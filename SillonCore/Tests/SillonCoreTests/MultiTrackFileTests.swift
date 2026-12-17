import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Lit tout le son d'un fichier (voie gauche) à partir de `start`.
private func samples(of file: URL, from start: AVAudioFramePosition = 0, count: Int? = nil) throws -> [Float] {
    let audio = try SoundFile(forReading: file)
    audio.framePosition = start
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384))
    var all: [Float] = []
    while count.map({ all.count < $0 }) ?? true {
        do { try audio.read(into: buffer, frameCount: 16_384) } catch { break }
        if buffer.frameLength == 0 { break }
        all += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
    }
    return count.map { Array(all.prefix($0)) } ?? all
}

/// La hauteur d'une note tenue, comptée à ses passages par zéro vers le haut.
private func pitch(of samples: [Float], rate: Double = 44_100) -> Double {
    let mean = samples.reduce(0, +) / Float(samples.count)
    let crossings = zip(samples, samples.dropFirst()).filter { $0 - mean < 0 && $1 - mean >= 0 }.count
    return Double(crossings) * rate / Double(samples.count)
}

/// Les fichiers `jeu.*` de `Fixtures` sont fabriqués pour ces tests : une note carrée de la puce de la Master System
/// (VGM, à 440 Hz, une demi-seconde) et trois notes de la NES dans un seul fichier (NSF : 440, 880 et 1760 Hz).
@Suite("Musiques de jeux")
struct GameMusicTests {
    let sandbox = try! Sandbox()

    @Test("Un VGM livre ses infos et sa durée", arguments: ["jeu.vgm", "jeu.vgz"])
    func infos(name: String) async throws {
        let track = try await TagReader.read(TagReaderTests.fixture(name))
        #expect(track.title == "Thème d'essai")
        #expect(track.album == "Jeu d'essai")
        #expect(track.artist == "Sillon")
        #expect(track.grouping == "Sega Master System")
        #expect(abs((track.duration ?? 0) - 0.5) < 0.01)
    }

    @Test("Un VGM est rejoué : la bonne note, puis la fin", arguments: ["jeu.vgm", "jeu.vgz"])
    func son(name: String) throws {
        let sound = try samples(of: TagReaderTests.fixture(name))
        #expect(abs(sound.count - 22_050) < 100)
        #expect(abs(pitch(of: Array(sound[2_000..<20_000])) - 440) < 5)
    }

    @Test("Un fichier de plusieurs musiques : le nom du fichier dit laquelle jouer")
    func plusieursMusiques() throws {
        let file = try TagReaderTests.fixture("jeu.nsf")
        #expect(SoundFile.gameTrackCount(of: file) == 3)
        #expect(SoundFile.gameTrackCount(of: try TagReaderTests.fixture("tags.flac")) == 0)
        for (name, expected) in [("Jeu.nsf", 440.0), ("Jeu #01.nsf", 440), ("Jeu #02.nsf", 880), ("Jeu #03.nsf", 1760), ("Jeu #03 2.nsf", 1760),
                                 // Un numéro qui n'existe pas, ou un « #2 » qui fait partie du nom du jeu : la première.
                                 ("Jeu #09.nsf", 440), ("Jeu #2.nsf", 440), ("Jeu#02.nsf", 440)] {
            let copy = sandbox.root.appending(path: name)
            try FileManager.default.copyItem(at: file, to: copy)
            let sound = try samples(of: copy, from: 4_410, count: 44_100)
            #expect(abs(pitch(of: sound) - expected) < expected * 0.02, "\(name)")
        }
        // Sans durée écrite dans le fichier : 2 min 30, puis 8 secondes de fondu.
        #expect(try SoundFile(forReading: file).length == 158 * 44_100)
    }

    @Test("Se placer dans une musique de jeu donne le même son que d'y arriver en lisant")
    func placement() throws {
        let file = try TagReaderTests.fixture("jeu.nsf")
        let whole = try samples(of: file, count: 100_000)
        for start in [50_000, 1_000, 70_001] {
            let part = try samples(of: file, from: AVAudioFramePosition(start), count: 2_000)
            let difference = zip(part, whole[start...]).map { abs($0 - $1) }.max() ?? 1
            #expect(difference < 0.001, "depuis \(start)")
        }
    }

