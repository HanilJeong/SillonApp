import AVFoundation
import Foundation
import Testing
@testable import SillonCore

@Suite("Contrôle qualité")
struct QualityTests {
    let sandbox = try! Sandbox()

    /// Écrit un fichier WAV stéréo : `voices` sinusoïdes réparties de 100 Hz à `top` (Hz), plus un souffle
    /// d'un pas de quantification 16 bits, comme un vrai fichier. `transform` peut modifier chaque échantillon.
    func bandLimited(_ name: String, top: Double, sampleRate: Double = 44_100, bitDepth: Int = 16, seconds: Double = 4,
                     identicalChannels: Bool = false, quantizeTo16: Bool = false,
                     transform: (Float) -> Float = { $0 }) throws -> URL {
        let url = sandbox.root.appending(path: name)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: bitDepth, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = Int(seconds * sampleRate)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = buffer.frameCapacity
        let voices = Int(top / 50)
        var state: UInt64 = 42
        func noise() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(state >> 40) / Double(1 << 24)) - 0.5
        }
        for channel in 0..<2 {
            let out = buffer.floatChannelData![channel]
            for i in 0..<frames { out[i] = 0 }
            for v in 0..<voices {
                // Rotation d'un nombre complexe : une sinusoïde sans appeler sin() à chaque échantillon.
                let frequency = 100 + (top - 100) * (Double(v) + 0.5) / Double(voices)
                let step = 2 * Double.pi * frequency / sampleRate
                let (c, s) = (cos(step), sin(step))
                // Phase au hasard : des sinusoïdes en phase s'additionneraient en impulsions qui saturent.
                let phase = 2 * Double.pi * Double(noise() + 0.5)
                var (re, im) = (cos(phase), sin(phase))
                let amplitude = 0.25 / Double(voices).squareRoot()
                for i in 0..<frames {
                    out[i] += Float(amplitude * im)
                    (re, im) = (re * c - im * s, re * s + im * c)
                }
            }
            for i in 0..<frames {
                var value = transform(out[i] + noise() / 32_768)
                if quantizeTo16 { value = (value * 32_768).rounded() / 32_768 }
                out[i] = value
            }
        }
        if identicalChannels {
            for i in 0..<frames { buffer.floatChannelData![1][i] = buffer.floatChannelData![0][i] }
        }
        try file.write(from: buffer)
        return url
    }

    func report(_ url: URL) throws -> QualityReport {
        try #require(try TrackAnalyzer.decode(url).quality)
    }

    @Test func unVraiFichierCDNaPasDeDefaut() throws {
        let quality = try report(try bandLimited("vrai.wav", top: 21_500))
        #expect(quality.issues.isEmpty, "\(quality.issues), coupure \(quality.cutoff ?? 0)")
        #expect(quality.isLossless && quality.bitDepth == 16 && quality.sampleRate == 44_100)
    }

    @Test func unWAVQuiVientDUnMP3EstUnFauxLossless() throws {
        let quality = try report(try bandLimited("faux.wav", top: 16_000))
        #expect(quality.issues == [.fakeLossless])
        let cutoff = try #require(quality.cutoff)
        #expect(abs(cutoff - 16_000) < 500, "coupure mesurée : \(cutoff)")
        #expect(quality.sourceBitRate == 128)
    }

    @Test func un96kHzSurechantillonneEstUnFauxHiRes() throws {
        let quality = try report(try bandLimited("hires.wav", top: 21_500, sampleRate: 96_000, bitDepth: 24, seconds: 3))
        #expect(quality.issues == [.fakeHighResolution], "\(quality.issues), coupure \(quality.cutoff ?? 0)")
    }

    @Test func un24BitsRempliDe16BitsEstUnFaux24Bits() throws {
        let fake = try report(try bandLimited("faux24.wav", top: 21_500, bitDepth: 24, quantizeTo16: true))
        #expect(fake.issues == [.fakeBitDepth])
        let real = try report(try bandLimited("vrai24.wav", top: 21_500, bitDepth: 24))
        #expect(real.issues.isEmpty, "\(real.issues)")
    }

    @Test func unSonEcreteEstSature() throws {
        let quality = try report(try bandLimited("sature.wav", top: 21_500) { max(-1, min(1, $0 * 40)) })
        #expect(quality.issues.contains(.clipping), "\(quality.clipsPerMinute) par minute")
    }

    @Test func deuxCanauxIdentiquesSontUnFauxStereo() throws {
        let quality = try report(try bandLimited("mono.wav", top: 21_500, identicalChannels: true))
        #expect(quality.issues == [.fakeStereo])
    }

    // MARK: - Le verdict

    func verdict(lossless: Bool, bitRate: Int, sampleRate: Double = 44_100, bitDepth: Int = 16, isAAC: Bool = false,
                 cutoff: Double? = nil, clips: Int = 0, padded: Bool = false, mono: Bool = false,
                 decoded: Double = 300, expected: Double = 300, readFailed: Bool = false) -> [QualityReport.Issue] {
        QualityReport(format: AudioQuality(isLossless: lossless, bitRate: bitRate, sampleRate: sampleRate, bitDepth: lossless ? bitDepth : 0),
                      isAAC: isAAC, channels: 2,
                      measured: .init(cutoff: cutoff, clipEvents: clips, isPadded16Bit: padded, isMono: mono,
                                      decodedSeconds: decoded, expectedSeconds: expected, readFailed: readFailed)).issues
    }

    @Test func leVerdictSuitLesSeuils() {
        // Un MP3 320 normal coupe vers 20 kHz : rien à signaler.
        #expect(verdict(lossless: false, bitRate: 320, cutoff: 20_068).isEmpty)
        // Un MP3 320 qui coupe à 16 kHz vient d'un 128.
        #expect(verdict(lossless: false, bitRate: 320, cutoff: 16_000) == [.transcoded])
        // Un MP3 192 qui coupe à 16 kHz : ancien encodeur possible, pas signalé.
        #expect(verdict(lossless: false, bitRate: 192, cutoff: 16_000).isEmpty)
        // Débit faible : la limite n'est pas la même en MP3 et en AAC.
        #expect(verdict(lossless: false, bitRate: 160) == [.lowBitRate])
        #expect(verdict(lossless: false, bitRate: 160, isAAC: true).isEmpty)
        #expect(verdict(lossless: false, bitRate: 128, isAAC: true) == [.lowBitRate])
        // Un Opus à 128 kbit/s est propre ; sa limite est plus basse.
        #expect(QualityReport(format: AudioQuality(isLossless: false, bitRate: 128, sampleRate: 48_000, bitDepth: 0), isAAC: false,
                              minimumBitRate: QualityReport.minimumOpusBitRate, channels: 2,
                              measured: .init(cutoff: nil, clipEvents: 0, isPadded16Bit: false, isMono: false,
                                              decodedSeconds: 60, expectedSeconds: 60, readFailed: false)).issues.isEmpty)
        // Fichier sans perte qui coupe à 20,6 kHz : fait depuis un MP3 320.
        #expect(verdict(lossless: true, bitRate: 1411, cutoff: 20_650) == [.fakeLossless])
        #expect(verdict(lossless: true, bitRate: 1411, cutoff: nil).isEmpty)
        // Abîmé : arrêté en route, ou bien plus court qu'annoncé.
        #expect(verdict(lossless: false, bitRate: 320, readFailed: true) == [.damaged])
        #expect(verdict(lossless: false, bitRate: 320, decoded: 200, expected: 300) == [.damaged])
        #expect(verdict(lossless: false, bitRate: 320, decoded: 299.5, expected: 300).isEmpty)
        // Saturation : seulement au-delà de 1 500 passages par minute (ici 5 minutes).
        #expect(verdict(lossless: false, bitRate: 320, clips: 5 * 1_000).isEmpty)
        #expect(verdict(lossless: false, bitRate: 320, clips: 5 * 2_000) == [.clipping])
        // Plusieurs défauts : du plus grave au moins grave.
        #expect(verdict(lossless: false, bitRate: 128, clips: 20_000, mono: true, readFailed: true)
                == [.damaged, .lowBitRate, .clipping, .fakeStereo])
    }

    @Test func leMasqueRetrouveLesDefauts() {
        let issues: [QualityReport.Issue] = [.fakeLossless, .clipping]
        let mask = issues.reduce(0) { $0 | $1.bit }
        #expect(QualityReport.Issue.issues(in: mask) == issues)
    }

    // MARK: Spectrogramme

    @Test func leSpectrogrammeMontreOuSArreteLeSon() throws {
        let full = try Spectrogram(file: bandLimited("plein.wav", top: 21_000, seconds: 1), columns: 200, rows: 256)
        let cut = try Spectrogram(file: bandLimited("coupe.wav", top: 16_000, seconds: 1), columns: 200, rows: 256)
        #expect(full.levels.count == 200 * 256)
        #expect(abs(full.duration - 1) < 0.01)
        // Sous la coupure, les deux se ressemblent ; au-dessus, il ne reste au fichier coupé que le souffle.
        #expect(abs(full.meanLevel(from: 2_000, to: 14_000) - cut.meanLevel(from: 2_000, to: 14_000)) < 0.05)
        #expect(full.meanLevel(from: 17_000, to: 20_000) > 0.5)
        #expect(cut.meanLevel(from: 17_000, to: 20_000) < full.meanLevel(from: 17_000, to: 20_000) - 0.2)
    }

    @Test func leSpectrogrammePlaceLesFrequencesDeBasEnHaut() throws {
        let url = sandbox.root.appending(path: "la.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<96_000 { buffer.floatChannelData![0][i] = Float(sin(2 * Double.pi * 6_000 * Double(i) / 48_000)) }
        // Le fichier n'est fermé (et lisible) qu'une fois l'objet libéré.
        do { try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer) }

        let spectrogram = try Spectrogram(file: url, columns: 50, rows: 240)
        // Une ligne couvre 100 Hz : 6 kHz est la 60e en partant du bas, à son maximum (0 dB).
        let brightest = (0..<spectrogram.rows).max { spectrogram.levels[$0 * 50 + 25] < spectrogram.levels[$1 * 50 + 25] }!
        #expect(spectrogram.rows - 1 - brightest == 60)
        #expect(spectrogram.levels[brightest * 50 + 25] > 250)
        #expect(spectrogram.meanLevel(from: 12_000, to: 20_000) < 0.3)
    }
}
