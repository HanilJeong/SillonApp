import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Un morceau d'une note continue : les échantillons `from..<from + frames` d'un la à 440 Hz (0,5) qui ne
/// s'arrête jamais. Deux morceaux écrits l'un après l'autre se raccordent donc sans saut, comme un album continu.
private func writeContinuous(from: Int, frames: Int, sampleRate: Double = 44_100, channels: AVAudioChannelCount = 2,
                             settings: [String: Any]? = nil, to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(channels) {
        for frame in 0..<frames {
            buffer.floatChannelData![channel][frame] = continuous(from + frame, sampleRate: sampleRate)
        }
    }
    try AVAudioFile(forWriting: url, settings: settings ?? format.settings).write(from: buffer)
}

/// Les formats de fichier d'une vraie bibliothèque : AIFF 16 bits et FLAC 16 bits, 44,1 kHz, stéréo.
@MainActor private let fileKinds: [(name: String, settings: [String: Any])] = [
    ("aiff", [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
              AVLinearPCMBitDepthKey: 16, AVLinearPCMIsBigEndianKey: true, AVLinearPCMIsFloatKey: false]),
    ("flac", [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16]),
]

private func continuous(_ frame: Int, sampleRate: Double = 44_100) -> Float {
    0.5 * Float(sin(2 * Double.pi * 440 * Double(frame) / sampleRate))
}

/// Le moteur hors ligne, avec le fil qui décode d'avance comme sur la carte son : c'est lui qui enchaîne.
@MainActor
private final class GaplessFixture {
    let sandbox = try! Sandbox()
    let engine = AudioEngine(mode: .offline(sampleRate: 44_100))
    let deck: Deck
    var finishedCount = 0
    var changes: [Int] = []
    /// Les échantillons déjà calculés.
    var rendered = 0
    var onChange: (() -> Void)?

    init() {
        engine.feedsOffline = true
        deck = engine.makeDeck()
        deck.onFinished = { [unowned self] in finishedCount += 1 }
        deck.onTrackChanged = { [unowned self] in
            changes.append(rendered)
            onChange?()
        }
    }

    func url(_ name: String) -> URL { sandbox.root.appending(path: name) }

    /// Le fil décode sur son propre fil, et les signaux passent par le fil principal : on leur laisse le temps.
    func settle(_ milliseconds: Int = 60) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    /// Calcule `frames` échantillons (canal gauche), par paquets de `step`, en laissant passer les signaux entre deux.
    func render(_ frames: Int, step: Int = 4096) async throws -> [Float] {
        var sound: [Float] = []
        var left = frames
        while left > 0 {
            let count = min(step, left)
            // Un peu plus d'un échantillon de marge : `render(seconds:)` arrondit vers le bas.
            let buffer = try engine.render(seconds: (Double(count) + 0.5) / 44_100)
            #expect(Int(buffer.frameLength) == count)
            sound += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count)
            rendered += count
            left -= count
            try await settle(step < 4096 ? 5 : 1)
        }
        return sound
    }
}

/// Le plus grand saut entre deux échantillons qui se suivent, sur `range`.
private func largestStep(_ sound: [Float], _ range: Range<Int>) -> Float {
    range.dropLast().map { abs(sound[$0 + 1] - sound[$0]) }.max() ?? 0
}

@MainActor
@Suite("Lecture sans blanc")
struct GaplessTests {
    static let lengthA = 52_000, lengthB = 50_000, lengthC = 47_000

