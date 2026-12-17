import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Un morceau de test : une fiche et l'empreinte d'un fichier imaginaire.
private func source(_ title: String, artist: String? = "Artiste", album: String? = "Album", number: Int? = 1,
                    size: Int64 = 100, id: UUID = UUID()) -> ExportSource {
    var track = Track(id: id, title: title)
    track.artist = artist
    track.album = album
    track.trackNumber = number
    track.duration = 200
    return ExportSource(track: track, file: URL(filePath: "/source/\(title).mp3"),
                        fingerprint: SourceFingerprint(size: size, modified: 1_000))
}

/// La mémoire d'un appareil où `sources` ont été exportés tels quels.
private func memory(after sources: [ExportSource], format: ExportFormat = .original) -> DeviceMemory {
    let plan = SyncPlan(memory: DeviceMemory(name: "Test", format: format), sources: sources, playlists: [])
    var memory = DeviceMemory(name: "Test", format: format)
    memory.exported = (plan.copies + plan.conversions).map {
        ExportedTrack(trackID: $0.source.track.id, path: $0.path, source: $0.source.fingerprint, format: $0.format)
    }
    return memory
}

@Suite("Export vers les appareils : plan")
struct SyncPlanTests {

    @Test("Un fichier déjà sur la carte, qui ne vient pas de Sillon, garde son nom : le nouveau morceau en prend un autre")
    func fichierDejaSurLaCarte() {
        let a = source("Titre A", number: 3)
        let free = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [a], playlists: []).copies[0].path
        let plan = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [a], playlists: [], foreignPaths: [free.lowercased()])
        #expect(plan.copies.count == 1)
        #expect(plan.copies[0].path.lowercased() != free.lowercased())
        #expect(plan.removals.isEmpty)
    }

    @Test("Un appareil neuf : tout est à copier, rangé par artiste et album")
    func ajout() {
        let a = source("Titre A", number: 3)
        let b = source("Titre B", artist: nil, album: nil, number: nil)
        let plan = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [a, b], playlists: [])
        #expect(plan.copies.map(\.path) == ["Music/Artiste/Album/03 Titre A.mp3", "Music/Artiste inconnu/Album inconnu/Titre B.mp3"])
        #expect(plan.conversions.isEmpty && plan.removals.isEmpty && plan.unchanged.isEmpty)
    }

    @Test("L'artiste d'album passe avant l'artiste")
    func artisteDAlbum() {
        var s = source("Titre")
        s.track.albumArtist = "Divers"
        let plan = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [s], playlists: [])
        #expect(plan.copies.first?.path == "Music/Divers/Album/01 Titre.mp3")
    }

    @Test("Deux morceaux au même nom ne s'écrasent pas")
    func doublons() {
        let plan = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [source("Titre"), source("TITRE")], playlists: [])
        #expect(plan.copies.map(\.path) == ["Music/Artiste/Album/01 Titre.mp3", "Music/Artiste/Album/01 TITRE (2).mp3"])
    }

    @Test("Un morceau retiré de la liste est à supprimer, un morceau inchangé n'est pas touché")
    func retraitEtInchange() {
        let a = source("A"), b = source("B")
        let known = memory(after: [a, b])
        let plan = SyncPlan(memory: known, sources: [a], playlists: [])
        #expect(plan.removals.map(\.trackID) == [b.track.id])
        #expect(plan.unchanged.map(\.trackID) == [a.track.id])
        #expect(plan.copies.isEmpty && plan.conversions.isEmpty)
    }

    @Test("Un fichier source modifié est refait, au même endroit")
    func sourceModifiee() {
        let a = source("A")
        let known = memory(after: [a])
        var changed = a
        changed.fingerprint.size += 1
        let plan = SyncPlan(memory: known, sources: [changed], playlists: [])
        #expect(plan.copies.map(\.path) == known.exported.map(\.path))
        #expect(plan.unchanged.isEmpty)
    }

    @Test("Un fichier disparu de l'appareil est refait")
    func fichierDisparu() {
        let a = source("A")
        let plan = SyncPlan(memory: memory(after: [a]), sources: [a], playlists: []) { _ in false }
        #expect(plan.copies.count == 1)
    }

    @Test("Un autre format demandé refait le morceau, et l'ancien fichier sera remplacé")
    func formatChange() {
        let a = source("A")
        var known = memory(after: [a])
        known.format = .mp3(kbps: 192)
        let plan = SyncPlan(memory: known, sources: [a], playlists: [])
        #expect(plan.conversions.count == 1 && plan.copies.isEmpty && plan.unchanged.isEmpty)
        #expect(plan.conversions[0].format == .mp3(kbps: 192))
        // Même extension (.mp3) : le fichier est réécrit sur place, sans suppression à part.
        #expect(plan.conversions[0].replaces == nil)

        known.format = .aac(kbps: 256)
        let aac = SyncPlan(memory: known, sources: [a], playlists: [])
        #expect(aac.conversions[0].path.hasSuffix(".m4a"))
        #expect(aac.conversions[0].replaces?.path == known.exported[0].path)
    }

    @Test("Un MP3 déjà léger est copié tel quel plutôt que réencodé")
    func pasDeReencodage() {
        var light = source("Léger")
        light.bitRate = 192
        var heavy = source("Lourd")
        heavy.bitRate = 320
        let device = DeviceMemory(name: "M0", format: .mp3(kbps: 256))
        let plan = SyncPlan(memory: device, sources: [light, heavy], playlists: [])
        #expect(plan.copies.map(\.source.track.title) == ["Léger"])
        #expect(plan.conversions.map(\.source.track.title) == ["Lourd"])
        // Une fois copié, il est reconnu comme à jour.
        var known = device
        known.exported = [ExportedTrack(trackID: light.track.id, path: plan.copies[0].path, source: light.fingerprint, format: .original)]
        #expect(SyncPlan(memory: known, sources: [light], playlists: []).unchanged.count == 1)
    }

    @Test("Un nouveau morceau ne prend pas le nom d'un fichier qui va être remplacé")
    func nomReserve() {
        let a = source("A")
        var known = memory(after: [a])
        known.format = .aac(kbps: 128)
        let other = source("A")
        let plan = SyncPlan(memory: known, sources: [a, other], playlists: [])
        #expect(Set(plan.conversions.map(\.path)).count == 2)
        #expect(!plan.conversions.map(\.path).contains(known.exported[0].path))
    }

    @Test("Les playlists : « Dossier - Playlist », sans doublon, morceaux dans l'ordre")
    func playlists() {
        let a = source("A"), b = source("B")
        let plan = SyncPlan(memory: DeviceMemory(name: "M0"), sources: [a, b], playlists: [
            ExportPlaylist(name: "Soirée", folders: ["Sets"], trackIDs: [b.track.id, a.track.id, b.track.id]),
            ExportPlaylist(name: "Sets/Soirée", trackIDs: []),
            ExportPlaylist(name: "sets - soirée", trackIDs: []),
        ])
        #expect(plan.playlists.map(\.fileName) == ["Sets - Soirée.m3u8", "SetsSoirée.m3u8", "sets - soirée (2).m3u8"])
        #expect(plan.playlists[0].tracks.map(\.title) == ["B", "A", "B"])
    }

    @Test("Une playlist qui n'existe plus est à retirer, mais pas les autres fichiers")
    func playlistObsolete() {
        var known = DeviceMemory(name: "M0")
        known.playlistFiles = ["Vieille.m3u8", "Gardée.m3u8"]
        let plan = SyncPlan(memory: known, sources: [], playlists: [ExportPlaylist(name: "Gardée", trackIDs: [])])
        #expect(plan.obsoletePlaylistFiles == ["Vieille.m3u8"])
    }

    @Test("ExportPlaylist retrouve les dossiers de la playlist dans le catalogue")
    func dossiersDuCatalogue() {
        let root = Playlist(name: "Sets", kind: .folder)
        let sub = Playlist(name: "Été", parentID: root.id, kind: .folder)
        let list = Playlist(name: "Plage", parentID: sub.id, kind: .list(trackIDs: []))
        let export = ExportPlaylist(list, in: Library(playlists: [root, sub, list]))
        #expect(export.folders == ["Sets", "Été"])
        #expect(DeviceNaming.playlistName(export) == "Sets - Été - Plage")
    }
}

