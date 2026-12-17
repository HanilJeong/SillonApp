import Foundation
import GRDB

/// Quels morceaux ont une pochette dans leur fichier : de quoi lister ceux à qui il en manque une.
extension Catalog {

    /// Des morceaux pas encore regardés, reliés à un fichier sur l'un des emplacements `locations`.
    public func tracksToCheckForCover(in locations: Set<MusicLocation.ID>, limit: Int) throws -> [(row: Int64, file: FileReference)] {
        guard !locations.isEmpty else { return [] }
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT track.rowID, location.id, trackFile.path FROM track
                JOIN trackFile ON trackFile.trackRowID = track.rowID
                JOIN location ON location.rowID = trackFile.locationRowID
                WHERE track.rowID NOT IN (SELECT trackRowID FROM cover)
                  AND location.id IN (\(locations.map { "'\($0.uuidString)'" }.joined(separator: ",")))
                LIMIT ?
                """, arguments: [limit]).map { ($0[0], FileReference(locationID: $0[1], path: $0[2])) }
        }
    }

    /// Retient, pour chaque morceau, si son fichier porte une pochette.
    public func saveCoverChecks(_ results: [Int64: Bool]) throws {
        try db.write { db in
            for (row, hasCover) in results {
                try db.execute(sql: "INSERT OR REPLACE INTO cover (trackRowID, hasCover) VALUES (?, ?)", arguments: [row, hasCover])
            }
        }
    }

    /// Ces morceaux seront regardés à nouveau (une pochette vient d'y être posée, par exemple).
    public func forgetCoverChecks(rows: [Int64]) throws {
        try db.write { db in
            for row in rows { try db.execute(sql: "DELETE FROM cover WHERE trackRowID = ?", arguments: [row]) }
        }
    }

    /// Le nombre d'albums dont au moins un morceau n'a pas de pochette.
    public func albumsWithoutCoverCount() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (
                    SELECT 1 FROM track JOIN cover ON cover.trackRowID = track.rowID AND NOT cover.hasCover
                    GROUP BY \(Self.albumKey), \(Self.albumArtistKey)
                )
                """) ?? 0
        }
    }

    /// Les albums (avec un nom) dont certains morceaux ont une pochette et d'autres non.
    public func partiallyCoveredAlbums() throws -> [PartialCoverAlbum] {
        let rows = try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(Self.albumKey), \(Self.albumArtistKey), track.rowID, cover.hasCover
                FROM track JOIN cover ON cover.trackRowID = track.rowID
                WHERE \(Self.albumKey) <> ''
                ORDER BY track.rowID
                """)
        }
        var albums: [String: PartialCoverAlbum] = [:]
        var order: [String] = []
        for row in rows {
            let title: String = row[0], artist: String = row[1], track: Int64 = row[2], hasCover: Bool = row[3]
            let key = title + "\u{1F}" + artist
            if albums[key] == nil {
                albums[key] = PartialCoverAlbum(title: title, artist: artist)
                order.append(key)
            }
            if hasCover { albums[key]!.withCover.append(track) } else { albums[key]!.withoutCover.append(track) }
        }
        return order.compactMap { albums[$0] }.filter { !$0.withCover.isEmpty && !$0.withoutCover.isEmpty }
    }

    /// Le nombre d'albums que `partiallyCoveredAlbums()` rend, compté par la base sans charger les morceaux.
    public func partiallyCoveredAlbumCount() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (
                    SELECT 1 FROM track JOIN cover ON cover.trackRowID = track.rowID
                    WHERE \(Self.albumKey) <> ''
                    GROUP BY \(Self.albumKey), \(Self.albumArtistKey)
                    HAVING MIN(cover.hasCover) = 0 AND MAX(cover.hasCover) = 1
                )
                """) ?? 0
        }
    }

    /// Le nombre de morceaux qui attendent d'être regardés.
    public func coverCheckBacklog() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trackFile WHERE trackRowID NOT IN (SELECT trackRowID FROM cover)") ?? 0
        }
    }
}

/// Un album dont la pochette n'est que sur certains morceaux.
public struct PartialCoverAlbum: Sendable, Hashable {
    public var title: String
    public var artist: String
    public var withCover: [Int64] = []
    public var withoutCover: [Int64] = []
}
