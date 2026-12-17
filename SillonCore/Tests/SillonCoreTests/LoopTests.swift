import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Un morceau de synthèse à 120 BPM : un temps tous les 0,5 s à partir de 0,2 s, chacun avec sa propre force
/// (le temps `k` a la force `0,1 × (k % 8 + 1)`), pour reconnaître d'où vient chaque temps entendu.
private func writeNumberedBeats(to url: URL, seconds: Double) throws {
    let rate = 44_100.0
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for i in 0..<Int(frames) {
        let t = Double(i) / rate
        var value = 0.0
        if t >= 0.2 {
            let beat = Int((t - 0.2) / 0.5)
            let since = (t - 0.2) - Double(beat) * 0.5
            if since < 0.15 { value = 0.1 * Double(beat % 8 + 1) * sin(2 * .pi * 110 * since) * exp(-since / 0.05) }
        }
        buffer.floatChannelData![0][i] = Float(value)
        buffer.floatChannelData![1][i] = Float(value)
    }
    try { try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer) }()
}

/// La crête de chaque temps entendu (fenêtre d'un temps, à partir de 0,2 s).
private func beatPeaks(_ buffer: AVAudioPCMBuffer, count: Int) -> [Float] {
    let rate = buffer.format.sampleRate
    let samples = buffer.floatChannelData![0]
    return (0..<count).map { beat in
        let from = Int((0.2 + Double(beat) * 0.5 - 0.01) * rate), to = min(from + Int(0.15 * rate), Int(buffer.frameLength))
        return (max(from, 0)..<to).map { abs(samples[$0]) }.max() ?? 0
    }
}

@MainActor
private final class LoopFixture {
    let sandbox = try! Sandbox()
    let engine = AudioEngine(mode: .offline(sampleRate: 44_100))
    let deck: Deck
    /// La crête d'un temps entendu pour chaque force du fichier (étalonnée sur une lecture sans boucle).
    let reference: [Float]

    init() throws {
        let url = sandbox.root.appending(path: "beats.wav")
        try writeNumberedBeats(to: url, seconds: 12)
        deck = engine.makeDeck(variableSpeed: true)
        try deck.load(url)
        deck.play()
        reference = beatPeaks(try engine.render(seconds: 4), count: 8)
        deck.pause()
        deck.seek(to: 0)
    }

    /// Calcule `seconds` secondes par paquets de 10 ms, comme une carte son : le relais entre les deux
    /// lecteurs de la platine (changement de boucle en pleine lecture) avance à chaque paquet.
    func renderSliced(seconds: Double) throws -> AVAudioPCMBuffer {
        try Self.renderSliced(engine, seconds: seconds)
    }

    static func renderSliced(_ engine: AudioEngine, seconds: Double) throws -> AVAudioPCMBuffer {
        let slices = Int((seconds / 0.01).rounded())
        let output = AVAudioPCMBuffer(pcmFormat: engine.avEngine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(slices * 441))!
        for _ in 0..<slices {
            let slice = try engine.render(seconds: 0.01)
            for channel in 0..<Int(output.format.channelCount) {
                memcpy(output.floatChannelData![channel] + Int(output.frameLength), slice.floatChannelData![channel],
                       Int(slice.frameLength) * MemoryLayout<Float>.size)
            }
            output.frameLength += slice.frameLength
        }
        return output
    }

    /// Le temps du fichier (0 à 7) dont la crête ressemble le plus à `peak`.
    func beat(ofPeak peak: Float) -> Int {
        reference.indices.min { abs(reference[$0] - peak) < abs(reference[$1] - peak) }!
    }
}

@MainActor
@Suite("Boucles")
struct LoopTests {
    private let grid = BeatTrack(grid: BeatGrid(firstBeat: 0.2, downbeat: 0), bpm: 120)!

    @Test("La boucle commence sur le temps qui vient de passer, ou sur le prochain à moins d'un huitième de temps")
    func debutSurLaGrille() {
        // Les temps tombent à 0,2 + 0,5 k.
        let early = MixMath.loopRange(on: grid, at: 1.3, length: 4, duration: 30)
        #expect(abs(early!.start - 1.2) < 1e-9 && abs(early!.end - 3.2) < 1e-9)
        #expect(abs(MixMath.loopRange(on: grid, at: 1.6, length: 1, duration: 30)!.start - 1.2) < 1e-9)
        // 1,66 : le temps de 1,7 est à 0,04 s, soit 0,08 temps.
        #expect(abs(MixMath.loopRange(on: grid, at: 1.66, length: 1, duration: 30)!.start - 1.7) < 1e-9)
        // Pile sur un temps.
        #expect(abs(MixMath.loopRange(on: grid, at: 1.7, length: 2, duration: 30)!.start - 1.7) < 1e-9)
    }

