import AudioToolbox
import AVFoundation
import os
import CSillonDecode

/// Le repère des paquets de son d'une platine, tenu sur le fil du son : il dit si un paquet est en cours de
/// calcul, et l'heure du moteur à la fin du dernier paquet. Le fil principal peut ainsi lire la position d'une
/// platine entre deux paquets, jamais au milieu, et savoir à quel instant elle vaut : c'est ce qui permet de
/// comparer deux platines à l'échantillon près.
final class RenderClock: Sendable {
    /// Impair pendant le calcul d'un paquet ; 0 tant que rien n'a été calculé.
    private let sequence = AtomicCounter()
    private let time = AtomicCounter()

    /// Fil du son : le calcul d'un paquet commence (avant de demander le son en amont)…
    func begin() {
        sequence.add(1)
    }

    /// …et finit ; `end` est l'heure du moteur, en échantillons, à la fin du paquet.
    func finish(at end: Int64) {
        time.store(end)
        sequence.add(1)
    }

    /// Fil principal : lit `body` entre deux paquets, avec l'heure du moteur à laquelle la lecture vaut.
    /// `nil` si un paquet était en cours de calcul (réessayer), ou si rien n'a encore été calculé.
    func read<Value>(_ body: () -> Value) -> (value: Value, time: Int64)? {
        let before = sequence.load()
        guard before > 0, before.isMultiple(of: 2) else { return nil }
        let value = body()
        let time = time.load()
        guard sequence.load() == before else { return nil }
        return (value, time)
    }

    /// Vrai si rien n'a encore été calculé.
    var isIdle: Bool { sequence.load() == 0 }

    /// Le nombre de paquets calculés ou en cours de calcul : le suivant portera ce numéro plus un.
    var startedPackets: Int { Int(sequence.load() + 1) / 2 }

    /// Fil du son, après `finish` : le numéro du paquet qui vient d'être calculé (le premier est le 1).
    var finishedPackets: Int { Int(sequence.load()) / 2 }
}

/// Les coupures du son d'une platine (pause, saut, changement de morceau), demandées par le fil principal et
/// adoucies sur le fil du son : voir `IsolatorKernel.soften`.
final class CutRequests: Sendable {
    /// Le nombre de coupures demandées.
    let count = AtomicCounter()
    /// La fin de la dernière coupure : son numéro (31 bits) puis le premier paquet de son (33 bits) où
    /// l'amont ne donne plus rien du son d'avant.
    let cleared = AtomicCounter()

    static func word(cut: UInt64, firstCleanPacket: Int) -> UInt64 {
        (cut & 0x7FFF_FFFF) << 33 | UInt64(firstCleanPacket) & 0x1_FFFF_FFFF
    }
}

/// L'égaliseur d'une platine : un isolateur trois bandes, comme sur une table DJ.
///
/// Le son est partagé en graves, médiums et aigus par deux filtres de croisement raides (Linkwitz-Riley,
/// 24 dB par octave), chaque bande a son volume, puis les trois sont remélangées. Potards au milieu, la somme
/// rend le son d'origine ; une bande coupée disparaît vraiment, sans entamer ses voisines (un filtre « en
/// plateau » poussé à la coupure, lui, emportait aussi les médiums).
///
/// Le volume de chaque bande et le gain glissent en quelques millisecondes : tourner un potard ne craque pas.
final class Isolator: @unchecked Sendable {
    /// Où les graves cèdent aux médiums, et les médiums aux aigus, en Hz.
    static let lowCrossover = 250.0
    static let highCrossover = 2500.0

    /// Ce que demandent les potards : volume de chaque bande et gain de la voie (1 = tel quel).
    struct Levels: Equatable {
        var low: Float = 1
        var mid: Float = 1
        var high: Float = 1
        var trim: Float = 1
    }

    /// Le nœud à brancher dans le moteur.
    let node: AVAudioUnitEffect
    private let targets: OSAllocatedUnfairLock<Levels>
    private let echoTargets: OSAllocatedUnfairLock<EchoKernel.Settings>
    private let cuts: CutRequests
    /// Le repère des paquets de son de la platine : tout ce qui est en amont (lecteur, vitesse) est calculé
    /// entre son début et sa fin.
    let clock: RenderClock

