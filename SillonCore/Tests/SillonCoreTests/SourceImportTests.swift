import Foundation
import Testing
@testable import SillonCore

/// Dossier temporaire pour un test ; les fichiers audio y sont de simples fichiers vides.
private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SourceImport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@discardableResult
private func touch(_ dir: URL, _ relative: String) throws -> URL {
    let url = dir.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: url)
    return url
}

private func list(_ r: SourceImport.Result, _ name: String) -> [String] {
    guard let p = r.library.playlists.first(where: { $0.name == name && $0.kind != .folder }) else { return [] }
    return p.trackIDs.map { id in r.library.tracks.first { $0.id == id }!.title }
}

private func parentName(_ r: SourceImport.Result, of name: String) -> String? {
    guard let p = r.library.playlists.first(where: { $0.name == name }), let pid = p.parentID else { return nil }
    return r.library.playlists.first { $0.id == pid }?.name
}

// MARK: - M3U

@Suite("Import M3U")
struct M3UImportTests {
    @Test("Ordre, doublon, EXTINF, chemins relatifs, URL et séparateurs Windows")
    func ordreEtChemins() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir, "Musique/Été café.mp3")
        try touch(dir, "Musique/b.mp3")
        let abs = try touch(dir, "Autre/c.mp3")
        let m3u = """
        #EXTM3U
        #EXTINF:215,Ténèbres - Café Noir
        Musique/Été café.mp3

        # un commentaire
        Musique\\b.mp3
        #EXTINF:90,Sans séparateur
        \(abs.path)
        \(dir.appendingPathComponent("Musique/Été café.mp3").absoluteString)
        C:\\Windows\\x.mp3
        """
        let file = dir.appendingPathComponent("Ma soirée.m3u8")
        try m3u.write(to: file, atomically: true, encoding: .utf8)

        let r = try M3UImporter.importPlaylist(at: file)
        #expect(r.library.playlists.count == 1)
        #expect(r.library.playlists[0].name == "Ma soirée")
        #expect(list(r, "Ma soirée") == ["Café Noir", "b", "Sans séparateur", "Café Noir"])
        #expect(r.library.tracks.count == 3)
        let first = r.library.tracks[0]
        #expect(first.artist == "Ténèbres")
        #expect(first.duration == 215)
        #expect(r.skipped.count == 1)
        #expect(r.missingFiles == 0)
    }

    @Test("Un .m3u en Windows-1252 est lu, un fichier manquant est compté")
    func windows1252() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir, "é.mp3")
        let data = "é.mp3\r\nabsent.mp3\r\n".data(using: .windowsCP1252)!
        let file = dir.appendingPathComponent("vieux.m3u")
        try data.write(to: file)
        let r = try M3UImporter.importPlaylist(at: file)
        #expect(list(r, "vieux") == ["é", "absent"])
        #expect(r.missingFiles == 1)
    }

    @Test("Un fichier illisible lève une erreur")
    func illisible() {
        let url = URL(fileURLWithPath: "/nonexistent/x.m3u")
        #expect(throws: SourceImport.ImportError.self) { try M3UImporter.importPlaylist(at: url) }
    }

    @Test("Plusieurs playlists d'un coup, ou un dossier entier ; une illisible est notée")
    func plusieurs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try touch(dir, "a.mp3")
        try "a.mp3\n".write(to: dir.appendingPathComponent("Un.m3u8"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Sous"), withIntermediateDirectories: true)
        try "../a.mp3\n../b.mp3\n".write(to: dir.appendingPathComponent("Sous/Deux.m3u"), atomically: true, encoding: .utf8)
        try Data([0xFF, 0xFE, 0xFD]).write(to: dir.appendingPathComponent("Cassée.m3u8"))

        let r = try M3UImporter.importPlaylists(at: [dir])
        #expect(r.library.playlists.map(\.name) == ["Deux", "Un"])
        #expect(list(r, "Deux") == ["a", "b"] && list(r, "Un") == ["a"])
        #expect(r.library.tracks.count == 2 && r.playlistCount == 2)
        #expect(r.skipped.count == 1 && r.skipped[0].contains("Cassée"))
        #expect(throws: SourceImport.ImportError.self) { try M3UImporter.importPlaylists(at: [dir.appendingPathComponent("Vide")]) }
    }
}

