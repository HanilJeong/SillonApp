import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Une note pure (un la à 440 Hz par défaut) écrite dans un vrai fichier WAV.
private func writeSine(seconds: Double, sampleRate: Double, channels: AVAudioChannelCount, frequency: Double = 440, to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * sampleRate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<Int(channels) {
        for frame in 0..<Int(frames) {
            buffer.floatChannelData![channel][frame] = 0.5 * Float(sin(2 * Double.pi * frequency * Double(frame) / sampleRate))
        }
    }
    try file.write(from: buffer)
}

/// Sous −120 dB : la traîne des filtres de l'égaliseur (quelques 1e-16 après un arrêt) n'est pas du son.
private let silence: Float = 1e-6

private func peak(_ buffer: AVAudioPCMBuffer) -> Float {
    var peak: Float = 0
    for channel in 0..<Int(buffer.format.channelCount) {
        for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(buffer.floatChannelData![channel][frame])) }
    }
    return peak
}

/// Le moteur hors ligne (jamais la vraie carte son), deux fichiers de test et un compteur fin de morceau.
@MainActor
private final class Fixture {
    let sandbox = try! Sandbox()
    let engine = AudioEngine(mode: .offline(sampleRate: 44_100))
    let deck: Deck
    let stereo: URL
    let mono48k: URL
    var finishedCount = 0

    init() throws {
        deck = engine.makeDeck()
        stereo = sandbox.root.appending(path: "stereo.wav")
        mono48k = sandbox.root.appending(path: "mono48k.wav")
        try writeSine(seconds: 1, sampleRate: 44_100, channels: 2, to: stereo)
        try writeSine(seconds: 0.5, sampleRate: 48_000, channels: 1, to: mono48k)
        deck.onFinished = { [unowned self] in finishedCount += 1 }
    }

    /// La fin de lecture passe par le fil principal : on lui laisse le temps d'arriver.
    func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }
}

@MainActor
@Suite("Audio")
struct AudioTests {