    /// Vrai si l'écho vient à la suite de l'égaliseur, dans le même nœud (platines du mixeur).
    let hasEcho: Bool

    init(echo: Bool = false) {
        hasEcho = echo
        IsolatorUnit.register()
        node = AVAudioUnitEffect(audioComponentDescription: IsolatorUnit.componentDescription)
        // Le moteur fabrique l'unité lui-même : on lui prend ses boîtes de réglages et son repère.
        let unit = node.auAudioUnit as? IsolatorUnit
        unit?.hasEcho = echo
        targets = unit?.kernel.targets ?? OSAllocatedUnfairLock(initialState: Levels())
        echoTargets = unit?.echo.targets ?? OSAllocatedUnfairLock(initialState: EchoKernel.Settings())
        cuts = unit?.kernel.cuts ?? CutRequests()
        clock = unit?.clock ?? RenderClock()
    }

    /// L'amont (le lecteur, le son sous la main) va être coupé net : ce qui sort s'éteint en quelques
    /// millisecondes au lieu de claquer. À appeler juste avant la coupure, et `endCut` juste après.
    func beginCut() {
        cuts.count.add(1)
    }

    /// L'amont est coupé : à partir du prochain paquet de son, il ne reçoit plus rien du son d'avant.
    func endCut() {
        let cut = UInt64(bitPattern: cuts.count.load())
        cuts.cleared.store(Int64(bitPattern: CutRequests.word(cut: cut, firstCleanPacket: clock.startedPackets + 1)))
    }

    var levels: Levels {
        get { targets.withLock { $0 } }
        set { targets.withLock { $0 = newValue } }
    }

    /// Les réglages de l'écho (sans effet sur une platine créée sans écho).
    var echo: EchoKernel.Settings {
        get { echoTargets.withLock { $0 } }
        set { echoTargets.withLock { $0 = newValue } }
    }
}

/// Le calcul, appelé par macOS sur le fil du son : ni attente, ni mémoire demandée en route.
final class IsolatorKernel: @unchecked Sendable {
    let targets = OSAllocatedUnfairLock(initialState: Isolator.Levels())

    private static let maxChannels = 2
    /// Par canal : 2 passe-bas (graves), 1 passe-tout (remet les graves en phase avec le reste),
    /// 2 passe-haut (le reste), puis 2 passe-bas (médiums) et 2 passe-haut (aigus) sur ce reste.
    private static let sections = 9
    /// Les cinq filtres différents : b0, b1, b2, a1, a2 chacun.
    private let coefficients = UnsafeMutablePointer<Double>.allocate(capacity: 5 * 5)
    /// Deux mémoires par filtre et par canal.
    private let state = UnsafeMutablePointer<Double>.allocate(capacity: maxChannels * sections * 2)
    /// Les volumes en cours de glissement (lus et écrits sur le fil du son seulement).
    private var current = Isolator.Levels()
    private var wanted = Isolator.Levels()
    private var smoothing: Float = 0.002

    // Les coupures sans clic (voir `soften`). Hormis `cuts`, tout ce qui suit n'est lu et écrit que sur le fil du son.
    let cuts = CutRequests()
    private var seenCuts: UInt64 = 0
    /// Vrai entre une coupure et le retour du son : rien de ce qui arrive ne passe.
    private var isMuted = false
    /// Vrai une fois la coupure levée par le fil principal : il reste alors `settling` échantillons à taire.
    private var isCleared = false
    private var settling = 0
    private var settleLength = 0
    /// Le dernier échantillon donné aux filtres, par canal.
    private let lastFed = UnsafeMutablePointer<Float>.allocate(capacity: maxChannels)
    /// Le raccord : l'écart, par canal, entre ce qui sortait et ce qui arrive, à l'instant où le son est coupé
    /// ou rendu. Il s'éteint en suivant `fade` (de 1 à 0, en arche de cosinus).
    private let bridge = UnsafeMutablePointer<Float>.allocate(capacity: maxChannels)
    private static let fadeCapacity = 2048
    private let fade = UnsafeMutablePointer<Float>.allocate(capacity: fadeCapacity)
    private var fadeLength = 0
    private var fadePosition = 0
    /// La durée d'un raccord (après une coupure, ou au départ en plein milieu d'une onde), en secondes.
    static let fadeTime = 0.005
    /// Après une coupure, l'amont (changement de fréquence, vitesse) rend encore un reste du son d'avant
    /// pendant 1 à 3 ms : rien ne passe pendant ce temps, compté large.
    static let settleTime = 0.012

