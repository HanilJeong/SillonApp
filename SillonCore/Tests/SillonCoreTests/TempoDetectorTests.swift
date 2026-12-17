import Foundation
import Testing
@testable import SillonCore

/// Signaux synthétisés : une grosse caisse (sinus grave qui descend), des charleys et caisses claires (bruit),
/// un pad d'accord continu et un peu de bruit de fond, pour ne pas se contenter de « clics » propres.
private enum Drums {
    enum Hit { case kick, hat, snare }

    struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(state >> 40) / Double(1 << 23)) - 1
        }
    }

    /// `bar` : (temps dans la mesure, coup). La mesure dure `barBeats` temps et se répète pendant `seconds`.
    static func render(
        bpm: Double, seconds: Double, sampleRate: Double = 11025,
        bar: [(Double, Hit)], barBeats: Double = 4, pad: Bool = true, noiseLevel: Float = 0.01
    ) -> [Float] {
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var noise = Noise(state: 42)
        let secondsPerBeat = 60 / bpm
        var barIndex = 0
        while Double(barIndex) * barBeats * secondsPerBeat < seconds {
            for (beat, hit) in bar {
                let start = Int(((Double(barIndex) * barBeats + beat) * secondsPerBeat * sampleRate).rounded())
                add(hit, at: start, to: &out, sampleRate: sampleRate, noise: &noise)
            }
            barIndex += 1
        }
        for i in 0..<count {
            var value = noiseLevel * noise.next()
            if pad {
                let t = Double(i) / sampleRate
                for f in [220.0, 261.63, 329.63] { value += Float(0.05 * sin(2 * .pi * f * t)) }
            }
            out[i] += value
        }
        return out
    }

    private static func add(_ hit: Hit, at start: Int, to out: inout [Float], sampleRate: Double, noise: inout Noise) {
        let length: Int
        switch hit {
        case .kick: length = Int(0.25 * sampleRate)
        case .hat: length = Int(0.04 * sampleRate)
        case .snare: length = Int(0.12 * sampleRate)
        }
        var phase = 0.0
        var previous: Float = 0
        for j in 0..<length where start + j < out.count {
            let t = Double(j) / sampleRate
            switch hit {
            case .kick:
                phase += 2 * .pi * (50 + 90 * exp(-t / 0.03)) / sampleRate
                out[start + j] += Float(0.8 * exp(-t / 0.1) * sin(phase))
            case .hat:
                let n = noise.next()
                out[start + j] += 0.8 * Float(exp(-t / 0.01)) * (n - previous) * 0.5   // passe-haut grossier
                previous = n
            case .snare:
                out[start + j] += 0.5 * Float(exp(-t / 0.04)) * noise.next()
                    + Float(0.3 * exp(-t / 0.05) * sin(2 * .pi * 190 * t))
            }
        }
    }

    /// Quatre temps sur quatre à la grosse caisse, charley à contretemps.
    static let house: [(Double, Hit)] = (0..<4).flatMap { [(Double($0), Hit.kick), (Double($0) + 0.5, .hat)] }
    /// Batterie drum & bass : grosse caisse sur 1 et sur le « et » de 3, caisse claire sur 2 et 4, charley en croches.
    static let drumAndBass: [(Double, Hit)] =
        [(0, .kick), (2.5, .kick), (1, .snare), (3, .snare)] + (0..<8).map { (Double($0) / 2, Hit.hat) }
    /// Hip-hop : caisse claire sur 2 et 4, grosse caisse syncopée, charley en croches.
    static let hipHop: [(Double, Hit)] =
        [(0, .kick), (1.5, .kick), (2.5, .kick), (1, .snare), (3, .snare)] + (0..<8).map { (Double($0) / 2, Hit.hat) }
}

@Suite("Tempo")
struct TempoDetectorTests {
    private func expectTempo(_ samples: [Float], _ expected: Double, sampleRate: Double = 11025, sourceLocation: SourceLocation = #_sourceLocation) {
        let bpm = TempoDetector.bpm(of: samples, sampleRate: sampleRate)
        #expect(bpm != nil && abs(bpm! - expected) <= 0.05, "attendu \(expected), obtenu \(String(describing: bpm))", sourceLocation: sourceLocation)
        if let bpm { print("tempo \(expected) → \(bpm)") }
    }