@Suite("Export vers les appareils : noms et playlists")
struct DeviceNamingTests {

    @Test("Les noms de fichiers sont sûrs pour FAT32 et exFAT")
    func nomsSurs() {
        #expect(DeviceNaming.safe("AC/DC: \"Back\" <In> Black?*|\\") == "ACDC Back In Black")
        #expect(DeviceNaming.safe("Titre\u{0007}\ntabulé\t") == "Titretabulé")
        #expect(DeviceNaming.safe("Fin avec points... ") == "Fin avec points")
        #expect(DeviceNaming.safe("  ...  ") == "")
        // NFC : « é » décomposé devient un seul caractère.
        #expect(DeviceNaming.safe("Ete\u{0301}").unicodeScalars.count == 3)
        #expect(DeviceNaming.safe(String(repeating: "x", count: 300)).count == 100)
    }

    @Test("Un chemin reste dans la limite de 100 caractères par composant, même avec « (2) »")
    func composantsCourts() {
        var taken = Set<String>()
        let long = source(String(repeating: "t", count: 300), artist: String(repeating: "a", count: 300)).track
        let first = DeviceNaming.path(for: long, fileExtension: "mp3", taken: &taken)
        let second = DeviceNaming.path(for: long, fileExtension: "mp3", taken: &taken)
        for path in [first, second] {
            #expect(path.split(separator: "/").allSatisfy { $0.count <= 100 })
        }
        #expect(first != second)
        #expect(second.hasSuffix(" (2).mp3"))
    }

