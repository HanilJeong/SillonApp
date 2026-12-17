import AVFoundation
import Foundation
import Testing
@testable import SillonCore

@Suite("Analyse des morceaux")
struct TrackAnalyzerTests {
    let sandbox = try! Sandbox()

    /// Écrit un son stéréo à 44,1 kHz : `seconds` de silence, puis autant de la à 440 Hz.
    func silenceThenTone(_ name: String, seconds: Double) throws -> URL {
        let url = sandbox.root.appending(path: name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        var settings = format.settings
        if url.pathExtension == "m4a" {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = Int(seconds * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(2 * frames))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<(2 * frames) {
            let sample: Float = frame < frames ? 0 : 0.5 * Float(sin(2 * Double.pi * 440 * Double(frame) / 44_100))
            buffer.floatChannelData![0][frame] = sample
            buffer.floatChannelData![1][frame] = sample
        }
        try file.write(from: buffer)
        return url
    }

    @Test("La forme d'onde suit le son du début à la fin", arguments: ["son.wav", "son.m4a"])
    func formeDOnde(name: String) throws {
        let decoded = try TrackAnalyzer.decode(try silenceThenTone(name, seconds: 2))
        let levels = decoded.waveform.levels
        #expect(levels.count == TrackAnalyzer.waveformLength)
        // Première moitié : le silence ; seconde moitié : le son, au plus fort.
        #expect(levels[..<480].allSatisfy { $0 < 10 })
        #expect(levels[560...].allSatisfy { $0 > 200 })
        // Le son est ramené en mono à 11 025 Hz : 4 secondes, à quelques millisecondes près.
        #expect(abs(decoded.samples.count - 4 * 11_025) < 3_000)
    }

    @Test func unLongMorceauNeGardeQueSonMilieuPourLAnalyse() throws {
        let decoded = try TrackAnalyzer.decode(try silenceThenTone("long.wav", seconds: 200))
        #expect(decoded.samples.count == Int(TrackAnalyzer.analysedDuration * TrackAnalyzer.sampleRate))
        // Le passage gardé est centré : 3 minutes de silence puis 3 minutes de son.
        let half = decoded.samples.count / 2
        #expect(decoded.samples[..<(half - 11_025)].allSatisfy { $0 == 0 })
        #expect(decoded.samples[(half + 11_025)...].contains { $0 > 0.4 })
    }

    @Test("Ogg Vorbis, Opus, AC3 et MP2 s'analysent comme les autres", arguments: ["tags.ogg", "tags.opus", "son.ac3", "son.mp2"])
    func autresFormats(name: String) throws {
        let decoded = try TrackAnalyzer.decode(TagReaderTests.fixture(name))
        #expect(decoded.waveform.levels.contains { $0 > 200 })
        // Une demi-seconde de son, plus le remplissage que chaque codage ajoute autour.
        #expect(abs(decoded.samples.count - 11_025 / 2) < 1_500)
        let quality = try #require(decoded.quality)
        #expect(!quality.isLossless)
        #expect(!quality.issues.contains(.damaged))
    }

    @Test("WMA, WavPack et DSF, décodés par FFmpeg, s'analysent comme les autres", arguments: [
        ("tags.wma", 0.5, false), ("tags.wv", 0.5, true), ("son.dsf", 0.1, true),
    ])
    func formatsDeFFmpeg(name: String, seconds: Double, lossless: Bool) throws {
        let decoded = try TrackAnalyzer.decode(TagReaderTests.fixture(name))
        #expect(decoded.waveform.levels.contains { $0 > 200 })
        #expect(abs(Double(decoded.samples.count) - seconds * 11_025) < 1_500)
        let quality = try #require(decoded.quality)
        #expect(quality.isLossless == lossless)
        #expect(!quality.issues.contains(.damaged))
    }

    @Test func unFichierQuiNEstPasDuSonEstRefuse() {
        #expect(throws: TrackAnalyzer.AnalysisError.unreadable) {
            try TrackAnalyzer.analyze(TagReaderTests.fixture("faux.mp3"))
        }
    }
}
