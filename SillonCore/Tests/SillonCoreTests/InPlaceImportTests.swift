import AVFoundation
import Foundation
import GRDB
import Testing
@testable import SillonCore

private func rekordboxLocation(_ path: String) -> String {
    "file://localhost" + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
}

// MARK: - Regroupement des dossiers racines

@Suite("Import sur place : dossiers racines")
struct InPlaceRootsTests {
    let home = URL(filePath: "/Users/dj", directoryHint: .isDirectory)

    /// Les disques de test : `/Volumes/USB` est un disque externe, tout le reste est le disque du Mac.
    func roots() -> InPlaceRoots {
        InPlaceRoots(home: home) { $0.path.hasPrefix("/Volumes/USB") ? URL(filePath: "/Volumes/USB") : URL(filePath: "/") }
    }

    func urls(_ paths: String...) -> [URL] { paths.map { URL(filePath: $0) } }

    @Test("Le dossier commun le plus profond, jamais plus haut")
    func dossierCommun() {
        let grouping = roots().group(urls("/Users/dj/Music/Set/a.mp3", "/Users/dj/Music/Set/Sous/b.mp3"))
        #expect(grouping.roots.map(\.folder.path) == ["/Users/dj/Music/Set"])
        #expect(grouping.roots[0].files.count == 2 && grouping.unplaced.isEmpty)
    }

    @Test("Téléchargements et Musique : le commun est le dossier de départ, donc un emplacement par sous-dossier")
    func dossierDeDepart() {
        let grouping = roots().group(urls("/Users/dj/Downloads/a.mp3", "/Users/dj/Music/x/b.mp3", "/Users/dj/Music/y/c.mp3"))
        #expect(grouping.roots.map(\.folder.path) == ["/Users/dj/Downloads", "/Users/dj/Music"])
        #expect(grouping.roots[1].files.count == 2)
        #expect(!grouping.roots.contains { $0.folder.path == "/Users/dj" || $0.folder.path == "/" })
    }

    @Test("Un disque entier : un emplacement par dossier de premier niveau, et un fichier à la racine reste de côté")
    func disqueEntier() {
        let grouping = roots().group(urls("/Volumes/USB/Techno/a.mp3", "/Volumes/USB/House/Vol 1/b.mp3", "/Volumes/USB/c.mp3"))
        #expect(grouping.roots.map(\.folder.path) == ["/Volumes/USB/House", "/Volumes/USB/Techno"])
        #expect(grouping.unplaced.map(\.path) == ["/Volumes/USB/c.mp3"])
    }

    @Test("Chaque disque a ses racines : le Mac et le disque externe ne se mélangent jamais")
    func plusieursDisques() {
        let grouping = roots().group(urls("/Users/dj/Music/Set/a.mp3", "/Volumes/USB/Techno/a.mp3", "/Volumes/USB/Techno/Live/b.mp3"))
        #expect(grouping.roots.map(\.folder.path) == ["/Users/dj/Music/Set", "/Volumes/USB/Techno"])
    }

    @Test("Un fichier seul dans le dossier de départ n'a aucun emplacement possible")
    func fichierDansLeDossierDeDepart() {
        let grouping = roots().group(urls("/Users/dj/a.mp3", "/Users/dj/Music/b.mp3"))
        #expect(grouping.unplaced.map(\.path) == ["/Users/dj/a.mp3"])
        #expect(grouping.roots.map(\.folder.path) == ["/Users/dj/Music"])
    }
}

// MARK: - Import sur place