    /// Le son d'un seul fichier qui contient la note entière : ce que l'enchaînement doit rendre, au son près.
    private func reference(frames: Int, render: Int, step: Int = 4096) async throws -> [Float] {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: frames, to: f.url("tout.wav"))
        try f.deck.load(f.url("tout.wav"))
        f.deck.play()
        try await f.settle()
        return try await f.render(render, step: step)
    }

    @Test("Deux fichiers de même format s'enchaînent sans trou ni saut : le son est celui d'un seul fichier, à l'échantillon près")
    func sansBlanc() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, to: f.url("a.wav"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, to: f.url("b.wav"))
        try f.deck.load(f.url("a.wav"))
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        let total = Self.lengthA + Self.lengthB
        let sound = try await f.render(total + 8820)
        let expected = try await reference(frames: total, render: total + 8820)
        // Le raccord tombe en pleine onde (0,5 × sin, ni à zéro ni au sommet) : un trou ou un départ adouci s'y verraient.
        #expect(abs(continuous(Self.lengthA)) > 0.1)
        let gap = zip(sound, expected).map { abs($0 - $1) }.max()!
        #expect(gap < 1e-5, "\(gap)")
        // La note seule bouge de 0,031 par échantillon au plus : rien de plus au raccord.
        #expect(largestStep(sound, (Self.lengthA - 2000)..<(Self.lengthA + 2000)) < 0.035)
        // Longueur exacte : le son s'arrête à la fin de B, sans les 64 échantillons de silence d'une fin.
        #expect(sound[(total - 300)..<total].map(abs).max()! > 0.3)
        let lastHeard = sound.lastIndex { abs($0) > 1e-3 } ?? 0
        #expect(lastHeard >= total - 1 && lastHeard <= total + 300, "\(lastHeard)")
        try await f.settle()
        #expect(f.changes.count == 1)
        #expect(f.finishedCount == 1)
    }

    @Test("En AIFF 16 bits comme en FLAC, l'enchaînement rend le son d'un seul fichier", arguments: 0..<2)
    func vraisFormats(kind: Int) async throws {
        let (name, settings) = fileKinds[kind]
        let total = Self.lengthA + Self.lengthB
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, settings: settings, to: f.url("a.\(name)"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, settings: settings, to: f.url("b.\(name)"))
        try f.deck.load(f.url("a.\(name)"))
        #expect(f.deck.prepareFollowing(f.url("b.\(name)")))
        f.deck.play()
        try await f.settle()
        let sound = try await f.render(total + 4410)
        let whole = GaplessFixture()
        try writeContinuous(from: 0, frames: total, settings: settings, to: whole.url("tout.\(name)"))
        try whole.deck.load(whole.url("tout.\(name)"))
        whole.deck.play()
        try await whole.settle()
        let expected = try await whole.render(total + 4410)
        let gap = zip(sound, expected).map { abs($0 - $1) }.max()!
        #expect(gap < 1e-5, "\(name) : \(gap)")
        try await f.settle()
        #expect(f.changes.count == 1)
    }

    @Test("Deux morceaux sans rapport : la marche du raccord est effacée, et le son reprend le sien en quelques millisecondes")
    func marcheAuRaccord() async throws {
        let f = GaplessFixture()
        // A finit à zéro (une note qui s'achève sur un passage par zéro) ; B commence au sommet de son onde.
        try writeContinuous(from: 0, frames: 44_100, to: f.url("a.wav"))
        try writeContinuous(from: 25, frames: Self.lengthB, to: f.url("b.wav"))
        #expect(abs(continuous(44_100)) < 0.001 && continuous(25) > 0.49)
        try f.deck.load(f.url("a.wav"))
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        let sound = try await f.render(44_100 + 8820)
        // Sans rien faire, le raccord sauterait de 0,5 d'un coup.
        #expect(largestStep(sound, 43_900..<44_600) < 0.04)
        // Passé l'adoucissement, c'est le son de B, intact, sans blanc : celui de B lu seul, 44 100 échantillons plus tôt.
        let alone = GaplessFixture()
        try writeContinuous(from: 25, frames: Self.lengthB, to: alone.url("b.wav"))
        try alone.deck.load(alone.url("b.wav"))
        alone.deck.play()
        try await alone.settle()
        let expected = try await alone.render(8820)
        let gap = (2205..<8820).map { abs(sound[44_100 + $0] - expected[$0]) }.max()!
        #expect(gap < 1e-3, "\(gap)")
    }

    @Test("« Morceau changé » arrive une fois, au raccord ; la position, la durée et les déplacements suivent alors B")
    func signalEtPosition() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, to: f.url("a.wav"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, to: f.url("b.wav"))
        try f.deck.load(f.url("a.wav"))
        f.deck.prepareFollowing(f.url("b.wav"))
        f.deck.play()
        try await f.settle()
        _ = try await f.render(Self.lengthA - 2048)
        #expect(f.changes.isEmpty)
        #expect(abs(f.deck.duration - Double(Self.lengthA) / 44_100) < 1e-9)
        _ = try await f.render(4096, step: 256)
        // Le signal suit le paquet qui contient le dernier échantillon de A (la fin d'aujourd'hui fait de même).
        #expect(f.changes.count == 1)
        let at = try #require(f.changes.first)
        #expect(at >= Self.lengthA && at <= Self.lengthA + 512, "\(at)")
        #expect(f.finishedCount == 0)
        #expect(abs(f.deck.duration - Double(Self.lengthB) / 44_100) < 1e-9)
        #expect(f.deck.playEnd == f.deck.duration)
        let heard = Double(f.rendered - Self.lengthA) / 44_100
        #expect(abs(f.deck.position - heard) < 0.001, "\(f.deck.position) / \(heard)")

        // Un déplacement juste après le raccord se fait dans B.
        f.deck.seek(to: 0.5)
        #expect(f.deck.position == 0.5)
        try await f.settle()
        let sound = try await f.render(4410)
        #expect(abs(f.deck.position - 0.6) < 0.001, "\(f.deck.position)")
        // Passé le départ adouci (5 ms), c'est le son de B à 0,5 s, comme sur une platine qui n'a lu que B.
        let other = GaplessFixture()
        try other.deck.load(f.url("b.wav"))
        other.deck.play()
        try await other.settle()
        _ = try await other.render(8192)
        other.deck.seek(to: 0.5)
        try await other.settle()
        let expected = try await other.render(4410)
        let drift = (882..<4410).map { abs(sound[$0] - expected[$0]) }.max()!
        #expect(drift < 1e-3, "\(drift)")
        _ = try await f.render(Self.lengthB / 2)
        try await f.settle()
        #expect(f.changes.count == 1 && f.finishedCount == 1)
    }

    @Test("Trois fichiers à la suite : deux raccords, un seul son continu")
    func troisALaSuite() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, to: f.url("a.wav"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, to: f.url("b.wav"))
        try writeContinuous(from: Self.lengthA + Self.lengthB, frames: Self.lengthC, to: f.url("c.wav"))
        try f.deck.load(f.url("a.wav"))
        f.deck.prepareFollowing(f.url("b.wav"))
        // Comme le lecteur : au premier changement, le suivant se prépare.
        f.onChange = { [unowned f] in
            if f.changes.count == 1 { #expect(f.deck.prepareFollowing(f.url("c.wav"))) }
        }
        f.deck.play()
        try await f.settle()
        let total = Self.lengthA + Self.lengthB + Self.lengthC
        // Les mêmes paquets que la référence : l'égaliseur lisse ses réglages paquet par paquet.
        var sound = try await f.render(512 * 110, step: 512)
        try await f.settle()
        sound += try await f.render(total + 4410 - sound.count, step: 512)
        let expected = try await reference(frames: total, render: total + 4410, step: 512)
        let gap = zip(sound, expected).map { abs($0 - $1) }.max()!
        #expect(gap < 1e-5, "\(gap)")
        try await f.settle()
        #expect(f.changes.count == 2 && f.finishedCount == 1)
        #expect(abs(f.deck.duration - Double(Self.lengthC) / 44_100) < 1e-9)
    }

    @Test("Une autre fréquence ou un autre nombre de canaux : la fin d'aujourd'hui, sans enchaînement")
    func formatsDifferents() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, to: f.url("a.wav"))
        try writeContinuous(from: 0, frames: 48_000, sampleRate: 48_000, to: f.url("b48.wav"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, channels: 1, to: f.url("bmono.wav"))
        try f.deck.load(f.url("a.wav"))
        #expect(!f.deck.prepareFollowing(f.url("b48.wav")))
        #expect(!f.deck.prepareFollowing(f.url("bmono.wav")))
        f.deck.play()
        try await f.settle()
        let sound = try await f.render(Self.lengthA + 8820)
        try await f.settle()
        #expect(f.changes.isEmpty && f.finishedCount == 1)
        #expect(!f.deck.isPlaying)
        #expect(((Self.lengthA + 882)..<sound.count).allSatisfy { abs(sound[$0]) < 1e-6 })
    }

    @Test("Une fin choisie sur A, ou un début choisi sur B : pas d'enchaînement (la coupure garde son fondu)")
    func bornes() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: Self.lengthA, to: f.url("a.wav"))
        try writeContinuous(from: Self.lengthA, frames: Self.lengthB, to: f.url("b.wav"))
        try f.deck.load(f.url("a.wav"), end: 1)
        #expect(!f.deck.prepareFollowing(f.url("b.wav")))
        try f.deck.load(f.url("a.wav"))
        #expect(!f.deck.prepareFollowing(f.url("b.wav"), start: 0.2))
        // Une fin choisie sur B ne gêne pas le raccord : c'est B qui s'éteindra à sa fin.
        #expect(f.deck.prepareFollowing(f.url("b.wav"), end: 0.8))
        f.deck.play()
        try await f.settle()
        let sound = try await f.render(Self.lengthA + 44_100)
        try await f.settle()
        #expect(f.changes.count == 1 && f.finishedCount == 1)
        #expect(f.deck.position == 0.8)
        let endOfB = Self.lengthA + 35_280
        #expect(((endOfB + 882)..<sound.count).allSatisfy { abs(sound[$0]) < 1e-6 })
    }

    @Test("Retirer le suivant à temps rend la fin d'aujourd'hui ; trop tard, la platine le dit et le raccord a lieu")
    func annuler() async throws {
        let f = GaplessFixture()
        // A dure 5 s : au départ, le suivant n'est pas encore programmé (il ne l'est qu'à 3 s de la fin).
        try writeContinuous(from: 0, frames: 220_500, to: f.url("a.wav"))
        try writeContinuous(from: 220_500, frames: Self.lengthB, to: f.url("b.wav"))
        try f.deck.load(f.url("a.wav"))
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        #expect(f.deck.cancelFollowing())
        let sound = try await f.render(220_500 + 8820)
        try await f.settle()
        #expect(f.changes.isEmpty && f.finishedCount == 1)
        #expect(((220_500 + 882)..<sound.count).allSatisfy { abs(sound[$0]) < 1e-6 })

        // Trop tard : à moins de 3 s de la fin, le premier paquet de B est déjà derrière A.
        try f.deck.load(f.url("a.wav"))
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        _ = try await f.render(176_400)
        try await f.settle()
        #expect(!f.deck.cancelFollowing())
        // Préparer autre chose est alors refusé aussi : c'est B qui vient.
        #expect(!f.deck.prepareFollowing(f.url("a.wav")))
        _ = try await f.render(44_100 + 8820)
        try await f.settle()
        #expect(f.changes.count == 1 && f.finishedCount == 1)
        #expect(abs(f.deck.duration - Double(Self.lengthB) / 44_100) < 1e-9)
    }

    @Test("Trop tard pour le retirer, le suivant peut encore être rendu muet : A finit entier, B ne s'entend pas, « morceau changé » vient")
    func rendreMuet() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: 220_500, to: f.url("a.wav"))
        try writeContinuous(from: 220_500, frames: Self.lengthB, to: f.url("b.wav"))
        try f.deck.load(f.url("a.wav"))
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        // À 1 s de la fin : B est déjà programmé derrière A.
        let before = try await f.render(176_400)
        try await f.settle()
        #expect(!f.deck.cancelFollowing())
        #expect(f.deck.silenceFollowing())
        #expect(!f.deck.silenceFollowing())
        let after = try await f.render(44_100 + 8820)
        try await f.settle()
        let sound = before + after
        // Le même A joué seul, sans suite préparée : le son doit être le même, A entier puis le silence.
        let alone = GaplessFixture()
        try writeContinuous(from: 0, frames: 220_500, to: alone.url("a.wav"))
        try alone.deck.load(alone.url("a.wav"))
        alone.deck.play()
        try await alone.settle()
        let reference = try await alone.render(sound.count)
        let gap = zip(sound, reference).map { abs($0 - $1) }.max()!
        #expect(gap < 1e-5, "\(gap)")
        #expect(f.changes.count == 1)

        // Trop près de la fin (moins de `silenceMargin`), la platine refuse : le suivant jouera, comme avant.
        let g = GaplessFixture()
        try writeContinuous(from: 0, frames: 220_500, to: g.url("a.wav"))
        try writeContinuous(from: 220_500, frames: Self.lengthB, to: g.url("b.wav"))
        try g.deck.load(g.url("a.wav"))
        #expect(g.deck.prepareFollowing(g.url("b.wav")))
        g.deck.play()
        try await g.settle()
        _ = try await g.render(220_500 - 4410)
        try await g.settle()
        #expect(!g.deck.silenceFollowing())
    }

    @Test("Un suivant qui ne s'ouvre pas, ou plus : la fin d'aujourd'hui, sans plantage")
    func suivantIllisible() async throws {
        let f = GaplessFixture()
        try writeContinuous(from: 0, frames: 220_500, to: f.url("a.wav"))
        try writeContinuous(from: 220_500, frames: Self.lengthB, to: f.url("b.wav"))
        try Data("pas du son".utf8).write(to: f.url("faux.wav"))
        try f.deck.load(f.url("a.wav"))
        #expect(!f.deck.prepareFollowing(f.url("faux.wav")))
        #expect(!f.deck.prepareFollowing(f.url("absent.wav")))
        // Préparé, puis disparu avant que le fil ne l'ouvre.
        #expect(f.deck.prepareFollowing(f.url("b.wav")))
        f.deck.play()
        try await f.settle()
        try FileManager.default.removeItem(at: f.url("b.wav"))
        let sound = try await f.render(220_500 + 8820)
        try await f.settle()
        #expect(f.changes.isEmpty && f.finishedCount == 1)
        #expect(((220_500 + 882)..<sound.count).allSatisfy { abs(sound[$0]) < 1e-6 })
    }

    @Test("La règle : même fréquence, mêmes canaux, ni fin choisie avant, ni début choisi après, ni boucle, vitesse normale")
    func regle() {
        func can(_ rate: Double = 44_100, _ channels: Int = 2, end: Bool = false, nextRate: Double = 44_100, nextChannels: Int = 2,
                 start: Bool = false, loop: Bool = false, speed: Float = 1) -> Bool {
            GaplessJoin.canChain(currentSampleRate: rate, currentChannels: channels, currentHasEnd: end,
                                 nextSampleRate: nextRate, nextChannels: nextChannels, nextHasStart: start, loopActive: loop, rate: speed)
        }
        #expect(can())
        #expect(can(48_000, 1, nextRate: 48_000, nextChannels: 1))
        #expect(!can(nextRate: 48_000))
        #expect(!can(nextChannels: 1))
        #expect(!can(end: true))
        #expect(!can(start: true))
        #expect(!can(loop: true))
        #expect(!can(speed: 1.02))
        #expect(!can(0, nextRate: 0))
    }
}

