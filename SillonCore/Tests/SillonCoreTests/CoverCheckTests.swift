import Foundation
import Testing
@testable import SillonCore

@Suite("Morceaux sans pochette")
struct CoverCheckTests {
    let catalog: Catalog
    let location = MusicLocation(id: UUID(), name: "Disque")

    init() throws {
        catalog = try Catalog.inMemory()
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/disque"))
    }

    @discardableResult
    func add(_ title: String, album: String, artist: String = "Artiste") throws -> Int64 {
        var track = Track(title: title)
        track.album = album
        track.artist = artist
        return try catalog.add(track, file: FileReference(locationID: location.id, path: "Musique/\(album)/\(title).mp3"))
    }

    @Test func lesAlbumsSansPochetteSeListent() throws {
        let a1 = try add("Un", album: "A")
        let a2 = try add("Deux", album: "A")
        let b1 = try add("Trois", album: "B")
        // Rien n'est regardé tant que le passage en arrière-plan n'est pas venu.
        #expect(try catalog.tracksToCheckForCover(in: [location.id], limit: 10).count == 3)
        #expect(try catalog.albums(withoutCover: true).isEmpty)

        try catalog.saveCoverChecks([a1: true, a2: false, b1: true])
        #expect(try catalog.tracksToCheckForCover(in: [location.id], limit: 10).isEmpty)
        let albums = try catalog.albums(withoutCover: true)
        #expect(albums.map(\.title) == ["A"])
        #expect(albums.first?.trackCount == 1)
        #expect(try catalog.albumsWithoutCoverCount() == 1)
        #expect(try catalog.coverCheckBacklog() == 0)

        // Une pochette posée : le morceau sera regardé à nouveau.
        try catalog.forgetCoverChecks(rows: [a2])
        #expect(try catalog.tracksToCheckForCover(in: [location.id], limit: 10).map(\.row) == [a2])
        #expect(try catalog.albumsWithoutCoverCount() == 0)
    }

    @Test func lesAlbumsAPochettePartielleSeTrouvent() throws {
        let a1 = try add("Un", album: "A"), a2 = try add("Deux", album: "A")
        let b1 = try add("Trois", album: "B"), b2 = try add("Quatre", album: "B")
        let c1 = try add("Cinq", album: "C")
        let sansAlbum1 = try add("Six", album: ""), sansAlbum2 = try add("Sept", album: "")
        try catalog.saveCoverChecks([a1: true, a2: false, b1: false, b2: false, c1: true, sansAlbum1: true, sansAlbum2: false])
        // B n'a aucune pochette, C les a toutes, les morceaux sans album ne forment pas un album.
        let partial = try catalog.partiallyCoveredAlbums()
        #expect(partial == [PartialCoverAlbum(title: "A", artist: "Artiste", withCover: [a1], withoutCover: [a2])])
    }

    @Test func laPochetteCommuneDUnAlbum() throws {
        let folder = try TagWriterTests.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let un = try TagWriterTests.copyOfFixture("pochette.mp3", in: folder)
        let deux = folder.appending(path: "deux.mp3")
        try FileManager.default.copyItem(at: un, to: deux)
        let common = try #require(CoverCompletion.commonCover(of: [un, deux]))
        #expect(common == ArtworkReader.cover(of: un))
        // Une autre pochette sur l'un des morceaux : rien n'est deviné.
        try CoverWriter.write(try #require(CoverWriter.prepare(try CoverTests.png(width: 50, height: 50))), to: deux)
        #expect(CoverCompletion.commonCover(of: [un, deux]) == nil)
        // Un fichier sans pochette non plus.
        #expect(CoverCompletion.commonCover(of: [un, try TagWriterTests.copyOfFixture("sans-tags.mp3", in: folder)]) == nil)
    }

    @Test func unAutreFichierEstRegardeANouveau() throws {
        let row = try add("Un", album: "A")
        try catalog.saveCoverChecks([row: false])
        try catalog.setFiles([row: FileReference(locationID: location.id, path: "Musique/A/Un.aif")])
        #expect(try catalog.tracksToCheckForCover(in: [location.id], limit: 10).map(\.row) == [row])
    }

    @Test func laPochetteDUnFichierSeVoit() throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        #expect(ArtworkReader.hasCover(fixtures.appending(path: "pochette.mp3")))
        #expect(!ArtworkReader.hasCover(fixtures.appending(path: "sans-tags.mp3")))
    }

    /// `hasCover` répond comme « la pochette se lit », avant et après l'écriture d'une pochette.
    @Test(arguments: TagWriterTests.formats + ["pochette.mp3", "sans-tags.mp3", "faux.mp3"])
    func laPresenceDeLaPochetteEstCelleDeLaLecture(_ name: String) throws {
        let folder = try TagWriterTests.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try TagWriterTests.copyOfFixture(name, in: folder)
        #expect(ArtworkReader.hasCover(file) == (ArtworkReader.cover(of: file) != nil))
        if name != "faux.mp3" {
            try CoverWriter.write(try #require(CoverWriter.prepare(try CoverTests.png(width: 100, height: 100))), to: file)
            #expect(ArtworkReader.hasCover(file))
        }
    }
}
