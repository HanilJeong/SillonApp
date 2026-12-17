import Foundation
import GRDB

/// Retirer des morceaux de la bibliothèque, fichiers à la corbeille.
extension Catalog {
    /// Ce qu'a fait un retrait.
    public struct RemovalReport: Sendable {
        public struct Failure: Sendable {
            public var title: String
            public var reason: String
        }

        /// Morceaux sortis du catalogue.
        public var removed = 0
        /// Morceaux laissés en place : leur fichier n'a pas pu être mis à la corbeille.
        public var failures: [Failure] = []
    }

    /// Les titres des morceaux dont le fichier est sur un disque qui n'est pas dans `available`.
    public func titlesOnUnavailableLocations(rows: [Int64], available: Set<MusicLocation.ID>) throws -> [String] {
        let stored = try tracks(rows: rows)
        return rows.compactMap { stored[$0] }
            .filter { $0.file.map { !available.contains($0.locationID) } ?? false }
            .map(\.track.title)
    }

    /// Retire ces morceaux du catalogue (et donc de toutes les playlists) et met leurs fichiers à la corbeille.
    ///
    /// Un fichier est d'abord mis à la corbeille, le morceau n'est retiré qu'ensuite : en cas d'échec,
    /// le morceau reste, intact. Un fichier que d'autres morceaux utilisent encore, ou déjà absent du disque,
    /// n'est pas touché. Un morceau dont le disque n'est pas dans `folders` est refusé.
    /// `trash` : la mise à la corbeille (jamais une suppression directe).
    public func removeFromLibrary(rows: [Int64], folders: [MusicLocation.ID: URL],
                                  trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws -> RemovalReport {
        let stored = try tracks(rows: rows)
        let removing = Set(rows)
        var report = RemovalReport()
        var removable: [Int64] = []
        for row in rows {
            guard let item = stored[row] else { continue }
            if let file = item.file {
                guard let folder = folders[file.locationID] else {
                    report.failures.append(.init(title: item.track.title, reason: localized("Son disque n'est pas branché.")))
                    continue
                }
                let url = folder.appending(path: file.path)
                if FileManager.default.fileExists(atPath: url.path), try !isUsed(file, besides: removing) {
                    do { try trash(url) } catch {
                        report.failures.append(.init(title: item.track.title, reason: error.localizedDescription))
                        continue
                    }
                }
            }
            removable.append(row)
        }
        try db.write { try Self.deleteTracks(removable, $0) }
        report.removed = removable.count
        return report
    }

    /// Vrai si un morceau autre que `rows` est relié à ce fichier.
    private func isUsed(_ file: FileReference, besides rows: Set<Int64>) throws -> Bool {
        try db.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                               WHERE location.id = ? AND trackFile.path = ?
                                 AND trackFile.trackRowID NOT IN (\(rows.map(String.init).joined(separator: ","))))
                """, arguments: [file.locationID.uuidString, file.path]) ?? false
        }
    }
}