    @Test("À l'ajout, chaque musique du fichier devient un morceau")
    func ajout() async throws {
        let catalog = try Catalog.inMemory()
        let library = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(library, name: "Disque")
        try catalog.saveLocation(location, folder: library)
        let file = sandbox.root.appending(path: "Arrivées/Jeu.nsf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TagReaderTests.fixture("jeu.nsf"), to: file)

        let report = try await MusicImporter.add(MusicImporter.audioFiles(in: [file]), into: library, location: location, catalog: catalog)
        #expect(report.added == 3)
        #expect(report.handled == [file])
        let tracks = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery())).values.sorted { $0.track.title < $1.track.title }
        #expect(tracks.map(\.track.title) == ["Jeu #01", "Jeu #02", "Jeu #03"])
        #expect(tracks.map(\.track.trackNumber) == [1, 2, 3])
        #expect(tracks.allSatisfy { $0.track.album == "Jeu d'essai" && $0.track.artist == "Sillon" && $0.track.trackCount == 3 })
        #expect(tracks.map { $0.file?.path } == (1...3).map { "Musique/Sillon/Jeu d'essai/Jeu #0\($0).nsf" })
        // Chaque morceau joue bien sa musique.
        let third = try samples(of: library.appending(path: try #require(tracks[2].file?.path)), from: 4_410, count: 44_100)
        #expect(abs(pitch(of: third) - 1760) < 30)
    }

    @Test("Le convertisseur en fait un AIFF pour la CDJ, et l'analyse n'y voit pas de défaut")
    func conversionEtAnalyse() async throws {
        let source = try TagReaderTests.fixture("jeu.vgm")
        let job = ConversionJob(source: source, track: nil, destination: sandbox.root.appending(path: "jeu.aif"))
        let result = try await BatchConverter.run(job, target: .cdj)
        #expect(result.outcome == .converted)
        let converted = try samples(of: result.file)
        #expect(abs(converted.count - 22_050) < 100)
        #expect(abs(pitch(of: Array(converted[2_000..<20_000])) - 440) < 5)
        #expect(try await TagReader.read(result.file).title == "Thème d'essai")

        let quality = try #require(try TrackAnalyzer.decode(source).quality)
        #expect(quality.isLossless)
        #expect(quality.issues.isEmpty)
    }
}

@Suite("Feuilles cue")
struct CueSheetTests {
    let sandbox = try! Sandbox()