    @Test("Un fichier .m3u8 : UTF-8, CRLF, chemins relatifs avec des /")
    func contenuM3U8() throws {
        var a = Track(title: "Été indien"), b = Track(title: "Sans durée")
        a.artist = "Joe Dassin"
        a.duration = 199.6
        b.duration = nil
        let text = DeviceNaming.m3u(entries: [(a, "Music/Joe Dassin/Album/01 Été indien.mp3"), (b, "Music/Artiste inconnu/Album inconnu/Sans durée.mp3")])
        #expect(text == "#EXTM3U\r\n#EXTINF:200,Joe Dassin - Été indien\r\nMusic/Joe Dassin/Album/01 Été indien.mp3\r\n"
                + "#EXTINF:-1,Sans durée\r\nMusic/Artiste inconnu/Album inconnu/Sans durée.mp3\r\n")
        #expect(!text.contains("../"))
        #expect(String(data: Data(text.utf8), encoding: .utf8) == text)
    }
}

/// Un dossier qui joue l'appareil, et des morceaux réels (les fichiers de `Fixtures`) copiés dans un autre dossier.
@Suite("Export vers les appareils : sur le disque")
struct DeviceExportRunTests {
    let device = try! Sandbox()
    let library = try! Sandbox()

    static func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    /// Copie une fixture dans le dossier « bibliothèque » et en fait un morceau.
    func importTrack(_ name: String, title: String? = nil, number: Int? = nil) async throws -> ExportSource {
        let file = library.root.appending(path: name)
        try FileManager.default.copyItem(at: Self.fixture(name), to: file)
        var track = try await TagReader.read(file)
        if let title { track.title = title }
        if let number { track.trackNumber = number }
        return try ExportSource(track: track, file: file)
    }

    func sync(_ memory: DeviceMemory, _ sources: [ExportSource], _ playlists: [ExportPlaylist] = []) async throws -> (memory: DeviceMemory, report: ExportReport) {
        let plan = DeviceExporter.plan(memory: memory, sources: sources, playlists: playlists, on: device.root)
        return try await DeviceExporter.run(plan, on: device.root, memory: memory)
    }

    @Test("Une synchronisation copie les fichiers, écrit la playlist et la mémoire, qui se relit ensuite")
    func synchronisation() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Premier", number: 1)
        let b = try await importTrack("aac.m4a", title: "Second", number: 2)
        let playlist = ExportPlaylist(name: "Soirée", folders: ["Sets"], trackIDs: [b.track.id, a.track.id])
        var start = DeviceMemory(name: "Mon M0")
        start.writesM3UCopies = true

