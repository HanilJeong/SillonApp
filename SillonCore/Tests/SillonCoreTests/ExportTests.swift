import Foundation
import Testing
@testable import SillonCore

/// Quatre morceaux dont un sans fichier, un dossier « Soirées » qui contient « Set »,
/// et une playlist « Rock & <Roll> » à la racine.
@Suite("Pont vers les logiciels DJ")
struct ExportTests {
    let catalog: Catalog
    let tracks: [Track]
    let folder: Playlist
    let set: Playlist
    let rock: Playlist

    init() throws {
        var a = Track(title: "Été & <Nuit>")
        a.artist = "Daft Punk"
        a.duration = 215.5
        a.rating = 4
        a.externalIDs["itunes"] = "1F1ED289406FF48C"
        tracks = [a, Track(title: "B"), Track(title: "C"), Track(title: "Sans fichier")]

        folder = Playlist(name: "Soirées", kind: .folder)
        set = Playlist(name: "Set", parentID: folder.id,
                       kind: .list(trackIDs: [tracks[1].id, tracks[3].id, tracks[0].id, tracks[1].id]))
        rock = Playlist(name: "Rock & <Roll>", kind: .list(trackIDs: [tracks[2].id]))

        catalog = try Catalog.inMemory()
        // Le dossier est donné en dernier : à l'écran comme dans le fichier, il passe quand même avant son contenu.
        try catalog.replaceContents(with: Library(tracks: tracks, playlists: [rock, set, folder]))

        let location = MusicLocation(name: "SILLON")
        try catalog.saveLocation(location, folder: URL(filePath: "/Volumes/SILLON/Sillon"))
        let stored = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery()))
        var files: [Int64: FileReference] = [:]
        for (row, track) in stored where track.track.title != "Sans fichier" {
            files[row] = FileReference(locationID: location.id, path: "Musique/Artiste/Album [1]/\(track.track.title) é.mp3")
        }
        try catalog.setFiles(files)
    }

    func exported() throws -> ITunesImporter.Result {
        try ITunesImporter.importLibrary(from: ITunesExporter.xml(for: try catalog.exportContents()))
    }

    @Test func unLogicielQuiLitITunesRetrouveLesMorceaux() throws {
        let library = try exported().library
        #expect(library.tracks.map(\.title) == ["Été & <Nuit>", "B", "C"])
        let first = try #require(library.tracks.first)
        #expect(first.artist == "Daft Punk")
        #expect(first.duration == 215.5)
        #expect(first.rating == 4)
        #expect(first.sourceLocation?.path == "/Volumes/SILLON/Sillon/Musique/Artiste/Album [1]/Été & <Nuit> é.mp3")
    }

    @Test func lesPlaylistsGardentLeurOrdreEtLeurDossier() throws {
        let library = try exported().library
        let titles = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0.title) })
        #expect(library.playlists.map(\.name) == ["Soirées", "Set", "Rock & <Roll>"])
        #expect(library.playlists[0].kind == .folder)
        #expect(library.playlists[1].parentID == library.playlists[0].id)
        #expect(library.playlists[2].parentID == nil)
        // Le morceau sans fichier a disparu ; le doublon et l'ordre restent.
        #expect(library.playlists[1].trackIDs.map { titles[$0] } == ["B", "Été & <Nuit>", "B"])
        #expect(library.playlists[2].trackIDs.map { titles[$0] } == ["C"])
    }

    @Test func leFichierALaFormeDUnExportITunes() throws {
        let data = ITunesExporter.xml(for: try catalog.exportContents())
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let all = try #require(plist["Tracks"] as? [String: [String: Any]])
        #expect(all.count == 3)
        #expect(all.allSatisfy { $0.key == "\($0.value["Track ID"] as? Int ?? -1)" && $0.value["Track Type"] as? String == "File" })
        #expect(all.values.contains { ($0["Location"] as? String)?.hasSuffix("/Album%20%5B1%5D/B%20e%CC%81.mp3") == true
            || ($0["Location"] as? String)?.hasSuffix("/Album%20%5B1%5D/B%20%C3%A9.mp3") == true })

        // rekordbox cherche ces lignes d'en-tête telles quelles avant de lire les morceaux.
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\t<key>Music Folder</key><string>file:///Volumes/SILLON/Sillon/Musique/</string>\n"))
        #expect(text.contains("\t<key>Library Persistent ID</key><string>53494C4C4F4E0001</string>\n\t<key>Tracks</key>\n"))

        // La bibliothèque entière d'abord, comme dans iTunes.
        let playlists = try #require(plist["Playlists"] as? [[String: Any]])
        #expect(playlists.first?["Master"] as? Bool == true)
        #expect((playlists.first?["Playlist Items"] as? [Any])?.count == 3)
        #expect(playlists[1]["Folder"] as? Bool == true)
        #expect(playlists[2]["Parent Persistent ID"] as? String == playlists[1]["Playlist Persistent ID"] as? String)
    }

    @Test func lesIdentifiantsITunesSontGardes() throws {
        let contents = try catalog.exportContents()
        let ids = contents.tracks.map { ITunesExporter.persistentID($0.track.externalIDs, $0.track.id) }
        #expect(ids.first == "1F1ED289406FF48C")
        #expect(ids.allSatisfy { $0.count == 16 && $0.allSatisfy(\.isHexDigit) })
        #expect(Set(ids).count == 3)
    }

    @Test func unEmplacementJamaisVuNeDonneAucunMorceau() throws {
        let empty = try Catalog.inMemory()
        try empty.replaceContents(with: Library(tracks: tracks, playlists: [rock]))
        let library = try ITunesImporter.importLibrary(from: ITunesExporter.xml(for: try empty.exportContents())).library
        #expect(library.tracks.isEmpty)
        #expect(library.playlists.map(\.name) == ["Rock & <Roll>"])
    }
}