    @Test func apresLeChargementLaPlatineEstALArret() throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        #expect(abs(f.deck.duration - 1) < 0.001)
        #expect(f.deck.position == 0)
        #expect(!f.deck.isPlaying)
        #expect(peak(try f.engine.render(seconds: 0.1)) < silence)
    }

    @Test func laLectureFaitDuSonEtAvanceLaPosition() throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.play()
        let buffer = try f.engine.render(seconds: 0.25)
        #expect(peak(buffer) > 0.1)
        #expect(abs(f.deck.position - 0.25) < 0.02)
        #expect(f.deck.isPlaying)
    }

    @Test("Un fichier décodé par FFmpeg se lit sur la platine", arguments: ["tags.wma", "tags.wv"])
    func laPlatineLitUnFichierDeFFmpeg(name: String) throws {
        let f = try Fixture()
        try f.deck.load(TagReaderTests.fixture(name))
        #expect(abs(f.deck.duration - 0.5) < 0.1)
        f.deck.play()
        let buffer = try f.engine.render(seconds: 0.25)
        #expect(peak(buffer) > 0.1)
        #expect(abs(f.deck.position - 0.25) < 0.02)
    }

    @Test func leVisualiseurEntendCeQuiJoue() async throws {
        let f = try Fixture()
        // Même le volume à zéro : le visualiseur écoute avant le volume général.
        f.engine.volume = 0
        f.engine.startMetering()
        try f.deck.load(f.stereo)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.5)
        // La mesure arrive par un autre fil : on lui laisse un instant.
        for _ in 0..<50 where f.engine.spectrum.level == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(f.engine.spectrum.level > 0.3)
        f.engine.stopMetering()
        #expect(f.engine.spectrum == .silent)
    }

    @Test func lEgaliseurCoupeChaqueBande() throws {
        let f = try Fixture()
        let bass = f.sandbox.root.appending(path: "bass.wav"), treble = f.sandbox.root.appending(path: "treble.wav")
        try writeSine(seconds: 1, sampleRate: 44_100, channels: 2, frequency: 60, to: bass)
        try writeSine(seconds: 1, sampleRate: 44_100, channels: 2, frequency: 8000, to: treble)
        /// Le niveau une fois le filtre établi (on écarte le début).
        func level(_ file: URL) throws -> Float {
            try f.deck.load(file)
            f.deck.play()
            _ = try f.engine.render(seconds: 0.2)
            let level = peak(try f.engine.render(seconds: 0.3))
            f.deck.pause()
            return level
        }
        #expect(try level(bass) > 0.4)
        f.deck.setGain(Deck.killGain, for: .low)
        #expect(try level(bass) < 0.02)
        #expect(try level(treble) > 0.4)
        f.deck.setGain(Deck.killGain, for: .high)
        #expect(try level(treble) < 0.02)
        f.deck.setGain(0, for: .low)
        #expect(try level(bass) > 0.4)
        f.deck.setGain(40, for: .high)
        #expect(f.deck.gain(for: .high) == 6)
    }

    @Test("Chaque bande de l'égaliseur ne touche qu'elle : couper les graves laisse les médiums et les aigus entiers")
    func lEgaliseurNeToucheQueSaBande() throws {
        let f = try Fixture()
        let notes: [Double] = [60, 630, 1000, 8000]
        /// Le niveau de chaque note une fois le filtre établi.
        func levels() throws -> [Float] {
            try notes.map { hertz in
                let file = f.sandbox.root.appending(path: "note-\(Int(hertz)).wav")
                try writeSine(seconds: 1, sampleRate: 44_100, channels: 2, frequency: hertz, to: file)
                try f.deck.load(file)
                f.deck.play()
                _ = try f.engine.render(seconds: 0.2)
                let level = peak(try f.engine.render(seconds: 0.3))
                f.deck.pause()
                return level
            }
        }
        // Au neutre, l'égaliseur ne change rien : chaque note ressort à son niveau (0,5), à 1 % près.
        let flat = try levels()
        #expect(flat.allSatisfy { abs($0 - 0.5) < 0.005 }, "\(flat)")

        // Graves coupés : la note grave disparaît, tout le reste passe à 3 % près (0,25 dB).
        f.deck.setGain(Deck.killGain, for: .low)
        let noLow = try levels()
        #expect(noLow[0] < 0.005, "\(noLow)")
        #expect(zip(noLow, flat).dropFirst().allSatisfy { abs($0 - $1) < 0.03 * $1 }, "\(noLow)")
        f.deck.setGain(0, for: .low)

        // Médiums coupés : les notes du milieu disparaissent, le grave et l'aigu restent.
        f.deck.setGain(Deck.killGain, for: .mid)
        let noMid = try levels()
        #expect(noMid[1] < 0.03 && noMid[2] < 0.03, "\(noMid)")
        #expect(abs(noMid[0] - flat[0]) < 0.03 * flat[0] && abs(noMid[3] - flat[3]) < 0.03 * flat[3], "\(noMid)")
        f.deck.setGain(0, for: .mid)

        // Aigus coupés : seule la note aiguë disparaît.
        f.deck.setGain(Deck.killGain, for: .high)
        let noHigh = try levels()
        #expect(noHigh[3] < 0.005, "\(noHigh)")
        #expect(zip(noHigh, flat).dropLast().allSatisfy { abs($0 - $1) < 0.03 * $1 }, "\(noHigh)")
        f.deck.setGain(0, for: .high)

        // Le gain de la voie : +6 dB double le niveau partout, −6 dB le divise par deux.
        f.deck.trim = 6
        #expect(zip(try levels(), flat).allSatisfy { abs($0 / $1 - 1.995) < 0.03 })
        f.deck.trim = -6
        #expect(zip(try levels(), flat).allSatisfy { abs($0 / $1 - 0.501) < 0.01 })
    }

    @Test("Tourner un potard d'un coup ne fait pas de clic : le niveau glisse en quelques millisecondes")
    func lEgaliseurNeCliquePas() throws {
        let f = try Fixture()
        let bass = f.sandbox.root.appending(path: "bass.wav")
        try writeSine(seconds: 2, sampleRate: 44_100, channels: 2, frequency: 60, to: bass)
        try f.deck.load(bass)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.2)
        var sound: [Float] = []
        // Graves coupés d'un coup, puis rendus d'un coup, puis le gain de la voie poussé d'un coup.
        let moves: [() -> Void] = [{}, { f.deck.setGain(Deck.killGain, for: .low) }, { f.deck.setGain(0, for: .low) }, { f.deck.trim = 6 }]
        for move in moves {
            move()
            let chunk = try f.engine.render(seconds: 0.2)
            sound += UnsafeBufferPointer(start: chunk.floatChannelData![0], count: Int(chunk.frameLength))
        }
        // La note seule bouge de 0,0043 par échantillon (0,0085 à +6 dB) ; un clic serait un saut dix fois plus grand.
        let step = zip(sound, sound.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(step < 0.02, "\(step)")
        #expect(sound.suffix(4410).map(abs).max()! > 0.9)
    }

    @Test func laPauseFigeLaPositionEtReprendALEndroit() throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.25)
        f.deck.pause()
        let paused = f.deck.position
        #expect(!f.deck.isPlaying)
        #expect(peak(try f.engine.render(seconds: 0.2)) < silence)
        #expect(f.deck.position == paused)

        f.deck.play()
        #expect(peak(try f.engine.render(seconds: 0.1)) > 0.1)
        #expect(abs(f.deck.position - (paused + 0.1)) < 0.02)
    }

    @Test func unSeekPendantLaLectureNeDeclenchePasLaFin() async throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.25)
        f.deck.seek(to: 0.8)
        #expect(abs(f.deck.position - 0.8) < 0.02)
        try await f.settle()
        #expect(f.finishedCount == 0)

        _ = try f.engine.render(seconds: 0.3)
        try await f.settle()
        #expect(f.finishedCount == 1)
        #expect(!f.deck.isPlaying)
        #expect(f.deck.position == f.deck.duration)
    }

    @Test func jouerApresLaFinRepartDeZero() async throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.seek(to: 0.9)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.2)
        try await f.settle()
        #expect(f.finishedCount == 1)

        f.deck.play()
        #expect(f.deck.isPlaying)
        #expect(peak(try f.engine.render(seconds: 0.1)) > 0.1)
        #expect(abs(f.deck.position - 0.1) < 0.02)
    }

    @Test func chargerUnAutreFichierNeSignaleJamaisLaFinDuPremier() async throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.5)
        try f.deck.load(f.mono48k)
        #expect(!f.deck.isPlaying)
        _ = try f.engine.render(seconds: 1)
        try await f.settle()
        #expect(f.finishedCount == 0)
    }

    @Test func unFichierMono48kJoueALaBonneVitesse() async throws {
        let f = try Fixture()
        try f.deck.load(f.mono48k)
        #expect(abs(f.deck.duration - 0.5) < 0.001)
        f.deck.play()
        #expect(peak(try f.engine.render(seconds: 0.25)) > 0.1)
        #expect(abs(f.deck.position - 0.25) < 0.02)
        try await f.settle()
        #expect(f.finishedCount == 0)

        _ = try f.engine.render(seconds: 0.3)
        try await f.settle()
        #expect(f.finishedCount == 1)
        #expect(f.deck.position == f.deck.duration)
    }

    @Test func leVolumeAZeroFaitLeSilenceMaisLaPositionAvance() throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.engine.volume = 0
        f.deck.play()
        #expect(peak(try f.engine.render(seconds: 0.25)) < silence)
        #expect(abs(f.deck.position - 0.25) < 0.02)
    }

    /// La fréquence entendue, d'après le nombre de passages par zéro (le début, où les effets se mettent en route, est sauté).
    private func frequency(_ buffer: AVAudioPCMBuffer) -> Double {
        let samples = buffer.floatChannelData![0]
        let start = Int(buffer.format.sampleRate * 0.1)
        var crossings = 0
        for frame in (start + 1)..<Int(buffer.frameLength) where (samples[frame - 1] < 0) != (samples[frame] < 0) {
            crossings += 1
        }
        return Double(crossings) / 2 / (Double(Int(buffer.frameLength) - start) / buffer.format.sampleRate)
    }

    @Test func laVitesseAccelereLeMorceauEtMonteLaHauteur() throws {
        let f = try Fixture()
        try writeSine(seconds: 4, sampleRate: 44_100, channels: 2, to: f.sandbox.root.appending(path: "long.wav"))
        let deck = f.engine.makeDeck(variableSpeed: true)
        try deck.load(f.sandbox.root.appending(path: "long.wav"))
        deck.rate = 1.25
        deck.play()
        let buffer = try f.engine.render(seconds: 1)
        // La position compte en secondes du morceau : 1 seconde à +25 % en fait 1,25.
        #expect(abs(deck.position - 1.25) < 0.02)
        #expect(abs(frequency(buffer) - 550) < 15)
        // Une platine sans réglage de vitesse reste à 1.
        f.deck.rate = 1.25
        #expect(f.deck.rate == 1)
    }

    @Test func changerDeVitessePendantLaLectureGardeLaPosition() throws {
        let f = try Fixture()
        try writeSine(seconds: 4, sampleRate: 44_100, channels: 2, to: f.sandbox.root.appending(path: "long.wav"))
        let deck = f.engine.makeDeck(variableSpeed: true)
        try deck.load(f.sandbox.root.appending(path: "long.wav"))
        deck.play()
        _ = try f.engine.render(seconds: 0.5)
        deck.rate = 0.8
        _ = try f.engine.render(seconds: 0.5)
        #expect(abs(deck.position - 0.9) < 0.02)
        // À la pause, plus rien ne sort, même de l'avance prise par la vitesse.
        deck.pause()
        #expect(peak(try f.engine.render(seconds: 0.1)) < silence)
    }

    @Test func leScratchSuitLaMainEtSeTaitQuandElleSArrete() throws {
        let f = try Fixture()
        try writeSine(seconds: 4, sampleRate: 44_100, channels: 2, to: f.sandbox.root.appending(path: "long.wav"))
        let deck = f.engine.makeDeck(variableSpeed: true)
        try deck.load(f.sandbox.root.appending(path: "long.wav"))
        deck.seek(to: 2)
        deck.beginScratch(motor: false)
        #expect(deck.isScratching)
        // Le son autour de la position est décodé à part : on lui laisse le temps d'arriver.
        Thread.sleep(forTimeInterval: 0.3)
        // La main ramène le disque d'une seconde en arrière : on entend le son passer.
        deck.scratch(by: -1)
        #expect(peak(try f.engine.render(seconds: 0.3)) > 0.1)
        _ = try f.engine.render(seconds: 0.3)
        #expect(abs(deck.position - 1) < 0.01)
        // La main tient le disque immobile : silence.
        #expect(peak(try f.engine.render(seconds: 0.1)) < silence)
        // Au relâchement, la platine reste à l'arrêt là où est le disque.
        deck.endScratch()
        #expect(!deck.isScratching && !deck.isPlaying)
        #expect(abs(deck.position - 1) < 0.01)
    }

    @Test func balayerPendantLaLectureLaissePartirLeDisque() throws {
        let f = try Fixture()
        try writeSine(seconds: 4, sampleRate: 44_100, channels: 2, to: f.sandbox.root.appending(path: "long.wav"))
        let deck = f.engine.makeDeck(variableSpeed: true)
        try deck.load(f.sandbox.root.appending(path: "long.wav"))
        deck.rate = 1.1
        deck.play()
        _ = try f.engine.render(seconds: 0.5)
        deck.beginScratch(motor: true)
        Thread.sleep(forTimeInterval: 0.3)
        // Sans geste, le disque continue de tourner à sa vitesse ; un coup de 0,5 s en avant s'y ajoute.
        deck.scratch(by: 0.5)
        _ = try f.engine.render(seconds: 1)
        #expect(abs(deck.position - (0.55 + 1.1 + 0.5)) < 0.08)
        deck.endScratch()
        #expect(deck.isPlaying)
        #expect(abs(deck.rate - 1.1) < 0.001)
    }

    @Test func deuxPlatinesSeMelangentChacuneASonVolume() throws {
        let f = try Fixture()
        let other = f.engine.makeDeck()
        try f.deck.load(f.stereo)
        try other.load(f.stereo)
        f.deck.volume = 0
        other.volume = 0
        f.deck.play()
        other.play()
        #expect(peak(try f.engine.render(seconds: 0.2)) < silence)
        other.volume = 1
        #expect(peak(try f.engine.render(seconds: 0.2)) > 0.1)
    }

    @Test func chargerUnFichierQuiNEstPasDuSonEchoue() throws {
        let f = try Fixture()
        let text = f.sandbox.root.appending(path: "texte.wav")
        try Data("pas du son".utf8).write(to: text)
        #expect(throws: (any Error).self) { try f.deck.load(text) }
    }

    @Test func dechargerVideLaPlatine() throws {
        let f = try Fixture()
        try f.deck.load(f.stereo)
        f.deck.play()
        _ = try f.engine.render(seconds: 0.1)
        f.deck.unload()
        #expect(f.deck.duration == 0)
        #expect(!f.deck.isPlaying)
        #expect(peak(try f.engine.render(seconds: 0.1)) < silence)
    }
}

