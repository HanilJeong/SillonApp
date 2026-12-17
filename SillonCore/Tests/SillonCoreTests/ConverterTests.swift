import AVFoundation
import Foundation
import Testing
@testable import SillonCore

@Suite("Convertisseur par lot : décisions")
struct ConversionDecisionTests {
    let cd = AudioQuality(isLossless: true, bitRate: 1411, sampleRate: 44_100, bitDepth: 16)
    let hiRes = AudioQuality(isLossless: true, bitRate: 4608, sampleRate: 96_000, bitDepth: 24)
    let mp3 = AudioQuality(isLossless: false, bitRate: 320, sampleRate: 44_100, bitDepth: 0)

    @Test("Un fichier avec perte passe en sans perte si on le demande (16 bits), signalé comme faux lossless")
    func fauxLossless() {
        for target in [ConversionTarget.aiff, .wav, .flac, .alac] {
            #expect(BatchConverter.decision(codec: .mp3, quality: mp3, target: target) == .convert(sampleRate: 44_100, bitDepth: 16))
            #expect(BatchConverter.isFakeLossless(codec: .aac, target: target))
        }
        #expect(!BatchConverter.isFakeLossless(codec: .mp3, target: .cdj))
        #expect(!BatchConverter.isFakeLossless(codec: .flac, target: .wav))
    }

    @Test("Réglages : fréquence et profondeur imposées, réencodage forcé")
    func reglages() {
        let settings = ConversionSettings(target: .wav, sampleRate: 48_000, bitDepth: 24)
        #expect(BatchConverter.decision(codec: .wav, quality: cd, settings: settings) == .convert(sampleRate: 48_000, bitDepth: 24))
        var mp3Settings = ConversionSettings(target: .mp3, mp3Bitrate: 192)
        #expect(BatchConverter.decision(codec: .mp3, quality: mp3, settings: mp3Settings) == .copy)
        mp3Settings.reencodeSameFormat = true
        #expect(BatchConverter.decision(codec: .mp3, quality: mp3, settings: mp3Settings) == .convert(sampleRate: 0, bitDepth: 0))
        let resampled = ConversionSettings(target: .aac, sampleRate: 48_000)
        #expect(BatchConverter.decision(codec: .aac, quality: mp3, settings: resampled) == .convert(sampleRate: 48_000, bitDepth: 0))
    }

    @Test("Compatible CDJ : MP3 et AAC copiés, sans perte en AIFF à 44,1 ou 48 kHz, 16 ou 24 bits")
    func cdj() {
        #expect(BatchConverter.decision(codec: .mp3, quality: mp3, target: .cdj) == .copy)
        #expect(BatchConverter.decision(codec: .aac, quality: mp3, target: .cdj) == .copy)
        #expect(BatchConverter.decision(codec: .aiff, quality: cd, target: .cdj) == .copy)
        #expect(BatchConverter.decision(codec: .wav, quality: cd, target: .cdj) == .convert(sampleRate: 44_100, bitDepth: 16))
        #expect(BatchConverter.decision(codec: .flac, quality: hiRes, target: .cdj) == .convert(sampleRate: 48_000, bitDepth: 24))
        let rate88 = AudioQuality(isLossless: true, bitRate: 0, sampleRate: 88_200, bitDepth: 24)
        #expect(BatchConverter.decision(codec: .alac, quality: rate88, target: .cdj) == .convert(sampleRate: 44_100, bitDepth: 24))
        let float32 = AudioQuality(isLossless: true, bitRate: 0, sampleRate: 48_000, bitDepth: 32)
        #expect(BatchConverter.decision(codec: .aiff, quality: float32, target: .cdj) == .convert(sampleRate: 48_000, bitDepth: 24))
    }

    @Test("Compatible CDJ : Ogg, Opus, AC3 et MP2, que les CDJ ne lisent pas, passent en AIFF 16 bits")
    func cdjAutresFormatsAvecPerte() {
        let opus = AudioQuality(isLossless: false, bitRate: 128, sampleRate: 48_000, bitDepth: 0)
        #expect(BatchConverter.decision(codec: .lossy, quality: mp3, target: .cdj) == .convert(sampleRate: 44_100, bitDepth: 16))
        #expect(BatchConverter.decision(codec: .lossy, quality: opus, target: .cdj) == .convert(sampleRate: 48_000, bitDepth: 16))
        #expect(BatchConverter.decision(codec: .lossy, quality: mp3, target: .mp3) == .convert(sampleRate: 0, bitDepth: 0))
        #expect(BatchConverter.isFakeLossless(codec: .lossy, target: .flac))
        // Les autres formats sans perte (APE, WavPack, Shorten, DSD) : en AIFF aussi, à leur profondeur.
        #expect(BatchConverter.decision(codec: .lossless, quality: cd, target: .cdj) == .convert(sampleRate: 44_100, bitDepth: 16))
        let dsd = AudioQuality(isLossless: true, bitRate: 5645, sampleRate: 88_200, bitDepth: 24)
        #expect(BatchConverter.decision(codec: .lossless, quality: dsd, target: .cdj) == .convert(sampleRate: 44_100, bitDepth: 24))
        #expect(!BatchConverter.isFakeLossless(codec: .lossless, target: .flac))
    }

