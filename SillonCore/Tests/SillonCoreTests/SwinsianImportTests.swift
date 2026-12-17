import Foundation
import GRDB
import Testing
@testable import SillonCore

@Suite("Import Swinsian")
struct SwinsianImportTests {
    /// Une base au schéma de Swinsian 3.1 (les colonnes qui servent), dans un dossier temporaire.
    private func makeLibrary(_ fill: (Database) throws -> Void) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Swinsian-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: dir.appendingPathComponent("Library.sqlite").path)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE track (track_id INTEGER PRIMARY KEY, title TEXT, artist TEXT, album TEXT, genre TEXT, length FLOAT,
                    dateadded FLOAT, lastplayed FLOAT, playcount INTEGER, rating INTEGER, path TEXT, filename TEXT, comment TEXT);
                CREATE TABLE playlist (playlist_id INTEGER PRIMARY KEY, name TEXT, pindex INTEGER, smart INTEGER, folder INTEGER);
                CREATE TABLE playlisttrack (id INTEGER PRIMARY KEY, playlist_id INTEGER, track_id INTEGER, tindex INTEGER);
                CREATE TABLE playlistfolderplaylist (id INTEGER PRIMARY KEY, playlistfolder_id INTEGER, playlist_id INTEGER, pindex INTEGER);
                CREATE TABLE topplaylist (topplaylist_id INTEGER PRIMARY KEY, pindex INTEGER UNIQUE, playlist_id INTEGER);
                """)
            try fill(db)
        }
        return dir
    }

    private func titles(_ r: SourceImport.Result, _ name: String) -> [String] {
        guard let p = r.library.playlists.first(where: { $0.name == name && $0.kind != .folder }) else { return [] }
        return p.trackIDs.map { id in r.library.tracks.first { $0.id == id }!.title }
    }

    @Test("Collection, ordre des playlists et des morceaux, dossier, doublon, note, écoutes, dates, intelligente laissée")
    func bibliotheque() throws {
        let dir = try makeLibrary { db in
            try db.execute(sql: """
                INSERT INTO track (track_id, title, artist, album, genre, length, dateadded, lastplayed, playcount, rating, path, filename, comment) VALUES
                    (1, 'Un', 'Artiste', 'Album', 'Electro', 200.5, 819201562.5, 819300000, 7, 4, '/Musique/un.aiff', 'un.aiff', 'à rejouer'),
                    (2, 'Deux', NULL, NULL, NULL, 100, 819201563, NULL, 0, 0, '/Musique/deux.aiff', 'deux.aiff', NULL),
                    (3, 'Hors playlist', NULL, NULL, NULL, 50, NULL, NULL, 0, 0, '/Musique/hors.aiff', 'hors.aiff', NULL),
                    (4, 'Sans chemin', NULL, NULL, NULL, 50, NULL, NULL, 0, 0, NULL, NULL, NULL);
                INSERT INTO playlist (playlist_id, name, pindex, smart, folder) VALUES
                    (1, 'Set A', 0, NULL, NULL), (2, 'Set B', 1, NULL, NULL), (3, 'Dossier', 2, NULL, 1),
                    (4, 'Dedans', 0, NULL, NULL), (5, 'Maligne', 3, 1, NULL);
                INSERT INTO topplaylist (pindex, playlist_id) VALUES (0, 2), (1, 3), (2, 1), (3, 5);
                INSERT INTO playlistfolderplaylist (playlistfolder_id, playlist_id, pindex) VALUES (3, 4, 0);
                INSERT INTO playlisttrack (playlist_id, track_id, tindex) VALUES (1, 2, 0), (1, 1, 1), (1, 2, 2), (2, 1, 0), (4, 2, 0);
                """)
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = try Data(contentsOf: dir.appendingPathComponent("Library.sqlite"))

        for input in [dir, dir.appendingPathComponent("Library.sqlite")] {
            let r = try SwinsianImporter.importLibrary(at: input)
            // L'ordre de premier niveau est celui de `topplaylist`, pas celui des identifiants.
            #expect(r.library.playlists.map(\.name) == ["Set B", "Dossier", "Dedans", "Set A"])
            #expect(r.library.playlists[1].kind == .folder)
            #expect(r.library.playlists[2].parentID == r.library.playlists[1].id)
            #expect(titles(r, "Set A") == ["Deux", "Un", "Deux"])
            #expect(titles(r, "Set B") == ["Un"] && titles(r, "Dedans") == ["Deux"])
            #expect(r.library.tracks.map(\.title) == ["Un", "Deux", "Hors playlist"])
            let un = r.library.tracks[0]
            #expect(un.artist == "Artiste" && un.album == "Album" && un.genre == "Electro" && un.duration == 200.5)
            #expect(un.rating == 4 && un.playCount == 7 && un.comments == "à rejouer")
            #expect(un.dateAdded == Date(timeIntervalSinceReferenceDate: 819201562.5))
            #expect(un.lastPlayed == Date(timeIntervalSinceReferenceDate: 819300000))
            #expect(un.sourceLocation?.path == "/Musique/un.aiff")
            #expect(r.library.tracks[1].lastPlayed == nil && r.library.tracks[2].dateAdded == nil)
            // La playlist intelligente et le morceau sans chemin (le texte dépend de la langue des tests).
            #expect(r.skipped.count == 2 && r.skipped.allSatisfy { $0.hasPrefix("Swinsian") })
        }
        // La bibliothèque de Swinsian n'a pas bougé.
        #expect(try Data(contentsOf: dir.appendingPathComponent("Library.sqlite")) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Library.sqlite"])
    }

    @Test("Un fichier absent, qui n'est pas une base, ou sans les bonnes tables lève une erreur")
    func erreurs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Swinsian-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: SourceImport.ImportError.self) { try SwinsianImporter.importLibrary(at: dir) }
        let fake = dir.appendingPathComponent("Library.sqlite")
        try Data("pas une base".utf8).write(to: fake)
        #expect(throws: SourceImport.ImportError.self) { try SwinsianImporter.importLibrary(at: fake) }
        try FileManager.default.removeItem(at: fake)
        try DatabaseQueue(path: fake.path).write { try $0.execute(sql: "CREATE TABLE autre (id INTEGER)") }
        #expect(throws: SourceImport.ImportError.self) { try SwinsianImporter.importLibrary(at: fake) }
    }
}
