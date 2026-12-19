import Foundation
import GRDB

/// L'empreinte d'un fichier : sa taille et sa date de modification. Bon marché à prendre (aucun contenu n'est lu),
/// ce qui permet de surveiller des dizaines de milliers de fichiers sur un disque externe.
public struct FileFingerprint: Equatable, Sendable {
    public var size: Int64
    public var modified: Date

    public init(size: Int64, modified: Date) {
        self.size = size
        self.modified = modified
    }

    /// `nil` si le fichier n'existe pas (ou n'est pas lisible).
    public init?(of file: URL) {
        // Un `URL` garde en mémoire les valeurs déjà lues : sans cela, une seconde lecture du même objet verrait l'ancienne empreinte.
        var file = file
        file.removeAllCachedResourceValues()
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        self.init(size: Int64(size), modified: modified)
    }

    /// La finesse des dates de modification du plus grossier des systèmes de fichiers courants : 2 secondes (FAT et exFAT,
    /// les clés USB et disques partagés avec Windows). Certains partages réseau arrondissent aussi.
    public static let granularity: TimeInterval = 2

    /// Vrai si `other` est la même empreinte, à la finesse des dates près.
    ///
    /// Le fichier est dit modifié si sa taille change, OU si sa date s'écarte de plus de `tolerance`. La marge couvre un
    /// disque qui arrondit la date une fois démonté puis rebranché (jusqu'à 2 s d'écart pour le même fichier). Elle ne peut
    /// cacher qu'une modification faite moins de 2 s après la dernière écriture de Sillon, sans changer la taille du fichier :
    /// une édition de tags à la main n'est pas si rapide, et elle change presque toujours la taille.
    public func matches(_ other: FileFingerprint, tolerance: TimeInterval = granularity) -> Bool {
        size == other.size && abs(modified.timeIntervalSince(other.modified)) <= tolerance
    }
}

/// Un fichier du catalogue avec l'empreinte que Sillon lui connaît (`nil` : pas encore connue).
public struct StampedFile: Sendable {
    public let row: Int64
    public let file: FileReference
    public let stamp: FileFingerprint?
}

extension Catalog {

    /// Les fichiers des emplacements `locations` (tous les morceaux, ou seulement `rows`) avec leur empreinte.
    public func stampedFiles(in locations: Set<MusicLocation.ID>, rows: [Int64]? = nil) throws -> [StampedFile] {
        guard !locations.isEmpty else { return [] }
        let ids = locations.map { "'\($0.uuidString)'" }.joined(separator: ",")
        let filter = rows.map { " AND trackFile.trackRowID IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT trackFile.trackRowID, location.id, trackFile.path, trackFile.size, trackFile.modified
                FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                WHERE location.id IN (\(ids))\(filter)
                ORDER BY trackFile.trackRowID
                """).compactMap { found in
                guard let location = UUID(uuidString: found[1]) else { return nil }
                let size: Int64? = found[3], modified: Double? = found[4]
                return StampedFile(row: found[0], file: FileReference(locationID: location, path: found[2]),
                                   stamp: size.flatMap { size in modified.map { FileFingerprint(size: size, modified: Date(timeIntervalSince1970: $0)) } })
            }
        }
    }

    /// L'empreinte connue du fichier d'un morceau (`nil` : pas encore connue).
    public func stamp(row: Int64) throws -> FileFingerprint? {
        try db.read { db in
            guard let found = try Row.fetchOne(db, sql: "SELECT size, modified FROM trackFile WHERE trackRowID = ?", arguments: [row]),
                  let size: Int64 = found[0], let modified: Double = found[1] else { return nil }
            return FileFingerprint(size: size, modified: Date(timeIntervalSince1970: modified))
        }
    }

    /// Vrai si le fichier est tel que Sillon l'a laissé : empreinte inconnue, ou identique à l'empreinte notée.
    public func isFileUnchanged(trackID: Track.ID, at file: URL) throws -> Bool {
        guard let row = try rows(ofTrackIDs: [trackID])[trackID], let known = try stamp(row: row),
              let current = FileFingerprint(of: file) else { return true }
        return known.matches(current)
    }

    /// Note les empreintes, d'un seul bloc.
    public func setStamps(_ stamps: [Int64: FileFingerprint]) throws {
        guard !stamps.isEmpty else { return }
        try db.write { db in
            let statement = try db.cachedStatement(sql: "UPDATE trackFile SET size = ?, modified = ? WHERE trackRowID = ?")
            for (row, stamp) in stamps {
                try statement.execute(arguments: [stamp.size, stamp.modified.timeIntervalSince1970, row])
            }
        }
    }

    /// Prend l'empreinte actuelle des fichiers de ces morceaux : à appeler APRÈS que Sillon a écrit ou remplacé un fichier,
    /// pour qu'il ne se signale pas lui-même.
    public func stampFiles(rows: [Int64], folders: [MusicLocation.ID: URL]) throws {
        let files = try stampedFiles(in: Set(folders.keys), rows: rows)
        var stamps: [Int64: FileFingerprint] = [:]
        for found in files {
            guard let folder = folders[found.file.locationID], let stamp = FileFingerprint(of: folder.appending(path: found.file.path)) else { continue }
            stamps[found.row] = stamp
        }
        try setStamps(stamps)
    }

    /// Comme `stampFiles(rows:folders:)`, pour les morceaux que `CoverWriter.Report.writtenTracks` nomme.
    public func stampFiles(tracks ids: [Track.ID], folders: [MusicLocation.ID: URL]) throws {
        guard !ids.isEmpty else { return }
        try stampFiles(rows: Array(try rows(ofTrackIDs: ids).values), folders: folders)
    }
}
