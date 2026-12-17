import Foundation
import Testing
@testable import SillonCore

/// Une petite bibliothèque iTunes inventée, qui contient les cas délicats.
private let sampleXML = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Music Folder</key><string>file:///Users/dj/Music/iTunes/iTunes%20Media/</string>
    <key>Tracks</key>
    <dict>
        <key>10</key>
        <dict>
            <key>Track ID</key><integer>10</integer>
            <key>Persistent ID</key><string>AAAA000000000010</string>
            <key>Name</key><string>Café Noir</string>
            <key>Artist</key><string>Ténèbres</string>
            <key>Album</key><string>Nuit</string>
            <key>Genre</key><string>Techno</string>
            <key>Year</key><integer>2019</integer>
            <key>Track Number</key><integer>3</integer>
            <key>Total Time</key><integer>372500</integer>
            <key>Rating</key><integer>80</integer>
            <key>Play Count</key><integer>12</integer>
            <key>Play Date UTC</key><date>2024-05-01T22:00:00Z</date>
            <key>Date Added</key><date>2015-08-28T21:45:28Z</date>
            <key>Comments</key><string>Bonne intro</string>
            <key>Compilation</key><true/>
            <key>Location</key><string>file:///Users/dj/Music/iTunes/iTunes%20Media/Music/T%C3%A9n%C3%A8bres/Nuit/03%20Caf%C3%A9%20Noir.mp3</string>
        </dict>
        <key>11</key>
        <dict>
            <key>Track ID</key><integer>11</integer>
            <key>Persistent ID</key><string>AAAA000000000011</string>
            <key>Name</key><string>Sans note perso</string>
            <key>Rating</key><integer>60</integer>
            <key>Rating Computed</key><true/>
            <key>Location</key><string>file:///Users/dj/Desktop/a.mp3</string>
        </dict>
        <key>12</key>
        <dict>
            <key>Track ID</key><integer>12</integer>
            <key>Persistent ID</key><string>AAAA000000000012</string>
            <key>Name</key><string>Troisième</string>
        </dict>
    </dict>
    <key>Playlists</key>
    <array>
        <dict>
            <key>Name</key><string>Bibliothèque</string>
            <key>Master</key><true/>
            <key>Playlist Persistent ID</key><string>P0</string>
            <key>Playlist Items</key><array><dict><key>Track ID</key><integer>10</integer></dict></array>
        </dict>
        <dict>
            <key>Name</key><string>Musique</string>
            <key>Distinguished Kind</key><integer>4</integer>
            <key>Playlist Persistent ID</key><string>P1</string>
        </dict>
        <dict>
            <key>Name</key><string>Années 90</string>
            <key>Smart Info</key><data>AQEAAwAAAAIAAAAZAAAAAAAAAAcAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA</data>
            <key>Playlist Persistent ID</key><string>P2</string>
        </dict>
        <dict>
            <key>Name</key><string>Peak time</string>
            <key>Playlist Persistent ID</key><string>P4</string>
            <key>Parent Persistent ID</key><string>P3</string>
            <key>Playlist Items</key>
            <array>
                <dict><key>Track ID</key><integer>12</integer></dict>
                <dict><key>Track ID</key><integer>10</integer></dict>
                <dict><key>Track ID</key><integer>12</integer></dict>
                <dict><key>Track ID</key><integer>11</integer></dict>
                <dict><key>Track ID</key><integer>999</integer></dict>
            </array>
        </dict>
        <dict>
            <key>Name</key><string>Techno</string>
            <key>Folder</key><true/>
            <key>Playlist Persistent ID</key><string>P3</string>
        </dict>
        <dict>
            <key>Name</key><string>Vide</string>
            <key>Playlist Persistent ID</key><string>P5</string>
        </dict>
    </array>