@Suite("Mesure du son pour le visualiseur")
struct AudioMeterTests {
    /// La bande qui contient `hertz`.
    func band(of hertz: Double) -> Int {
        Int(Double(AudioSpectrum.bandCount) * log(hertz / 40) / log(16_000 / 40))
    }

    @Test func unLa440SortDansSaBande() {
        let samples = (0..<2048).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 44_100)) }
        let spectrum = AudioMeter.spectrum(of: samples, sampleRate: 44_100, fft: Spectrum(size: 2048))
        let loudest = spectrum.bands.indices.max { spectrum.bands[$0] < spectrum.bands[$1] }!
        #expect(abs(loudest - band(of: 440)) <= 1)
        #expect(spectrum.bands[band(of: 8_000)] < 0.2)
        #expect(spectrum.level > 0.5)
        #expect(spectrum.waveform.count == AudioSpectrum.waveformCount)
        #expect(spectrum.bass < 0.3)
    }

    @Test func leSilenceResteAZero() {
        let spectrum = AudioMeter.spectrum(of: Array(repeating: 0, count: 2048), sampleRate: 44_100, fft: Spectrum(size: 2048))
        #expect(spectrum.bands.allSatisfy { $0 == 0 } && spectrum.level == 0)
    }
}

@Suite("Coupures et départs sans clic")
struct ClickTests {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    /// Le plus grand saut entre deux échantillons qui se suivent.
    private func largestStep(_ sound: [Float]) -> Float {
        zip(sound, sound.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    private func buffer(frames: Int, _ value: (Int) -> Float) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<2 {
            for frame in 0..<frames { buffer.floatChannelData![channel][frame] = value(frame) }
        }
        return buffer
    }

    @Test("Une coupure s'éteint au lieu de claquer, rien ne passe tant qu'elle dure, et le son revient sans saut")
    func uneCoupureNeClaquePas() {
        let kernel = IsolatorKernel()
        kernel.prepare(sampleRate: 44_100)
        var sound: [Float] = []
        // L'amont donne une note grave sans jamais s'arrêter : le pire cas, le son est encore là quand on coupe
        // (la note est alors à son sommet), et déjà là quand il revient.
        for number in 1...40 {
            if number == 15 {
                // Le fil principal coupe : l'amont ne reçoit plus rien du son d'avant à partir du paquet 16.
                kernel.cuts.count.add(1, ordering: .sequentiallyConsistent)
                kernel.cuts.cleared.store(CutRequests.word(cut: 1, firstCleanPacket: 16), ordering: .sequentiallyConsistent)
            }
            let packet = buffer(frames: 512) { 0.5 * Float(sin(2 * Double.pi * 60 * Double((number - 1) * 512 + $0) / 44_100)) }
            kernel.process(UnsafeMutableAudioBufferListPointer(packet.mutableAudioBufferList), frames: 512, packet: number)
            sound += UnsafeBufferPointer(start: packet.floatChannelData![0], count: 512)
        }
        // La note seule bouge de 0,0043 par échantillon ; une coupure nette serait ici un saut de 0,5.
        #expect(largestStep(sound) < 0.012, "\(largestStep(sound))")
        // Coupé au début du paquet 15 ; le son revient 12 ms après le début du paquet 16.
        let cut = 14 * 512, back = 15 * 512 + Int(IsolatorKernel.settleTime * 44_100)
        #expect(sound[(cut + 900)..<back].map(abs).max()! < 1e-5)
        #expect(sound[(back + 1000)...].map(abs).max()! > 0.45)
    }

    @Test("Un départ en plein milieu d'une onde part de zéro, et le son d'origine est là 5 ms plus tard")
    func unDepartEnPleinMilieuDUneOndeNeClaquePas() {
        // Une note grave prise à son sommet : telle quelle, elle commencerait par un saut de 0,5.
        func original(_ frame: Int) -> Float { 0.5 * Float(cos(2 * Double.pi * 60 * Double(frame) / 44_100)) }
        let start = buffer(frames: 4410, original)
        start.removeStartStep()
        let length = Int(IsolatorKernel.fadeTime * 44_100)
        for channel in 0..<2 {
            let sound = Array(UnsafeBufferPointer(start: start.floatChannelData![channel], count: 4410))
            #expect(sound[0] == 0)
            #expect(largestStep([0] + sound) < 0.01, "\(largestStep([0] + sound))")
            #expect((length..<4410).allSatisfy { sound[$0] == original($0) })
        }
    }

    @Test("Un morceau qui part de zéro n'est pas touché : l'attaque d'un kick posé sur le repère reste entière")
    func unDepartSurUneAttaqueResteIntact() {
        func original(_ frame: Int) -> Float { frame == 0 ? 0 : 0.9 * Float(exp(-Double(frame) / 300) * cos(Double(frame) / 4)) }
        let start = buffer(frames: 1024, original)
        start.removeStartStep()
        for channel in 0..<2 {
            #expect((0..<1024).allSatisfy { start.floatChannelData![channel][$0] == original($0) })
        }
    }

    @Test("Le son sous la main monte depuis zéro quand il arrive")
    func leSonSousLaMainMonteDepuisZero() {
        let source = ScratchSource(outputRate: 44_100)
        // Le disque tourne sous la main ; le morceau, ici, est un niveau constant.
        source.begin(at: 0, fileRate: 44_100, motor: 1)
        let output = buffer(frames: 4096) { _ in 0 }
        let list = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        // Le son décodé arrive un instant après le début du geste : d'ici là, rien ne sort.
        source.render(frames: 4096, into: list)
        #expect(output.floatChannelData![0][4095] == 0)
        source.provide(buffer(frames: 16_384) { _ in 0.5 }, startFrame: 0)
        source.render(frames: 4096, into: list)
        let sound = Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: 4096))
        #expect(largestStep([0] + sound) < 0.01, "\(largestStep([0] + sound))")
        #expect(sound[4095] > 0.45)
    }
}