    @Test("La longueur est un nombre de temps, et la boucle ne sort pas du morceau")
    func longueurEtLimites() {
        for beats in [0.5, 1, 2, 4, 8, 16] {
            let range = MixMath.loopRange(on: grid, at: 5.3, length: beats, duration: 30)!
            #expect(abs((range.end - range.start) - beats * 0.5) < 1e-9, "\(beats)")
        }
        #expect(MixMath.loopRange(on: grid, at: 5.3, length: 16, duration: 8) == nil)
        // ÷2 et ×2 gardent le début.
        #expect(abs(MixMath.loopEnd(on: grid, start: 1.2, length: 2, duration: 30)! - 2.2) < 1e-9)
        #expect(abs(MixMath.loopEnd(on: grid, start: 1.2, length: 8, duration: 30)! - 5.2) < 1e-9)
        #expect(MixMath.loopEnd(on: grid, start: 1.2, length: 100, duration: 30) == nil)
    }

    @Test("Dans la boucle la position tourne, au-delà de la fin elle revient au début")
    func pliage() {
        let loop = DeckLoop(start: 1.2, end: 2.2)
        #expect(loop.fold(0.5) == 0.5 && loop.fold(2.1) == 2.1)
        #expect(abs(loop.fold(2.2) - 1.2) < 1e-9 && abs(loop.fold(3.5) - 1.5) < 1e-9)
    }

    @Test("La platine revient au début de la boucle, à l'échantillon près, et la position suit")
    func retourAuDebut() throws {
        let f = try LoopFixture()
        f.deck.setLoop(start: 1.2, end: 2.2)
        #expect(f.deck.loop == DeckLoop(start: 1.2, end: 2.2))
        f.deck.play()
        let sound = try f.engine.render(seconds: 7)
        // Les temps du fichier : 0, 1, 2, 3, puis la boucle (2, 3) à l'infini.
        let heard = beatPeaks(sound, count: 12).map(f.beat(ofPeak:))
        #expect(heard == [0, 1, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3])
        // 7 s écoulées : 1,2 + (7 − 1,2) mod 1 = 2,0.
        #expect(abs(f.deck.renderPosition - 2.0) < 0.03, "\(f.deck.renderPosition)")
        // Le tour dure exactement 1 s : le son d'une seconde à la suivante est le même, échantillon par échantillon.
        let rate = 44_100, samples = sound.floatChannelData![0]
        var worst: Float = 0
        for i in (4 * rate)..<(5 * rate) { worst = max(worst, abs(samples[i] - samples[i + rate])) }
        #expect(worst < 1e-4, "\(worst)")
    }

    @Test("Quitter la boucle : la lecture continue au-delà de la fin")
    func sortie() throws {
        let f = try LoopFixture()
        f.deck.setLoop(start: 1.2, end: 2.2)
        f.deck.play()
        // 3 s écoulées : en plein milieu du deuxième tour (position 2,0).
        _ = try f.engine.render(seconds: 3)
        f.deck.clearLoop()
        #expect(f.deck.loop == nil)
        let before = f.deck.position
        _ = try f.renderSliced(seconds: 2)
        #expect(f.deck.position > before + 1.5 && f.deck.position > 2.2, "\(before) -> \(f.deck.position)")
    }

    @Test("Une boucle plus courte ou plus longue, avec le même début")
    func moitieEtDouble() throws {
        let f = try LoopFixture()
        f.deck.setLoop(start: 1.2, end: 2.2)
        f.deck.play()
        _ = try f.engine.render(seconds: 3.2)
        // ÷2 : un seul temps, répété : le son se répète toutes les 0,5 s.
        f.deck.setLoop(start: 1.2, end: 1.7)
        let short = try f.renderSliced(seconds: 3)
        #expect(Self.worstGap(short, period: 22_050, from: 44_100, to: 3 * 44_100 - 22_050) < 1e-4)
        let position = f.deck.renderPosition
        #expect(position >= 1.2 && position < 1.7, "\(position)")
        // ×2 : de nouveau deux temps différents, qui se répètent toutes les secondes et pas plus souvent.
        f.deck.setLoop(start: 1.2, end: 2.2)
        let long = try f.renderSliced(seconds: 4)
        #expect(Self.worstGap(long, period: 44_100, from: 2 * 44_100, to: 3 * 44_100) < 1e-4)
        #expect(Self.worstGap(long, period: 22_050, from: 2 * 44_100, to: 3 * 44_100) > 0.05)
    }