        let (memory, report) = try await sync(start, [a, b], [playlist])
        #expect(report.copied == 2 && report.converted == 0 && report.failures.isEmpty)
        #expect(device.exists("Music/Divers/Façade/01 Premier.mp3"))
        #expect(device.exists("Music/Divers/Façade/02 Second.m4a"))
        // Le fichier source n'a pas bougé.
        #expect(try SourceFingerprint(file: a.file) == a.fingerprint)

        let expected = "#EXTM3U\r\n#EXTINF:0,Les Tests - Second\r\nMusic/Divers/Façade/02 Second.m4a\r\n"
            + "#EXTINF:1,Les Tests - Premier\r\nMusic/Divers/Façade/01 Premier.mp3\r\n"
        let m3u8 = try String(contentsOf: device.root.appending(path: "Sets - Soirée.m3u8"), encoding: .utf8)
        #expect(m3u8 == expected, "\(m3u8.debugDescription)")
        #expect(try String(contentsOf: device.root.appending(path: "Sets - Soirée.m3u"), encoding: .utf8) == expected)

        // Rebranché : la mémoire écrite sur l'appareil est celle qu'on a obtenue.
        let reloaded = try #require(try DeviceMemory.load(from: device.root))
        #expect(reloaded == memory)
        #expect(reloaded.id == start.id && reloaded.name == "Mon M0")
        #expect(Set(reloaded.exported.map(\.trackID)) == [a.track.id, b.track.id])
        #expect(Set(reloaded.playlistFiles) == ["Sets - Soirée.m3u8", "Sets - Soirée.m3u", "_explaylist_data/Sets - Soirée.m3u"])
        #expect(reloaded.writtenPlaylists == [WrittenPlaylist(playlistID: playlist.id, name: "Soirée",
                                                              files: ["Sets - Soirée.m3u8", "_explaylist_data/Sets - Soirée.m3u", "Sets - Soirée.m3u"],
                                                              trackIDs: [b.track.id, a.track.id])])
        // La copie pour les Shanling : chemins absolus sur la carte, avec des \.
        let shanling = try String(contentsOf: device.root.appending(path: "_explaylist_data/Sets - Soirée.m3u"), encoding: .utf8)
        #expect(shanling == expected.replacingOccurrences(of: "\r\nMusic/Divers/Façade/", with: "\r\nA:\\Music\\Divers\\Façade\\"),
                "\(shanling.debugDescription)")
        #expect(try DeviceMemory.load(from: library.root) == nil)
    }

    @Test("Les playlists que la carte porte déjà ne sont jamais écrasées, ni retirées, même au nom d'une playlist de Sillon")
    func playlistsDejaSurLaCarte() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Premier", number: 1)
        // Faites par un autre logiciel : à la racine, sous l'autre extension, et dans le dossier des Shanling.
        let theirs = ["Set.m3u8": "#EXTM3U\r\nMusic/Original.mp3\r\n", "Soirée.M3U": "ailleurs", "_explaylist_data/Nuit.m3u": "shanling"]
        for (name, text) in theirs { try device.write(text, to: name) }
        func untouched() throws -> Bool {
            try theirs.allSatisfy { try Data(contentsOf: device.root.appending(path: $0.key)) == Data($0.value.utf8) }
        }
        let playlists = ["Set", "Soirée", "Nuit", "Libre"].map { ExportPlaylist(name: $0, trackIDs: [a.track.id]) }
        var start = DeviceMemory(name: "M0")
        start.writesM3UCopies = true

        let (memory, report) = try await sync(start, [a], playlists)
        #expect(report.failures.isEmpty)
        #expect(try untouched())
        // Celles de Sillon ont pris un nom libre ; un nom sans rival garde le sien.
        #expect(Set(memory.playlistFiles.filter { $0.hasSuffix(".m3u8") }) == ["Set (2).m3u8", "Soirée (2).m3u8", "Nuit (2).m3u8", "Libre.m3u8"])
        #expect(device.exists("Set (2).m3u8") && device.exists("_explaylist_data/Set (2).m3u") && device.exists("Libre.m3u"))

        // Une deuxième synchronisation garde les mêmes noms, et retirer les playlists de Sillon ne touche pas aux autres.
        let (again, _) = try await sync(memory, [a], playlists)
        #expect(Set(again.playlistFiles) == Set(memory.playlistFiles))
        #expect(try untouched())
        let (emptied, _) = try await sync(again, [a], [])
        #expect(emptied.playlistFiles.isEmpty)
        #expect(!device.exists("Set (2).m3u8") && !device.exists("Libre.m3u8"))
        #expect(try untouched())
    }

    @Test("Une deuxième synchronisation ne refait rien")
    func deuxiemeSynchronisation() async throws {
        let a = try await importTrack("id3v23.mp3")
        let (memory, _) = try await sync(DeviceMemory(name: "M0"), [a])
        let reloaded = try #require(try DeviceMemory.load(from: device.root))

        let plan = DeviceExporter.plan(memory: reloaded, sources: [a], playlists: [], on: device.root)
        #expect(plan.jobCount == 0 && plan.removals.isEmpty && plan.unchanged.count == 1)
        let (_, report) = try await DeviceExporter.run(plan, on: device.root, memory: memory)
        #expect(report.copied == 0 && report.converted == 0 && report.removed == 0 && report.unchanged == 1)
    }

    @Test("Retirer un morceau supprime son fichier exporté, mais aucun autre fichier de l'appareil")
    func retrait() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Garde")
        let b = try await importTrack("aac.m4a", title: "Part")
        try device.write("à moi", to: "Music/Divers/Façade/perso.txt")
        try device.write("à moi aussi", to: "Photos/vacances.txt")
        var start = DeviceMemory(name: "M0")
        start.playlistFiles = []
        let (first, _) = try await sync(start, [a, b], [ExportPlaylist(name: "L", trackIDs: [a.track.id, b.track.id])])
        try device.write("pas de Sillon", to: "Autre.m3u8")

        let (second, report) = try await sync(first, [a], [])
        #expect(report.removed == 1)
        #expect(second.exported.map(\.trackID) == [a.track.id])
        #expect(!device.exists(first.exported.first { $0.trackID == b.track.id }!.path))
        #expect(device.exists(first.exported.first { $0.trackID == a.track.id }!.path))
        #expect(device.exists("Music/Divers/Façade/perso.txt"))
        #expect(device.exists("Photos/vacances.txt"))
        #expect(device.exists("Autre.m3u8"))
        // La playlist de Sillon, qui n'est plus demandée, est retirée ; celle d'un autre logiciel reste.
        #expect(!device.exists("L.m3u8"))
    }

    @Test("Un fichier source qui change est recopié")
    func sourceChangee() async throws {
        var a = try await importTrack("id3v23.mp3")
        let (first, _) = try await sync(DeviceMemory(name: "M0"), [a])
        try Data("autre contenu".utf8).write(to: a.file)
        a = try ExportSource(track: a.track, file: a.file)
        let (_, report) = try await sync(first, [a])
        #expect(report.copied == 1, "\(report) \(first.exported) \(a.fingerprint)")
        #expect(try Data(contentsOf: device.root.appending(path: first.exported[0].path)) == Data("autre contenu".utf8))
    }

    @Test("Un morceau illisible est signalé avec son titre et n'empêche pas les autres")
    func echec() async throws {
        let good = try await importTrack("id3v23.mp3", title: "Bon")
        // Un faux MP3 (du texte) : TagReader le refuse, mais un morceau du catalogue peut pointer vers un fichier abîmé.
        let fake = library.root.appending(path: "faux.mp3")
        try FileManager.default.copyItem(at: Self.fixture("faux.mp3"), to: fake)
        let bad = try ExportSource(track: Track(title: "Faux"), file: fake)
        var memory = DeviceMemory(name: "M0")
        memory.format = .mp3(kbps: 128)
        let (result, report) = try await sync(memory, [bad, good])
        #expect(report.converted == 1)
        #expect(report.failures.map(\.title) == ["Faux"])
        #expect(!report.failures[0].reason.isEmpty)
        #expect(result.exported.map(\.trackID) == [good.track.id])
        // Pas de fichier temporaire oublié.
        let leftovers = FileManager.default.enumerator(atPath: device.root.path)?.allObjects.compactMap { $0 as? String }
            .filter { $0.contains(".sillon-tmp") } ?? []
        #expect(leftovers.isEmpty)
    }

    @Test("L'annulation arrête l'export et garde une mémoire exacte")
    func annulation() async throws {
        let a = try await importTrack("id3v23.mp3")
        let plan = DeviceExporter.plan(memory: DeviceMemory(name: "M0"), sources: [a], playlists: [], on: device.root)
        let root = device.root
        let task = Task { () -> ExportReport in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DeviceExporter.run(plan, on: root, memory: DeviceMemory(name: "M0")).report
        }
        let report = try await task.value
        #expect(report.cancelled && report.copied == 0)
        #expect(try #require(try DeviceMemory.load(from: device.root)).exported.isEmpty)
    }

    @Test("La progression compte les fichiers faits et les octets écrits")
    func progression() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Un")
        let b = try await importTrack("aac.m4a", title: "Deux")
        let plan = DeviceExporter.plan(memory: DeviceMemory(name: "M0"), sources: [a, b], playlists: [], on: device.root)
        let steps = Steps(), bytes = Steps()
        _ = try await DeviceExporter.run(plan, on: device.root, memory: DeviceMemory(name: "M0")) { done, total, written in
            steps.add(done, total)
            bytes.add(Int(written), 0)
        }
        #expect(steps.values == [[0, 2], [1, 2], [2, 2]])
        // Les copies se font dans l'ordre : les octets écrits s'ajoutent fichier après fichier.
        let sizes = try [a, b].map { source in
            try #require(FileManager.default.attributesOfItem(atPath: source.file.path)[.size] as? NSNumber).intValue
        }
        #expect(bytes.values.map(\.[0]) == [0, sizes[0], sizes[0] + sizes[1]])
    }

    // MARK: Conversion

    /// La durée et les tags lus dans un fichier exporté.
    func inspect(_ path: String) async throws -> (seconds: Double, track: Track) {
        let url = device.root.appending(path: path)
        let audio = try AVAudioFile(forReading: url)
        return (Double(audio.length) / audio.fileFormat.sampleRate, try await TagReader.read(url))
    }

    @Test("Conversion en MP3 : lisible, bonne durée, tags et pochette conservés", arguments: [128, 320])
    func conversionMP3(kbps: Int) async throws {
        var a = try await importTrack("pochette.mp3")
        // Ce petit MP3 serait copié tel quel (son débit est faible) : un débit inconnu force la conversion.
        a.bitRate = nil
        let original = try await TagReader.read(a.file)
        var start = DeviceMemory(name: "M0")
        start.format = .mp3(kbps: kbps)
        let (memory, report) = try await sync(start, [a])
        #expect(report.converted == 1 && report.failures.isEmpty)

        let path = memory.exported[0].path
        #expect(path.hasSuffix(".mp3"))
        let (seconds, tags) = try await inspect(path)
        #expect(abs(seconds - (original.duration ?? 0)) <= 0.1)
        #expect(tags.title == original.title && tags.artist == original.artist && tags.album == original.album)
        #expect(tags.trackNumber == original.trackNumber)
        #expect(await ArtworkReader.thumbnail(of: device.root.appending(path: path), maxPixelSize: 100) != nil)
        // Débit constant au débit voulu (l'étiquette Info comprise).
        let size = try FileManager.default.attributesOfItem(atPath: device.root.appending(path: path).path)[.size] as! Int
        #expect(abs(Double(size) * 8 / 1000 / seconds - Double(kbps)) < Double(kbps) * 0.35)
        // Le fichier source n'a pas été touché.
        #expect(try SourceFingerprint(file: a.file) == a.fingerprint)
    }

    @Test("Conversion en AAC depuis un WAV : lisible, bonne durée, tags conservés")
    func conversionAAC() async throws {
        let a = try await importTrack("id3.wav")
        let original = try await TagReader.read(a.file)
        var start = DeviceMemory(name: "M0")
        start.format = .aac(kbps: 256)
        let (memory, report) = try await sync(start, [a])
        #expect(report.converted == 1 && report.failures.isEmpty)

        let path = memory.exported[0].path
        #expect(path.hasSuffix(".m4a"))
        let (seconds, tags) = try await inspect(path)
        #expect(abs(seconds - (original.duration ?? 0)) <= 0.1)
        #expect(tags.title == original.title && tags.artist == original.artist && tags.album == original.album)
        #expect(tags.genre == original.genre && tags.year == original.year)
    }

    @Test("Conversion en AAC : la pochette est conservée")
    func pochetteAAC() async throws {
        let a = try await importTrack("pochette.mp3")
        var start = DeviceMemory(name: "M0")
        start.format = .aac(kbps: 128)
        let (memory, report) = try await sync(start, [a])
        #expect(report.converted == 1 && report.failures.isEmpty)
        #expect(await ArtworkReader.thumbnail(of: device.root.appending(path: memory.exported[0].path), maxPixelSize: 100) != nil)
    }

    @Test("Conversion d'un FLAC et d'un AAC en MP3")
    func autresSources() async throws {
        let flac = try await importTrack("tags.flac", title: "Flac")
        let aac = try await importTrack("aac.m4a", title: "Aac")
        var start = DeviceMemory(name: "M0")
        start.format = .mp3(kbps: 192)
        let (memory, report) = try await sync(start, [flac, aac])
        #expect(report.converted == 2 && report.failures.isEmpty)
        for entry in memory.exported {
            let (seconds, _) = try await inspect(entry.path)
            #expect(abs(seconds - 0.5) <= 0.1)
        }
    }

    @Test("Changer de format après coup remplace l'ancien fichier")
    func changementDeFormat() async throws {
        let a = try await importTrack("id3v23.mp3")
        let (first, _) = try await sync(DeviceMemory(name: "M0"), [a])
        var changed = first
        changed.format = .aac(kbps: 128)
        let (second, report) = try await sync(changed, [a])
        #expect(report.converted == 1 && report.removed == 0)
        #expect(second.exported.count == 1 && second.exported[0].path.hasSuffix(".m4a"))
        #expect(!device.exists(first.exported[0].path))
        #expect(device.exists(second.exported[0].path))
    }
}