    init() {
        coefficients.initialize(repeating: 0, count: 25)
        state.initialize(repeating: 0, count: Self.maxChannels * Self.sections * 2)
        lastFed.initialize(repeating: 0, count: Self.maxChannels)
        bridge.initialize(repeating: 0, count: Self.maxChannels)
        fade.initialize(repeating: 0, count: Self.fadeCapacity)
        prepare(sampleRate: 44_100)
    }

    deinit {
        coefficients.deallocate()
        state.deallocate()
        lastFed.deallocate()
        bridge.deallocate()
        fade.deallocate()
    }

    /// Calcule les filtres pour `sampleRate` et vide leurs mémoires. Jamais pendant le rendu.
    func prepare(sampleRate: Double) {
        func write(_ index: Int, _ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
            let c = coefficients + index * 5
            c[0] = b0 / a0; c[1] = b1 / a0; c[2] = b2 / a0; c[3] = a1 / a0; c[4] = a2 / a0
        }
        // Filtres de Butterworth du 2e ordre : deux à la suite font un Linkwitz-Riley du 4e ordre.
        for (slot, frequency) in [(0, Isolator.lowCrossover), (2, Isolator.highCrossover)] {
            let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
            let cosw = cos(w), alpha = sin(w) / 2.0.squareRoot()
            write(slot, (1 - cosw) / 2, 1 - cosw, (1 - cosw) / 2, 1 + alpha, -2 * cosw, 1 - alpha)          // passe-bas
            write(slot + 1, (1 + cosw) / 2, -(1 + cosw), (1 + cosw) / 2, 1 + alpha, -2 * cosw, 1 - alpha)   // passe-haut
            if slot == 2 { write(4, 1 - alpha, -2 * cosw, 1 + alpha, 1 + alpha, -2 * cosw, 1 - alpha) }      // passe-tout
        }
        // Un volume rejoint sa cible en ~10 ms.
        smoothing = Float(1 - exp(-1 / (0.003 * sampleRate)))
        fadeLength = min(Self.fadeCapacity, max(1, Int(Self.fadeTime * sampleRate)))
        for index in 0..<fadeLength { fade[index] = Float(0.5 * (1 + cos(Double.pi * Double(index) / Double(fadeLength)))) }
        settleLength = Int(Self.settleTime * sampleRate)
        reset()
        current = targets.withLock { $0 }
        wanted = current
    }

    func reset() {
        state.update(repeating: 0, count: Self.maxChannels * Self.sections * 2)
        // Le moteur est au repos, plus rien ne sonne : pas de raccord en cours, et le prochain son passe.
        lastFed.update(repeating: 0, count: Self.maxChannels)
        fadePosition = fadeLength
        isMuted = false
        seenCuts = UInt64(bitPattern: cuts.count.load())
    }

