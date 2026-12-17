import Foundation
import GRDB
import Testing
@testable import SillonCore

@Suite("Vitesse du catalogue")
struct CatalogSpeedTests {
    @Test func laDetectionDeDoublonGardeLeMemeCritere() throws {
        let catalog = try Catalog.inMemory()
        func add(_ title: String, _ artist: String?, _ duration: Double) throws -> Int64 {
            var track = Track(title: title)
            track.artist = artist
            track.duration = duration
            return try catalog.add(track, file: FileReference(locationID: UUID(), path: "\(title)\(duration).mp3"))
        }
        let exact = try add("Café Noir", "Ténèbres", 100)
        let minus2 = try add("café noir", "TÉNÈBRES", 98)
        let plus2 = try add("CAFÉ NOIR", "ténèbres", 102)
        _ = try add("Café Noir", "Ténèbres", 102.01)
        _ = try add("Café Noir", "Ténèbres", 97.99)
        _ = try add("Cafe Noir", "Ténèbres", 100)
        _ = try add("Café Noir", "Autre", 100)
        let sansArtiste = try add("Piste", nil, 50)

        var probe = Track(title: "Café noir")
        probe.artist = "ténèbres"
        probe.duration = 100
        #expect(Set(try catalog.duplicates(of: probe).keys) == [exact, minus2, plus2])

        var piste = Track(title: "Piste")
        piste.duration = 51.5
        #expect(Set(try catalog.duplicates(of: piste).keys) == [sansArtiste])
        piste.duration = nil
        #expect(try catalog.duplicates(of: piste).isEmpty)
    }