/// Recueille la progression envoyée depuis la tâche d'export.
private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[Int]] = []
    var values: [[Int]] { lock.withLock { stored } }
    func add(_ done: Int, _ total: Int) { lock.withLock { stored.append([done, total]) } }
}

@Suite("Baladeur : ce qui a changé sur l'appareil")
struct DeviceChangesTests {
    let device = try! Sandbox()
    let library = try! Sandbox()

    @Test("Les chemins de playlists se comparent quelle que soit leur écriture")
    func cheminsNormalises() {
        #expect(DeviceNaming.normalized("A:\\Music\\Été\\01 X.mp3") == "music/été/01 x.mp3")
        #expect(DeviceNaming.normalized("/Music/Été/01 X.mp3") == "music/été/01 x.mp3")
        #expect(DeviceNaming.normalized("../Music/Été/01 X.mp3", folder: "_explaylist_data") == "music/été/01 x.mp3")
        #expect(DeviceNaming.normalized("01 X.mp3", folder: "Music/Été") == "music/été/01 x.mp3")
        // Un « é » décomposé (NFD) est le même que le « é » composé.
        #expect(DeviceNaming.normalized("Music/E\u{301}te\u{301}/X.mp3") == "music/été/x.mp3")
        #expect(DeviceNaming.m3uPaths(Data("\u{FEFF}#EXTM3U\r\n#EXTINF:1,A\r\nMusic/A.mp3\r\n\r\nMusic/B.mp3".utf8)) == ["Music/A.mp3", "Music/B.mp3"])
    }

