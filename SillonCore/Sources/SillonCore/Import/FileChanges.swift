import Foundation
import GRDB

extension TrackEvent.Kind {
    /// Des infos reprises du fichier, modifié dans un autre logiciel.
    public static let fileRead = TrackEvent.Kind(rawValue: "relecture")
    /// Le son du fichier a changé (durée ou format) : l'analyse et la pochette sont refaites.
    public static let soundChanged = TrackEvent.Kind(rawValue: "son")
}

/// Repère les fichiers modifiés ailleurs que dans Sillon (rekordbox, un éditeur de tags, le Finder) et en montre les différences.
///
/// Rien n'est appliqué sans décision : `scan` ne touche à aucune info du catalogue, il note seulement les empreintes sans
/// surprise (`FileFingerprint`). L'utilisateur choisit ensuite, morceau par morceau et info par info (`Catalog.resolve`).
public enum FileChanges {

    /// Une différence qui ne concerne plus le catalogue actuel (remplacé depuis, par une restauration ou une reprise).
    public struct StaleChange: Error {}

    /// Une info qui diffère entre le catalogue et le fichier.
    public struct Difference: Identifiable, Hashable, Sendable {
        /// Une seule des infos de `TagFields` (la piste et son total vont ensemble, comme dans le fichier).
        public let field: TagFields
        /// Ce que dit le catalogue ; `nil` si l'info est vide.
        public let sillon: String?
        /// Ce que dit le fichier ; `nil` si l'info est vide.
        public let file: String?
        /// Une écriture de Sillon attend sur cette même info : les deux valeurs se disputent le fichier.
        public let hasPendingWrite: Bool
        public var id: Int { field.rawValue }
    }

    /// Le son du fichier n'est plus celui que Sillon a analysé.
    public struct SoundChange: Hashable, Sendable {
        public let oldDuration: TimeInterval?
        public let newDuration: TimeInterval?
        /// Le format (sans perte ou non, fréquence, profondeur) n'est plus le même.
        public let formatChanged: Bool
    }

    /// Un morceau dont le fichier a changé, avec ce qui diffère.
    public struct Change: Identifiable, Sendable {
        public let row: Int64
        public let trackID: Track.ID
        /// Le titre et l'artiste du catalogue, pour l'affichage.
        public let title: String
        public let artist: String?
        public let file: FileReference
        /// Ce que le fichier contient (relu).
        public let fileTrack: Track
        public internal(set) var differences: [Difference]
        public internal(set) var sound: SoundChange?
        /// L'empreinte du fichier relu : elle n'est notée qu'une fois tout décidé, pour que la différence reste signalée d'un lancement à l'autre.
        public let stamp: FileFingerprint
        public var id: Int64 { row }

        public var fields: TagFields { differences.reduce([]) { $0.union($1.field) } }
        public var conflicts: [Difference] { differences.filter(\.hasPendingWrite) }
        public var isEmpty: Bool { differences.isEmpty && sound == nil }
    }

    public struct Report: Sendable {
        public var changes: [Change] = []
        /// Les fichiers dont l'empreinte a été notée pour la première fois, sans rien relire.
        public var recorded = 0
        /// Les fichiers relus.
        public var reread = 0
        /// Les fichiers relus dont rien d'important n'a changé (pochette, autre atome…) : l'empreinte est mise à jour sans bruit.
        public var refreshed = 0
        /// Les fichiers que Sillon n'a pas pu relire (rien n'est noté : ils seront retentés).
        public var unreadable = 0
    }

    /// Plus de ce nombre de secondes d'écart sur la durée : le son n'est plus le même (un encodage change la durée de quelques
    /// millisecondes, un montage de bien plus).
    static let durationTolerance: TimeInterval = 0.5

    // MARK: - Comparer