    /// Le plus grand écart entre le son et le même son `period` échantillons plus tard, sur `from..<to`.
    private static func worstGap(_ buffer: AVAudioPCMBuffer, period: Int, from: Int, to: Int) -> Float {
        let samples = buffer.floatChannelData![0]
        return (from..<to).map { abs(samples[$0] - samples[$0 + period]) }.max() ?? 0
    }

    @Test("Poser, raccourcir, allonger, quitter une boucle en pleine lecture : aucune coupure, aucun décalage")
    func sansCoupure() throws {
        // Une note de 882 Hz : 50 échantillons par période. Les boucles durent un nombre entier de périodes :
        // tant que rien n'est coupé ni décalé, le son reste le même d'une période à la suivante.
        let sandbox = try Sandbox()
        let url = sandbox.root.appending(path: "note.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let note = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12 * 44_100)!
        note.frameLength = note.frameCapacity
        for i in 0..<Int(note.frameLength) {
            let value = Float(0.5 * sin(2 * Double.pi * Double(i % 50) / 50))
            note.floatChannelData![0][i] = value
            note.floatChannelData![1][i] = value
        }
        try { try AVAudioFile(forWriting: url, settings: format.settings).write(from: note) }()
        let engine = AudioEngine(mode: .offline(sampleRate: 44_100))
        let deck = engine.makeDeck(variableSpeed: true)
        try deck.load(url)
        deck.play()

        var sound: [Float] = []
        func render(_ seconds: Double) throws {
            let buffer = try LoopFixture.renderSliced(engine, seconds: seconds)
            sound += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        try render(1)
        // Posée devant la lecture : rien ne doit bouger.
        deck.setLoop(start: 2, end: 3)
        try render(1.5)
        #expect(abs(deck.renderPosition - 2.5) < 0.02, "\(deck.renderPosition)")
        // ÷2 alors qu'on est juste après la nouvelle fin : retour dans la boucle, à la même phase.
        deck.setLoop(start: 2, end: 2.5)
        try render(0.7)
        #expect(abs(deck.renderPosition - 2.2) < 0.02, "\(deck.renderPosition)")
        // ×2.
        deck.setLoop(start: 2, end: 3)
        try render(1)
        #expect(abs(deck.renderPosition - 2.2) < 0.02, "\(deck.renderPosition)")
        // Sortie : la lecture continue tout droit.
        deck.clearLoop()
        try render(1.5)
        #expect(abs(deck.renderPosition - 3.7) < 0.02, "\(deck.renderPosition)")

        // Après le départ (adouci sur quelques millisecondes), la note ne change plus.
        var worst: Float = 0, quietest: Float = 1
        for i in 4_410..<(sound.count - 50) {
            worst = max(worst, abs(sound[i] - sound[i + 50]))
            if i % 50 == 0 { quietest = min(quietest, sound[i..<(i + 50)].map(abs).max() ?? 0) }
        }
        #expect(worst < 2e-3, "\(worst)")
        #expect(quietest > 0.4, "\(quietest)")
    }

    @Test("Un saut hors de la boucle la quitte, un saut dedans la garde")
    func saut() throws {
        let f = try LoopFixture()
        f.deck.setLoop(start: 1.2, end: 2.2)
        f.deck.seek(to: 1.5)
        #expect(f.deck.loop != nil)
        f.deck.seek(to: 5)
        #expect(f.deck.loop == nil)
        f.deck.setLoop(start: 1.2, end: 2.2)
        try f.deck.load(f.sandbox.root.appending(path: "beats.wav"))
        #expect(f.deck.loop == nil)
    }

    @Test("Le tour de boucle est raccordé : la fin glisse vers le son qui précède le début")
    func raccord() throws {
        let sandbox = try Sandbox()
        let url = sandbox.root.appending(path: "ramp.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let ramp = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2000)!
        ramp.frameLength = 2000
        for i in 0..<2000 { ramp.floatChannelData![0][i] = Float(i) / 2000 }
        try { try AVAudioFile(forWriting: url, settings: format.settings).write(from: ramp) }()
        let file = try SoundFile(forReading: url)
        // La boucle va de 500 à 1500 : le paquet s'arrête à 1500, et doit finir sur l'échantillon 499.
        let tail = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1000)!
        file.framePosition = 500
        try file.read(into: tail, frameCount: 1000)
        DeckFeeder.splice(tail, before: 500, from: file)
        let samples = tail.floatChannelData![0]
        #expect(abs(samples[999] - 499.0 / 2000) < 1e-4)
        #expect(abs(samples[0] - 500.0 / 2000) < 1e-6 && abs(samples[800] - 1300.0 / 2000) < 1e-6)
    }
}
