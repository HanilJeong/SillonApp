import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Une bibliothèque vide sur un disque de test, et un dossier « Arrivées » d'où viennent les fichiers.
@Suite("Ajout de musique")
struct ImportTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Disque/Sillon"))
    }

    /// Écrit une seconde de son : sans perte (`.wav`) ou compressé en AAC (`.m4a`).
    @discardableResult
    func writeSound(_ path: String, seconds: Double = 1) throws -> URL {
        let url = sandbox.root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        var settings = format.settings
        if url.pathExtension == "m4a" {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 64_000]
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 44_100))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            let sample = 0.5 * Float(sin(2 * Double.pi * 440 * Double(frame) / 44_100))
            buffer.floatChannelData![0][frame] = sample
            buffer.floatChannelData![1][frame] = sample
        }
        try file.write(from: buffer)
        return url
    }

    func add(_ sources: URL...) async throws -> MusicImporter.Report {
        try await MusicImporter.add(MusicImporter.audioFiles(in: sources), into: library, location: location, catalog: catalog)
    }

    /// « titre → chemin du fichier » pour tout le catalogue.
    func paths() throws -> [String: String] {
        let tracks = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery()))
        return Dictionary(uniqueKeysWithValues: tracks.values.map { ($0.track.title, $0.file?.path ?? "-") })
    }

    @Test func ajouteUnDossierEntierEtLaisseLesOriginaux() async throws {
        try writeSound("Arrivées/Album/Un.wav")
        try writeSound("Arrivées/Album/Deux.m4a")
        try sandbox.write("pochette", to: "Arrivées/Album/cover.jpg")

        let report = try await add(sandbox.root.appending(path: "Arrivées"))
        #expect(report.added == 2)
        #expect(report.handled.count == 2)
        #expect(try paths() == ["Un": "Musique/Artiste inconnu/Album inconnu/Un.wav",
                                "Deux": "Musique/Artiste inconnu/Album inconnu/Deux.m4a"])
        #expect(sandbox.exists("Disque/Sillon/Musique/Artiste inconnu/Album inconnu/Un.wav"))
        #expect(sandbox.exists("Arrivées/Album/Un.wav"))
        // Un morceau ajouté a une date d'ajout : il apparaît en tête des ajouts récents.
        #expect(try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery())).values.allSatisfy { $0.track.dateAdded != nil })
    }

    @Test("Un morceau dont le fichier a disparu du disque retrouve un fichier quand le même arrive, sans rien perdre")
    func fichierDisparuRetrouve() async throws {
        let file = try writeSound("Arrivées/Un.wav")
        _ = try await add(file)
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let before = try #require(try catalog.tracks(rows: [row])[row])
        // Le fichier de la bibliothèque disparaît (effacé à la main, disque abîmé…).
        try FileManager.default.removeItem(at: library.appending(path: try #require(before.file?.path)))

        let report = try await add(file)
        #expect(report.added == 0)
        #expect(report.restored == ["Un"])
        #expect(report.upgraded.isEmpty)
        #expect(report.handled == [file])
        // Le même morceau (même identifiant, donc mêmes playlists, notes et compteurs), de nouveau relié à un vrai fichier.
        let after = try #require(try catalog.tracks(rows: [row])[row])
        #expect(after.track.id == before.track.id)
        #expect(try catalog.trackCount() == 1)
        #expect(FileManager.default.fileExists(atPath: library.appending(path: try #require(after.file?.path)).path))
    }

    @Test("Un doublon dont l'ancien fichier ne se lit plus : le fichier qui arrive n'est pas « traité », il reste où il est")
    func ancienFichierIllisible() async throws {
        let file = try writeSound("Arrivées/Un.wav")
        _ = try await add(file)
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let stored = library.appending(path: try #require(try catalog.tracks(rows: [row])[row]?.file?.path))
        try Data("abîmé".utf8).write(to: stored)

        let report = try await add(file)
        #expect(report.handled.isEmpty)
        #expect(report.uncertain == [file])
        #expect(report.restored.isEmpty && report.upgraded.isEmpty)
    }

    @Test func leMemeMorceauNEstPasAjouteDeuxFois() async throws {
        let file = try writeSound("Arrivées/Un.wav")
        _ = try await add(file)
        let again = try await add(file)
        #expect(again.added == 0)
        #expect(again.alreadyThere == 1)
        #expect(again.handled == [file])
        #expect(try catalog.trackCount() == 1)
    }

    @Test func uneMeilleureVersionPrendLaPlaceDansLesPlaylists() async throws {
        _ = try await add(try writeSound("Arrivées/Un.m4a"))
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let created = try catalog.createPlaylist(named: "Set", in: nil, isFolder: false)
        try catalog.setEntries([row, row], of: created.id)

        let report = try await add(try writeSound("Mieux/Un.wav"))
        #expect(report.added == 0)
        #expect(report.upgraded == ["Un"])
        // Le morceau est resté le même : la playlist n'a pas bougé, seul son fichier a changé.
        #expect(try catalog.trackCount() == 1)
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .playlist(created.id))) == [row, row])
        #expect(try paths() == ["Un": "Musique/Artiste inconnu/Album inconnu/Un.wav"])
        // L'ancien fichier n'est pas supprimé : il attend dans l'archive.
        #expect(!sandbox.exists("Disque/Sillon/Musique/Artiste inconnu/Album inconnu/Un.m4a"))
        #expect(sandbox.exists("Disque/Sillon/Archive/Artiste inconnu/Album inconnu/Un.m4a"))
    }

    @Test func unMorceauAvecDesCuesNEstJamaisRemplaceDOffice() async throws {
        _ = try await add(try writeSound("Arrivées/Un.m4a"))
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let marks = SourceCues(cues: [SourceCue(type: 0, slot: 0, start: 1)])
        try catalog.storeSourceCues(attaching: [(row, SourceCueEntry(source: "rekordbox", location: nil, title: nil, artist: nil,
                                                                     duration: nil, trackID: nil, marks: marks))],
                                    settingAside: [], backups: nil)
        let better = try writeSound("Mieux/Un.wav")
        let before = try paths()

        let report = try await add(better)
        #expect(report.upgraded.isEmpty && report.withCues == [better] && report.handled.isEmpty && report.rows.isEmpty)
        #expect(try paths() == before)
        #expect(try catalog.cues(row: row).cues.count == 1)
    }

    @Test func uneMoinsBonneVersionEstLaisseeDeCote() async throws {
        _ = try await add(try writeSound("Arrivées/Un.wav"))
        let report = try await add(try writeSound("Moins bien/Un.m4a"))
        #expect(report.alreadyThere == 1)
        #expect(report.upgraded.isEmpty)
        #expect(try paths() == ["Un": "Musique/Artiste inconnu/Album inconnu/Un.wav"])
        #expect(!sandbox.exists("Disque/Sillon/Archive/Artiste inconnu/Album inconnu/Un.wav"))
    }

    @Test func unMorceauSansFichierRecoitLeSien() async throws {
        var lost = Track(title: "un")
        lost.duration = 1
        try catalog.replaceContents(with: Library(tracks: [lost], playlists: []))
        let report = try await add(try writeSound("Arrivées/Un.wav"))
        #expect(report.upgraded == ["Un"])
        #expect(try paths() == ["un": "Musique/Artiste inconnu/Album inconnu/Un.wav"])
    }

    @Test func deuxFichiersDeMemeNomNeSEcrasentPas() async throws {
        _ = try await add(try writeSound("Arrivées/Un.wav", seconds: 1))
        // Même nom de fichier, mais un autre morceau : sa durée n'est pas la même.
        let report = try await add(try writeSound("Autre/Un.wav", seconds: 5))
        #expect(report.added == 1)
        #expect(Set(try catalog.usedPaths(in: location.id)) == ["Musique/Artiste inconnu/Album inconnu/Un.wav",
                                                                "Musique/Artiste inconnu/Album inconnu/Un 2.wav"])
    }

    @Test func ceQuiNEstPasDuSonEstSignale() async throws {
        try sandbox.write("pas du son", to: "Arrivées/Faux.mp3")
        let report = try await add(sandbox.root.appending(path: "Arrivées"))
        #expect(report.added == 0)
        #expect(report.unreadable.map(\.lastPathComponent) == ["Faux.mp3"])
        #expect(report.handled.isEmpty)
    }
}

