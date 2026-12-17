import Foundation
import Testing
@testable import SillonCore

/// Une petite bibliothèque inventée : 4 morceaux, un dossier, deux playlists.
private func sampleLibrary() -> Library {
    var cafe = Track(title: "Café Noir")
    cafe.artist = "Ténèbres"
    cafe.album = "Nuit"
    cafe.genre = "Techno"
    cafe.year = 2019
    cafe.trackNumber = 3
    cafe.duration = 372.5
    cafe.rating = 4
    cafe.playCount = 12
    cafe.isCompilation = true
    cafe.comments = "Bonne intro"
    cafe.dateAdded = Date(timeIntervalSince1970: 1_440_798_328)
    cafe.lastPlayed = Date(timeIntervalSince1970: 1_714_600_800)
    cafe.sourceLocation = URL(string: "file:///Users/dj/Music/T%C3%A9n%C3%A8bres/03%20Caf%C3%A9%20Noir.mp3")
    cafe.externalIDs = ["itunes": "AAAA000000000010"]

    var piste2 = Track(title: "Piste 2")
    piste2.artist = "Zoé"
    piste2.genre = "House"
    piste2.duration = 200
    var piste10 = Track(title: "Piste 10")
    piste10.artist = "alpha"
    piste10.genre = "House"
    piste10.duration = 100
    var acid = Track(title: "Acid Tracks")
    acid.artist = "Phuture"
    acid.genre = "Acid house"
    acid.duration = 730

    let dossier = Playlist(name: "Techno", kind: .folder)
    // Le dossier est rangé après son enfant, comme cela arrive dans un export.
    let peak = Playlist(name: "Peak time", parentID: dossier.id,
                        kind: .list(trackIDs: [acid.id, cafe.id, acid.id, piste2.id]))
    let vide = Playlist(name: "Vide", kind: .list(trackIDs: []))
    return Library(tracks: [cafe, piste2, piste10, acid], playlists: [peak, dossier, vide])
}

@Suite("Catalogue")
struct CatalogTests {
    let library = sampleLibrary()
    let catalog: Catalog

    init() throws {
        catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: library)
    }

    func titles(_ query: TrackQuery) throws -> [String] {
        let rows = try catalog.trackRows(matching: query)
        let tracks = try catalog.tracks(rows: rows)
        return rows.map { tracks[$0]!.track.title }
    }

    @Test func retrouveLesLignesDesMorceaux() throws {
        let ids = library.tracks.map(\.id)
        let rows = try catalog.rows(ofTrackIDs: ids + [UUID()])
        #expect(rows.count == ids.count)
        let stored = try catalog.tracks(rows: Array(rows.values))
        #expect(rows.allSatisfy { stored[$0.value]?.track.id == $0.key })
    }

    @Test func rendCeQuOnLuiADonne() throws {
        let relu = try catalog.library()
        #expect(relu.tracks == library.tracks)
        #expect(relu.playlists == library.playlists)
    }

    @Test func remplacerNeLaisseRienDeLAncien() throws {
        try catalog.replaceContents(with: Library(tracks: [Track(title: "Seul")], playlists: []))
        #expect(try catalog.trackCount() == 1)
        #expect(try catalog.playlistSummaries().isEmpty)
        #expect(try titles(TrackQuery()) == ["Seul"])
    }

    @Test func resumeLesPlaylists() throws {
        let summaries = try catalog.playlistSummaries()
        // Les dossiers d'abord, puis par nom.
        #expect(summaries.map(\.name) == ["Techno", "Peak time", "Vide"])
        #expect(summaries.map(\.trackCount) == [0, 4, 0])
        #expect(summaries.map(\.isFolder) == [true, false, false])
        #expect(summaries[1].parentID == summaries[0].id)
    }

    @Test func unePlaylistGardeSonOrdreEtSesDoublons() throws {
        let peak = library.playlists[0]
        #expect(try titles(TrackQuery(scope: .playlist(peak.id))) == ["Acid Tracks", "Café Noir", "Acid Tracks", "Piste 2"])
    }

    @Test func touteLaBibliothequeEstRangeeParArtiste() throws {
        // « alpha » se range avec les A malgré sa minuscule.
        #expect(try titles(TrackQuery()) == ["Piste 10", "Acid Tracks", "Café Noir", "Piste 2"])
    }

    @Test func trieParColonne() throws {
        var query = TrackQuery()
        query.sortKey = .title
        // « Piste 2 » avant « Piste 10 », comme dans le Finder.
        #expect(try titles(query) == ["Acid Tracks", "Café Noir", "Piste 2", "Piste 10"])
        query.sortKey = .duration
        query.ascending = false
        #expect(try titles(query) == ["Acid Tracks", "Café Noir", "Piste 2", "Piste 10"])
        query.ascending = true
        #expect(try titles(query) == ["Piste 10", "Piste 2", "Café Noir", "Acid Tracks"])
    }

    @Test func chercheSansAccentsNiMajuscules() throws {
        var query = TrackQuery()
        query.search = "cafe"
        #expect(try titles(query) == ["Café Noir"])
        query.search = "TENEB"          // début de mot, dans l'artiste
        #expect(try titles(query) == ["Café Noir"])
        query.search = "house acid"     // deux mots, dans des champs différents
        #expect(try titles(query) == ["Acid Tracks"])
        query.search = "introuvable"
        #expect(try titles(query).isEmpty)
    }

    @Test func chercheDansUnePlaylist() throws {
        var query = TrackQuery(scope: .playlist(library.playlists[0].id))
        query.search = "acid"
        #expect(try titles(query) == ["Acid Tracks", "Acid Tracks"])
    }

    @Test func laRechercheSuitLesModifications() throws {
        try catalog.replaceContents(with: Library(tracks: [Track(title: "Nouveau morceau")], playlists: []))
        var query = TrackQuery()
        query.search = "cafe"
        #expect(try titles(query).isEmpty)
        query.search = "nouv"
        #expect(try titles(query) == ["Nouveau morceau"])
    }
}