// MARK: - Dossier

@Suite("Import d'un dossier")
struct FolderImportTests {
    @Test("Une playlist par dossier d'audio, un dossier par dossier de sous-dossiers, ordre du Finder")
    func arborescence() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("Soirées")
        try touch(root, "Été/10 dix.mp3")
        try touch(root, "Été/2 deux.MP3")
        try touch(root, "Été/pochette.jpg")
        try touch(root, "Hiver/Noël/a.flac")
        try touch(root, "Hiver/Noël/b.wav")
        try touch(root, "Hiver/c.m4a")
        try touch(root, "Vide/notes.txt")
        try touch(root, "Vide/Sous-vide/lisez-moi.txt")

        let r = try FolderImporter.importFolder(at: root)
        let names = r.library.playlists.map(\.name)
        // « Soirées » n'a que des sous-dossiers : dossier. « Hiver » a un morceau et un sous-dossier :
        // dossier + playlist du même nom. « Vide » n'a pas d'audio : absent.
        #expect(names == ["Soirées", "Été", "Hiver", "Hiver", "Noël"])
        #expect(r.library.playlists[0].kind == .folder)
        #expect(r.library.playlists[2].kind == .folder)
        #expect(parentName(r, of: "Noël") == "Hiver")
        #expect(parentName(r, of: "Été") == "Soirées")
        #expect(list(r, "Été") == ["2 deux", "10 dix"])
        #expect(list(r, "Noël") == ["a", "b"])
        #expect(r.library.tracks.count == 5)
        #expect(r.missingFiles == 0)
    }

    @Test("Ce qui n'est pas un dossier lève une erreur")
    func pasUnDossier() {
        #expect(throws: SourceImport.ImportError.self) { try FolderImporter.importFolder(at: URL(fileURLWithPath: "/nonexistent")) }
    }
}

// MARK: - Détection

@Suite("Bibliothèques trouvées sur le Mac")
struct SourceDetectorTests {
    @Test("Traktor le plus récent, Serato et Engine du Mac et des disques, Swinsian, rekordbox et Musique")
    func trouve() throws {
        let home = try makeTempDir(), disk = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: disk) }
        try touch(home, "Documents/Native Instruments/Traktor 2.11.1/collection.nml")
        try touch(home, "Documents/Native Instruments/Traktor 3.9.0/collection.nml")
        try touch(home, "Documents/Native Instruments/Traktor 3.10.0/autre.txt")
        try touch(home, "Documents/Native Instruments/Kontakt 7/collection.nml")
        try touch(home, "Music/_Serato_/Subcrates/a.crate")
        try touch(disk, "Engine Library/Database2/m.db")
        try touch(disk, "_Serato_/Subcrates/b.crate")
        try touch(home, "Library/Application Support/Swinsian/Library.sqlite")
        try touch(home, "Library/Pioneer/rekordbox/master.db")
        try touch(home, "Music/iTunes/iTunes Library.itl")

        let found = SourceDetector.find(home: home, volumes: [disk])
        func urls(_ software: SourceDetector.Software) -> [String] {
            found.filter { $0.software == software }
                // La lecture d'un dossier rend « /private/var… » pour « /var… ».
                .map { $0.url.path.replacingOccurrences(of: "/private" + home.path, with: "~").replacingOccurrences(of: home.path, with: "~").replacingOccurrences(of: disk.path, with: "disque") }
        }
        #expect(urls(.traktor) == ["~/Documents/Native Instruments/Traktor 3.9.0/collection.nml"])
        #expect(urls(.serato) == ["~/Music/_Serato_", "disque/_Serato_"])
        #expect(urls(.engine) == ["disque/Engine Library"])
        #expect(urls(.swinsian) == ["~/Library/Application Support/Swinsian/Library.sqlite"])
        #expect(urls(.rekordbox).count == 1 && urls(.music) == ["~/Music/iTunes"])
    }

    @Test("Rien d'installé : rien de trouvé")
    func rien() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(SourceDetector.find(home: home, volumes: []).isEmpty)
    }
}

// MARK: - rekordbox