    /// Adoucit les coupures, sur place, avant les filtres. Arrêter un lecteur coupe le son net, en plein
    /// milieu d'une onde : une marche, qu'on entend comme un clic. Ici, à chaque coupure demandée par le fil
    /// principal (`Isolator.beginCut`), le silence prend la suite du dernier échantillon sorti, qui s'éteint en
    /// quelques millisecondes. Rien ne passe ensuite tant que l'amont peut rendre un reste du son d'avant ;
    /// puis le son revient, raccordé de la même façon s'il est déjà là. (Le départ, lui, est adouci à la
    /// source, avant la vitesse : voir `AVAudioPCMBuffer.removeStartStep`.)
    /// `packet` : le numéro du paquet de son en cours (celui de `RenderClock`).
    private func soften(_ channels: UnsafeMutableAudioBufferListPointer, frames: Int, packet: Int) {
        let count = min(channels.count, Self.maxChannels)
        let requested = UInt64(bitPattern: cuts.count.load())
        if requested != seenCuts {
            seenCuts = requested
            isCleared = false
            if !isMuted {
                isMuted = true
                for channel in 0..<Self.maxChannels { bridge[channel] = lastFed[channel] }
                fadePosition = 0
            }
        }
        if isMuted, !isCleared {
            // Le fil principal dit à partir de quel paquet l'amont ne reçoit plus rien du son d'avant.
            let cleared = UInt64(bitPattern: cuts.cleared.load())
            if cleared >> 33 == seenCuts & 0x7FFF_FFFF, UInt64(packet) >= cleared & 0x1_FFFF_FFFF {
                isCleared = true
                settling = settleLength
            }
        }
        // Le cas de tous les instants : le son passe, sans raccord en cours.
        guard isMuted || fadePosition < fadeLength else {
            if frames > 0 {
                for channel in 0..<count {
                    if let samples = channels[channel].mData?.assumingMemoryBound(to: Float.self) { lastFed[channel] = samples[frames - 1] }
                }
            }
            return
        }
        for frame in 0..<frames {
            if isMuted, isCleared {
                if settling > 0 {
                    settling -= 1
                } else {
                    // Le son revient : s'il est déjà là, il se raccorde à ce qui sortait.
                    isMuted = false
                    for channel in 0..<count {
                        if let samples = channels[channel].mData?.assumingMemoryBound(to: Float.self) { bridge[channel] = lastFed[channel] - samples[frame] }
                    }
                    fadePosition = 0
                }
            }
            let fading: Float = fadePosition < fadeLength ? fade[fadePosition] : 0
            if fadePosition < fadeLength { fadePosition += 1 }
            for channel in 0..<count {
                guard let samples = channels[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let value = (isMuted ? 0 : samples[frame]) + bridge[channel] * fading
                samples[frame] = value
                lastFed[channel] = value
            }
        }
    }

    /// Traite `frames` échantillons de chaque canal, sur place. `packet` : le numéro du paquet de son en cours.
    func process(_ channels: UnsafeMutableAudioBufferListPointer, frames: Int, packet: Int) {
        if let fresh = targets.withLockIfAvailable({ $0 }) { wanted = fresh }
        soften(channels, frames: frames, packet: packet)
        let c = coefficients
        let start = current
        var end = start
        for (channelIndex, buffer) in channels.enumerated() where channelIndex < Self.maxChannels {
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let z = state + channelIndex * Self.sections * 2
            var levels = start
            // Un filtre : forme directe II transposée. `slot` choisit les coefficients, `section` les mémoires.
            @inline(__always) func filter(_ x: Double, _ slot: Int, _ section: Int) -> Double {
                let k = c + slot * 5, m = z + section * 2
                let y = k[0] * x + m[0]
                m[0] = k[1] * x - k[3] * y + m[1]
                m[1] = k[2] * x - k[4] * y
                return y
            }
            for frame in 0..<frames {
                levels.low += (wanted.low - levels.low) * smoothing
                levels.mid += (wanted.mid - levels.mid) * smoothing
                levels.high += (wanted.high - levels.high) * smoothing
                levels.trim += (wanted.trim - levels.trim) * smoothing
                let x = Double(samples[frame])
                let low = filter(filter(filter(x, 0, 0), 0, 1), 4, 2)
                let rest = filter(filter(x, 1, 3), 1, 4)
                let mid = filter(filter(rest, 2, 5), 2, 6)
                let high = filter(filter(rest, 3, 7), 3, 8)
                samples[frame] = Float(low * Double(levels.low) + mid * Double(levels.mid) + high * Double(levels.high)) * levels.trim
            }
            // Un silence prolongé laisse des nombres minuscules dans les mémoires : ils coûtent cher à calculer.
            for index in 0..<(Self.sections * 2) where abs(z[index]) < 1e-30 { z[index] = 0 }
            end = levels
        }
        current = end
    }
}

/// L'enveloppe que macOS demande pour brancher un calcul maison dans le moteur audio.
final class IsolatorUnit: AUAudioUnit, @unchecked Sendable {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x7369_736F /* siso */,
        componentManufacturer: 0x5369_6C6C /* Sill */, componentFlags: 0, componentFlagsMask: 0)