extension ImportTests {
    @Test func uneListeImporteeRetrouveSesMorceauxEtAjouteLesAutres() async throws {
        _ = try await add(writeSound("Arrivées/Déjà là.wav"))
        let existingRow = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let existingPath = try #require(try catalog.tracks(rows: [existingRow])[existingRow]?.file?.path)
        try writeSound("Ailleurs/Nouveau.wav", seconds: 2)
        let list = sandbox.root.appending(path: "Ailleurs/Set.m3u8")
        try """
            #EXTM3U
            \(library.appending(path: existingPath).path)
            Nouveau.wav
            Absent.mp3
            \(library.appending(path: existingPath).path)
            """.write(to: list, atomically: true, encoding: .utf8)

        let report = try await SourceImport.apply(try M3UImporter.importPlaylist(at: list), named: "M3U",
                                                  into: library, location: location, catalog: catalog)
        #expect(report.matched == 1)
        #expect(report.music.added == 1)
        #expect(report.playlists == 1)
        #expect(report.notFound == ["Absent"])

        let set = try #require(try catalog.playlistSummaries().first { $0.name == "Set" })
        #expect(set.parentID == report.folderID)
        let rows = try catalog.trackRows(matching: TrackQuery(scope: .playlist(set.id)))
        let titles = try catalog.tracks(rows: rows)
        #expect(rows.map { titles[$0]!.track.title } == ["Déjà là", "Nouveau", "Déjà là"])

        // Annuler retire les playlists importées, pas les morceaux.
        _ = try catalog.restorePlaylists(report.undo)
        #expect(try catalog.playlistSummaries().isEmpty)
        #expect(try catalog.trackCount() == 2)
    }

