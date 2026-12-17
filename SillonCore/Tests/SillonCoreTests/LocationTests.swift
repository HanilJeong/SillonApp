import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Un dossier temporaire, effacé à la fin du test.
final class Sandbox {
    let root = FileManager.default.temporaryDirectory.appending(path: "sillon-tests-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ text: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Écrit un vrai fichier son (du silence) de la durée voulue.
    func writeSilence(seconds: Double, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 8000))!
        buffer.frameLength = buffer.frameCapacity
        try file.write(from: buffer)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path)
    }
}

private func track(_ title: String, at source: String, artist: String? = nil, album: String? = nil, duration: Double? = nil) -> Track {
    var track = Track(title: title)
    track.artist = artist
    track.album = album
    track.duration = duration
    track.sourceLocation = URL(filePath: source)
    return track
}

@Suite("Emplacements")
struct LocationTests {

    @Test func unDossierPrepareGardeSonIdentite() throws {
        let sandbox = try Sandbox()
        let folder = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(folder, name: "Disque")
        #expect(sandbox.exists("Disque/Sillon/Musique"))
        #expect(sandbox.exists("Disque/Sillon/Archive"))
        #expect(sandbox.exists("Disque/Sillon/Sauvegardes"))
        // Préparer à nouveau ne change pas l'identité.
        #expect(try LocationFolder.prepare(folder, name: "Autre nom") == location)
        #expect(LocationFolder.identity(of: folder) == location)
        #expect(LocationFolder.identity(of: sandbox.root) == nil)
    }

    @Test func retrouveLesEmplacementsBranches() throws {
        let sandbox = try Sandbox()
        let disque = try LocationFolder.prepare(sandbox.root.appending(path: "Volumes/A/Sillon"), name: "A")
        let ailleurs = try LocationFolder.prepare(sandbox.root.appending(path: "Mac/Musique/Sillon"), name: "Mac")
        let volumes = [sandbox.root.appending(path: "Volumes/A"), sandbox.root.appending(path: "Volumes/Vide")]

        // Seul le disque est trouvé à la racine d'un volume…
        var found = LocationFolder.available(volumes: volumes, knownFolders: [])
        #expect(Set(found.keys) == [disque.id])
        // …l'autre l'est parce qu'on se souvient de son dossier.
        found = LocationFolder.available(volumes: volumes, knownFolders: [sandbox.root.appending(path: "Mac/Musique/Sillon"),
                                                                           sandbox.root.appending(path: "Disparu/Sillon")])
        #expect(Set(found.keys) == [disque.id, ailleurs.id])
        #expect(found[disque.id]?.lastPathComponent == "Sillon")
    }

    @Test func entreLOriginalEtSaCopieLOriginalChoisiPasseDevant() throws {
        let sandbox = try Sandbox()
        let original = sandbox.root.appending(path: "Volumes/SSD/Sillon"), copy = sandbox.root.appending(path: "Volumes/NAS/Musique/Sillon")
        let location = try LocationFolder.prepare(original, name: "SSD")
        // La copie porte la même identité : c'est la même bibliothèque, ailleurs.
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original.appending(path: LocationFolder.identityFile), to: copy.appending(path: LocationFolder.identityFile))
        let volumes = [sandbox.root.appending(path: "Volumes/SSD")]

        #expect(LocationFolder.available(volumes: volumes, knownFolders: [copy])[location.id]?.path == original.path)
        #expect(LocationFolder.available(volumes: volumes, knownFolders: [copy], preferred: copy)[location.id]?.path == copy.path)
        // L'original choisi n'est pas branché : la copie sert en attendant.
        #expect(LocationFolder.available(volumes: [], knownFolders: [copy], preferred: original.appending(path: "absent"))[location.id]?.path == copy.path)
    }
}

@Suite("Adoption des fichiers")
struct FileAdoptionTests {
    let sandbox: Sandbox
    let catalog: Catalog
    let location: MusicLocation
    var media: URL { sandbox.root.appending(path: "Copie/iTunes Media") }
    var sillon: URL { sandbox.root.appending(path: "Copie/Sillon") }
    let old = "/Users/dj/Music/iTunes/iTunes Media"