    private static let registration: Void = {
        AUAudioUnit.registerSubclass(IsolatorUnit.self, as: componentDescription, name: "Sillon: Isolateur", version: 1)
    }()

    static func register() { registration }

    let kernel = IsolatorKernel()
    /// L'écho, à la suite de l'égaliseur : en service seulement si `hasEcho` (à régler avant le premier rendu).
    let echo = EchoKernel()
    var hasEcho = false
    let clock = RenderClock()
    private var inputBus: AUAudioUnitBus
    private var outputBus: AUAudioUnitBus
    private lazy var inputArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
    private lazy var outputArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    /// Là où arrive le son d'entrée (demandé au nœud d'avant à chaque rendu).
    private var pulled: AVAudioPCMBuffer?

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inputArray }
    override var outputBusses: AUAudioUnitBusArray { outputArray }
    override var canProcessInPlace: Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let format = outputBus.format
        guard inputBus.format == format, format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        pulled = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender)
        
        kernel.prepare(sampleRate: format.sampleRate)
        if hasEcho { echo.prepare(sampleRate: format.sampleRate) }
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        pulled = nil
    }

    override func reset() {
        super.reset()
        kernel.reset()
        echo.reset()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        let echo = self.echo
        let clock = self.clock
        return { [unowned self] _, timestamp, frameCount, _, outputData, _, pullInput in
            guard let pullInput, let pulled = self.pulled, frameCount <= pulled.frameCapacity else { return kAudioUnitErr_NoConnection }
            // Le son d'entrée arrive dans notre tampon.
            pulled.frameLength = frameCount
            let input = UnsafeMutableAudioBufferListPointer(pulled.mutableAudioBufferList)
            let byteSize = UInt32(frameCount) * UInt32(MemoryLayout<Float>.size)
            for index in 0..<input.count {
                input[index].mData = UnsafeMutableRawPointer(pulled.floatChannelData?[index])
                input[index].mDataByteSize = byteSize
            }
            var flags = AudioUnitRenderActionFlags()
            // Tout l'amont de la platine (lecteur, vitesse) est calculé pendant cette demande.
            clock.begin()
            let status = pullInput(&flags, timestamp, frameCount, 0, pulled.mutableAudioBufferList)
            clock.finish(at: Int64(timestamp.pointee.mSampleTime) + Int64(frameCount))
            guard status == noErr else { return status }
            // Puis il est traité là où la sortie l'attend (chez nous si elle n'a pas de tampon à elle).
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            for index in 0..<output.count {
                let source = input[min(index, input.count - 1)]
                if output[index].mData == nil {
                    output[index].mData = source.mData
                } else if output[index].mData != source.mData, let from = source.mData {
                    memcpy(output[index].mData, from, Int(byteSize))
                }
                output[index].mDataByteSize = byteSize
            }
            kernel.process(output, frames: Int(frameCount), packet: clock.finishedPackets)
            echo.process(output, frames: Int(frameCount))
            return noErr
        }
    }
}

/// Un entier partagé entre le fil du son et le fil principal, lu et écrit sans verrou ni allocation.
final class AtomicCounter: @unchecked Sendable {
    private let value: UnsafeMutablePointer<Int64>

    init() {
        value = .allocate(capacity: 1)
        value.initialize(to: 0)
    }

    deinit { value.deallocate() }

    func load() -> Int64 { sillon_atomic_load(value) }
    func store(_ newValue: Int64) { sillon_atomic_store(value, newValue) }
    func add(_ delta: Int64) { sillon_atomic_add(value, delta) }
}