@Suite("Import rekordbox")
struct RekordboxImportTests {
    private func location(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "file:///", with: "file://localhost/")
    }

    @Test("Dossiers, ordre, doublon, partage, accents, clé par emplacement, manquant, orphelin")
    func export() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try touch(dir, "Été & café/a ré.mp3")
        let b = try touch(dir, "b.aiff")
        let absent = dir.appendingPathComponent("absent.mp3")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <PRODUCT Name="rekordbox" Version="6.7.2" Company="AlphaTheta"/>
          <COLLECTION Entries="3">
            <TRACK TrackID="1" Name="Café Noir" Artist="Ténèbres" Album="Nuit" Genre="Techno" TotalTime="372" AverageBpm="128.00" Location="\(location(a).replacingOccurrences(of: "&", with: "&amp;"))">
              <TEMPO Inizio="0.0" Bpm="128.00" Metro="4/4" Battito="1"/>
              <POSITION_MARK Name="" Type="0" Start="0.0" Num="-1"/>
            </TRACK>
            <TRACK TrackID="2" Name="Deux" Location="\(location(b))"/>
            <TRACK TrackID="3" Name="Fantôme" Location="\(location(absent))"/>
          </COLLECTION>
          <PLAYLISTS>
            <NODE Type="0" Name="ROOT" Count="3">
              <NODE Type="0" Name="Soirées" Count="1">
                <NODE Name="Peak" Type="1" KeyType="0" Entries="5">
                  <TRACK Key="2"/>
                  <TRACK Key="1"/>
                  <TRACK Key="2"/>
                  <TRACK Key="3"/>
                  <TRACK Key="999"/>
                </NODE>
              </NODE>
              <NODE Name="Par chemin" Type="1" KeyType="1" Entries="2">
                <TRACK Key="\(location(a).replacingOccurrences(of: "&", with: "&amp;"))"/>
                <TRACK Key="\(location(b))"/>
              </NODE>
              <NODE Type="0" Name="Dossier vide" Count="0"/>
            </NODE>
          </PLAYLISTS>
        </DJ_PLAYLISTS>
        """
        let r = try RekordboxImporter.importLibrary(from: Data(xml.utf8))
        #expect(r.library.playlists.map(\.name) == ["Soirées", "Peak", "Par chemin", "Dossier vide"])
        #expect(parentName(r, of: "Peak") == "Soirées")
        #expect(parentName(r, of: "Soirées") == nil)
        #expect(r.library.playlists[3].kind == .folder)
        #expect(list(r, "Peak") == ["Deux", "Café Noir", "Deux", "Fantôme"])
        #expect(list(r, "Par chemin") == ["Café Noir", "Deux"])
        // Un fichier partagé par deux playlists (ou par TrackID et par emplacement) : un seul morceau.
        #expect(r.library.tracks.count == 3)
        let cafe = r.library.tracks.first { $0.title == "Café Noir" }!
        #expect(cafe.artist == "Ténèbres" && cafe.genre == "Techno" && cafe.duration == 372)
        #expect(cafe.sourceLocation?.lastPathComponent == "a ré.mp3")
        #expect(r.missingFiles == 1)
        #expect(r.skipped.count == 1)
    }

    @Test("Toute la collection arrive, avec note, écoutes, date d'ajout et commentaire")
    func collectionEntiere() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <COLLECTION Entries="3">
            <TRACK TrackID="7" Name="Hors playlist" Rating="153" PlayCount="4" DateAdded="2023-06-05" Comments="à rejouer" Location="file://localhost/Musique/hors.mp3"/>
            <TRACK TrackID="2" Name="Dedans" Rating="255" Location="file://localhost/Musique/dedans.mp3"/>
            <TRACK TrackID="3" Name="Sans note" Rating="0" PlayCount="0" Location="file://localhost/Musique/rien.mp3"/>
          </COLLECTION>
          <PLAYLISTS><NODE Type="0" Name="ROOT" Count="1">
            <NODE Name="Set" Type="1" KeyType="0" Entries="1"><TRACK Key="2"/></NODE>
          </NODE></PLAYLISTS>
        </DJ_PLAYLISTS>
        """
        let r = try RekordboxImporter.importLibrary(from: Data(xml.utf8))
        // Les morceaux des playlists d'abord, puis le reste dans l'ordre du fichier.
        #expect(r.library.tracks.map(\.title) == ["Dedans", "Hors playlist", "Sans note"])
        #expect(list(r, "Set") == ["Dedans"])
        let hors = r.library.tracks[1]
        #expect(hors.rating == 3 && hors.playCount == 4 && hors.comments == "à rejouer")
        #expect(hors.dateAdded.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) }
                == DateComponents(year: 2023, month: 6, day: 5))
        #expect(r.library.tracks[0].rating == 5)
        let rien = r.library.tracks[2]
        #expect(rien.rating == 0 && rien.playCount == 0 && rien.dateAdded == nil && rien.comments == nil)
    }

    @Test("Un XML invalide ou un fichier absent lève une erreur")
    func erreurs() {
        #expect(throws: SourceImport.ImportError.self) { try RekordboxImporter.importLibrary(from: Data("<DJ_PLAYLISTS>".utf8)) }
        #expect(throws: SourceImport.ImportError.self) { try RekordboxImporter.importLibrary(from: Data("<a/>".utf8)) }
        #expect(throws: SourceImport.ImportError.self) { try RekordboxImporter.importLibrary(at: URL(fileURLWithPath: "/nonexistent.xml")) }
    }
}

