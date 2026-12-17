import Foundation
import Testing
@testable import SillonCore

/// Morceaux synthétisés : quatre accords de quelques secondes (basse sur la fondamentale, notes en dents de scie),
/// répétés, avec un peu de bruit de fond.
private enum Harmony {
    struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(state >> 40) / Double(1 << 23)) - 1
        }
    }

    static func frequency(midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

    /// Une note à harmoniques 1/h (dents de scie adoucie), avec un fondu court au début et à la fin.
    private static func addNote(_ frequency: Double, amplitude: Float, from start: Int, count: Int, sampleRate: Double, to out: inout [Float]) {
        let harmonics = Int(min(8, 4000 / frequency))
        let fade = Int(0.03 * sampleRate)
        for j in 0..<count where start + j < out.count {
            let t = Double(j) / sampleRate
            var value = 0.0
            for h in 1...max(1, harmonics) { value += sin(2 * .pi * frequency * Double(h) * t) / Double(h) }
            let envelope = Float(min(1, Double(min(j, count - j)) / Double(fade)))
            out[start + j] += amplitude * envelope * Float(value)
        }
    }

    /// `chords` : (fondamentale 0...11 avec do = 0, mineur ?) ; chaque accord dure `chordSeconds`, la suite se répète.
    static func render(
        _ chords: [(Int, Bool)], seconds: Double = 40, chordSeconds: Double = 3, sampleRate: Double = 11025,
        tuningCents: Double = 0, noiseLevel: Float = 0.01
    ) -> [Float] {
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        let ratio = pow(2, tuningCents / 1200)
        let length = Int(chordSeconds * sampleRate)
        var start = 0, index = 0
        while start < count {
            let (root, minor) = chords[index % chords.count]
            addNote(frequency(midi: 36 + root) * ratio, amplitude: 0.25, from: start, count: length, sampleRate: sampleRate, to: &out)
            for interval in [0, minor ? 3 : 4, 7] {
                addNote(frequency(midi: 60 + root + interval) * ratio, amplitude: 0.08, from: start, count: length, sampleRate: sampleRate, to: &out)
            }
            start += length
            index += 1
        }
        var noise = Noise(state: 99)
        for i in 0..<count { out[i] += noiseLevel * noise.next() }
        return out
    }

    /// Batterie seule : grosse caisse, caisse claire (bruit + un peu de ton), charleys.
    static func drumLoop(seconds: Double = 40, sampleRate: Double = 11025) -> [Float] {
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var noise = Noise(state: 5)
        let beat = Int(0.5 * sampleRate)
        var start = 0, index = 0
        while start < count {
            for j in 0..<Int(0.25 * sampleRate) where start + j < count {
                let t = Double(j) / sampleRate
                if index % 2 == 0 {
                    out[start + j] += Float(0.8 * exp(-t / 0.1) * sin(2 * .pi * (50 * t + 3 * (1 - exp(-t / 0.03)) * 30 / 1)))
                } else {
                    out[start + j] += 0.5 * Float(exp(-t / 0.05)) * noise.next()
                }
            }
            for j in 0..<Int(0.04 * sampleRate) where start + beat / 2 + j < count {
                out[start + beat / 2 + j] += 0.3 * Float(exp(-Double(j) / sampleRate / 0.01)) * noise.next()
            }
            start += beat
            index += 1
        }
        return out
    }
}

@Suite("Tonalité")
struct KeyDetectorTests {
    private func expectKey(_ samples: [Float], _ tonic: Int, minor: Bool, sampleRate: Double = 11025, sourceLocation: SourceLocation = #_sourceLocation) {
        let key = KeyDetector.key(of: samples, sampleRate: sampleRate)
        #expect(key == MusicalKey(tonic: tonic, isMinor: minor), "attendu \(MusicalKey(tonic: tonic, isMinor: minor).classic), obtenu \(key?.classic ?? "nil")", sourceLocation: sourceLocation)
        print("tonalité attendue \(MusicalKey(tonic: tonic, isMinor: minor).classic) → \(key?.classic ?? "nil")")
    }

    @Test func aMinor() {
        expectKey(Harmony.render([(9, true), (2, true), (4, true), (9, true)]), 9, minor: true)
    }

    @Test func cMajor() {
        expectKey(Harmony.render([(0, false), (5, false), (7, false), (0, false)]), 0, minor: false)
    }

    @Test func fSharpMinor() {
        expectKey(Harmony.render([(6, true), (11, true), (1, true), (6, true)]), 6, minor: true)
    }

    @Test func eFlatMajor() {
        expectKey(Harmony.render([(3, false), (8, false), (10, false), (3, false)]), 3, minor: false)
    }

    @Test func gMinor() {
        expectKey(Harmony.render([(7, true), (0, true), (2, true), (7, true)]), 7, minor: true)
    }

    @Test func otherSampleRate() {
        expectKey(Harmony.render([(9, true), (2, true), (4, true), (9, true)], sampleRate: 22050), 9, minor: true, sampleRate: 22050)
    }

    /// Un morceau accordé 30 cents trop bas (presque un quart de ton) doit rester dans sa tonalité.
    @Test func detunedTrack() {
        expectKey(Harmony.render([(9, true), (2, true), (4, true), (9, true)], tuningCents: -30), 9, minor: true)
    }

    /// Les accords restent audibles sous une batterie.
    @Test func chordsOverDrums() {
        let chords = Harmony.render([(9, true), (2, true), (4, true), (9, true)])
        let drums = Harmony.drumLoop()
        expectKey(zip(chords, drums).map { $0 + 0.6 * $1 }, 9, minor: true)
    }

    @Test func silenceHasNoKey() {
        #expect(KeyDetector.key(of: [Float](repeating: 0, count: 11025 * 40), sampleRate: 11025) == nil)
    }

    @Test func noiseHasNoKey() {
        var noise = Harmony.Noise(state: 3)
        let samples = (0..<(11025 * 40)).map { _ in 0.5 * noise.next() }
        #expect(KeyDetector.key(of: samples, sampleRate: 11025) == nil)
    }

    @Test func tooShortHasNoKey() {
        #expect(KeyDetector.key(of: Harmony.render([(9, true)], seconds: 5), sampleRate: 11025) == nil)
    }

    /// Six minutes à 11 025 Hz : doit rester bien sous 0,2 s en release (affiché ; vérifié seulement hors debug).
    @Test func timingOnSixMinutes() {
        let loop = Harmony.render([(9, true), (2, true), (4, true), (9, true)], seconds: 12)
        let samples = (0..<30).flatMap { _ in loop }
        let clock = ContinuousClock()
        var key: MusicalKey?
        let elapsed = clock.measure { key = KeyDetector.key(of: samples, sampleRate: 11025) }
        print("TONALITÉ 6 min : \(elapsed) → \(key?.classic ?? "nil")")
        #expect(key == MusicalKey(tonic: 9, isMinor: true))
        #if !DEBUG
        #expect(elapsed < .milliseconds(200))
        #endif
    }
}