    @Test("Avec perte : déjà dans le bon codage, copié sans réencoder")
    func avecPerte() {
        #expect(BatchConverter.decision(codec: .mp3, quality: mp3, target: .mp3) == .copy)
        #expect(BatchConverter.decision(codec: .aac, quality: mp3, target: .aac) == .copy)
        #expect(BatchConverter.decision(codec: .aac, quality: mp3, target: .mp3) == .convert(sampleRate: 0, bitDepth: 0))
        #expect(BatchConverter.decision(codec: .flac, quality: cd, target: .mp3) == .convert(sampleRate: 0, bitDepth: 0))
    }

    @Test("Sans perte vers sans perte : fréquence et profondeur gardées")
    func sansPerte() {
        #expect(BatchConverter.decision(codec: .flac, quality: hiRes, target: .aiff) == .convert(sampleRate: 96_000, bitDepth: 24))
        #expect(BatchConverter.decision(codec: .aiff, quality: cd, target: .flac) == .convert(sampleRate: 44_100, bitDepth: 16))
        #expect(BatchConverter.decision(codec: .alac, quality: cd, target: .alac) == .copy)
        #expect(BatchConverter.decision(codec: .wav, quality: cd, target: .wav) == .copy)
    }

    @Test("Noms : Artiste/Album/NN Titre pour la bibliothèque, nom d'origine pour un fichier, sans écraser")
    func noms() throws {
        let sandbox = try Sandbox()
        var track = Track(title: "Titre")
        track.artist = "Artiste"
        track.album = "Album"
        track.trackNumber = 3
        try sandbox.write("déjà là", to: "Fichier.mp3")
        let jobs = BatchConverter.plan([(sandbox.root.appending(path: "a.flac"), track),
                                        (sandbox.root.appending(path: "a.flac"), track),
                                        (URL(fileURLWithPath: "/x/Fichier.wav"), nil)],
                                       target: .mp3, folder: sandbox.root)
        #expect(jobs.map { $0.destination.path.replacingOccurrences(of: sandbox.root.path + "/", with: "") }
                == ["Artiste/Album/03 Titre.mp3", "Artiste/Album/03 Titre (2).mp3", "Fichier (2).mp3"])
    }
}

@Suite("Convertisseur par lot : sur le disque")
struct ConversionRunTests {
    let output = try! Sandbox()

    func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    func run(_ name: String, _ target: ConversionTarget, track: Track? = nil) async throws -> (URL, ConversionOutcome) {
        let job = try #require(BatchConverter.plan([(try fixture(name), track)], target: target, folder: output.root).first)
        let result = try await BatchConverter.run(job, target: target)
        #expect(FileManager.default.fileExists(atPath: result.file.path))
        return (result.file, result.outcome)
    }

    @Test("FLAC → compatible CDJ : un AIFF 16 ou 24 bits à 44,1 ou 48 kHz, avec ses infos")
    func flacVersCDJ() async throws {
        let source = try fixture("tags.flac")
        let (file, outcome) = try await run("tags.flac", .cdj)
        #expect(outcome == .converted)
        #expect(file.pathExtension == "aif")
        let quality = try AudioQuality(file: file)
        #expect(quality.isLossless)
        #expect([44_100.0, 48_000].contains(quality.sampleRate))
        #expect([16, 24].contains(quality.bitDepth))
        let before = try await TagReader.read(source), after = try await TagReader.read(file)
        #expect(after.title == before.title)
        #expect(after.artist == before.artist)
        #expect(after.album == before.album)
    }

    @Test("Les infos du catalogue passent avant celles du fichier")
    func infosDuCatalogue() async throws {
        var track = try await TagReader.read(try fixture("tags.flac"))
        track.title = "Titre corrigé dans Sillon"
        let (file, _) = try await run("tags.flac", .flac, track: track)
        #expect(try await TagReader.read(file).title == "Titre corrigé dans Sillon")
    }