</dict>
</plist>
"""

@Suite("Import iTunes")
struct ITunesImporterTests {
    let result = try! ITunesImporter.importLibrary(from: Data(sampleXML.utf8))

    func track(_ itunesID: String) -> Track {
        result.library.tracks.first { $0.externalIDs["itunes"] == itunesID }!
    }

    @Test func importeTousLesMorceaux() {
        #expect(result.library.tracks.count == 3)
        #expect(result.musicFolder?.path == "/Users/dj/Music/iTunes/iTunes Media")
    }

    @Test func reprendLesInfosDuMorceau() throws {
        let t = track("AAAA000000000010")
        #expect(t.title == "Café Noir")
        #expect(t.artist == "Ténèbres")
        #expect(t.album == "Nuit")
        #expect(t.genre == "Techno")
        #expect(t.year == 2019)
        #expect(t.trackNumber == 3)
        #expect(t.duration == 372.5)
        #expect(t.rating == 4)
        #expect(t.playCount == 12)
        #expect(t.comments == "Bonne intro")
        #expect(t.isCompilation)
        #expect(t.dateAdded == ISO8601DateFormatter().date(from: "2015-08-28T21:45:28Z"))
        #expect(t.lastPlayed == ISO8601DateFormatter().date(from: "2024-05-01T22:00:00Z"))
        #expect(t.sourceLocation?.path == "/Users/dj/Music/iTunes/iTunes Media/Music/Ténèbres/Nuit/03 Café Noir.mp3")
    }

    @Test func ignoreLesNotesCalculeesDepuisLAlbum() {
        #expect(track("AAAA000000000011").rating == 0)
    }

    @Test func ecarteLesPlaylistsDITunesEtLesIntelligentes() {
        #expect(result.library.playlists.map(\.name) == ["Peak time", "Techno", "Vide"])
        #expect(result.skippedPlaylists == ["Bibliothèque", "Musique", "Années 90"])
    }

    @Test func gardeOrdreEtDoublons() {
        let peak = result.library.playlists[0]
        let attendu = ["AAAA000000000012", "AAAA000000000010", "AAAA000000000012", "AAAA000000000011"].map { track($0).id }
        #expect(peak.trackIDs == attendu)
        #expect(result.danglingEntries == 1)
    }

    @Test func rangeLesPlaylistsDansLeurDossier() {
        let peak = result.library.playlists[0]
        let dossier = result.library.playlists[1]
        #expect(dossier.kind == .folder)
        #expect(peak.parentID == dossier.id)
        #expect(dossier.parentID == nil)
    }
}

// MARK: - Sur une vraie bibliothèque (facultatif : poser son propre export iTunes dans data/Bibliothèque.xml, jamais versionné)

private let realXML = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "data/Bibliothèque.xml")

@Suite("Vraie bibliothèque", .enabled(if: FileManager.default.fileExists(atPath: realXML.path)))
struct RealLibraryTests {

    /// Chaque playlist doit ressortir à l'identique : même nom, mêmes morceaux, même ordre.
    /// On compare avec une lecture indépendante du XML, sans passer par l'importeur.
    @Test func lesPlaylistsRessortentALIdentique() throws {
        let data = try Data(contentsOf: realXML)
        let result = try ITunesImporter.importLibrary(from: data)

        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let rawTracks = try #require(plist["Tracks"] as? [String: [String: Any]])
        let rawPlaylists = try #require(plist["Playlists"] as? [[String: Any]])
        let attendues = rawPlaylists.filter {
            $0["Master"] == nil && $0["Distinguished Kind"] == nil && $0["Smart Info"] == nil
        }

        #expect(result.library.tracks.count == rawTracks.count)
        #expect(result.library.playlists.count == attendues.count)
        #expect(result.danglingEntries == 0)

        let persistentID = Dictionary(uniqueKeysWithValues: result.library.tracks.map { ($0.id, $0.externalIDs["itunes"]!) })
        for (playlist, brute) in zip(result.library.playlists, attendues) {
            #expect(playlist.name == brute["Name"] as? String)
            let attendu = ((brute["Playlist Items"] as? [[String: Any]]) ?? []).map {
                rawTracks[String($0["Track ID"] as! Int)]!["Persistent ID"] as! String
            }
            #expect(playlist.trackIDs.map { persistentID[$0]! } == attendu, "Playlist \(playlist.name)")
        }
    }
}