    /// Compare l'empreinte de chaque fichier à celle que Sillon a notée, et relit ceux qui ont changé.
    ///
    /// - `rows` : seulement ces morceaux (« Relire les infos du fichier ») ; `nil` : tous ceux des emplacements joignables.
    /// - `force` : relit même si l'empreinte n'a pas changé.
    /// - `recordingStamps` : `false` en lecture seule (un autre Mac a la main sur le catalogue) : on compare, on n'écrit rien.
    /// - Une empreinte inconnue (`nil`) n'est jamais un changement : elle est notée, sans rien relire, sauf avec `force`.
    /// - Un fichier disparu n'est pas l'affaire de cette passe.
    public static func scan(
        _ catalog: Catalog, locations: [MusicLocation.ID: URL], rows: [Int64]? = nil, force: Bool = false,
        recordingStamps: Bool = true, tolerance: TimeInterval = FileFingerprint.granularity
    ) async throws -> Report {
        var report = Report()
        let files = try catalog.stampedFiles(in: Set(locations.keys), rows: rows)
        var toRecord: [Int64: FileFingerprint] = [:]
        var toRead: [(file: StampedFile, current: FileFingerprint)] = []

        for found in files {
            if Task.isCancelled { break }
            guard let folder = locations[found.file.locationID],
                  let current = FileFingerprint(of: folder.appending(path: found.file.path)) else { continue }
            if let known = found.stamp {
                if force || !known.matches(current, tolerance: tolerance) { toRead.append((found, current)) }
            } else if force {
                toRead.append((found, current))
            } else {
                toRecord[found.row] = current
            }
            // Par paquets : la vraie bibliothèque compte des dizaines de milliers de fichiers.
            if toRecord.count >= 500 {
                if recordingStamps { try catalog.setStamps(toRecord) }
                report.recorded += toRecord.count
                toRecord = [:]
            }
        }
        if recordingStamps { try catalog.setStamps(toRecord) }
        report.recorded += toRecord.count
        guard !toRead.isEmpty else { return report }

        let stored = try catalog.tracks(rows: toRead.map(\.file.row))
        let pending = try catalog.pendingFields()
        var refreshed: [Int64: FileFingerprint] = [:]
        for (found, current) in toRead {
            if Task.isCancelled { break }
            guard let folder = locations[found.file.locationID], let track = stored[found.row] else { continue }
            let url = folder.appending(path: found.file.path)
            guard let fileTrack = try? await TagReader.read(url) else {
                report.unreadable += 1
                continue
            }
            report.reread += 1
            let change = Change(
                row: found.row, trackID: track.track.id, title: track.track.title, artist: track.track.artist, file: found.file,
                fileTrack: fileTrack,
                differences: differences(of: track.track, fileTrack: fileTrack, fileName: url.deletingPathExtension().lastPathComponent,
                                         pending: pending[found.row] ?? [], comparesLyrics: TagWriter.writesLyrics(to: url)),
                sound: soundChange(of: track, fileTrack: fileTrack, url: url), stamp: current)
            if change.isEmpty {
                refreshed[found.row] = current
                report.refreshed += 1
            } else {
                report.changes.append(change)
            }
        }
        if recordingStamps { try catalog.setStamps(refreshed) }
        return report
    }