/// Le moteur hors ligne et de quoi fabriquer une platine du mixeur. Créé dans chaque test, comme `Fixture` :
/// il disparaît ainsi sur le fil principal, à la fin du test.
@MainActor
private final class EffectFixture {
    let sandbox = try! Sandbox()
    let engine = AudioEngine(mode: .offline(sampleRate: 44_100))

    /// Une platine du mixeur qui joue `sound(échantillon)` pendant trois secondes.
    func deck(_ sound: (Int) -> Double) throws -> Deck {
        let url = sandbox.root.appending(path: "son.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 132_300)!
        buffer.frameLength = 132_300
        for channel in 0..<2 {
            for frame in 0..<132_300 { buffer.floatChannelData![channel][frame] = Float(sound(frame)) }
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let deck = engine.makeDeck(variableSpeed: true)
        try deck.load(url)
        return deck
    }

    /// Un dixième de seconde de note pure (bords adoucis), puis le silence.
    static func burst(_ frequency: Double) -> (Int) -> Double {
        { $0 < 4410 ? 0.5 * min(1, Double($0) / 88, Double(4410 - $0) / 88) * sin(2 * Double.pi * frequency * Double($0) / 44_100) : 0 }
    }

    func render(_ seconds: Double) throws -> [Float] {
        let buffer = try engine.render(seconds: seconds)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}

@MainActor
@Suite("Écho et réverbération")
struct EffectTests {
    /// Le niveau le plus fort entre deux instants, en secondes.
    private func peak(_ sound: [Float], _ from: Double, _ to: Double) -> Float {
        sound[Int(from * 44_100)..<Int(to * 44_100)].map(abs).max() ?? 0
    }

    @Test("L'écho répète le son sur le temps, moins fort à chaque retour, et le son direct baisse d'autant")
    func lEchoRepeteLeSon() throws {
        let f = EffectFixture()
        let deck = try f.deck(EffectFixture.burst(1000))
        // Potard à fond, temps de 0,4 s : un retour toutes les 0,3 s (3/4 de temps), 60 % repart à chaque fois.
        deck.setDelay(1, beat: 0.4)
        deck.play()
        let sound = try f.render(1)
        // Les niveaux de l'écho de macOS, que celui-ci remplace : mélange à puissance égale (0,5 × √½ = 0,354).
        #expect(abs(peak(sound, 0.01, 0.09) - 0.3536) < 0.004)
        #expect(abs(peak(sound, 0.31, 0.39) - 0.3517) < 0.004)
        #expect(abs(peak(sound, 0.61, 0.69) - 0.2099) < 0.004)
        #expect(peak(sound, 0.15, 0.28) < 1e-4)
        // L'indicateur de niveau de la voie entend le tout, effets compris.
        #expect(deck.readLevel().peak > 0.3)
    }

    @Test("Chaque retour de l'écho est plus sourd : les aigus s'éteignent plus vite que le reste")
    func lEchoPerdSesAigus() throws {
        let f = EffectFixture()
        let deck = try f.deck(EffectFixture.burst(12_000))
        deck.setDelay(1, beat: 0.4)
        deck.play()
        let sound = try f.render(1)
        #expect(abs(peak(sound, 0.01, 0.09) - 0.3536) < 0.004)
        #expect(abs(peak(sound, 0.31, 0.39) - 0.2378) < 0.004)
        #expect(abs(peak(sound, 0.61, 0.69) - 0.0960) < 0.004)
    }

    @Test("Potard à zéro, l'écho écoute déjà : ouvert après coup, il répète ce qui vient de jouer")
    func lEchoRepeteCeQuiVientDeJouer() throws {
        let f = EffectFixture()
        let deck = try f.deck(EffectFixture.burst(1000))
        deck.setDelay(0, beat: 0.4)
        deck.play()
        #expect(abs(peak(try f.render(0.2), 0.01, 0.09) - 0.5) < 0.004)
        deck.setDelay(1, beat: 0.4)
        #expect(peak(try f.render(0.3), 0.11, 0.19) > 0.3)
    }

    @Test("Ouvrir ou couper un effet d'un coup, ou changer de tempo avec l'écho, ne fait pas de clic")
    func lesEffetsNeCliquentPas() throws {
        let f = EffectFixture()
        let deck = try f.deck { 0.5 * sin(2 * Double.pi * 60 * Double($0) / 44_100) }
        deck.play()
        // Écho à fond d'un coup, tempo qui bouge, écho remis à zéro (double-clic), puis pareil pour la réverbération.
        let moves: [() -> Void] = [{}, { deck.setDelay(1, beat: 0.5) }, { deck.setDelay(1, beat: 0.47) }, { deck.setDelay(0, beat: 0.47) },
                                   { deck.setReverb(1) }, { deck.setReverb(0) }]
        var sound: [Float] = []
        for move in moves {
            move()
            sound += try f.render(0.4)
        }
        // La note seule bouge de 0,0043 par échantillon, un peu plus avec ses retours ; l'ancien écho sautait de 0,4.
        let step = zip(sound, sound.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(step < 0.03, "\(step)")
    }

    @Test("Une durée de temps impossible (pas un nombre, infinie, nulle) ne casse pas l'écho : le son continue")
    func uneDureeImpossibleNeCassePasLEcho() throws {
        let f = EffectFixture()
        let deck = try f.deck { 0.5 * sin(2 * Double.pi * 60 * Double($0) / 44_100) }
        deck.play()
        var sound: [Float] = []
        for beat in [Double.nan, .infinity, -.infinity, 0, 0.4] {
            deck.setDelay(1, beat: beat)
            sound += try f.render(0.2)
        }
        let isFinite = sound.allSatisfy { $0.isFinite }
        #expect(isFinite)
        #expect(peak(sound, 0.8, 1) > 0.1)
    }

    @Test("La réverbération laisse une traîne, et le son direct baisse quand on la monte")
    func laReverberationLaisseUneTraine() throws {
        let f = EffectFixture()
        let deck = try f.deck(EffectFixture.burst(1000))
        deck.setReverb(1)
        deck.play()
        let sound = try f.render(1)
        // À fond : 60 % d'effet, à puissance égale (0,5 × √0,4 = 0,316 pour le son direct).
        #expect(abs(peak(sound, 0.0005, 0.0055) - 0.32) < 0.01)
        #expect(peak(sound, 0.3, 0.6) > 0.05)
    }
}
