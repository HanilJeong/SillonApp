import Foundation
import GRDB

extension Catalog {
    /// La durée totale, en secondes, des morceaux `rows` (ceux dont la durée est inconnue comptent pour zéro).
    /// Un morceau présent deux fois dans une playlist compte deux fois, comme dans le nombre de morceaux.
    /// Le catalogue ne retient pas la taille des fichiers : elle n'y est donc pas.
    public func totalDuration(ofRows rows: [Int64]) throws -> TimeInterval {
        var times: [Int64: Int] = [:]
        for row in rows { times[row, default: 0] += 1 }
        let unique = Array(times.keys)
        return try db.read { db in
            // Par paquets : une liste de 100 000 numéros dépasserait la longueur permise d'une requête.
            try stride(from: 0, to: unique.count, by: 10_000).reduce(0) { total, start in
                let list = unique[start..<min(start + 10_000, unique.count)].map(String.init).joined(separator: ",")
                let found = try Row.fetchAll(db, sql: "SELECT rowID, duration FROM track WHERE rowID IN (\(list)) AND duration IS NOT NULL")
                return total + found.reduce(0) { sum, row in
                    let id: Int64 = row["rowID"], duration: Double = row["duration"]
                    return sum + duration * Double(times[id] ?? 1)
                }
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
