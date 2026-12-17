import Foundation
import Testing
@testable import SillonCore

@Suite("Retirer des morceaux de la bibliothèque")
struct LibraryRemovalTests {
    let catalog: Catalog
    let folder: URL
    let location = MusicLocation(name: "Disque")
    /// Les numéros de ligne de A, B et C ; A et B ont un fichier, C n'en a pas.
    let rows: [Int64]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "retrait-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        catalog = try Catalog.inMemory()
        let tracks = ["A", "B", "C"].map { Track(title: $0) }
        let playlist = Playlist(name: "Set", kind: .list(trackIDs: tracks.map(\.id)))
        try catalog.replaceContents(with: Library(tracks: tracks, playlists: [playlist]))
        try catalog.saveLocation(location, folder: folder)
        let stored = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery()))
        rows = try ["A", "B", "C"].map { title in try #require(stored.first { $0.value.track.title == title }?.key) }
        for (row, name) in zip(rows, ["a.mp3", "b.mp3"]) {
            try Data("x".utf8).write(to: folder.appending(path: name))
            try catalog.setFiles([row: FileReference(locationID: location.id, path: name)])
        }
    }

    /// Une « corbeille » de test : déplace le fichier dans un dossier à part.
    func fakeTrash(_ log: Log) -> (URL) throws -> Void {
        let bin = folder.appending(path: "corbeille")
        return { url in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appending(path: url.lastPathComponent))
            log.trashed.append(url.lastPathComponent)
        }
    }

    final class Log: @unchecked Sendable { var trashed: [String] = [] }

    @Test func retireDuCatalogueEtDesPlaylistsEtMetLesFichiersALaCorbeille() throws {
        let log = Log()
        let report = try catalog.removeFromLibrary(rows: [rows[0], rows[2]], folders: [location.id: folder], trash: fakeTrash(log))
        #expect(report.removed == 2 && report.failures.isEmpty)
        #expect(log.trashed == ["a.mp3"])
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "a.mp3").path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "b.mp3").path))
        #expect(try catalog.trackCount() == 1)
        let playlist = try #require(try catalog.playlistSummaries().first)
        #expect(playlist.trackCount == 1)
    }

    @Test func refuseUnMorceauDontLeDisqueEstDebranche() throws {
        let log = Log()
        let report = try catalog.removeFromLibrary(rows: [rows[0], rows[1]], folders: [:], trash: fakeTrash(log))
        #expect(report.removed == 0 && report.failures.map(\.title) == ["A", "B"])
        #expect(log.trashed.isEmpty)
        #expect(try catalog.trackCount() == 3)
        #expect(try catalog.titlesOnUnavailableLocations(rows: rows, available: []) == ["A", "B"])
        #expect(try catalog.titlesOnUnavailableLocations(rows: rows, available: [location.id]).isEmpty)
    }

    @Test func gardeLeMorceauSiLaCorbeilleEchoue() throws {
        struct Refus: Error {}
        let report = try catalog.removeFromLibrary(rows: [rows[0], rows[1]], folders: [location.id: folder]) { url in
            if url.lastPathComponent == "a.mp3" { throw Refus() }
        }
        #expect(report.removed == 1 && report.failures.map(\.title) == ["A"])
        #expect(try catalog.trackCount() == 2)
    }

    @Test func neTouchePasUnFichierQuUnAutreMorceauUtilise() throws {
        try catalog.setFiles([rows[2]: FileReference(locationID: location.id, path: "a.mp3")])
        let log = Log()
        let report = try catalog.removeFromLibrary(rows: [rows[0]], folders: [location.id: folder], trash: fakeTrash(log))
        #expect(report.removed == 1)
        #expect(log.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "a.mp3").path))
    }
}

@Suite("Exporter une playlist")
struct PlaylistExportTests {
    func track(_ title: String, artist: String?, duration: Double? = nil) -> Track {
        var track = Track(title: title)
        track.artist = artist
        track.duration = duration
        return track
    }

    @Test func listeEnTexte() {
        let text = PlaylistExport.textList([track("Un", artist: "Moi"), track("Deux", artist: nil)])
        #expect(text == "01. Moi – Un\n02. Deux\n")
    }

    @Test func m3u8AvecCheminsAbsolus() {
        let text = PlaylistExport.m3u8(entries: [(track("Un", artist: "Moi", duration: 200.4), "/Volumes/D/Moi/un.mp3")])
        #expect(text == "#EXTM3U\r\n#EXTINF:200,Moi - Un\r\n/Volumes/D/Moi/un.mp3\r\n")
    }
}