    @Test(arguments: [124.0, 128.0, 140.0])
    func houseTempo(bpm: Double) {
        expectTempo(Drums.render(bpm: bpm, seconds: 60, bar: Drums.house), bpm)
    }

    @Test func laGrilleTombeSurLesGrossesCaisses() throws {
        // Le rythme commence par une grosse caisse à l'instant 0 : le premier temps est là (ou un temps plus loin).
        let result = try #require(TempoDetector.analyze(Drums.render(bpm: 125, seconds: 60, bar: Drums.house), sampleRate: 11025))
        let beat = 60 / 125.0
        let error = min(result.firstBeat, beat - result.firstBeat)
        #expect(error < 0.02, "premier temps à \(result.firstBeat) s")
        #expect(result.confidence > 1)
    }

    @Test func laGrilleSeRameneAuDebutDuMorceau() {
        let grid = BeatGrid(firstBeat: 0.1, downbeat: 6)
        #expect(grid.downbeat == 2)
    }

    @Test func drumAndBass174() {
        expectTempo(Drums.render(bpm: 174, seconds: 60, bar: Drums.drumAndBass), 174)
    }

    @Test func hipHop90() {
        expectTempo(Drums.render(bpm: 90, seconds: 60, bar: Drums.hipHop), 90)
    }

    @Test func fractionalTempo() {
        expectTempo(Drums.render(bpm: 123.45, seconds: 60, bar: Drums.house), 123.45)
    }

    @Test func otherSampleRates() {
        expectTempo(Drums.render(bpm: 128, seconds: 40, sampleRate: 22050, bar: Drums.house), 128, sampleRate: 22050)
        expectTempo(Drums.render(bpm: 128, seconds: 40, sampleRate: 44100, bar: Drums.house), 128, sampleRate: 44100)
    }

    /// 70 BPM est hors de [78, 180[ : on attend le double, 140, que les charleys à contretemps soutiennent.
    @Test func slowTempoFoldsUp() {
        expectTempo(Drums.render(bpm: 70, seconds: 60, bar: Drums.house), 140)
    }

    @Test func silenceHasNoTempo() {
        #expect(TempoDetector.bpm(of: [Float](repeating: 0, count: 11025 * 60), sampleRate: 11025) == nil)
    }

    @Test func noiseHasNoTempo() {
        var noise = Drums.Noise(state: 7)
        let samples = (0..<(11025 * 60)).map { _ in 0.5 * noise.next() }
        #expect(TempoDetector.bpm(of: samples, sampleRate: 11025) == nil)
    }

    @Test func sustainedChordHasNoTempo() {
        let samples = Drums.render(bpm: 120, seconds: 60, bar: [])
        #expect(TempoDetector.bpm(of: samples, sampleRate: 11025) == nil)
    }

    @Test func tooShortHasNoTempo() {
        #expect(TempoDetector.bpm(of: Drums.render(bpm: 128, seconds: 5, bar: Drums.house), sampleRate: 11025) == nil)
    }

    /// Six minutes à 11 025 Hz : doit rester bien sous 0,2 s en release (affiché ; vérifié seulement hors debug).
    @Test func timingOnSixMinutes() {
        // 15 s = 32 temps à 128 BPM : un nombre entier d'échantillons, donc la boucle se répète sans décalage.
        let loop = Drums.render(bpm: 128, seconds: 15, bar: Drums.house)
        let samples = (0..<24).flatMap { _ in loop }
        let clock = ContinuousClock()
        var bpm: Double?
        let elapsed = clock.measure { bpm = TempoDetector.bpm(of: samples, sampleRate: 11025) }
        print("TEMPO 6 min : \(elapsed) → \(String(describing: bpm))")
        #expect(bpm != nil && abs(bpm! - 128) <= 0.05)
        #if !DEBUG
        #expect(elapsed < .milliseconds(200))
        #endif
    }
}