    init() throws {
        sandbox = try Sandbox()
        try sandbox.write("un", to: "Copie/iTunes Media/Music/Ténèbres/Nuit/03 Café Noir.mp3")
        try sandbox.write("deux", to: "Copie/iTunes Media/Music/Ténèbres/Nuit/04 Aube.mp3")
        // Renuméroté depuis l'export : le catalogue le connaît comme « 02 … ».
        try sandbox.write("trois", to: "Copie/iTunes Media/Music/Compilations/Daytona/25 Let's Go Away (AD).mp3")
        try sandbox.write("mémo", to: "Copie/iTunes Media/Voice Memos/idée.m4a")

        catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: [
            track("Café Noir", at: "\(old)/Music/Ténèbres/Nuit/03 Café Noir.mp3"),
            track("Aube", at: "\(old)/Music/Ténèbres/Nuit/04 Aube.mp3"),
            track("Let's Go Away (AD)", at: "\(old)/Music/Compilations/Daytona/02 Let's Go Away (AD).mp3"),
            track("Idée", at: "\(old)/Voice Memos/idée.m4a"),
            track("Disparu", at: "\(old)/Music/Ténèbres/Nuit/05 Disparu.mp3"),
            // Un doublon : une seconde fiche qui pointe vers le même fichier qu'« Aube ».
            track("Aube (doublon)", at: "\(old)/Music/Ténèbres/Nuit/04 Aube.mp3"),
            // Son fichier « 09 Café Noir » n'existe pas, mais « 03 Café Noir » appartient déjà à un autre morceau.
            track("Faux jumeau", at: "\(old)/Music/Ténèbres/Nuit/09 Café Noir.mp3"),
            track("Ailleurs", at: "/Users/dj/Desktop/samples/Stanray.wav", artist: "Moi", album: nil, duration: 1),
        ], playlists: []))
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Copie/Sillon"), name: "Copie")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Copie/Sillon"))
    }

    func paths() throws -> [String: String] {
        let rows = try catalog.trackRows(matching: TrackQuery())
        let tracks = try catalog.tracks(rows: rows)
        return Dictionary(uniqueKeysWithValues: tracks.values.compactMap { stored in
            stored.file.map { (stored.track.title, $0.path) }
        })
    }

    @Test func relieEtCloneLaCopie() throws {
        let report = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog)
        #expect(report == FileAdoption.Report(linked: 5, foundRenamed: 1, stillMissing: 3))
        #expect(try paths() == [
            "Café Noir": "Musique/Ténèbres/Nuit/03 Café Noir.mp3",
            "Aube": "Musique/Ténèbres/Nuit/04 Aube.mp3",
            "Aube (doublon)": "Musique/Ténèbres/Nuit/04 Aube.mp3",
            "Let's Go Away (AD)": "Musique/Compilations/Daytona/25 Let's Go Away (AD).mp3",
            "Idée": "Musique/Voice Memos/idée.m4a",
        ])
        // Les clones existent, avec le même contenu, et la copie d'origine est intacte.
        #expect(try String(contentsOf: sillon.appending(path: "Musique/Ténèbres/Nuit/03 Café Noir.mp3"), encoding: .utf8) == "un")
        #expect(sandbox.exists("Copie/iTunes Media/Music/Ténèbres/Nuit/03 Café Noir.mp3"))
        #expect(try catalog.trackWithoutFileCount() == 3)
    }

    /// Un export piégé : l'emplacement remonte hors du dossier choisi avec « .. ».
    private func adoptWithEscape(_ mode: FileAdoption.Mode) throws -> FileAdoption.Report {
        try sandbox.write("secret", to: "Copie/hors.mp3")
        let catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: [
            track("Piège", at: "\(old)/Music/../../hors.mp3"),
            track("Piège 2", at: "\(old)/Music/Ténèbres/../../../hors.mp3"),
            track("Normal", at: "\(old)/Music/Ténèbres/Nuit/04 Aube.mp3"),
        ], playlists: []))
        try catalog.saveLocation(location, folder: sillon)
        return try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog, mode: mode)
    }

    @Test func unEmplacementQuiRemonteNEstNiCopieNiDeplaceEnCopie() throws {
        let report = try adoptWithEscape(.copy)
        #expect(report.linked == 1)
        #expect(sandbox.exists("Copie/hors.mp3"))
        #expect(!sandbox.exists("Copie/Sillon/Musique/hors.mp3"))
        #expect(!sandbox.exists("Copie/Sillon/hors.mp3"))
        #expect(sandbox.exists("Copie/Sillon/Musique/Ténèbres/Nuit/04 Aube.mp3"))
    }

    @Test func unEmplacementQuiRemonteNEstNiCopieNiDeplaceEnDeplacement() throws {
        let report = try adoptWithEscape(.move)
        #expect(report.linked == 1)
        #expect(sandbox.exists("Copie/hors.mp3"))
        #expect(!sandbox.exists("Copie/Sillon/Musique/hors.mp3"))
        #expect(sandbox.exists("Copie/Sillon/Musique/Ténèbres/Nuit/04 Aube.mp3"))
        #expect(!sandbox.exists("Copie/iTunes Media/Music/Ténèbres/Nuit/04 Aube.mp3"))
    }

    @Test func designerLeDisqueEntierDonneLeMemeRangement() throws {
        // On choisit le dossier au-dessus d'« iTunes Media » : les clones se rangent pareil.
        let report = try FileAdoption.adoptLibraryCopy(at: sandbox.root.appending(path: "Copie"), into: sillon,
                                                       location: location, catalog: catalog)
        #expect(report == FileAdoption.Report(linked: 5, foundRenamed: 1, stillMissing: 3))
        #expect(try paths()["Café Noir"] == "Musique/Ténèbres/Nuit/03 Café Noir.mp3")
        #expect(try paths()["Idée"] == "Musique/Voice Memos/idée.m4a")
    }

    @Test func leDossierSillonVaACoteDeLaCopieOuDansLeDisqueDesigne() {
        #expect(LocationFolder.folder(forLibraryCopy: media).path == sillon.path)
        // Un disque entier (ici celui du Mac) : le dossier se crée dedans, pas au-dessus.
        #expect(LocationFolder.folder(forLibraryCopy: URL(filePath: "/")).path == "/Sillon")
    }

    @Test func recommencerNeChangeRien() throws {
        _ = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog)
        let avant = try paths()
        let report = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog)
        #expect(report == FileAdoption.Report(linked: 0, foundRenamed: 0, stillMissing: 3))
        #expect(try paths() == avant)
    }

    @Test func verifieQueToutLAncienDossierASaCopie() throws {
        _ = try FileAdoption.adoptLibraryCopy(at: sandbox.root.appending(path: "Copie"), into: sillon,
                                              location: location, catalog: catalog)
        // Désigné plus haut, le dossier vérifié reste « iTunes Media » : c'est lui seul qui pourrait partir.
        let check = try FileAdoption.checkCopies(of: sandbox.root.appending(path: "Copie"), into: sillon, catalog: catalog)
        #expect(check.folder.lastPathComponent == "iTunes Media")
        #expect(check.checked == 4)
        #expect(check.uncopied.isEmpty)
        #expect(check.isComplete)
    }

    @Test func unFichierHorsBibliothequeOuDifferentEmpecheLaCorbeille() throws {
        _ = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog)
        // Un livret que le catalogue ne connaît pas, et une copie qui n'a plus la même taille.
        try sandbox.write("pdf", to: "Copie/iTunes Media/Music/Ténèbres/Nuit/Livret.pdf")
        try sandbox.write("autre contenu", to: "Copie/Sillon/Musique/Ténèbres/Nuit/04 Aube.mp3")
        let check = try FileAdoption.checkCopies(of: media, into: sillon, catalog: catalog)
        #expect(check.checked == 5)
        #expect(Set(check.uncopied) == ["Music/Ténèbres/Nuit/Livret.pdf", "Music/Ténèbres/Nuit/04 Aube.mp3"])
        #expect(!check.isComplete)
    }

    @Test func deplacerLaisseLAncienDossierSansCesFichiers() throws {
        let report = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog, mode: .move)
        // Même résultat que la copie, doublon compris (il retrouve le fichier déjà déplacé).
        #expect(report == FileAdoption.Report(linked: 5, foundRenamed: 1, stillMissing: 3))
        #expect(try paths()["Aube (doublon)"] == "Musique/Ténèbres/Nuit/04 Aube.mp3")
        #expect(try String(contentsOf: sillon.appending(path: "Musique/Ténèbres/Nuit/03 Café Noir.mp3"), encoding: .utf8) == "un")
        #expect(!sandbox.exists("Copie/iTunes Media/Music/Ténèbres/Nuit/03 Café Noir.mp3"))
        #expect(!sandbox.exists("Copie/iTunes Media/Music/Compilations/Daytona/25 Let's Go Away (AD).mp3"))
    }

    @Test func laisserEnPlaceNeToucheAucunFichier() throws {
        let folder = try FileAdoption.libraryFolder(for: sandbox.root.appending(path: "Copie"), catalog: catalog)
        #expect(folder.lastPathComponent == "iTunes Media")
        let here = try LocationFolder.prepare(folder, name: "Copie")
        try catalog.saveLocation(here, folder: folder)
        let report = try FileAdoption.adoptLibraryCopy(at: folder, into: folder, location: here, catalog: catalog, mode: .inPlace)
        #expect(report == FileAdoption.Report(linked: 5, foundRenamed: 1, stillMissing: 3))
        #expect(try paths() == [
            "Café Noir": "Music/Ténèbres/Nuit/03 Café Noir.mp3",
            "Aube": "Music/Ténèbres/Nuit/04 Aube.mp3",
            "Aube (doublon)": "Music/Ténèbres/Nuit/04 Aube.mp3",
            "Let's Go Away (AD)": "Music/Compilations/Daytona/25 Let's Go Away (AD).mp3",
            "Idée": "Voice Memos/idée.m4a",
        ])
        #expect(sandbox.exists("Copie/iTunes Media/Music/Ténèbres/Nuit/03 Café Noir.mp3"))
        #expect(!sandbox.exists("Copie/Sillon/Musique/Ténèbres"))
    }

    @Test func refuseUnDossierSansRapport() throws {
        #expect(throws: FileAdoption.AdoptionError.self) {
            try FileAdoption.adoptLibraryCopy(at: sandbox.root.appending(path: "Copie/Sillon"), into: sillon,
                                              location: location, catalog: catalog)
        }
    }

    @Test func retrouveUnFichierManquantParNomEtDuree() throws {
        _ = try FileAdoption.adoptLibraryCopy(at: media, into: sillon, location: location, catalog: catalog)
        // Deux fichiers portent le bon nom ; un seul a la bonne durée.
        try sandbox.writeSilence(seconds: 1, to: "Extra/samples/Stanray.wav")
        try sandbox.writeSilence(seconds: 5, to: "Extra/autre/Stanray.wav")
        let report = try FileAdoption.adoptMissingFiles(from: sandbox.root.appending(path: "Extra"), into: sillon,
                                                        location: location, catalog: catalog)
        #expect(report == FileAdoption.Report(linked: 1, foundRenamed: 0, stillMissing: 2))
        #expect(try paths()["Ailleurs"] == "Musique/Moi/Album inconnu/Stanray.wav")
        #expect(sandbox.exists("Copie/Sillon/Musique/Moi/Album inconnu/Stanray.wav"))
        #expect(sandbox.exists("Extra/samples/Stanray.wav"))
    }

    @Test func ignoreLeNumeroDePiste() {
        #expect(FileAdoption.withoutTrackNumber("02 Let's Go.mp3") == FileAdoption.withoutTrackNumber("25 Let's Go.mp3"))
        #expect(FileAdoption.withoutTrackNumber("1-02 Titre.mp3") == "titre.mp3")
        #expect(FileAdoption.withoutTrackNumber("1979.mp3") == "1979.mp3")
        #expect(FileAdoption.withoutTrackNumber("02 A.mp3") != FileAdoption.withoutTrackNumber("02 B.mp3"))
    }
}

