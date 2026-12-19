import Foundation
import GRDB

/// Trouver et fusionner les morceaux présents plusieurs fois dans la bibliothèque.
extension Catalog {
    /// Ce qu'a fait une fusion de doublons.
    public struct MergeReport: Sendable {
        /// Fichiers rangés dans `Archive/`.
        public var archived: [FileReference] = []
        /// Fichiers laissés en place parce que leur disque n'est pas branché.
        public var leftInPlace: [FileReference] = []
    }

    /// Les groupes de doublons : même titre et même artiste (sans tenir compte de la casse ni des
    /// accents), durées à deux secondes près. Dans chaque groupe, le morceau à garder vient d'abord :
    /// le fichier sans perte, puis le meilleur débit, puis le plus joué.
    public func duplicateGroups() throws -> [[Int64]] {
        let rows = try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT track.rowID, track.title, COALESCE(track.artist, ''), track.duration,
                       COALESCE(\(Self.qualityField("isLossless")), 0), COALESCE(\(Self.qualityField("bitRate")), 0), track.playCount
                FROM track LEFT JOIN analysis ON analysis.trackRowID = track.rowID
                WHERE track.duration IS NOT NULL
                """)
        }
        struct Candidate { var row: Int64; var duration: Double; var lossless: Bool; var bitRate: Int; var plays: Int }
        var byName: [String: [Candidate]] = [:]
        for row in rows {
            let title: String = row[1], artist: String = row[2]
            let name = [title, artist].map {
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                    .trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\u{1F}")
            byName[name, default: []].append(Candidate(row: row[0], duration: row[3], lossless: row[4], bitRate: row[5], plays: row[6]))
        }

        var groups: [[Candidate]] = []
        for (_, candidates) in byName where candidates.count > 1 {
            // Des durées qui se suivent à deux secondes près forment un groupe.
            var current: [Candidate] = []
            for candidate in candidates.sorted(by: { $0.duration < $1.duration }) {
                if let last = current.last, candidate.duration - last.duration > 2 {
                    if current.count > 1 { groups.append(current) }
                    current = []
                }
                current.append(candidate)
            }
            if current.count > 1 { groups.append(current) }
        }
        return groups
            .map { group in
                group.sorted {
                    ($0.lossless ? 1 : 0, $0.bitRate, $0.plays, -$0.row) > ($1.lossless ? 1 : 0, $1.bitRate, $1.plays, -$1.row)
                }.map(\.row)
            }
            .sorted { $0.min()! < $1.min()! }
    }

    /// Garde le morceau `keep` et retire les autres : leurs places dans les playlists passent à `keep`,
    /// leurs compteurs s'y ajoutent, et leurs fichiers (s'ils ne servent plus) vont dans `Archive/`.
    /// `folders` : les disques branchés et leur dossier. Rien n'est supprimé.
    public func mergeDuplicates(keeping keep: Int64, removing others: [Int64],
                                folders: [MusicLocation.ID: URL]) throws -> MergeReport {
        let others = others.filter { $0 != keep }
        guard !others.isEmpty else { return MergeReport() }
        let list = others.map(String.init).joined(separator: ",")
        let files = try db.write { db -> [FileReference] in
            let files = try Row.fetchAll(db, sql: """
                SELECT location.id, trackFile.path FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                WHERE trackFile.trackRowID IN (\(list))
                """).map { FileReference(locationID: $0[0], path: $0[1]) }
            try db.execute(sql: "UPDATE playlistEntry SET trackRowID = ? WHERE trackRowID IN (\(list))", arguments: [keep])
            try db.execute(sql: """
                UPDATE track SET
                    playCount = playCount + (SELECT SUM(playCount) FROM track WHERE rowID IN (\(list))),
                    skipCount = skipCount + (SELECT SUM(skipCount) FROM track WHERE rowID IN (\(list))),
                    rating = MAX(rating, (SELECT MAX(rating) FROM track WHERE rowID IN (\(list)))),
                    isLoved = isLoved OR (SELECT MAX(isLoved) FROM track WHERE rowID IN (\(list))),
                    dateAdded = MIN(COALESCE(dateAdded, '9999'), COALESCE((SELECT MIN(dateAdded) FROM track WHERE rowID IN (\(list))), '9999')),
                    lastPlayed = MAX(COALESCE(lastPlayed, ''), COALESCE((SELECT MAX(lastPlayed) FROM track WHERE rowID IN (\(list))), ''))
                WHERE rowID = ?
                """, arguments: [keep])
            try db.execute(sql: "UPDATE track SET dateAdded = NULL WHERE rowID = ? AND dateAdded = '9999'", arguments: [keep])
            try db.execute(sql: "UPDATE track SET lastPlayed = NULL WHERE rowID = ? AND lastPlayed = ''", arguments: [keep])
            // L'historique des morceaux retirés passe au morceau gardé, avant la suppression en cascade.
            let removed = try Row.fetchAll(db, sql: "SELECT title, artist FROM track WHERE rowID IN (\(list))")
                .map { [$0[1] as String?, $0[0] as String?].compactMap { $0 }.joined(separator: " – ") }
            try db.execute(sql: "UPDATE trackEvent SET trackRowID = ? WHERE trackRowID IN (\(list))", arguments: [keep])
            // Les cues rekordbox aussi, ou mis de côté si le morceau gardé a déjà les siens.
            try Self.mergeCues(db, keeping: keep, removing: others)
            try Self.record(db, row: keep, kind: .merged, detail: ["removed": removed.joined(separator: " | "), "count": String(others.count)])
            try Self.deleteTracks(others, db)
            return files
        }

        var report = MergeReport()
        for file in Set(files) where try !isUsed(file) {
            if let folder = folders[file.locationID] {
                try MusicImporter.archive(file, in: folder)
                report.archived.append(file)
            } else {
                report.leftInPlace.append(file)
            }
        }
        return report
    }

    /// Retire ces morceaux du catalogue : leurs fichiers, leurs places dans les playlists, leur analyse
    /// et leurs écritures en attente partent avec (suppression en cascade). Leurs cues rekordbox, eux, sont
    /// d'abord mis de côté.
    static func deleteTracks(_ rows: [Int64], _ db: Database) throws {
        guard !rows.isEmpty else { return }
        try stashCues(db, rows: rows, reason: .removed)
        try db.execute(sql: "DELETE FROM track WHERE rowID IN (\(rows.map(String.init).joined(separator: ",")))")
    }
}