    /// Les infos qui diffèrent entre un morceau du catalogue et ce que son fichier contient.
    ///
    /// Seules comptent les infos que Sillon écrit dans les fichiers (`TagFields`) : une note, un compteur d'écoutes ou une date
    /// ne vivent que dans le catalogue. Les textes sont comparés sans les espaces autour, un texte vide valant « pas d'info ».
    static func differences(of track: Track, fileTrack: Track, fileName: String, pending: TagFields,
                            comparesLyrics: Bool = true) -> [Difference] {
        var found: [Difference] = []
        func compare(_ field: TagFields, _ sillon: String?, _ file: String?, ignoringEmptyFile: Bool = false) {
            let sillon = normalized(sillon), file = normalized(file)
            if sillon == file || (ignoringEmptyFile && file == nil) { return }
            found.append(Difference(field: field, sillon: sillon, file: file, hasPendingWrite: pending.contains(field)))
        }
        // Un fichier sans titre reçoit son nom de fichier à la lecture : ce n'est pas un titre que le fichier porte.
        if normalized(fileTrack.title) != normalized(fileName) { compare(.title, track.title, fileTrack.title) }
        compare(.artist, track.artist, fileTrack.artist)
        compare(.albumArtist, track.albumArtist, fileTrack.albumArtist)
        compare(.album, track.album, fileTrack.album)
        compare(.composer, track.composer, fileTrack.composer)
        compare(.genre, track.genre, fileTrack.genre)
        compare(.grouping, track.grouping, fileTrack.grouping)
        compare(.comments, track.comments, fileTrack.comments)
        compare(.year, track.year.map(String.init), fileTrack.year.map(String.init))
        compare(.track, numbers(track.trackNumber, track.trackCount), numbers(fileTrack.trackNumber, fileTrack.trackCount))
        compare(.disc, numbers(track.discNumber, track.discCount), numbers(fileTrack.discNumber, fileTrack.discCount))
        compare(.compilation, track.isCompilation ? "1" : "0", fileTrack.isCompilation ? "1" : "0")
        // Tous les formats ne portent pas le label ni le numéro de catalogue : leur absence du fichier n'est pas une différence.
        compare(.label, track.label, fileTrack.label, ignoringEmptyFile: true)
        compare(.catalogNumber, track.catalogNumber, fileTrack.catalogNumber, ignoringEmptyFile: true)
        // De même pour les champs de la 1.2 : un fichier d'avant n'en porte aucun.
        compare(.remixer, track.remixer, fileTrack.remixer, ignoringEmptyFile: true)
        compare(.featuring, track.featuring, fileTrack.featuring, ignoringEmptyFile: true)
        compare(.mixName, track.mixName, fileTrack.mixName, ignoringEmptyFile: true)
        // Les paroles d'un M4A ne sont jamais écrites par Sillon : elles n'ont pas à concorder avec le fichier.
        if comparesLyrics { compare(.lyrics, track.lyrics, fileTrack.lyrics, ignoringEmptyFile: true) }
        // La note et le cœur, que Sillon écrit aussi depuis la 1.2 : changés par un autre logiciel, ils ne doivent pas
        // être écrasés en silence par une écriture en attente. Un fichier sans note ni cœur ne dit rien.
        compare(.rating, track.rating > 0 ? String(track.rating) : nil, fileTrack.rating > 0 ? String(fileTrack.rating) : nil,
                ignoringEmptyFile: true)
        compare(.loved, track.isLoved ? "1" : nil, fileTrack.isLoved ? "1" : nil, ignoringEmptyFile: true)
        return found
    }

    private static func normalized(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    private static func numbers(_ number: Int?, _ count: Int?) -> String? {
        switch (number, count) {
        case (nil, nil): nil
        case (let number?, nil): String(number)
        case (let number, let count?): "\(number.map(String.init) ?? "")/\(count)"
        }
    }

    private static func soundChange(of stored: StoredTrack, fileTrack: Track, url: URL) -> SoundChange? {
        let durationChanged: Bool
        if let old = stored.track.duration, let new = fileTrack.duration { durationChanged = abs(old - new) > durationTolerance } else { durationChanged = false }
        var formatChanged = false
        // Le format n'est connu que d'un morceau déjà analysé ; le débit n'est pas comparé (il bouge avec la taille des tags).
        if let old = stored.properties, let now = try? AudioQuality(file: url) {
            formatChanged = old.isLossless != now.isLossless || abs(old.sampleRate - now.sampleRate) > 1 || old.bitDepth != now.bitDepth
        }
        guard durationChanged || formatChanged else { return nil }
        return SoundChange(oldDuration: stored.track.duration, newDuration: fileTrack.duration, formatChanged: formatChanged)
    }
}

extension FileChanges.Change {
    /// Ce qui reste à décider une fois `decided` réglé.
    func removing(_ decided: TagFields) -> FileChanges.Change {
        var rest = self
        rest.differences.removeAll { decided.contains($0.field) }
        rest.sound = nil
        return rest
    }
}

extension Track {
    /// Reprend de `other` les infos `fields`.
    mutating func take(_ fields: TagFields, from other: Track) {
        if fields.contains(.title) { title = other.title }
        if fields.contains(.artist) { artist = other.artist }
        if fields.contains(.albumArtist) { albumArtist = other.albumArtist }
        if fields.contains(.album) { album = other.album }
        if fields.contains(.composer) { composer = other.composer }
        if fields.contains(.genre) { genre = other.genre }
        if fields.contains(.grouping) { grouping = other.grouping }
        if fields.contains(.comments) { comments = other.comments }
        if fields.contains(.year) { year = other.year }
        if fields.contains(.track) { (trackNumber, trackCount) = (other.trackNumber, other.trackCount) }
        if fields.contains(.disc) { (discNumber, discCount) = (other.discNumber, other.discCount) }
        if fields.contains(.compilation) { isCompilation = other.isCompilation }
        if fields.contains(.label) { label = other.label }
        if fields.contains(.catalogNumber) { catalogNumber = other.catalogNumber }
        if fields.contains(.remixer) { remixer = other.remixer }
        if fields.contains(.featuring) { featuring = other.featuring }
        if fields.contains(.mixName) { mixName = other.mixName }
        if fields.contains(.lyrics) { lyrics = other.lyrics }
        if fields.contains(.rating) { rating = other.rating }
        if fields.contains(.loved) { isLoved = other.isLoved }
    }
}

extension Catalog {