@Suite("Import sur place")
struct InPlaceImportTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }
    var home: URL { sandbox.root.appending(path: "Home") }
    var backups: URL { sandbox.root.appending(path: "Catalogue/Sauvegardes") }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Disque/Sillon"))
    }

    @discardableResult
    func writeSound(_ path: String, seconds: Double = 1) throws -> URL {
        try sandbox.writeSilence(seconds: seconds, to: path)
        return sandbox.root.appending(path: path)
    }

    func apply(_ result: SourceImport.Result, mode: FileAdoption.Mode = .inPlace) async throws -> SourceImport.ApplyReport {
        try await SourceImport.apply(result, named: "rekordbox", software: "rekordbox", into: library, location: location,
                                     catalog: catalog, mode: mode, roots: InPlaceRoots(home: home), backups: backups)
    }

    func allTracks() throws -> [String: StoredTrack] {
        Dictionary(uniqueKeysWithValues: try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery())).values.map { ($0.track.title, $0) })
    }

    func musicFiles() -> [String] {
        let folder = library.appending(path: "Musique")
        return (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter { $0.contains(".") }
    }

    @Test("Aucune copie : le morceau est relié au fichier d'origine, et son dossier devient un emplacement sans Musique/")
    func aucuneCopie() async throws {
        let first = try writeSound("Home/Music/Set/Un.wav")
        let second = try writeSound("Home/Music/Set/Sous/Deux.wav", seconds: 2)
        let before = try Data(contentsOf: first)
        var builder = SourceLibraryBuilder()
        let one = builder.track(at: first, duration: 1), two = builder.track(at: second, duration: 2)
        builder.addList("Set", parent: nil, trackIDs: [two, one])

        let report = try await apply(builder.finish())
        #expect(report.music.added == 2 && report.linkedInPlace == 2 && report.notPlaced.isEmpty && report.playlists == 1)
        // Rien dans Musique/, rien changé dans les fichiers d'origine.
        #expect(musicFiles().isEmpty)
        #expect(try Data(contentsOf: first) == before)

        let tracks = try allTracks()
        #expect(tracks["Un"]?.file?.path == "Un.wav" && tracks["Deux"]?.file?.path == "Sous/Deux.wav")
        let root = home.appending(path: "Music/Set")
        let identity = try #require(LocationFolder.identity(of: root))
        #expect(tracks["Un"]?.file?.locationID == identity.id)
        #expect(sandbox.exists("Home/Music/Set/emplacement.sillon") && sandbox.exists("Home/Music/Set/Archive"))
        #expect(!sandbox.exists("Home/Music/Set/Musique"))
        // L'app retrouve la racine au lancement : le catalogue se souvient de son dossier.
        #expect(try catalog.knownLocations().first { $0.key.id == identity.id }?.value.path == root.path)
        // La playlist garde son ordre.
        let set = try #require(try catalog.playlistSummaries().first { $0.name == "Set" })
        let titles = try catalog.trackRows(matching: TrackQuery(scope: .playlist(set.id))).map { try #require(try catalog.tracks(rows: [$0])[$0]).track.title }
        #expect(titles == ["Deux", "Un"])
    }

    @Test("Deux dossiers du dossier de départ : deux emplacements, jamais le dossier de départ")
    func deuxEmplacements() async throws {
        let download = try writeSound("Home/Downloads/Un.wav")
        let music = try writeSound("Home/Music/Deux.wav", seconds: 2)
        var builder = SourceLibraryBuilder()
        builder.track(at: download, duration: 1)
        builder.track(at: music, duration: 2)

        let report = try await apply(builder.finish())
        #expect(report.linkedInPlace == 2)
        #expect(sandbox.exists("Home/Downloads/emplacement.sillon") && sandbox.exists("Home/Music/emplacement.sillon"))
        #expect(!sandbox.exists("Home/emplacement.sillon"))
        #expect(try catalog.knownLocations().count == 3)
        let tracks = try allTracks()
        #expect(tracks["Un"]?.file?.locationID != tracks["Deux"]?.file?.locationID)
    }

    @Test("Un fichier directement dans le dossier de départ n'est ni copié ni relié : il est compté à part")
    func fichierSansEmplacement() async throws {
        let loose = try writeSound("Home/Seul.wav")
        let kept = try writeSound("Home/Music/Set/Un.wav")
        var builder = SourceLibraryBuilder()
        builder.track(at: loose, duration: 1)
        builder.track(at: kept, duration: 1)
        let report = try await apply(builder.finish())
        #expect(report.notPlaced.map(\.lastPathComponent) == ["Seul.wav"])
        #expect(report.notFound.isEmpty && report.music.added == 1)
        #expect(musicFiles().isEmpty)
    }

    @Test("Un second import du même dossier réutilise l'emplacement et ne recrée rien")
    func reimport() async throws {
        let file = try writeSound("Home/Music/Set/Un.wav")
        var builder = SourceLibraryBuilder()
        builder.track(at: file, duration: 1)
        let result = builder.finish()
        _ = try await apply(result)
        let count = try catalog.knownLocations().count
        let report = try await apply(result)
        #expect(report.music.added == 0 && report.matched == 1)
        #expect(try catalog.knownLocations().count == count && catalog.trackCount() == 1)
    }

    @Test("Un fichier dans un emplacement déjà connu y est relié, sans nouvel emplacement")
    func emplacementConnu() async throws {
        let inside = try writeSound("Disque/Sillon/Vrac/Un.wav")
        var builder = SourceLibraryBuilder()
        builder.track(at: inside, duration: 1)
        let report = try await apply(builder.finish())
        #expect(report.linkedInPlace == 1 && report.music.added == 1)
        #expect(try allTracks()["Un"]?.file == FileReference(locationID: location.id, path: "Vrac/Un.wav"))
        #expect(try catalog.knownLocations().count == 1)
    }

    @Test("Les cues rekordbox sont rattachés au morceau relié sur place")
    func cuesSurPlace() async throws {
        let file = try writeSound("Home/Music/Set/Nuit.wav")
        let xml = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <DJ_PLAYLISTS Version="1.0.0"><COLLECTION Entries="1">
            <TRACK TrackID="1" Name="Nuit" TotalTime="1" AverageBpm="126.00" Location="\(rekordboxLocation(file.path))">
            <TEMPO Inizio="0.050" Bpm="126.00" Metro="4/4" Battito="1"/>
            <POSITION_MARK Name="Drop" Type="0" Start="0.500" Num="0" Red="40" Green="226" Blue="20"/>
            </TRACK></COLLECTION><PLAYLISTS><NODE Type="0" Name="ROOT" Count="1">
            <NODE Name="Set" Type="1" KeyType="0" Entries="1"><TRACK Key="1"/></NODE></NODE></PLAYLISTS></DJ_PLAYLISTS>
            """.utf8)
        let report = try await apply(try RekordboxImporter.importLibrary(from: xml))
        #expect(report.cueTracks == 1 && report.cuesSetAside == 0)
        let row = try #require(report.music.rows[file])
        #expect(try catalog.cues(row: row).cues.map(\.name) == ["Drop"])
        #expect(try catalog.cues(row: row).cues.count == 1 && musicFiles().isEmpty)

        // Le même export relu : les cues sont retrouvés par le fichier lui-même.
        let again = try await apply(try RekordboxImporter.importLibrary(from: xml))
        #expect(again.cueTracks == 1 && again.cuesSetAside == 0 && again.music.added == 0)
    }

    @Test("La note reprise de rekordbox n'est pas réécrite dans un fichier laissé sur place (essai du 2026-12-19)")
    func pasDEcritureSurPlace() async throws {
        let file = try writeSound("Home/Music/Set/Note.wav")
        let xml = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <DJ_PLAYLISTS Version="1.0.0"><COLLECTION Entries="1">
            <TRACK TrackID="1" Name="Note" TotalTime="1" Rating="153" Comments="Pic" Location="\(rekordboxLocation(file.path))"/>
            </COLLECTION><PLAYLISTS><NODE Type="0" Name="ROOT" Count="0"/></PLAYLISTS></DJ_PLAYLISTS>
            """.utf8)
        let report = try await apply(try RekordboxImporter.importLibrary(from: xml))
        let row = try #require(report.music.rows[file])
        #expect(try catalog.tracks(rows: [row])[row]?.track.rating == 3)
        #expect(try catalog.pendingWrites().isEmpty)
    }

    @Test("L'import en copie ne change pas : le fichier est copié dans Musique/")
    func importEnCopie() async throws {
        let file = try writeSound("Home/Music/Set/Un.wav")
        var builder = SourceLibraryBuilder()
        builder.track(at: file, duration: 1)
        let report = try await apply(builder.finish(), mode: .copy)
        #expect(report.music.added == 1 && report.linkedInPlace == 0)
        #expect(musicFiles() == ["Artiste inconnu/Album inconnu/Un.wav"])
        #expect(!sandbox.exists("Home/Music/Set/emplacement.sillon"))
    }
}