    @Test("La pochette suit le morceau converti")
    func pochette() async throws {
        let (file, outcome) = try await run("pochette.mp3", .aac)
        #expect(outcome == .converted)
        #expect(try AudioQuality(file: file).isLossless == false)
        #expect(await ArtworkReader.thumbnail(of: file, maxPixelSize: 100) != nil)
    }

    @Test("MP3 → MP3 : copié tel quel ; MP3 → AIFF sur demande : un AIFF (faux lossless) est écrit")
    func copieEtFauxLossless() async throws {
        let (file, outcome) = try await run("id3v23.mp3", .mp3)
        #expect(outcome == .copied)
        #expect(try Data(contentsOf: file) == Data(contentsOf: try fixture("id3v23.mp3")))
        let (aiff, aiffOutcome) = try await run("pochette.mp3", .aiff)
        #expect(aiffOutcome == .converted)
        #expect(try AudioQuality(file: aiff).isLossless)
    }

    @Test("FLAC → MP3 V2 à 48 kHz : les réglages sont appliqués")
    func reglagesMP3() async throws {
        let settings = ConversionSettings(target: .mp3, sampleRate: 48_000, mp3Bitrate: 0, mp3Quality: 2)
        let job = try #require(BatchConverter.plan([(try fixture("tags.flac"), nil)], target: .mp3, folder: output.root).first)
        let result = try await BatchConverter.run(job, settings: settings)
        #expect(try AudioQuality(file: result.file).sampleRate == 48_000)
    }

    @Test("Ogg et Opus → compatible CDJ et MP3 : convertis, avec leurs infos", arguments: ["tags.ogg", "tags.opus"])
    func oggEtOpus(name: String) async throws {
        let (aiff, outcome) = try await run(name, .cdj)
        #expect(outcome == .converted)
        #expect(aiff.pathExtension == "aif")
        let quality = try AudioQuality(file: aiff)
        #expect(quality.isLossless)
        #expect(quality.bitDepth == 16)
        #expect(quality.sampleRate == (name == "tags.opus" ? 48_000 : 44_100))
        let (mp3, _) = try await run(name, .mp3)
        for file in [aiff, mp3] {
            let tags = try await TagReader.read(file)
            #expect(tags.title == "Été indien")
            #expect(tags.artist == "Les Tests")
            #expect(tags.album == "Façade")
            #expect(tags.trackNumber == 3)
            #expect(abs((tags.duration ?? 0) - 0.5) < 0.1)
        }
    }

    @Test("WMA et WavPack → compatible CDJ et MP3 : convertis par FFmpeg, avec leurs infos", arguments: ["tags.wma", "tags.wv"])
    func wmaEtWavPack(name: String) async throws {
        let (aiff, outcome) = try await run(name, .cdj)
        #expect(outcome == .converted)
        let quality = try AudioQuality(file: aiff)
        #expect(quality.isLossless && quality.bitDepth == 16 && quality.sampleRate == 44_100)
        let (mp3, _) = try await run(name, .mp3)
        for file in [aiff, mp3] {
            let tags = try await TagReader.read(file)
            #expect(tags.title == "Été indien")
            #expect(tags.artist == "Les Tests")
            #expect(tags.album == "Façade")
            #expect(tags.trackNumber == 3)
            #expect(abs((tags.duration ?? 0) - 0.5) < 0.1)
        }
    }

    @Test("DSF → compatible CDJ : un AIFF 24 bits à 44,1 kHz ; → FLAC : 88,2 kHz gardés")
    func dsf() async throws {
        let (aiff, _) = try await run("son.dsf", .cdj)
        let quality = try AudioQuality(file: aiff)
        #expect(quality.isLossless && quality.bitDepth == 24 && quality.sampleRate == 44_100)
        let (flac, _) = try await run("son.dsf", .flac)
        #expect(try AudioQuality(file: flac).sampleRate == 88_200)
    }

    @Test("AC3 et MP2 → AIFF : convertis", arguments: ["son.ac3", "son.mp2"])
    func ac3EtMP2(name: String) async throws {
        let (file, outcome) = try await run(name, .aiff)
        #expect(outcome == .converted)
        #expect(try AudioQuality(file: file).isLossless)
    }

    @Test("FLAC → MP3 V0 et WAV → ALAC : des fichiers lisibles")
    func encodages() async throws {
        let (mp3, _) = try await run("tags.flac", .mp3)
        #expect(try AudioQuality(file: mp3).isLossless == false)
        let (alac, _) = try await run("id3.wav", .alac)
        #expect(try AudioQuality(file: alac).isLossless)
        #expect(AudioCodec(file: alac, quality: try AudioQuality(file: alac)) == .alac)
    }
}