// MARK: - Traktor

@Suite("Import Traktor")
struct TraktorImportTests {
    /// Chemin d'un fichier au format Traktor : « /:dossier/:sous-dossier/: ».
    private func dirString(_ url: URL) -> String {
        "/:" + url.deletingLastPathComponent().pathComponents.dropFirst().joined(separator: "/:") + "/:"
    }

    @Test("Dossiers, ordre, doublon, volumes, accents, manquant, playlists spéciales ignorées")
    func collection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try touch(dir, "Été café/a ré.mp3")
        let b = try touch(dir, "b.mp3")
        let aKey = "Test HD" + dirString(a) + a.lastPathComponent
        let bKey = "Test HD" + dirString(b) + b.lastPathComponent
        let ssdKey = "SSD/:Musique/:x.mp3"
        let nml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <NML VERSION="19"><HEAD COMPANY="www.native-instruments.com" PROGRAM="Traktor"></HEAD>
        <COLLECTION ENTRIES="3">
        <ENTRY TITLE="Café Noir" ARTIST="Ténèbres"><LOCATION DIR="\(dirString(a))" FILE="\(a.lastPathComponent)" VOLUME="Test HD" VOLUMEID="x"></LOCATION>
        <ALBUM TITLE="Nuit"></ALBUM><INFO PLAYTIME="372" BITRATE="320000"></INFO><TEMPO BPM="128"></TEMPO></ENTRY>
        <ENTRY TITLE="Deux"><LOCATION DIR="\(dirString(b))" FILE="b.mp3" VOLUME="Test HD"></LOCATION></ENTRY>
        <ENTRY TITLE="Sur SSD"><LOCATION DIR="/:Musique/:" FILE="x.mp3" VOLUME="SSD"></LOCATION></ENTRY>
        </COLLECTION>
        <PLAYLISTS><NODE TYPE="FOLDER" NAME="$ROOT"><SUBNODES COUNT="5">
        <NODE TYPE="PLAYLIST" NAME="_LOOPS"><PLAYLIST ENTRIES="0" TYPE="LIST"></PLAYLIST></NODE>
        <NODE TYPE="PLAYLIST" NAME="_RECORDINGS"><PLAYLIST ENTRIES="0" TYPE="LIST"></PLAYLIST></NODE>
        <NODE TYPE="FOLDER" NAME="Soirées"><SUBNODES COUNT="1">
          <NODE TYPE="PLAYLIST" NAME="Peak"><PLAYLIST ENTRIES="4" TYPE="LIST">
            <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="\(bKey)"></PRIMARYKEY></ENTRY>
            <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="\(aKey)"></PRIMARYKEY></ENTRY>
            <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="\(bKey)"></PRIMARYKEY></ENTRY>
            <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="\(ssdKey)"></PRIMARYKEY></ENTRY>
          </PLAYLIST></NODE>
        </SUBNODES></NODE>
        <NODE TYPE="PLAYLIST" NAME="Partage"><PLAYLIST ENTRIES="1" TYPE="LIST">
          <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="\(aKey)"></PRIMARYKEY></ENTRY>
        </PLAYLIST></NODE>
        <NODE TYPE="PLAYLIST" NAME="Preparation"><PLAYLIST ENTRIES="0" TYPE="LIST"></PLAYLIST></NODE>
        </SUBNODES></NODE></PLAYLISTS>
        </NML>
        """
        let r = try TraktorImporter.importLibrary(from: Data(nml.utf8), startupVolume: "Test HD")
        #expect(r.library.playlists.map(\.name) == ["Soirées", "Peak", "Partage"])
        #expect(parentName(r, of: "Peak") == "Soirées")
        #expect(list(r, "Peak") == ["Deux", "Café Noir", "Deux", "Sur SSD"])
        #expect(list(r, "Partage") == ["Café Noir"])
        #expect(r.library.tracks.count == 3)
        let cafe = r.library.tracks.first { $0.title == "Café Noir" }!
        #expect(cafe.artist == "Ténèbres" && cafe.album == "Nuit" && cafe.duration == 372)
        #expect(cafe.sourceLocation?.lastPathComponent == "a ré.mp3")
        let ssd = r.library.tracks.first { $0.title == "Sur SSD" }!
        #expect(ssd.sourceLocation?.path == "/Volumes/SSD/Musique/x.mp3")
        #expect(r.missingFiles == 1)
        #expect(r.skipped.count == 3)
        #expect(r.skipped.contains { $0.contains("_LOOPS") } && r.skipped.contains { $0.contains("Preparation") })
    }

    @Test("Toute la collection arrive, avec note, écoutes, dates et commentaire")
    func collectionEntiere() throws {
        let nml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <NML VERSION="19">
        <COLLECTION ENTRIES="2">
        <ENTRY TITLE="Hors playlist"><LOCATION DIR="/:Musique/:" FILE="hors.mp3" VOLUME="Test HD"></LOCATION>
        <INFO PLAYTIME="200" GENRE="Electro" COMMENT="vinyle" RANKING="204" PLAYCOUNT="12" IMPORT_DATE="2018/8/29" LAST_PLAYED="2023/8/9"></INFO></ENTRY>
        <ENTRY TITLE="Dedans"><LOCATION DIR="/:Musique/:" FILE="dedans.mp3" VOLUME="Test HD"></LOCATION><INFO RANKING="0"></INFO></ENTRY>
        </COLLECTION>
        <PLAYLISTS><NODE TYPE="FOLDER" NAME="$ROOT"><SUBNODES COUNT="1">
        <NODE TYPE="PLAYLIST" NAME="Set"><PLAYLIST ENTRIES="1" TYPE="LIST">
          <ENTRY><PRIMARYKEY TYPE="TRACK" KEY="Test HD/:Musique/:dedans.mp3"></PRIMARYKEY></ENTRY>
        </PLAYLIST></NODE>
        </SUBNODES></NODE></PLAYLISTS>
        </NML>
        """
        let r = try TraktorImporter.importLibrary(from: Data(nml.utf8), startupVolume: "Test HD")
        #expect(r.library.tracks.map(\.title) == ["Dedans", "Hors playlist"])
        let hors = r.library.tracks[1]
        #expect(hors.rating == 4 && hors.playCount == 12 && hors.comments == "vinyle" && hors.genre == "Electro")
        let day: (Date?) -> DateComponents? = { $0.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) } }
        #expect(day(hors.dateAdded) == DateComponents(year: 2018, month: 8, day: 29))
        #expect(day(hors.lastPlayed) == DateComponents(year: 2023, month: 8, day: 9))
        #expect(r.library.tracks[0].rating == 0 && r.library.tracks[0].dateAdded == nil)
    }

    @Test("Un XML invalide lève une erreur")
    func erreur() {
        #expect(throws: SourceImport.ImportError.self) { try TraktorImporter.importLibrary(from: Data("<NML>".utf8)) }
        #expect(throws: SourceImport.ImportError.self) { try TraktorImporter.importLibrary(at: URL(fileURLWithPath: "/nonexistent.nml")) }
    }
}