@Suite("Catalogue sur disque")
struct CatalogFileTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "sillon-tests-\(UUID().uuidString)")

    func backups() throws -> [String] {
        let path = folder.appending(path: "Sauvegardes").path
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    @Test func retrouveToutApresFermeture() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = sampleLibrary()
        do {
            let catalog = try Catalog(directory: folder)
            try catalog.replaceContents(with: library)
        }
        let relu = try Catalog(directory: folder).library()
        #expect(relu.tracks == library.tracks)
        #expect(relu.playlists == library.playlists)
    }

    @Test func faitUneSauvegardeParJour() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try Catalog(directory: folder)          // création : rien à sauvegarder
        #expect(try backups().isEmpty)
        _ = try Catalog(directory: folder)          // première réouverture du jour
        #expect(try backups().count == 1)
        _ = try Catalog(directory: folder)          // déjà sauvegardé aujourd'hui
        #expect(try backups().count == 1)
    }
}

// MARK: - Sur une vraie bibliothèque (facultatif : poser son propre export iTunes dans data/Bibliothèque.xml, jamais versionné)

private let realXML = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "data/Bibliothèque.xml")

@Suite("Catalogue de la vraie bibliothèque", .enabled(if: FileManager.default.fileExists(atPath: realXML.path)))
struct RealCatalogTests {

    /// Importer, fermer, rouvrir : tout doit ressortir à l'identique, et vite.
    @Test func importeFermeRouvre() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sillon-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = ContinuousClock()

        let imported = try ITunesImporter.importLibrary(at: realXML).library
        let write = try clock.measure {
            try Catalog(directory: folder).replaceContents(with: imported)
        }

        let catalog = try Catalog(directory: folder)
        let relu = try catalog.library()
        #expect(relu.tracks == imported.tracks)
        #expect(relu.playlists == imported.playlists)

        var all = TrackQuery()
        var rows: [Int64] = []
        let list = try clock.measure { rows = try catalog.trackRows(matching: all) }
        #expect(rows.count == imported.tracks.count)
        let page = try clock.measure { _ = try catalog.tracks(rows: Array(rows.prefix(200))) }
        all.sortKey = .title
        let sort = try clock.measure { _ = try catalog.trackRows(matching: all) }
        all.search = "tech"
        let search = try clock.measure { _ = try catalog.trackRows(matching: all) }

        let size = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "Sillon.sqlite").path)[.size] as! Int
        print("MESURES écriture \(write) | liste \(list) | page de 200 \(page) | tri par titre \(sort) | recherche \(search) | taille \(size / 1_000_000) Mo")
    }
}

@Suite("Ouverture du catalogue")
struct CatalogOpeningTests {
    @Test("Un catalogue écrit par une version plus récente est refusé, sans y toucher")
    func catalogueDUneVersionPlusRecente() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sillon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let catalog = try Catalog(directory: folder)
            try catalog.db.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('migration-du-futur')") }
        }
        #expect(throws: Catalog.OpenError.self) { _ = try Catalog(directory: folder) }
    }
}