@Suite("Lecture sans blanc : la file")
struct GaplessQueueTests {
    private func queue(_ items: [Int64], at index: Int, repeat mode: RepeatMode = .off) -> PlayQueue {
        var queue = PlayQueue()
        queue.repeatMode = mode
        queue.start(items, at: index)
        return queue
    }

    @Test("Le suivant préparé est celui d'une fin naturelle : répétition, bout de la file, « arrêter après » compris")
    func suivant() {
        var stopAfter = StopAfterTrack()
        #expect(queue([1, 2, 3], at: 0).followingOnNaturalEnd(stopAfter: stopAfter) == 2)
        #expect(queue([1, 2, 3], at: 2).followingOnNaturalEnd(stopAfter: stopAfter) == nil)
        #expect(queue([1, 2, 3], at: 2, repeat: .all).followingOnNaturalEnd(stopAfter: stopAfter) == 1)
        #expect(queue([1, 2, 3], at: 1, repeat: .one).followingOnNaturalEnd(stopAfter: stopAfter) == 2)
        #expect(PlayQueue().followingOnNaturalEnd(stopAfter: stopAfter) == nil)
        // La file elle-même ne bouge pas.
        let untouched = queue([1, 2, 3], at: 0)
        _ = untouched.followingOnNaturalEnd(stopAfter: stopAfter)
        #expect(untouched.current == 1)
        stopAfter.toggle()
        #expect(queue([1, 2, 3], at: 0).followingOnNaturalEnd(stopAfter: stopAfter) == nil)
    }