    @Test func lesIndexSontUtilises() throws {
        let catalog = try Catalog.inMemory()
        let plans = try catalog.db.read { db -> [String] in
            func plan(_ sql: String) throws -> String {
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }.joined(separator: " | ")
            }
            return [
                try plan("SELECT rowID FROM track WHERE duration BETWEEN 1 AND 2 AND ABS(duration - 1) <= 2"),
                try plan("SELECT COUNT(*) FROM analysis WHERE qualityIssues > 0"),
                try plan("""
                    SELECT COUNT(*) FROM trackFile LEFT JOIN analysis ON analysis.trackRowID = trackFile.trackRowID
                    WHERE analysis.version IS NULL OR analysis.version < 3
                    """),
            ]
        }
        #expect(plans[0].contains("track_duration"), "\(plans[0])")
        #expect(plans[1].contains("analysis_quality"), "\(plans[1])")
        // L'arriéré cherche chaque analyse par sa clé : aucun index sur la version n'y servirait.
        #expect(plans[2].contains("analysis USING INTEGER PRIMARY KEY"), "\(plans[2])")
    }

    @Test func lesReglagesSQLiteSontAppliques() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let catalog = try Catalog(directory: folder)
        let values = try catalog.db.read { db in
            (try Int.fetchOne(db, sql: "PRAGMA synchronous"), try Int.fetchOne(db, sql: "PRAGMA cache_size"),
             try Int.fetchOne(db, sql: "PRAGMA temp_store"))
        }
        #expect(values.0 == 1 && values.1 == -65536 && values.2 == 2)
    }

    @Test func doublonSurVingtMilleMorceaux() throws {
        let catalog = try Catalog.inMemory()
        try catalog.db.write { db in
            for index in 0..<20_000 {
                try db.execute(sql: """
                    INSERT INTO track (id, title, artist, duration, isCompilation, rating, isLoved, playCount, skipCount, externalIDs)
                    VALUES (?, ?, ?, ?, 0, 0, 0, 0, 0, '{}')
                    """,
                               arguments: [UUID().uuidString, "Titre \(index)", "Artiste \(index % 500)", Double(60 + index % 600) + Double(index % 97) / 97])
            }
        }
        var probe = Track(title: "titre 12345")
        probe.artist = "artiste 345"
        probe.duration = Double(60 + 12345 % 600) + Double(12345 % 97) / 97
        let start = Date()
        let found = try catalog.duplicates(of: probe)
        let after = Date().timeIntervalSince(start)
        // L'ancien filtre, pour comparer.
        let collation = "COLLATE \(DatabaseCollation.localizedCaseInsensitiveCompare.name)"
        let startOld = Date()
        let old = try catalog.db.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT rowID FROM track
                WHERE title \(collation) = ? AND COALESCE(artist, '') \(collation) = ? AND ABS(duration - ?) <= 2
                """, arguments: [probe.title, probe.artist ?? "", probe.duration])
        }
        print("TEMPS doublon 20000 morceaux : avant", Date().timeIntervalSince(startOld), "après", after)
        #expect(found.count == 1 && Set(found.keys) == Set(old))
    }

    /// Le même nombre que l'ancien calcul (`partiallyCoveredAlbums().count`) sur un catalogue varié.
    @Test func lesAlbumsAPochettePartielleSeComptentEnBase() throws {
        let catalog = try Catalog.inMemory()
        let location = MusicLocation(id: UUID(), name: "D")
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/D"))
        var results: [Int64: Bool] = [:]
        var number = 0
        func add(album: String?, artist: String?, albumArtist: String? = nil, compilation: Bool = false, cover: Bool?) throws {
            number += 1
            var track = Track(title: "T\(number)")
            track.album = album
            track.artist = artist
            track.albumArtist = albumArtist
            track.isCompilation = compilation
            let row = try catalog.add(track, file: FileReference(locationID: location.id, path: "\(number).mp3"))
            if let cover { results[row] = cover }
        }
        // Partiel ; sans pochette ; avec toutes ; même titre d'album chez deux artistes (un partiel, un complet).
        try add(album: "A", artist: "X", cover: true); try add(album: "A", artist: "X", cover: false)
        try add(album: "B", artist: "X", cover: false); try add(album: "B", artist: "X", cover: false)
        try add(album: "C", artist: "X", cover: true); try add(album: "C", artist: "X", cover: true)
        try add(album: "A", artist: "Y", cover: true); try add(album: "A", artist: "Y", cover: true)
        // Une compilation : les artistes diffèrent mais l'album est le même ; un artiste d'album compte aussi.
        try add(album: "Comp", artist: "P", compilation: true, cover: true); try add(album: "Comp", artist: "Q", compilation: true, cover: false)
        try add(album: "D", artist: "P", albumArtist: "Z", cover: true); try add(album: "D", artist: "Q", albumArtist: "Z", cover: false)
        try add(album: "D", artist: "P", cover: true); try add(album: "D", artist: "Q", cover: false)
        // Sans album, album vide, morceau pas encore regardé, album sans artiste.
        try add(album: nil, artist: "X", cover: true); try add(album: "", artist: "X", cover: false)
        try add(album: "E", artist: "X", cover: true); try add(album: "E", artist: "X", cover: nil)
        try add(album: "F", artist: nil, cover: true); try add(album: "F", artist: nil, cover: false)
        try catalog.saveCoverChecks(results)
        let count = try catalog.partiallyCoveredAlbumCount()
        #expect(count == (try catalog.partiallyCoveredAlbums().count))
        #expect(count == 4)  // A de X, Comp, D de Z, F
    }

    @Test func lesPlaylistsIntelligentesSeComptentASeparement() throws {
        let catalog = try Catalog.inMemory()
        for genre in ["Techno", "Techno", "House"] {
            var track = Track(title: "T")
            track.genre = genre
            try catalog.add(track, file: FileReference(locationID: UUID(), path: UUID().uuidString))
        }
        let smart = try catalog.createSmartPlaylist(named: "Techno", rules: SmartRules(conditions: [.init(.genre, .is, text: "Techno")])).id
        let normal = try catalog.createPlaylist(named: "Normale").id
        try catalog.setEntries([1, 3], of: normal)
        let full = try catalog.playlistSummaries()
        let light = try catalog.playlistSummaries(countingSmart: false)
        #expect(full.map(\.id) == light.map(\.id))
        #expect(full.first { $0.id == smart }?.trackCount == 2 && light.first { $0.id == smart }?.isSmart == true)
        #expect(light.first { $0.id == normal }?.trackCount == 2)
        #expect(try catalog.smartPlaylistCounts() == [smart: 2])
    }
}