    @Test("Ramener une playlist garde à leur place les morceaux qui n'ont jamais été sur l'appareil")
    func fusion() {
        let a = UUID(), b = UUID(), c = UUID(), absent = UUID(), retire = UUID()
        // Bibliothèque : a, absent, b, c, retire ; sur l'appareil, réordonnée et sans « retire » : c, b, a.
        let merged = DeviceChanges.merged(device: [c, b, a], library: [a, absent, b, c, retire],
                                          onDevice: [a, b, c, retire])
        #expect(merged == [c, absent, b, a])
        #expect(DeviceChanges.merged(device: [], library: [absent], onDevice: []) == [absent])
    }

    @Test("Une mémoire écrite par une ancienne version se relit, sans les nouveaux réglages")
    func ancienneMemoire() throws {
        let json = """
            {"id":"\(UUID().uuidString)","name":"M0","format":{"original":{}},"syncedPlaylistIDs":[],
             "writesM3UCopies":true,"exported":[],"playlistFiles":["A.m3u8"]}
            """
        let memory = try JSONDecoder().decode(DeviceMemory.self, from: Data(json.utf8))
        #expect(memory.name == "M0" && memory.writesM3UCopies && memory.playlistFiles == ["A.m3u8"])
        #expect(!memory.syncsWholeLibrary && memory.writtenPlaylists.isEmpty && memory.ignoredPaths.isEmpty && !memory.libraryIsMaster)
    }