// MARK: - Serato

@Suite("Import Serato")
struct SeratoImportTests {
    private func block(_ tag: String, _ payload: Data) -> Data {
        var d = Data(tag.utf8)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { d.append(contentsOf: $0) }
        return d + payload
    }

    private func utf16(_ s: String) -> Data { s.data(using: .utf16BigEndian)! }

    /// Un fichier .crate : vrsn, puis un otrk (contenant un ptrk) par chemin.
    private func crate(_ paths: [String]) -> Data {
        var d = block("vrsn", utf16("1.0/Serato ScratchLive Crate"))
        for p in paths { d += block("otrk", block("ptrk", utf16(p))) }
        return d
    }

    @Test("Sous-crates, ordre, doublon, partage, accents, manquant, crate illisible notée")
    func crates() throws {
        let vol = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: vol) }
        try touch(vol, "Musique/Été café/a ré.mp3")
        try touch(vol, "Musique/b.mp3")
        let sub = vol.appendingPathComponent("_Serato_/Subcrates")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let a = "Musique/Été café/a ré.mp3", b = "Musique/b.mp3"
        try crate([b, a, b]).write(to: sub.appendingPathComponent("Soirées.crate"))
        try crate([a, "Musique/absent.mp3"]).write(to: sub.appendingPathComponent("Soirées%%Peak.crate"))
        try crate([a]).write(to: sub.appendingPathComponent("Dossier%%Enfant.crate"))
        try crate([]).write(to: sub.appendingPathComponent("Vide.crate"))
        try crate([a]).dropLast(3).write(to: sub.appendingPathComponent("Cassée.crate"))

        for input in [vol.appendingPathComponent("_Serato_"), vol] {
            // Le dossier temporaire joue le rôle d'un disque externe.
            let r = try SeratoImporter.importLibrary(at: input, volumeRoot: vol)
            // « Soirées » : dossier + playlist du même nom (ses morceaux) + sous-crate. « Dossier » : dossier seul.
            #expect(r.library.playlists.map(\.name) == ["Dossier", "Enfant", "Soirées", "Soirées", "Peak", "Vide"])
            #expect(r.library.playlists[0].kind == .folder && r.library.playlists[2].kind == .folder)
            #expect(parentName(r, of: "Enfant") == "Dossier")
            #expect(parentName(r, of: "Peak") == "Soirées")
            #expect(list(r, "Soirées") == ["b", "a ré", "b"])
            #expect(list(r, "Peak") == ["a ré", "absent"])
            #expect(list(r, "Vide") == [])
            #expect(r.library.tracks.count == 3)
            #expect(r.missingFiles == 1)
            #expect(r.skipped.count == 1 && r.skipped[0].contains("Cassée"))
        }
    }

    @Test("La base « database V2 » apporte le reste de la collection, les commentaires et les dates d'ajout")
    func collectionEntiere() throws {
        let vol = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: vol) }
        let sub = vol.appendingPathComponent("_Serato_/Subcrates")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try crate(["Musique/dedans.mp3"]).write(to: sub.appendingPathComponent("Set.crate"))
        func entry(_ path: String, comment: String? = nil, added: UInt32? = nil) -> Data {
            var inner = block("ttyp", utf16("mp3")) + block("pfil", utf16(path))
            if let comment { inner += block("tcom", utf16(comment)) }
            if let added { inner += block("uadd", withUnsafeBytes(of: added.bigEndian) { Data($0) }) }
            return block("otrk", inner)
        }
        let database = block("vrsn", utf16("2.0/Serato Scratch LIVE Database"))
            + entry("Musique/hors.mp3", comment: "à rejouer", added: 1_600_000_000)
            + entry("Musique/dedans.mp3", comment: "dans le set")
        try database.write(to: vol.appendingPathComponent("_Serato_/database V2"))

        let r = try SeratoImporter.importLibrary(at: vol, volumeRoot: vol)
        #expect(r.library.tracks.map(\.title) == ["dedans", "hors"])
        #expect(list(r, "Set") == ["dedans"])
        #expect(r.library.tracks[0].comments == "dans le set" && r.library.tracks[0].dateAdded == nil)
        #expect(r.library.tracks[1].comments == "à rejouer")
        #expect(r.library.tracks[1].dateAdded == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(r.skipped.isEmpty)
    }

    @Test("Un dossier sans Subcrates lève une erreur")
    func erreur() throws {
        let vol = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: vol) }
        #expect(throws: SourceImport.ImportError.self) { try SeratoImporter.importLibrary(at: vol) }
    }
}