    @Test("Un changement de la file pendant la préparation change le suivant")
    func changementPendantLaPreparation() {
        let stopAfter = StopAfterTrack()
        var q = queue([1, 2, 3], at: 0)
        q.playNext([9])
        #expect(q.followingOnNaturalEnd(stopAfter: stopAfter) == 9)
        q.removeUpcoming(at: [0])
        #expect(q.followingOnNaturalEnd(stopAfter: stopAfter) == 2)
        q.repeatMode = .one
        #expect(q.followingOnNaturalEnd(stopAfter: stopAfter) == 1)
        q.repeatMode = .off
        q.removeUpcoming()
        #expect(q.followingOnNaturalEnd(stopAfter: stopAfter) == nil)
    }

    @Test("Au raccord, la file avance comme à une fin naturelle")
    func avanceNaturelle() {
        var q = queue([1, 2, 3], at: 0)
        q.advance(toJoined: 2)
        #expect(q.items == [1, 2, 3] && q.current == 2)
        var wrap = queue([1, 2, 3], at: 2, repeat: .all)
        wrap.advance(toJoined: 1)
        #expect(wrap.current == 1 && wrap.items == [1, 2, 3])
        var same = queue([1, 2, 3], at: 1, repeat: .one)
        same.advance(toJoined: 2)
        #expect(same.current == 2 && same.items == [1, 2, 3])
    }

