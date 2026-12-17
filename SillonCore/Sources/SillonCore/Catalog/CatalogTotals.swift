import Foundation
import GRDB

extension Catalog {
    /// La durée totale, en secondes, des morceaux `rows` (ceux dont la durée est inconnue comptent pour zéro).
    /// Le catalogue ne retient pas la taille des fichiers : elle n'y est donc pas.
    public func totalDuration(ofRows rows: [Int64]) throws -> TimeInterval {
        try db.read { db in
            // Par paquets : une liste de 100 000 numéros dépasserait la longueur permise d'une requête.
            try stride(from: 0, to: rows.count, by: 10_000).reduce(0) { total, start in
                let list = rows[start..<min(start + 10_000, rows.count)].map(String.init).joined(separator: ",")
                return total + (try Double.fetchOne(db, sql: "SELECT TOTAL(duration) FROM track WHERE rowID IN (\(list))") ?? 0)
            }
        }
    }

    /// Les playlists (ni dossiers ni intelligentes) qui contiennent le morceau `row`, par ordre alphabétique.
    public func playlistIDs(containingTrack row: Int64) throws -> [Playlist.ID] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT playlist.id, playlist.name FROM playlistEntry
                JOIN playlist ON playlist.rowID = playlistEntry.playlistRowID
                WHERE playlistEntry.trackRowID = ? AND NOT playlist.isFolder AND playlist.smartRules IS NULL
                ORDER BY playlist.name COLLATE \(DatabaseCollation.localizedStandardCompare.name)
                """, arguments: [row]).map { $0["id"] }
        }
    }
}
