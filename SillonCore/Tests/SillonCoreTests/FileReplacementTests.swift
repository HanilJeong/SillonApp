import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Une bibliothèque sur un disque de test, et des fichiers qui viennent la remplacer.
@Suite("Remplacement de fichiers")
struct FileReplacementTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }
    var locations: [MusicLocation.ID: URL] { [location.id: library] }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: library)
    }

    /// Écrit du son : sans perte (`.wav`) ou compressé en AAC (`.m4a`).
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

    func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    /// Ajoute un fichier à la bibliothèque et rend le numéro de ligne de son morceau.
    func addTrack(_ file: URL) async throws -> Int64 {
        _ = try await MusicImporter.add([file], into: library, location: location, catalog: catalog)
        return try #require(try catalog.trackRows(matching: TrackQuery()).last)
    }

    func replace(_ rows: [Int64], with file: URL, convertForCDJ: Bool = false) async throws -> FileReference {
        var used = try catalog.usedPaths(in: location.id)
        return try await FileReplacement.replace(rows: rows, with: file, convertForCDJ: convertForCDJ, into: library,
                                                 location: location, catalog: catalog, locations: locations, usedPaths: &used).file
    }

    // MARK: - Correspondances

    @Test func lesTitresSeComparentSansLesDetails() {
        let n = FileReplacement.normalized
        #expect(n("Strobe (Original Mix)") == n("strobe"))
        #expect(n("Strobe [Original Mix]") == n("Strobe"))
        #expect(n("Strobe - Original Mix") == n("Strobe"))
        #expect(n("Café del Mar feat. Someone") == n("Cafe Del Mar"))
        #expect(n("Simon & Garfunkel") == n("Simon and Garfunkel"))
        // Un autre montage reste un autre titre.
        #expect(n("Strobe (Radio Edit)") != n("Strobe"))
        #expect(FileReplacement.artistsMatch(n("Deadmau5"), n("deadmau5 & Kaskade")))
        #expect(!FileReplacement.artistsMatch(n("Daft Punk"), n("Justice")))
    }

    @Test func chaqueFichierTrouveSonMorceau() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        _ = try await addTrack(try writeSound("Avant/Deux.m4a", seconds: 2))

        let scan = try await FileReplacement.scan(
            [try writeSound("Lot/Un.wav"), try writeSound("Lot/Deux.wav", seconds: 6), try writeSound("Lot/Trois.wav"),
             try writeSound("Lot/Un.m4a")],
            catalog: catalog, locations: locations)
        let verdicts = Dictionary(uniqueKeysWithValues: scan.proposals.map { ($0.file.lastPathComponent, $0.verdict) })
        #expect(verdicts["Un.wav"] == .better)
        #expect(scan.proposals.first { $0.file.lastPathComponent == "Un.wav" }?.rows == [row])
        // Même titre, mais 4 secondes d'écart : un autre montage, peut-être.
        #expect(verdicts["Deux.wav"] == .durationDiffers(seconds: 4))
        #expect(verdicts["Trois.wav"] == .noMatch)
        // Un second fichier pour « Un », moins bon que le WAV du même lot.
        #expect(verdicts["Un.m4a"] == .alsoInBatch)
    }

    @Test func unFichierMoinsBonNEstPasProposeDOffice() async throws {
        _ = try await addTrack(try writeSound("Avant/Un.wav"))
        let scan = try await FileReplacement.scan([try writeSound("Lot/Un.m4a")], catalog: catalog, locations: locations)
        #expect(scan.proposals.map(\.verdict) == [.notBetter])
    }

    @Test func leFichierDejaEnPlaceNeSeRemplacePasParLuiMeme() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.wav"))
        let path = try #require(try catalog.tracks(rows: [row])[row]?.file?.path)
        let scan = try await FileReplacement.scan([library.appending(path: path)], catalog: catalog, locations: locations)
        #expect(scan.proposals.map(\.verdict) == [.sameFile])
    }

    // MARK: - Remplacer

    @Test func leMorceauGardeSesPlaylistsEtSesInfos() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: [1, 2, 3]), bpm: 124, key: nil), row: row)
        _ = try catalog.edit(rows: [row]) {
            $0.title = "Mon titre"
            $0.artist = "Mon artiste"
            $0.rating = 4
        }
        let playlist = try catalog.createPlaylist(named: "Set")
        try catalog.setEntries([row, row], of: playlist.id)

        let source = try writeSound("Achats/Un.wav")
        let reference = try await replace([row], with: source)

        #expect(reference.path == "Musique/Mon artiste/Album inconnu/Un.wav")
        let stored = try #require(try catalog.tracks(rows: [row])[row])
        #expect(stored.file == reference)
        #expect(stored.track.rating == 4)
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .playlist(playlist.id))) == [row, row])
        // Un autre fichier : il sera analysé à nouveau.
        #expect(try !catalog.isAnalyzed(row: row))
        // Le nouveau fichier porte les infos du catalogue ; l'original acheté ne bouge pas.
        let written = try await TagReader.read(library.appending(path: reference.path))
        #expect(written.title == "Mon titre")
        #expect(written.artist == "Mon artiste")
        #expect(FileManager.default.fileExists(atPath: source.path))
        // L'ancien fichier attend dans l'archive.
        #expect(!sandbox.exists("Disque/Sillon/Musique/Artiste inconnu/Album inconnu/Un.m4a"))
        #expect(sandbox.exists("Disque/Sillon/Archive/Artiste inconnu/Album inconnu/Un.m4a"))
        // Le registre dit où retrouver l'ancien fichier.
        let line = try #require(try catalog.history(row: row).first { $0.kind == .replaced })
        #expect(line.detail["archive"] == "Archive/Artiste inconnu/Album inconnu/Un.m4a")
    }

    @Test func leRegistreDonneLeVraiNomDeLAncienFichierQuandLArchiveEnADejaUnDeCeNom() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        // Un fichier du même nom attend déjà dans l'archive (un remplacement plus ancien).
        let taken = library.appending(path: "Archive/Artiste inconnu/Album inconnu/Un.m4a")
        try FileManager.default.createDirectory(at: taken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ancien".utf8).write(to: taken)

        _ = try await replace([row], with: try writeSound("Achats/Un.wav"))

        #expect(try Data(contentsOf: taken) == Data("ancien".utf8))
        #expect(sandbox.exists("Disque/Sillon/Archive/Artiste inconnu/Album inconnu/Un 2.m4a"))
        let line = try #require(try catalog.history(row: row).first { $0.kind == .replaced })
        #expect(line.detail["archive"] == "Archive/Artiste inconnu/Album inconnu/Un 2.m4a")
    }

    @Test func chaqueAncienFichierAUneArchiveEtUnRegistreJuste() async throws {
        let first = try await addTrack(try writeSound("Avant/Un.m4a"))
        // Un doublon qui a son propre fichier, d'un autre nom.
        let other = try writeSound("Avant/Autre/Deux.m4a")
        let stored = FileReference(locationID: location.id, path: "Musique/Autre/Deux.m4a")
        try FileManager.default.createDirectory(at: library.appending(path: "Musique/Autre"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: other, to: library.appending(path: stored.path))
        let second = try catalog.add(Track(title: "Un"), file: stored)

        _ = try await replace([first, second], with: try writeSound("Achats/Un.wav"))

        let archives = try [first, second].map { row in
            try #require(try catalog.history(row: row).first { $0.kind == .replaced }?.detail["archive"])
        }
        #expect(archives[0] == "Archive/Artiste inconnu/Album inconnu/Un.m4a" && archives[1] == "Archive/Autre/Deux.m4a")
        for archive in archives { #expect(sandbox.exists("Disque/Sillon/" + archive)) }
    }

    @Test func unAncienFichierQuiNePeutPasPartirALArchiveNEstPasAnnonceCommeRange() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        let old = try #require(try catalog.tracks(rows: [row])[row]?.file)
        // Un fichier à la place du dossier de l'archive : le déplacement échoue.
        try FileManager.default.createDirectory(at: library.appending(path: "Archive"), withIntermediateDirectories: true)
        try Data().write(to: library.appending(path: "Archive/Artiste inconnu"))

        // Le morceau est remplacé quand même : l'ancien fichier reste à sa place, et le résultat le dit.
        var used = try catalog.usedPaths(in: location.id)
        let result = try await FileReplacement.replace(rows: [row], with: try writeSound("Achats/Un.wav"), convertForCDJ: false,
                                                       into: library, location: location, catalog: catalog, locations: locations,
                                                       usedPaths: &used)

        #expect(result.oldFilesLeft == [old.path])
        #expect(try catalog.tracks(rows: [row])[row]?.file == result.file)
        #expect(sandbox.exists("Disque/Sillon/" + old.path))
        let line = try #require(try catalog.history(row: row).first { $0.kind == .replaced })
        #expect(line.detail["archive"] == nil)
    }

    /// Un vieil album remplacé reste à sa place dans « Ajouts récents ».
    @Test func laDateDAjoutNeChangePas() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        let before = try #require(try catalog.tracks(rows: [row])[row]?.track.dateAdded)
        try await Task.sleep(for: .milliseconds(1100))
        _ = try await replace([row], with: try writeSound("Achats/Un.wav"))
        #expect(try catalog.tracks(rows: [row])[row]?.track.dateAdded == before)
    }

    @Test func laPochetteDeLAncienFichierEstGardee() async throws {
        let old = sandbox.root.appending(path: "Avant/pochette.mp3")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try fixture("pochette.mp3"), to: old)
        let row = try await addTrack(old)

        let reference = try await replace([row], with: try writeSound("Achats/Neuf.wav"))
        let cover = try #require(ArtworkReader.cover(of: library.appending(path: reference.path)))
        #expect(CoverWriter.pixelSize(of: cover) != nil)
    }

    @Test func unFlacDevientUnAIFFPourLesCDJ() async throws {
        let row = try await addTrack(try writeSound("Avant/Un.m4a"))
        let reference = try await replace([row], with: try fixture("tags.flac"), convertForCDJ: true)
        // Le nouveau fichier prend le nom de l'ancien.
        #expect(reference.path.hasSuffix("/Un.aif"))
        let quality = try AudioQuality(file: library.appending(path: reference.path))
        #expect(quality.isLossless)
        // Sans la conversion, le FLAC est gardé tel quel.
        let second = try await addTrack(try writeSound("Avant/Deux.m4a", seconds: 2))
        let secondPath = try await replace([second], with: try fixture("tags.flac")).path
        #expect(secondPath.hasSuffix(".flac") && !secondPath.hasSuffix("/tags.flac"), "\(secondPath)")
    }

    @Test func unMorceauSansFichierRecoitLeSien() async throws {
        var lost = Track(title: "Perdu")
        lost.duration = 1
        try catalog.replaceContents(with: Library(tracks: [lost], playlists: []))
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        let proposal = try #require(try await FileReplacement.proposal(for: try writeSound("Achats/Perdu.wav"), row: row,
                                                                      catalog: catalog, locations: locations))
        #expect(proposal.verdict == .better)
        let reference = try await replace([row], with: proposal.file)
        #expect(try catalog.tracks(rows: [row])[row]?.file == reference)
    }
}