    @Test func unImportApporteToutCeQueLaSourceSaitSansRienEcraser() async throws {
        _ = try await add(writeSound("Arrivées/Déjà là.wav"))
        let existingRow = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let existing = try #require(try catalog.tracks(rows: [existingRow])[existingRow])
        try catalog.edit(rows: [existingRow]) { $0.rating = 2 }
        let existingFile = library.appending(path: try #require(existing.file?.path))
        let newFile = try writeSound("Ailleurs/Nouveau.wav", seconds: 2)
        let alone = try writeSound("Ailleurs/Hors playlist.wav", seconds: 3)

        let added = Date(timeIntervalSince1970: 1_500_000_000), played = Date(timeIntervalSince1970: 1_600_000_000)
        var builder = SourceLibraryBuilder()
        let known = builder.track(at: existingFile, rating: 5, playCount: 7, lastPlayed: played, dateAdded: added, comments: "de la source")
        let new = builder.track(at: newFile, rating: 4, playCount: 3, lastPlayed: played, dateAdded: added, comments: "nouveau")
        builder.addList("Set", parent: nil, trackIDs: [known, new])
        builder.track(at: alone, rating: 1)

        let report = try await SourceImport.apply(builder.finish(), named: "Import", into: library, location: location, catalog: catalog)
        #expect(report.tracks == 3 && report.matched == 1 && report.music.added == 2 && report.playlists == 1)

        let tracks = Dictionary(uniqueKeysWithValues: try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery()))
            .values.map { ($0.track.title, $0.track) })
        // Déjà dans la bibliothèque : seuls les champs vides sont remplis, et sa date d'ajout reste la sienne.
        let old = try #require(tracks["Déjà là"])
        #expect(old.rating == 2 && old.playCount == 7 && old.lastPlayed == played && old.comments == "de la source")
        #expect(old.dateAdded == existing.track.dateAdded)
        // Ajouté par l'import : tout vient de la source, date d'ajout comprise.
        let fresh = try #require(tracks["Nouveau"])
        #expect(fresh.rating == 4 && fresh.playCount == 3 && fresh.lastPlayed == played && fresh.comments == "nouveau")
        #expect(fresh.dateAdded == added)
        // Hors playlist : ajouté quand même ; sans date dans la source, il garde celle de l'import.
        let lone = try #require(tracks["Hors playlist"])
        #expect(lone.rating == 1 && lone.dateAdded != nil && lone.dateAdded != added)
    }
}