    /// Un son où chaque échantillon se reconnaît : une rampe qui recommence tous les 1 000 échantillons.
    @discardableResult
    func writeRamp(_ path: String, seconds: Double) throws -> URL {
        let url = sandbox.root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 44_100))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][frame] = Float(frame % 1_000) / 2_000
            buffer.floatChannelData![1][frame] = -Float(frame % 1_000) / 2_000
        }
        try file.write(from: buffer)
        return url
    }

    static let sheet = """
        REM GENRE "Techno"
        REM DATE 1999
        PERFORMER "DJ Essai"
        TITLE "Mix d'essai"
        FILE "Mix.wav" WAVE
          TRACK 01 AUDIO
            TITLE "Ouverture"
            PERFORMER "Premier"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Milieu / cœur"
            INDEX 00 00:00:70
            INDEX 01 00:01:00
          TRACK 03 AUDIO
            TITLE "Fin"
            PERFORMER "Dernier"
            INDEX 01 00:02:37
        """

    @Test func lectureDeLaFeuille() {
        let sheet = CueSheet(text: Self.sheet)
        #expect(sheet.title == "Mix d'essai")
        #expect(sheet.performer == "DJ Essai")
        #expect(sheet.genre == "Techno")
        #expect(sheet.year == 1999)
        #expect(sheet.entries.map(\.title) == ["Ouverture", "Milieu / cœur", "Fin"])
        #expect(sheet.entries.map(\.performer) == ["Premier", nil, "Dernier"])
        #expect(sheet.entries.map(\.start) == [0, 75, 187])
        #expect(sheet.entries.allSatisfy { $0.file == "Mix.wav" })
        // Sans guillemets, et un fichier par morceau.
        let other = CueSheet(text: "FILE Un.flac WAVE\nTRACK 01 AUDIO\nTITLE Seul\nINDEX 01 00:00:00\nFILE \"Deux.flac\" WAVE\nTRACK 02 AUDIO\nINDEX 01 00:00:00")
        #expect(other.entries.map(\.file) == ["Un.flac", "Deux.flac"])
        #expect(other.entries.first?.title == "Seul")
    }

    @Test("À l'ajout, le gros fichier est découpé en un AIFF par morceau, à l'échantillon près")
    func decoupage() async throws {
        let catalog = try Catalog.inMemory()
        let library = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(library, name: "Disque")
        try catalog.saveLocation(location, folder: library)
        let mix = try writeRamp("Arrivées/Mix.wav", seconds: 3)
        try sandbox.write(Self.sheet, to: "Arrivées/Mix.cue")

        let files = MusicImporter.audioFiles(in: [sandbox.root.appending(path: "Arrivées")])
        // Le gros fichier n'est pas ajouté en plus de ses morceaux.
        #expect(files.map(\.lastPathComponent) == ["Mix.cue"])
        #expect(MusicImporter.audioFiles(in: [sandbox.root.appending(path: "Arrivées")], cueSheets: false).map(\.lastPathComponent) == ["Mix.wav"])
        let report = try await MusicImporter.add(files, into: library, location: location, catalog: catalog)
        #expect(report.added == 3)
        #expect(Set(report.handled.map(\.lastPathComponent)) == ["Mix.cue", "Mix.wav"])
        // Le gros fichier d'origine n'a pas bougé.
        #expect(sandbox.exists("Arrivées/Mix.wav"))

        let tracks = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery())).values.sorted { ($0.track.trackNumber ?? 0) < ($1.track.trackNumber ?? 0) }
        #expect(tracks.map(\.track.title) == ["Ouverture", "Milieu / cœur", "Fin"])
        #expect(tracks.map(\.track.artist) == ["Premier", "DJ Essai", "Dernier"])
        #expect(tracks.allSatisfy { $0.track.album == "Mix d'essai" && $0.track.albumArtist == "DJ Essai" && $0.track.year == 1999 && $0.track.genre == "Techno" && $0.track.trackCount == 3 })
        #expect(tracks.map { $0.file?.path } == ["Musique/DJ Essai/Mix d'essai/01 Ouverture.aif", "Musique/DJ Essai/Mix d'essai/02 Milieu _ cœur.aif",
                                                  "Musique/DJ Essai/Mix d'essai/03 Fin.aif"])

        // Chaque morceau commence et finit à l'échantillon écrit dans la feuille (75 par seconde : 588 échantillons).
        let whole = try samples(of: mix)
        let starts = [0, 75 * 588, 187 * 588, whole.count]
        for (index, track) in tracks.enumerated() {
            let file = library.appending(path: try #require(track.file?.path))
            let piece = try samples(of: file)
            #expect(piece.count == starts[index + 1] - starts[index])
            #expect(zip(piece, whole[starts[index]...]).allSatisfy { abs($0 - $1) < 0.0001 })
            let quality = try AudioQuality(file: file)
            #expect(quality.isLossless && quality.sampleRate == 44_100 && quality.bitDepth == 16)
        }
    }

    @Test("Une feuille dont le fichier audio manque n'ajoute rien")
    func fichierManquant() async throws {
        let catalog = try Catalog.inMemory()
        let library = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(library, name: "Disque")
        try catalog.saveLocation(location, folder: library)
        try sandbox.write(Self.sheet, to: "Arrivées/Mix.cue")
        let cue = sandbox.root.appending(path: "Arrivées/Mix.cue")
        let report = try await MusicImporter.add([cue], into: library, location: location, catalog: catalog)
        #expect(report.added == 0)
        #expect(report.unreadable == [cue])
        #expect(report.handled.isEmpty)
    }

    @Test("La feuille dit « .wav », le fichier est en FLAC : il est trouvé quand même")
    func autreExtension() throws {
        try FileManager.default.createDirectory(at: sandbox.root.appending(path: "Album"), withIntermediateDirectories: true)
        let flac = sandbox.root.appending(path: "Album/Mix.flac")
        try FileManager.default.copyItem(at: TagReaderTests.fixture("tags.flac"), to: flac)
        let cue = sandbox.root.appending(path: "Album/Mix.cue")
        #expect(CueSheet(text: Self.sheet).audioFiles(besides: cue) == ["Mix.wav": flac])
    }

    @Test("Une feuille qui ne va pas avec son fichier : rien n'est découpé, le fichier est ajouté entier et la feuille reste")
    func feuilleHorsDuFichier() async throws {
        let catalog = try Catalog.inMemory()
        let library = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(library, name: "Disque")
        try catalog.saveLocation(location, folder: library)
        try FileManager.default.createDirectory(at: sandbox.root.appending(path: "Arrivées"), withIntermediateDirectories: true)
        let flac = sandbox.root.appending(path: "Arrivées/Mix.flac")
        try FileManager.default.copyItem(at: TagReaderTests.fixture("tags.flac"), to: flac)
        try sandbox.write("FILE \"Mix.flac\" WAVE\n TRACK 01 AUDIO\n INDEX 01 98:00:00\n TRACK 02 AUDIO\n INDEX 01 99:00:00", to: "Arrivées/Mix.cue")

        let files = MusicImporter.audioFiles(in: [sandbox.root.appending(path: "Arrivées")])
        let report = try await MusicImporter.add(files, into: library, location: location, catalog: catalog)
        // La feuille n'est pas « traitée » (elle ne partira pas à la corbeille) ; le fichier, lui, est bien dans la bibliothèque.
        #expect(report.added == 1)
        #expect(report.unreadable.map(\.lastPathComponent) == ["Mix.cue"])
        #expect(report.handled.map(\.lastPathComponent) == ["Mix.flac"])
        #expect(try catalog.trackCount() == 1)
        // Aucun morceau découpé à moitié ne traîne.
        let stored = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery())).values.compactMap { $0.file?.path }
        #expect(stored.count == 1 && stored[0].hasSuffix("Mix.flac"))
    }
}