    @Test("Changée trop tard, la file garde le morceau qui joue, puis le changement comme fait juste après")
    func changementTropTard() {
        // « Lire ensuite » trop tard : 2 joue déjà ; 9 vient juste après lui.
        var q = queue([1, 2, 3], at: 0)
        q.playNext([9])
        q.advance(toJoined: 2)
        #expect(q.current == 2 && q.items == [1, 2, 9, 3])
        // 2 retiré trop tard : il joue quand même, une seule fois.
        var removed = queue([1, 2, 3], at: 0)
        removed.removeUpcoming(at: [0])
        removed.advance(toJoined: 2)
        #expect(removed.current == 2 && removed.items == [1, 2, 3])
        // Déplacé plus loin trop tard : il joue maintenant, et ne rejouera pas à sa nouvelle place.
        var moved = queue([1, 2, 3, 4], at: 0)
        moved.moveUpcoming(from: [0], to: 3)
        moved.advance(toJoined: 2)
        #expect(moved.current == 2 && moved.items == [1, 2, 3, 4])
        // Répétition coupée trop tard : le morceau rejoue une fois, puis la file reprend.
        var once = queue([1, 2, 3], at: 0, repeat: .one)
        once.repeatMode = .off
        once.advance(toJoined: 1)
        #expect(once.current == 1 && once.items == [1, 1, 2, 3])
        #expect(once.followingOnNaturalEnd(stopAfter: StopAfterTrack()) == 2)
        // Bout de la file, « tout répéter » coupé trop tard : le premier rejoue, puis la file finit.
        var end = queue([1, 2], at: 1, repeat: .all)
        end.repeatMode = .off
        end.advance(toJoined: 1)
        #expect(end.current == 1 && end.items == [1, 2, 1])
        #expect(end.followingOnNaturalEnd(stopAfter: StopAfterTrack()) == nil)
    }
}