@Suite("Albums")
struct AlbumTests {
    let catalog: Catalog

    init() throws {
        func make(_ title: String, artist: String?, album: String?, added: Double, number: Int? = nil,
                  albumArtist: String? = nil, compilation: Bool = false) -> Track {
            var track = Track(title: title)
            track.artist = artist
            track.album = album
            track.albumArtist = albumArtist
            track.isCompilation = compilation
            track.trackNumber = number
            track.dateAdded = Date(timeIntervalSince1970: added)
            return track
        }
        catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: [
            make("B2", artist: "Ancien", album: "Vieux disque", added: 100, number: 2),
            make("B1", artist: "Ancien", album: "Vieux disque", added: 100, number: 1),
            make("N1", artist: "Récent", album: "Nouveauté", added: 900, number: 1),
            // Même nom d'album, autre artiste : un album à part.
            make("H1", artist: "Homonyme", album: "Nouveauté", added: 500),
            // Une compilation réunit ses artistes ; un invité ne coupe pas l'album.
            make("C1", artist: "Un", album: "Compile", added: 300, compilation: true),
            make("C2", artist: "Deux", album: "Compile", added: 700, compilation: true),
            make("F1", artist: "Récent feat. X", album: "Nouveauté", added: 800, number: 2, albumArtist: "Récent"),
            make("Seul", artist: "Solo", album: nil, added: 50),
        ], playlists: []))
    }

    @Test func regroupeEtRangeParDateDAjout() throws {
        let albums = try catalog.albums()
        #expect(albums.map(\.title) == ["Nouveauté", "Compile", "Nouveauté", "Vieux disque", ""])
        #expect(albums.map(\.artist) == ["Récent", "", "Homonyme", "Ancien", "Solo"])
        #expect(albums.map(\.trackCount) == [2, 2, 1, 2, 1])
        #expect(albums[1].isCompilation)
        // La compilation prend la date de son morceau le plus récent.
        #expect(albums[1].dateAdded == Date(timeIntervalSince1970: 700))
    }

    @Test func listeLesMorceauxDUnAlbumDansLOrdreDuDisque() throws {
        let rows = try catalog.trackRows(matching: TrackQuery(scope: .album(title: "Vieux disque", artist: "Ancien")))
        let tracks = try catalog.tracks(rows: rows)
        #expect(rows.map { tracks[$0]!.track.title } == ["B1", "B2"])
        let compile = try catalog.trackRows(matching: TrackQuery(scope: .album(title: "Compile", artist: "")))
        #expect(compile.count == 2)
    }

    @Test func rangeAussiLesAlbumsParArtiste() throws {
        let albums = try catalog.albums(byArtist: true)
        #expect(albums.map(\.artist) == ["", "Ancien", "Homonyme", "Récent", "Solo"])
    }

    @Test func regroupeLesMorceauxParArtisteEtParGenre() throws {
        let artists = try catalog.groups(by: .artist)
        #expect(artists.map(\.name) == ["Ancien", "Deux", "Homonyme", "Récent", "Récent feat. X", "Solo", "Un"])
        #expect(artists.map(\.trackCount) == [2, 1, 1, 1, 1, 1, 1])
        let rows = try catalog.trackRows(matching: TrackQuery(scope: .artist("Ancien")))
        let tracks = try catalog.tracks(rows: rows)
        #expect(rows.map { tracks[$0]!.track.title } == ["B1", "B2"])

        // Aucun morceau n'a de genre : ils forment un seul groupe, au nom vide.
        #expect(try catalog.groups(by: .genre) == [TrackGroup(name: "", trackCount: 8)])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .genre(""))).count == 8)
        // Un genre fait d'un espace reste « sans genre ».
        try catalog.edit(rows: rows) { $0.genre = " " }
        #expect(try catalog.groups(by: .genre).map(\.name) == [""])
        try catalog.edit(rows: rows) { $0.genre = "Techno" }
        #expect(try catalog.groups(by: .genre).map(\.name) == ["", "Techno"])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .genre("Techno"))) == rows)
    }

    @Test func retrouveLAlbumDUnMorceau() throws {
        let all = try catalog.trackRows(matching: TrackQuery(scope: .allTracks))
        let tracks = try catalog.tracks(rows: all)
        func album(of title: String) throws -> AlbumSummary? {
            try catalog.album(containing: all.first { tracks[$0]!.track.title == title }!)
        }
        // Un invité retrouve l'album de l'artiste de l'album, avec ses deux morceaux.
        let invite = try album(of: "F1")
        #expect(invite?.title == "Nouveauté" && invite?.artist == "Récent" && invite?.trackCount == 2)
        #expect(try album(of: "H1")?.artist == "Homonyme")
        let compile = try album(of: "C2")
        #expect(compile?.artist == "" && compile?.trackCount == 2 && compile?.isCompilation == true)
        #expect(try album(of: "Seul")?.title == "")
        #expect(try catalog.album(containing: 999_999) == nil)
    }

    @Test func laRechercheFiltreLesAlbums() throws {
        #expect(try catalog.albums(search: "homon").map(\.artist) == ["Homonyme"])
        #expect(try catalog.albums(search: "rien du tout").isEmpty)
    }
}

@Suite("Pochettes")
struct ArtworkTests {
    @Test func reduitUneGrandeImage() throws {
        // Une image de 1200 × 800 fabriquée pour le test.
        let context = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let png = NSMutableData()
        let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))

        let thumbnail = try #require(ArtworkReader.downsample(png as Data, maxPixelSize: 320))
        let image = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(thumbnail as CFData, nil)!, 0, nil))
        #expect(image.width == 320)
        #expect(image.height == 213)
        #expect(ArtworkReader.downsample(Data("pas une image".utf8), maxPixelSize: 320) == nil)
    }
}