    func importTrack(_ name: String, title: String, number: Int) async throws -> ExportSource {
        let file = library.root.appending(path: name)
        try FileManager.default.copyItem(at: DeviceExportRunTests.fixture(name), to: file)
        var track = try await TagReader.read(file)
        track.title = title
        track.trackNumber = number
        return try ExportSource(track: track, file: file)
    }

    @Test("Rien n'a bougé sur l'appareil : rien à ramener")
    func rienAChanger() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Premier", number: 1)
        let playlist = ExportPlaylist(name: "Soirée", trackIDs: [a.track.id])
        let plan = DeviceExporter.plan(memory: DeviceMemory(name: "M0"), sources: [a], playlists: [playlist], on: device.root)
        let (memory, _) = try await DeviceExporter.run(plan, on: device.root, memory: DeviceMemory(name: "M0"))
        #expect(DeviceChanges.scan(root: device.root, memory: memory).isEmpty)
    }

    @Test("Une playlist modifiée sur l'appareil, une playlist créée dessus et de la musique ajoutée sont trouvées")
    func changementsTrouves() async throws {
        let a = try await importTrack("id3v23.mp3", title: "Premier", number: 1)
        let b = try await importTrack("aac.m4a", title: "Second", number: 2)
        let playlist = ExportPlaylist(name: "Soirée", trackIDs: [a.track.id, b.track.id])
        let plan = DeviceExporter.plan(memory: DeviceMemory(name: "M0"), sources: [a, b], playlists: [playlist], on: device.root)
        var (memory, _) = try await DeviceExporter.run(plan, on: device.root, memory: DeviceMemory(name: "M0"))

        // Sur le baladeur : la playlist réordonnée et exportée, un morceau ajouté à la main, une playlist neuve.
        try device.write("#EXTM3U\r\nA:\\Music\\Divers\\Façade\\02 Second.m4a\r\nA:\\Music\\Divers\\Façade\\01 Premier.mp3\r\nA:\\Perso\\Démo.mp3\r\n",
                         to: "_explaylist_data/Soirée.m3u")
        try device.write("son", to: "Perso/Démo.mp3")
        try device.write("son", to: "PIONEER/rekordbox/x.mp3")
        try device.write("son", to: "Contents/Artiste/y.mp3")
        try device.write("Music/Divers/Façade/02 Second.m4a\n", to: "Course.m3u")

        var changes = DeviceChanges.scan(root: device.root, memory: memory)
        #expect(changes.playlists.count == 2)
        let modified = try #require(changes.playlists.first { $0.playlistID == playlist.id })
        #expect(modified.file == "_explaylist_data/Soirée.m3u")
        #expect(modified.trackIDs == [b.track.id, a.track.id] && modified.otherEntries == 1)
        let created = try #require(changes.playlists.first { $0.playlistID == nil })
        #expect(created.name == "Course" && created.trackIDs == [b.track.id])
        // Les dossiers de rekordbox ne sont pas fouillés.
        #expect(changes.newFiles == ["Perso/Démo.mp3"])

        // Ce que l'on a choisi de ne pas ramener n'est plus proposé.
        #expect(Set(changes.foreignPaths) == ["course.m3u", "perso/démo.mp3"])
        memory.ignoredPaths = changes.foreignPaths
        changes = DeviceChanges.scan(root: device.root, memory: memory)
        #expect(changes.newFiles.isEmpty && changes.playlists.map(\.playlistID) == [playlist.id])
    }
}