    /// Les infos en attente d'écriture dans les fichiers, par morceau.
    func pendingFields() throws -> [Int64: TagFields] {
        try db.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT trackRowID, fields FROM pendingWrite").map { ($0[0] as Int64, TagFields(rawValue: $0[1])) })
        }
    }

    /// Règle une partie d'un changement, d'un seul bloc.
    ///
    /// - `fileFields` : le catalogue prend les valeurs du fichier. Elles ne repartent pas dans le fichier (il les a déjà) :
    ///   une écriture en attente sur ces infos est retirée. Une ligne « relecture » est écrite au registre.
    /// - `sillonFields` : le catalogue garde ses valeurs, et elles sont mises en attente pour être écrites dans le fichier.
    /// - Si le son a changé (durée, format), la durée est reprise du fichier, l'analyse et la pochette sont refaites, et le
    ///   registre le dit : le son est un fait du fichier, pas un choix.
    /// - L'empreinte n'est notée que lorsque plus rien ne reste à décider.
    ///
    /// Rend les anciennes valeurs du morceau (pour annuler avec `restore`) et ce qui reste à décider.
    /// Refusé (`FileChanges.StaleChange`) si la ligne ne désigne plus le même morceau ni le même fichier : le catalogue a été
    /// remplacé depuis la comparaison.
    @discardableResult
    public func resolve(_ change: FileChanges.Change, takingFile fileFields: TagFields, keepingSillon sillonFields: TagFields
    ) throws -> (old: [Int64: Track], remaining: FileChanges.Change) {
        let remaining = change.removing(fileFields.union(sillonFields))
        let now = Date()
        let old: [Int64: Track] = try db.write { db in
            let current = try Row.fetchOne(db, sql: """
                SELECT track.id, location.id, trackFile.path FROM track
                JOIN trackFile ON trackFile.trackRowID = track.rowID
                JOIN location ON location.rowID = trackFile.locationRowID WHERE track.rowID = ?
                """, arguments: [change.row])
            guard let current, current[0] as String == change.trackID.uuidString,
                  current[1] as String == change.file.locationID.uuidString, current[2] as String == change.file.path
            else { throw FileChanges.StaleChange() }
            var old: [Int64: Track] = [:]
            if var record = try TrackRecord.fetchOne(db, key: change.row) {
                let before = record.track
                record.track.take(fileFields, from: change.fileTrack)
                if change.sound != nil, let duration = change.fileTrack.duration { record.track.duration = duration }
                if record.track != before {
                    old[change.row] = before
                    try record.update(db)
                    try Self.record(db, row: change.row, from: before, to: record.track, kind: .fileRead,
                                    detail: ["source": "fichier"], date: now)
                }
            }
            if let sound = change.sound {
                try Self.record(db, row: change.row, kind: .soundChanged, field: "duration",
                                old: sound.oldDuration.map { String($0) }, new: sound.newDuration.map { String($0) },
                                detail: sound.formatChanged ? ["format": "1"] : nil, date: now)
                try db.execute(sql: "UPDATE analysis SET version = 0 WHERE trackRowID = ?", arguments: [change.row])
                try db.execute(sql: "DELETE FROM cover WHERE trackRowID = ?", arguments: [change.row])
            }
            if !fileFields.isEmpty {
                try db.execute(sql: "UPDATE pendingWrite SET fields = fields & ? WHERE trackRowID = ?",
                               arguments: [~fileFields.rawValue, change.row])
                try db.execute(sql: "DELETE FROM pendingWrite WHERE trackRowID = ? AND fields = 0", arguments: [change.row])
            }
            if !sillonFields.isEmpty {
                try Self.queueWrite(db, row: change.row, fields: sillonFields)
            }
            if remaining.isEmpty {
                try db.execute(sql: "UPDATE trackFile SET size = ?, modified = ? WHERE trackRowID = ?",
                               arguments: [change.stamp.size, change.stamp.modified.timeIntervalSince1970, change.row])
            }
            return old
        }
        return (old, remaining)
    }
}
