import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Une fausse bibliothèque Engine : `Engine Library/Database2/m.db` et trois fichiers audio vides dans `Musique`.
private struct FakeEngine {
    let root: URL
    var library: URL { root.appendingPathComponent("Engine Library") }
    var database: URL { library.appendingPathComponent("Database2/m.db") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("EngineImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        let music = root.appendingPathComponent("Musique")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        for name in ["a.mp3", "b.mp3", "c.mp3", "d.mp3"] { try Data().write(to: music.appendingPathComponent(name)) }
        // « e.mp3 » n'existe pas : le morceau manque.

        let queue = try DatabaseQueue(path: database.path)
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE Track (id INTEGER PRIMARY KEY AUTOINCREMENT, length INTEGER, path TEXT, title TEXT,
                    artist TEXT, album TEXT, genre TEXT, comment TEXT, rating INTEGER, timeLastPlayed INTEGER,
                    dateAdded INTEGER, bpm INTEGER);
                CREATE TABLE Playlist (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, parentListId INTEGER,
                    isPersisted NUMERIC, nextListId INTEGER, lastEditTime DATETIME, isExplicitlyExported NUMERIC);
                CREATE TABLE PlaylistEntity (id INTEGER PRIMARY KEY AUTOINCREMENT, listId INTEGER, trackId INTEGER,
                    databaseUuid TEXT, nextEntityId INTEGER, membershipReference INTEGER);
                """)
            let tracks: [(String, String, String?, Int, Int, Int)] = [
                // chemin, titre, commentaire, note 0-100, dernière écoute, ajout
                ("../../Musique/a.mp3", "Alpha", "ouverture", 100, 1_700_000_000, 1_600_000_000),
                ("../../Musique/b.mp3", "Bravo", nil, 60, 0, 1_600_000_100),
                ("../../Musique/c.mp3", "Charlie", nil, 0, 0, 0),
                ("../../Musique/d.mp3", "Delta", "hors playlist", 40, 0, 1_600_000_200),
                ("../../Musique/e.mp3", "Écho", nil, 20, 0, 0),
            ]
            for t in tracks {
                try db.execute(sql: "INSERT INTO Track (length, path, title, artist, album, genre, comment, rating, timeLastPlayed, dateAdded, bpm) VALUES (200, ?, ?, 'Artiste', 'Album', 'House', ?, ?, ?, ?, 124)",
                               arguments: [t.0, t.1, t.2, t.3, t.4, t.5])
            }
            // Dossier « Sets » (1) > « Warm » (3) puis « Peak » (2) ; « Top » (4) à la racine, après « Sets ».
            for p: (Int, String, Int, Int) in [(1, "Sets", 0, 4), (2, "Peak", 1, 0), (3, "Warm", 1, 2), (4, "Top", 0, 0)] {
                try db.execute(sql: "INSERT INTO Playlist (id, title, parentListId, isPersisted, nextListId) VALUES (?, ?, ?, 1, ?)",
                               arguments: [p.0, p.1, p.2, p.3])
            }
            // Warm : c, a, c (doublon), b ; ordre chaîné différent de l'ordre des identifiants.
            let warm: [(Int, Int, Int)] = [(10, 2, 0), (11, 3, 12), (12, 1, 13), (13, 3, 10)] // id, morceau, suivant
            for e in warm {
                try db.execute(sql: "INSERT INTO PlaylistEntity (id, listId, trackId, nextEntityId) VALUES (?, 3, ?, ?)", arguments: [e.0, e.1, e.2])
            }
            // Peak : e (fichier manquant) puis b.
            try db.execute(sql: "INSERT INTO PlaylistEntity (id, listId, trackId, nextEntityId) VALUES (20, 2, 5, 0), (21, 2, 2, 20)")
            // Top : un morceau.
            try db.execute(sql: "INSERT INTO PlaylistEntity (id, listId, trackId, nextEntityId) VALUES (30, 4, 2, 0)")
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private func titles(_ r: SourceImport.Result, _ name: String) -> [String] {
    guard let p = r.library.playlists.first(where: { $0.name == name && $0.kind != .folder }) else { return [] }
    return p.trackIDs.map { id in r.library.tracks.first { $0.id == id }!.title }
}

@Suite("Import Engine DJ")
struct EngineImportTests {

    @Test("Playlists, dossier et ordre chaîné (différent de l'ordre des identifiants), doublon gardé")
    func playlistsEtOrdre() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let r = try EngineImporter.importLibrary(at: fake.library)

        #expect(r.library.playlists.map(\.name) == ["Sets", "Warm", "Peak", "Top"])
        let sets = try #require(r.library.playlists.first { $0.name == "Sets" })
        #expect(sets.kind == .folder)
        #expect(sets.parentID == nil)
        for name in ["Warm", "Peak"] {
            #expect(r.library.playlists.first { $0.name == name }?.parentID == sets.id)
        }
        #expect(r.library.playlists.first { $0.name == "Top" }?.parentID == nil)
        // La chaîne des entités 11 -> 12 -> 13 -> 10 donne c, a, c, b.
        #expect(titles(r, "Warm") == ["Charlie", "Alpha", "Charlie", "Bravo"])
        // La chaîne 21 -> 20 donne b puis e.
        #expect(titles(r, "Peak") == ["Bravo", "Écho"])
        #expect(titles(r, "Top") == ["Bravo"])
    }

    @Test("Toute la collection est reprise : playlists d'abord, puis le reste ; un fichier manquant est gardé et compté")
    func collectionEtManquants() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let r = try EngineImporter.importLibrary(at: fake.library)
        // Rencontrés dans les playlists : c, a, b, e ; puis d, hors playlist.
        #expect(r.library.tracks.map(\.title) == ["Charlie", "Alpha", "Bravo", "Écho", "Delta"])
        #expect(r.missingFiles == 1)
        #expect(r.library.tracks[0].sourceLocation?.lastPathComponent == "c.mp3")
        #expect(r.library.tracks[0].sourceLocation?.path.hasSuffix("/Musique/c.mp3") == true)
        #expect(r.library.tracks[0].sourceLocation?.path.contains("..") == false)
    }

    @Test("Titre, artiste, album, genre, durée, note en étoiles, dates et commentaire")
    func champs() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let r = try EngineImporter.importLibrary(at: fake.library)
        let alpha = try #require(r.library.tracks.first { $0.title == "Alpha" })
        #expect(alpha.artist == "Artiste")
        #expect(alpha.album == "Album")
        #expect(alpha.genre == "House")
        #expect(alpha.duration == 200)
        #expect(alpha.rating == 5)
        #expect(alpha.comments == "ouverture")
        #expect(alpha.lastPlayed == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(alpha.dateAdded == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(alpha.playCount == 0)
        let bravo = try #require(r.library.tracks.first { $0.title == "Bravo" })
        #expect(bravo.rating == 3)
        #expect(bravo.lastPlayed == nil)
        let charlie = try #require(r.library.tracks.first { $0.title == "Charlie" })
        #expect(charlie.rating == 0)
        #expect(charlie.dateAdded == nil)
    }

    @Test("Le dossier Database2 et le fichier m.db marchent comme le dossier Engine Library")
    func troisEntrees() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let a = try EngineImporter.importLibrary(at: fake.library)
        let b = try EngineImporter.importLibrary(at: fake.database.deletingLastPathComponent())
        let c = try EngineImporter.importLibrary(at: fake.database)
        #expect(a.library.tracks.map(\.title) == b.library.tracks.map(\.title))
        #expect(a.library.tracks.map(\.title) == c.library.tracks.map(\.title))
        #expect(a.library.tracks.map(\.sourceLocation) == c.library.tracks.map(\.sourceLocation))
    }

    @Test("La base d'Engine n'est pas modifiée : mêmes octets, même date, aucun fichier ajouté")
    func baseIntacte() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let folder = fake.database.deletingLastPathComponent()
        let before = try Data(contentsOf: fake.database)
        let dateBefore = try FileManager.default.attributesOfItem(atPath: fake.database.path)[.modificationDate] as? Date
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

        _ = try EngineImporter.importLibrary(at: fake.library)

        #expect(try Data(contentsOf: fake.database) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: fake.database.path)[.modificationDate] as? Date == dateBefore)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == filesBefore)
    }

    @Test("Chaîne cassée ou en boucle : rien ne boucle, les éléments restants arrivent à la fin")
    func chaineCassee() throws {
        let fake = try FakeEngine()
        defer { fake.cleanup() }
        let queue = try DatabaseQueue(path: fake.database.path)
        try queue.write { db in
            // Warm : 11 -> 12 -> 11 (boucle), 13 pointe vers un identifiant inexistant, 10 est orpheline.
            try db.execute(sql: "UPDATE PlaylistEntity SET nextEntityId = 11 WHERE id = 12")
            try db.execute(sql: "UPDATE PlaylistEntity SET nextEntityId = 99 WHERE id = 13")
            // Playlists : « Top » et « Sets » se pointent l'une l'autre.
            try db.execute(sql: "UPDATE Playlist SET nextListId = 1 WHERE id = 4")
        }
        let r = try EngineImporter.importLibrary(at: fake.library)
        #expect(Set(r.library.playlists.map(\.name)) == ["Sets", "Warm", "Peak", "Top"])
        #expect(titles(r, "Warm").count == 4)
        #expect(Set(titles(r, "Warm")) == ["Alpha", "Bravo", "Charlie"])
    }

    @Test("Un fichier qui n'est pas une base SQLite, ou une base sans playlists, donne une erreur claire")
    func erreurs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EngineImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: SourceImport.ImportError.self) { try EngineImporter.importLibrary(at: dir) }
        #expect(throws: SourceImport.ImportError.self) { try EngineImporter.importLibrary(at: dir.appendingPathComponent("absent")) }

        let junk = dir.appendingPathComponent("m.db")
        try Data("pas du sqlite, juste du texte assez long pour ne pas être vide".utf8).write(to: junk)
        #expect(throws: SourceImport.ImportError.self) { try EngineImporter.importLibrary(at: junk) }

        let empty = dir.appendingPathComponent("vide.db")
        let queue = try DatabaseQueue(path: empty.path)
        try queue.write { try $0.execute(sql: "CREATE TABLE Track (id INTEGER PRIMARY KEY)") }
        #expect(throws: SourceImport.ImportError.self) { try EngineImporter.importLibrary(at: empty) }
    }
}
