import AVFoundation

/// Les trois bandes de l'égaliseur, comme sur une table de mixage.
public enum EQBand: Int, CaseIterable, Sendable {
    case low, mid, high
}

/// Une boucle : le morceau repart de `start` quand la lecture atteint `end` (secondes du fichier).
public struct DeckLoop: Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    public var length: TimeInterval { end - start }

    /// La position de lecture qu'on entend quand le fichier « déroulé » (sans boucle) en serait à `time` :
    /// avant la fin, la même ; après, elle tourne dans la boucle.
    public func fold(_ time: TimeInterval) -> TimeInterval {
        time < end ? time : start + (time - start).truncatingRemainder(dividingBy: length)
    }
}

/// Une platine : lit un fichier audio.
@MainActor
public final class Deck {

    /// Vrai pendant la lecture (faux en pause, à l'arrêt, ou une fois le morceau fini).
    public private(set) var isPlaying = false

    /// La boucle en cours, ou `nil`. Le retour au début se fait dans la lecture du son, à l'échantillon près.
    public private(set) var loop: DeckLoop?

    /// Appelé (sur le fil principal) quand le morceau a été joué jusqu'au bout.
    /// Jamais appelé après `pause`, `seek`, `load` ou `unload`.
    public var onFinished: (() -> Void)?

    // La chaîne de la platine (lecteur → entrée → [vitesse →] égaliseur → mélangeur) est entièrement ici.
    private var player = AVAudioPlayerNode()
    /// Un second lecteur, au repos : quand la boucle change en pleine lecture, il prend le relais sans coupure (voir `handOver`).
    private var spare = AVAudioPlayerNode()
    /// Accepte le format de chaque fichier et le change en stéréo à la fréquence du moteur : la suite garde ainsi
    /// un format fixe (un effet ne peut pas changer de format pendant que le moteur tourne). Son volume est celui de la platine.
    private let input = AVAudioMixerNode()
    /// La vitesse comme sur une platine sans « Master Tempo » : le tempo et la hauteur bougent ensemble.
    /// Seulement sur les platines qui en ont besoin (le mini mix) : le lecteur principal n'en a pas.
    private let varispeed: AVAudioUnitVarispeed?
    /// L'égaliseur trois bandes et le gain de la voie ; sur les platines du mixeur, l'écho à sa suite.
    private let isolator: Isolator
    private var bandGains = [Float](repeating: 0, count: EQBand.allCases.count)
    private var trimGain: Float = 0
    private var delayAmount: Float = 0
    /// La réverbération, après l'égaliseur et l'écho : seulement sur les platines du mixeur. Elle ne rend que
    /// l'effet : `dry` et `wet` dosent le son direct et l'effet, `blend` les réunit. Le volume d'un mélangeur
    /// glisse, quand le réglage « mélange » de la réverbération saute (un clic à chaque mouvement du potard).
    private let reverb: AVAudioUnitReverb?
    private let dry: AVAudioMixerNode?
    private let wet: AVAudioMixerNode?
    private let blend: AVAudioMixerNode?
    private var reverbAmount: Float = 0
    /// Platines du mixeur : la voie (volume × crossfader) vient en dernier, après le gain, l'EQ et les effets,
    /// pour que l'indicateur de niveau montre le son avant la voie, comme sur une table DJ.
    private let channel: AVAudioMixerNode?
    private let meter: ChannelMeter?
    /// Platines du mixeur : le son « sous la main » quand on fait glisser la forme d'onde (scratch).
    private let scratchSource: ScratchSource?
    private var scratchNode: AVAudioSourceNode?
    /// Avant le scratch : la lecture et la vitesse, rendues au relâchement.
    private var scratchResume: (wasPlaying: Bool, rate: Float)?
    private weak var engine: AudioEngine?
    private var file: SoundFile?
    private var url: URL?
    /// Le fil qui décode le morceau en avance pendant la lecture sur la carte son.
    private var feeder: DeckFeeder?
    /// La boucle que suit le son en cours : celle demandée (`loop`), sauf pendant le court instant d'un relais.
    private var soundingLoop: DeckLoop?
    /// Le relais en cours entre les deux lecteurs.
    private var handOver: HandOver?
    private var connectedFormat: AVAudioFormat?
    /// Position (en secondes) d'où part le morceau programmé, ou position figée quand on ne joue pas.
    private var anchor: TimeInterval = 0
    /// L'échantillon du fichier d'où part le son programmé sur le lecteur.
    private var anchorFrame: AVAudioFramePosition = 0
    /// L'heure du moteur au dernier vidage de la vitesse (voir `SyncPoint.scheduleClock`).
    private var flushTime: Int64?
    /// Change à chaque load / seek / pause / unload : une fin de lecture périmée est ignorée.
    private var generation = 0
    /// L'instant du dernier départ de lecture (ou du dernier changement de vitesse), et la position d'alors.
    private var startedAt = ContinuousClock.now
    private var clockAnchor: TimeInterval = 0

    init(engine: AudioEngine, variableSpeed: Bool) {
        self.engine = engine
        varispeed = variableSpeed ? AVAudioUnitVarispeed() : nil
        isolator = Isolator(echo: variableSpeed)
        reverb = variableSpeed ? AVAudioUnitReverb() : nil
        dry = variableSpeed ? AVAudioMixerNode() : nil
        wet = variableSpeed ? AVAudioMixerNode() : nil
        blend = variableSpeed ? AVAudioMixerNode() : nil
        channel = variableSpeed ? AVAudioMixerNode() : nil
        meter = variableSpeed ? ChannelMeter() : nil
        scratchSource = variableSpeed ? ScratchSource(outputRate: engine.mix.outputFormat(forBus: 0).sampleRate) : nil
        engine.avEngine.attach(player)
        engine.avEngine.attach(spare)
        // Le lecteur au repos reste muet : son volume ne monte que pendant un relais.
        spare.volume = 0
        engine.avEngine.attach(input)
        let equalizer = isolator.node
        engine.avEngine.attach(equalizer)
        let format = AVAudioFormat(standardFormatWithSampleRate: engine.mix.outputFormat(forBus: 0).sampleRate, channels: 2)
        if let scratchSource, let format {
            // Une seconde entrée, muette tant qu'on ne scratche pas.
            let node = AVAudioSourceNode(format: format, renderBlock: Self.render(scratchSource))
            engine.avEngine.attach(node)
            engine.avEngine.connect(node, to: input, fromBus: 0, toBus: input.nextAvailableInputBus, format: format)
            scratchNode = node
        }
        if let varispeed {
            engine.avEngine.attach(varispeed)
            engine.avEngine.connect(input, to: varispeed, format: format)
            engine.avEngine.connect(varispeed, to: equalizer, format: format)
        } else {
            engine.avEngine.connect(input, to: equalizer, format: format)
        }
        if let reverb, let dry, let wet, let blend, let channel, let meter {
            for node in [reverb, dry, wet, blend, channel] { engine.avEngine.attach(node) }
            // Le son de l'égaliseur va à la fois tel quel vers `dry`, et dans la réverbération vers `wet`.
            engine.avEngine.connect(equalizer, to: [AVAudioConnectionPoint(node: dry, bus: 0), AVAudioConnectionPoint(node: reverb, bus: 0)],
                                    fromBus: 0, format: format)
            engine.avEngine.connect(reverb, to: wet, format: format)
            engine.avEngine.connect(dry, to: blend, format: format)
            engine.avEngine.connect(wet, to: blend, format: format)
            engine.avEngine.connect(blend, to: channel, format: format)
            engine.avEngine.connect(channel, to: engine.mix, format: format)
            blend.installTap(onBus: 0, bufferSize: 1024, format: nil, block: Self.tap(into: meter))
            reverb.loadFactoryPreset(.largeHall)
            reverb.wetDryMix = 100
            wet.outputVolume = 0
        } else {
            engine.avEngine.connect(equalizer, to: engine.mix, format: format)
        }
    }

    /// Le plus bas qu'une bande puisse descendre : la bande est alors coupée.
    public static let killGain: Float = -96

    /// Règle une bande de l'égaliseur, en dB : 0 la laisse telle quelle, `killGain` la coupe, +6 au plus.
    /// Graves sous 250 Hz, aigus au-dessus de 2,5 kHz, médiums entre les deux.
    public func setGain(_ gain: Float, for band: EQBand) {
        bandGains[band.rawValue] = min(max(gain, Self.killGain), 6)
        applyLevels()
    }

    public func gain(for band: EQBand) -> Float {
        bandGains[band.rawValue]
    }

    private func applyLevels() {
        func amplitude(_ decibels: Float) -> Float { decibels <= Self.killGain ? 0 : pow(10, decibels / 20) }
        isolator.levels = Isolator.Levels(low: amplitude(bandGains[EQBand.low.rawValue]), mid: amplitude(bandGains[EQBand.mid.rawValue]),
                                          high: amplitude(bandGains[EQBand.high.rawValue]), trim: pow(10, trimGain / 20))
    }

    /// L'écho, de 0 (coupé) à 1 : plus on tourne, plus il est fort et plus il se répète.
    /// `beat` : la durée d'un temps qu'on entend, en secondes ; l'écho tombe sur les temps (3/4 de temps, comme sur une table DJ).
    public func setDelay(_ amount: Float, beat: TimeInterval) {
        guard isolator.hasEcho else { return }
        delayAmount = min(max(amount, 0), 1)
        isolator.echo = EchoKernel.Settings(mix: delayAmount * 0.5, feedback: 0.15 + delayAmount * 0.45, time: beat * 0.75)
    }

    /// Vrai si l'écho ou la réverbération est en service : son reste doit pouvoir finir de sonner après l'arrêt.
    var hasEffectTail: Bool {
        delayAmount > 0.001 || reverbAmount > 0.001
    }

    /// Vide l'égaliseur, l'écho et la réverbération (moteur au repos) : rien de l'ancien son ne reste dedans.
    func clearEffects() {
        isolator.node.reset()
        reverb?.reset()
    }

    /// La réverbération, de 0 (coupée) à 1.
    public func setReverb(_ amount: Float) {
        guard let dry, let wet else { return }
        reverbAmount = min(max(amount, 0), 1)
        // Le même dosage que le réglage « mélange » de la réverbération (à puissance égale) : 60 % d'effet au plus.
        let mix = reverbAmount * 0.6
        dry.outputVolume = (1 - mix).squareRoot()
        wet.outputVolume = mix.squareRoot()
    }

    /// La vitesse de lecture : 1 normale, 1,08 pour +8 %, bornée entre 0,5 et 2. Toujours 1 sur une platine sans réglage de vitesse.
    public var rate: Float {
        get { scratchResume?.rate ?? varispeed?.rate ?? 1 }
        set {
            guard let varispeed else { return }
            let rate = min(max(newValue, 0.5), 2)
            // Sous la main, la vitesse est celle de la main : la nouvelle sera prise au relâchement.
            if isScratching { scratchResume?.rate = rate; return }
            guard rate != varispeed.rate else { return }
            // L'horloge de secours repart de la position actuelle, à la nouvelle vitesse.
            if isPlaying {
                clockAnchor = clockPosition
                startedAt = .now
            }
            varispeed.rate = rate
        }
    }

    /// Le bloc appelé par macOS à chaque paquet de son, sur un fil audio : il ne doit pas appartenir au fil principal.
    nonisolated private static func tap(into meter: ChannelMeter) -> AVAudioNodeTapBlock {
        { buffer, _ in meter.process(buffer) }
    }

    nonisolated private static func render(_ source: ScratchSource) -> AVAudioSourceNodeRenderBlock {
        { _, _, frameCount, audioBufferList in
            source.render(frames: Int(frameCount), into: UnsafeMutableAudioBufferListPointer(audioBufferList))
            return noErr
        }
    }

    // MARK: - Scratch

    /// On a la main sur le disque : la forme d'onde suit la main, en avant comme en arrière.
    public private(set) var isScratching = false

    /// Pose la main sur le disque. `motor` : le disque continue de tourner sous la main à sa vitesse
    /// (on le pousse ou le retient, pour un balayage du trackpad) ; sinon il s'arrête tant que la main ne bouge pas.
    public func beginScratch(motor: Bool) {
        guard let scratchSource, let file, let url, !isScratching else { return }
        // Le disque glisse librement, en arrière aussi : le plus simple est de quitter la boucle.
        loop = nil
        let wasPlaying = isPlaying
        let here = position
        scratchResume = (wasPlaying, rate)
        isScratching = true
        if wasPlaying { stop() }
        // Sous la main, le son va à la vitesse de la main : pas de tempo en plus.
        varispeed?.rate = 1
        let fileRate = file.processingFormat.sampleRate
        scratchSource.begin(at: here * fileRate, fileRate: fileRate,
                            motor: motor && wasPlaying ? Double(scratchResume?.rate ?? 1) : 0)
        // Le son autour de la position, décodé à part (quelques centièmes de seconde) : 30 s de chaque côté.
        let start = max(0, here - 30), length = min(60, duration - start)
        DispatchQueue.global(qos: .userInteractive).async {
            guard let reader = try? SoundFile(forReading: url),
                  let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(length * fileRate) + 1)
            else { return }
            reader.framePosition = AVAudioFramePosition(start * fileRate)
            try? reader.read(into: buffer, frameCount: AVAudioFrameCount(length * fileRate))
            scratchSource.provide(buffer, startFrame: start * fileRate)
        }
        engine?.refreshRunning()
    }

    /// La main a bougé : `seconds` en avant (négatif : en arrière).
    public func scratch(by seconds: TimeInterval) {
        guard isScratching, let file else { return }
        scratchSource?.move(by: seconds * file.processingFormat.sampleRate, limit: Double(file.length))
    }

    /// La main lâche le disque : la lecture reprend là où il est, si elle était en cours.
    public func endScratch() {
        guard let scratchSource, isScratching, let file else { return }
        // Le son sous la main s'arrête net : il s'éteint en douceur (voir `stop`).
        isolator.beginCut()
        let head = scratchSource.end() / file.processingFormat.sampleRate
        isolator.endCut()
        isScratching = false
        anchor = min(max(head, 0), duration)
        let resume = scratchResume
        scratchResume = nil
        varispeed?.rate = resume?.rate ?? 1
        if resume?.wasPlaying == true { start() } else { engine?.refreshRunning() }
    }

    /// Volume de la platine, de 0 à 1 (le volume général est celui du moteur).
    public var volume: Float {
        get { (channel ?? input).outputVolume }
        set { (channel ?? input).outputVolume = min(max(newValue, 0), 1) }
    }

    /// Le gain (trim) avant l'égaliseur, en dB : 0 ne change rien, de −24 à +12.
    public var trim: Float {
        get { trimGain }
        set {
            trimGain = min(max(newValue, -24), 12)
            applyLevels()
        }
    }

    /// Le niveau du son avant la voie (gain, EQ et effets compris), depuis la dernière lecture :
    /// crête et moyenne de 0 à 1 (1 = 0 dBFS), et `clipped` si le son a atteint 0 dBFS.
    /// Toujours nul sur une platine sans mixeur.
    public func readLevel() -> (peak: Float, rms: Float, clipped: Bool) {
        meter?.read() ?? (0, 0, false)
    }

    /// Durée du fichier chargé, en secondes (0 si rien n'est chargé).
    public var duration: TimeInterval {
        guard let file else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Position de lecture, en secondes : ce qu'on entend à l'instant. Le moteur calcule le son par paquets
    /// (23 ms) ; entre deux paquets, la position avance à la vitesse de la platine, sans marches.
    public var position: TimeInterval {
        let (position, isRunning) = renderState
        guard isRunning, let elapsed = engine?.secondsSinceLastRender else { return position }
        // Dans une boucle, la position revient en arrière au tour : pas de plancher à la position de départ.
        return min(max(fold(position + elapsed * Double(rate)), soundingLoop == nil ? anchor : 0), duration)
    }

    /// `time` ramené dans la boucle si on a dépassé sa fin.
    private func fold(_ time: TimeInterval) -> TimeInterval { soundingLoop?.fold(time) ?? time }

    /// Position au dernier paquet de son calculé : toutes les platines du moteur y sont au même instant,
    /// ce qui permet de les comparer à l'échantillon près (voir `syncPoint`, qui dit aussi à quel instant elle vaut).
    public var renderPosition: TimeInterval { renderState.position }

    private var renderState: (position: TimeInterval, isRunning: Bool) {
        if isScratching, let scratchSource, let file {
            return (min(max(scratchSource.head / file.processingFormat.sampleRate, 0), duration), false)
        }
        // Un lecteur que le moteur n'a pas encore fait tourner n'a pas d'heure valable.
        guard isPlaying, let time = player.lastRenderTime, time.isSampleTimeValid,
              let played = player.playerTime(forNodeTime: time), played.sampleTime >= 0 else { return (anchor, false) }
        return (min(max(fold(anchor + Double(played.sampleTime) / played.sampleRate), 0), duration), true)
    }

    /// Charge un fichier, à l'arrêt, position 0. Remplace le fichier précédent. Lance une erreur si le fichier est illisible.
    public func load(_ url: URL) throws {
        let newFile = try SoundFile(forReading: url)
        if isScratching { endScratch() }
        stop()
        file = newFile
        self.url = url
        loop = nil
        anchor = 0
        // Une autre fréquence ou un autre nombre de canaux demande une nouvelle connexion, sinon le morceau jouerait à la mauvaise vitesse.
        if newFile.processingFormat != connectedFormat, let engine {
            for node in [player, spare] {
                engine.avEngine.disconnectNodeOutput(node)
                engine.avEngine.connect(node, to: input, format: newFile.processingFormat)
            }
            connectedFormat = newFile.processingFormat
        }
    }

    public func play() {
        // Sous la main : la lecture reprendra au relâchement.
        if isScratching { scratchResume?.wasPlaying = true; return }
        guard file != nil, !isPlaying else { return }
        if anchor >= duration { anchor = 0 }
        start()
    }

    public func pause() {
        if isScratching { scratchResume?.wasPlaying = false; return }
        guard isPlaying else { return }
        anchor = position
        stop()
    }

    /// Va à `time` (borné entre 0 et la durée), en gardant l'état lecture / pause.
    /// Un saut hors de la boucle la quitte.
    public func seek(to time: TimeInterval) {
        if let loop, !(time >= loop.start && time < loop.end) { self.loop = nil }
        jump(to: time)
    }

    private func jump(to time: TimeInterval) {
        let wasPlaying = isPlaying
        stop()
        anchor = min(max(time, 0), duration)
        if wasPlaying { start() }
    }

    // MARK: - Boucle

    /// Lance une boucle de `start` à `end` (secondes du fichier ; `nil` si elles sont hors du morceau). La lecture
    /// n'est pas déplacée, sauf si elle est déjà au-delà de la fin (elle revient alors dans la boucle, à la même
    /// phase). Le moteur fournit le son de la boucle en avance : en pleine lecture, un second lecteur prend le
    /// relais avec le son de la boucle, sans coupure (voir `handOver`).
    public func setLoop(start: TimeInterval, end: TimeInterval) {
        guard let file, !isScratching else { return }
        // Calée sur des échantillons entiers : la longueur de la boucle est exacte.
        let rate = file.processingFormat.sampleRate
        let snappedStart = (start * rate).rounded() / rate, snappedEnd = (end * rate).rounded() / rate
        guard snappedStart >= 0, snappedEnd > snappedStart, snappedEnd <= duration else { return }
        let here = position
        let loop = DeckLoop(start: snappedStart, end: snappedEnd)
        self.loop = loop
        relaunch(at: loop.fold(here))
    }

    /// Sort de la boucle : la lecture continue au-delà de sa fin.
    public func clearLoop() {
        guard loop != nil else { return }
        let here = position
        loop = nil
        relaunch(at: here)
    }

    /// Fait suivre au son la boucle demandée. En lecture, par un relais sans coupure ; s'il est impossible, en
    /// relançant la lecture à `time` (l'ancien son s'éteint en quelques millisecondes). À l'arrêt, se place.
    private func relaunch(at time: TimeInterval) {
        guard isPlaying else { anchor = min(max(time, 0), duration); return }
        // Un relais est en cours : il se termine, puis un autre suit la boucle demandée (voir `stepHandOver`).
        if handOver != nil { return }
        if !beginHandOver() { jump(to: time) }
    }

    // MARK: - Relais

    /// Le lecteur a toujours quelques secondes de son programmées, qu'on ne peut pas lui retirer sans l'arrêter :
    /// un trou. Pour changer de boucle sans coupure, le nouveau son est préparé sur le second lecteur, muet,
    /// et lancé à l'échantillon près là où en sera le premier un instant plus tard. Les deux jouent alors le
    /// même son, en phase : un fondu croisé de quelques millisecondes passe de l'un à l'autre sans s'entendre.
    private struct HandOver {
        let incoming: AVAudioPlayerNode
        let feeder: DeckFeeder?
        let startFrame: AVAudioFramePosition
        /// L'heure du second lecteur à laquelle il part.
        let startClock: Int64
        let loop: DeckLoop?
        /// Après le passage : le lecteur qui s'éteint, et le fil qui le nourrissait.
        var outgoing: (player: AVAudioPlayerNode, feeder: DeckFeeder?)?
        /// Avant le passage : le nombre de fois où le second lecteur n'était pas encore parti.
        var waits = 0
        /// Après le passage : la marche du fondu, et le paquet de son à attendre avant la suivante.
        var step = 0
        var nextStepPacket = 0
        let task: Task<Void, Never>?
    }

    /// L'avance prise pour préparer le nouveau son, en secondes.
    private static let handOverLead: TimeInterval = 0.1

    /// Prépare le relais vers la boucle demandée. Faux si rien n'a été fait (le son ne sort pas encore, fin du morceau…).
    private func beginHandOver() -> Bool {
        guard let file, !isScratching else { return false }
        let incoming = spare
        let outgoing = player
        // Les deux lecteurs lus entre deux paquets de son : où en est le premier (en échantillons joués), l'heure du second.
        var read: (played: Int64?, clock: Int64?)?
        for _ in 0..<40 where read == nil {
            read = isolator.clock.read {
                let played = outgoing.lastRenderTime.flatMap { outgoing.playerTime(forNodeTime: $0) }?.sampleTime
                return (played, incoming.lastRenderTime.flatMap { $0.isSampleTimeValid ? $0.sampleTime : nil })
            }?.value
            if read == nil {
                if isolator.clock.isIdle { return false }
                usleep(100)
            }
        }
        guard let read, let played = read.played, played >= 0, let clock = read.clock else { return false }
        let sampleRate = file.processingFormat.sampleRate
        // Tout se compte en échantillons entiers du fichier : un seul d'écart entre les deux lecteurs s'entendrait.
        func fold(_ frame: AVAudioFramePosition, in loop: DeckLoop?) -> AVAudioFramePosition {
            guard let loop else { return frame }
            let start = AVAudioFramePosition((loop.start * sampleRate).rounded()), end = AVAudioFramePosition((loop.end * sampleRate).rounded())
            return frame < end ? frame : start + (frame - start) % (end - start)
        }
        // L'heure d'un lecteur se compte en échantillons du fichier, qui défilent à la vitesse de la platine.
        let lead = AVAudioFramePosition(Self.handOverLead * Double(rate) * sampleRate)
        // Où en est le son en cours ; puis où il en sera à cet instant en suivant, dès maintenant, la boucle
        // demandée (sortie demandée juste avant la fin de la boucle : la lecture continue tout droit).
        let startFrame = fold(fold(anchorFrame + played, in: soundingLoop) + lead, in: loop)
        let expected = generation + 1
        let finished: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.finish(ifGeneration: expected) }
        }
        let scheduled = schedule(on: incoming, from: startFrame, finished: finished)
        guard scheduled.done else { return false }
        incoming.play(at: AVAudioTime(sampleTime: clock + lead, atRate: sampleRate))
        // Préparé trop tard (disque lent) : le départ tomberait à côté.
        if let now = incoming.lastRenderTime, now.isSampleTimeValid, now.sampleTime + 2048 > clock + lead {
            scheduled.feeder?.cancel()
            incoming.stop()
            return false
        }
        // En direct, le relais avance sur une minuterie ; hors ligne, après chaque paquet calculé (`AudioEngine.render`).
        let task = engine?.isOffline == true ? nil : Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                if Task.isCancelled { return }
                self?.stepHandOver()
            }
        }
        handOver = HandOver(incoming: incoming, feeder: scheduled.feeder, startFrame: startFrame, startClock: clock + lead, loop: loop, task: task)
        return true
    }

    /// Fait avancer le relais en cours : attend le départ du second lecteur, puis monte son volume pendant que
    /// celui du premier descend. Les deux jouent le même son : la somme des deux volumes reste 1. Un volume
    /// glisse vers sa nouvelle valeur le temps d'un paquet de son : chaque marche attend que ce paquet soit passé.
    func stepHandOver() {
        guard var pending = handOver else { return }
        guard let outgoing = pending.outgoing else {
            // Le second lecteur est parti quand son heure a passé celle du départ.
            if let time = pending.incoming.lastRenderTime, time.isSampleTimeValid, time.sampleTime >= pending.startClock {
                passHandOver()
            } else if pending.waits > 600 {
                // Il n'est jamais parti : on relance la lecture, comme pour un saut.
                followLoopByJump()
            } else {
                pending.waits += 1
                handOver = pending
            }
            return
        }
        guard isolator.clock.finishedPackets >= pending.nextStepPacket else { return }
        let steps = 4
        guard pending.step < steps else {
            cancelHandOver()
            // La boucle a encore changé pendant le fondu.
            if isPlaying, loop != soundingLoop, !beginHandOver() { followLoopByJump() }
            return
        }
        pending.step += 1
        pending.incoming.volume = Float(pending.step) / Float(steps)
        outgoing.player.volume = 1 - Float(pending.step) / Float(steps)
        pending.nextStepPacket = isolator.clock.finishedPackets + 2
        handOver = pending
    }

    private func followLoopByJump() {
        let here = position
        jump(to: loop?.fold(here) ?? here)
    }

    /// Le second lecteur est parti : c'est lui, désormais, qui donne la position.
    private func passHandOver() {
        guard var pending = handOver, pending.outgoing == nil else { return }
        pending.outgoing = (player, feeder)
        spare = player
        player = pending.incoming
        feeder = pending.feeder
        anchorFrame = pending.startFrame
        if let file { anchor = Double(anchorFrame) / file.processingFormat.sampleRate }
        soundingLoop = pending.loop
        // Les fins de lecture de l'ancien lecteur sont périmées ; celles du nouveau portent ce numéro.
        generation += 1
        startedAt = .now
        clockAnchor = renderState.position
        handOver = pending
    }

    /// Termine tout de suite le relais en cours : avant le passage, le second lecteur est abandonné ; après,
    /// le premier est arrêté (les deux jouent le même son : rien ne s'entend).
    private func cancelHandOver() {
        guard let pending = handOver else { return }
        handOver = nil
        pending.task?.cancel()
        if let outgoing = pending.outgoing {
            outgoing.feeder?.cancel()
            outgoing.player.stop()
            outgoing.player.volume = 0
            player.volume = 1
            _ = outgoing.player.lastRenderTime
        } else {
            pending.feeder?.cancel()
            pending.incoming.stop()
            _ = pending.incoming.lastRenderTime
        }
    }

    /// Une lecture de la platine prise entre deux paquets de son, pour la comparer à une autre platine.
    public struct SyncPoint: Sendable {
        /// La position au dernier paquet de son calculé, et si le son de la platine sort vraiment.
        public let position: TimeInterval
        public let isRunning: Bool
        /// L'heure du moteur (en échantillons) à laquelle vaut cette lecture : deux platines lues à la même
        /// heure sont au même instant ; sinon, l'écart dit de combien avancer la plus ancienne.
        public let engineTime: Int64
        /// L'heure du lecteur à cet instant : le repère d'un départ programmé (`play(from:in:since:)`).
        /// `nil` juste après un arrêt (le temps d'un paquet de son) : l'horloge du lecteur n'est pas à jour.
        public let scheduleClock: Int64?
    }

    /// La platine lue entre deux paquets de son. `nil` si le moteur n'a pas encore tourné.
    public var syncPoint: SyncPoint? {
        // Un paquet en cours de calcul est fini en moins d'une milliseconde : on attend qu'il passe.
        for _ in 0..<40 {
            let read = isolator.clock.read { () -> (state: (position: TimeInterval, isRunning: Bool), clock: Int64?) in
                let last = player.lastRenderTime
                return (renderState, last.flatMap { $0.isSampleTimeValid ? $0.sampleTime : nil })
            }
            if let read {
                return SyncPoint(position: read.value.state.position, isRunning: read.value.state.isRunning, engineTime: read.time,
                                 scheduleClock: read.time == flushTime ? nil : read.value.clock)
            }
            if isolator.clock.isIdle { return nil }
            usleep(100)
        }
        return nil
    }

    /// Va à `time` et lance la lecture pour qu'elle y commence exactement `delay` secondes après l'instant
    /// `clock` (le `scheduleClock` d'un `syncPoint`) : c'est ce qui permet de poser une platine pile sur les
    /// temps d'une autre, lue au même instant. Sans `clock`, la lecture part tout de suite.
    public func play(from time: TimeInterval, in delay: TimeInterval, since clock: Int64?) {
        guard file != nil, !isScratching else { return }
        if let loop, !(time >= loop.start && time < loop.end) { self.loop = nil }
        stop(flush: false)
        anchor = min(max(time, 0), duration)
        start(at: clock.map { ($0, delay) })
    }

    /// Décharge le fichier : plus rien à lire, durée 0.
    public func unload() {
        if isScratching { endScratch() }
        stop()
        file = nil
        url = nil
        loop = nil
        anchor = 0
    }

    /// Relance là où on en était (changement de sortie son).
    func restart() {
        // Sous la main, rien à relancer : la lecture reprendra au relâchement.
        guard !isScratching else { return }
        // Le système vient d'arrêter le moteur, qui ne sait plus où en était la lecture : l'horloge, si.
        anchor = min(fold(clockPosition), duration)
        stop()
        start()
    }

    /// La position d'après l'horloge : celle du dernier départ (ou changement de vitesse), plus le temps écoulé à la vitesse actuelle.
    private var clockPosition: TimeInterval {
        clockAnchor + (ContinuousClock.now - startedAt) / .seconds(1) * Double(rate)
    }

    /// Arrête le lecteur et invalide toute fin de lecture en attente.
    /// `flush: false` avant un départ programmé : vider la vitesse remettrait l'horloge du lecteur à celle du
    /// moteur, et le départ, compté sur l'ancienne, tomberait à côté. Le moteur tourne : le reste sort tout seul.
    private func stop(flush: Bool = true) {
        cancelHandOver()
        generation += 1
        feeder?.cancel()
        feeder = nil
        // Arrêter le lecteur coupe le son net, en plein milieu d'une onde : un clic. L'égaliseur éteint ce
        // qui sort en quelques millisecondes à la place.
        let wasPlaying = isPlaying
        if wasPlaying { isolator.beginCut() }
        player.stop()
        // La vitesse garde quelques échantillons d'avance : ils ne doivent pas sortir après l'arrêt.
        if flush, varispeed != nil {
            varispeed?.reset()
            // L'horloge du lecteur n'est plus valable tant qu'un paquet de son n'est pas passé.
            flushTime = isolator.clock.read { 0 }?.time
        }
        if wasPlaying { isolator.endCut() }
        isPlaying = false
        engine?.refreshRunning()
        // Le moteur ne tient l'heure d'un lecteur qu'une fois qu'on la lui a demandée : on la demande ici,
        // pour qu'elle soit à jour quand il faudra programmer un départ (`SyncPoint.scheduleClock`).
        _ = player.lastRenderTime
        _ = spare.lastRenderTime
    }

    /// Programme sur `player` le son du fichier à partir de `startFrame`, en suivant la boucle demandée.
    /// `done` est faux s'il n'y a rien à jouer ; `feeder` est le fil qui nourrit le lecteur (aucun hors ligne).
    private func schedule(on player: AVAudioPlayerNode, from startFrame: AVAudioFramePosition,
                          finished: @escaping @Sendable () -> Void) -> (done: Bool, feeder: DeckFeeder?) {
        guard let file, let engine else { return (false, nil) }
        let sampleRate = file.processingFormat.sampleRate
        let loopFrames = loop.map { (start: AVAudioFramePosition(($0.start * sampleRate).rounded()), end: AVAudioFramePosition(($0.end * sampleRate).rounded())) }
        let count = AVAudioFrameCount(max(file.length - startFrame, 0))
        guard count > 0 else { return (false, nil) }
        if engine.isOffline {
            // Hors ligne, le calcul va plus vite que le temps réel : le lecteur lit le fichier lui-même.
            // La fin y est signalée quand le calcul est fait (le son ne « sort » jamais).
            if let frames = loopFrames {
                // La boucle se répète d'avance (dix minutes) : le calcul hors ligne n'a pas de fil qui la nourrit.
                let rate = file.processingFormat.sampleRate
                Self.scheduleOffline(file, on: player, from: startFrame, count: AVAudioFrameCount(frames.end - startFrame)) {}
                let length = AVAudioFrameCount(frames.end - frames.start)
                let repeats = Int((600 * rate / Double(length)).rounded(.up))
                for index in 0..<repeats {
                    Self.scheduleOffline(file, on: player, from: frames.start, count: length) { if index == repeats - 1 { finished() } }
                }
            } else {
                Self.scheduleOffline(file, on: player, from: startFrame, count: count, done: finished)
            }
            return (true, nil)
        }
        // Sur la carte son, le son est décodé en avance par un fil à part : un disque lent ou occupé
        // (l'analyse lit aussi le SSD) ne fait plus attendre la sortie, donc plus de craquements.
        guard let url, let feeder = DeckFeeder(url: url, player: player, from: startFrame, loop: loopFrames, onFinished: finished) else { return (false, nil) }
        feeder.start()
        return (true, feeder)
    }

    /// Hors ligne, programme un passage du fichier : macOS le lit lui-même ; un fichier décodé par FFmpeg est lu d'avance, en entier.
    private static func scheduleOffline(_ file: SoundFile, on player: AVAudioPlayerNode, from start: AVAudioFramePosition,
                                        count: AVAudioFrameCount, done: @escaping @Sendable () -> Void) {
        if let native = file.native {
            player.scheduleSegment(native, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataRendered) { _ in done() }
        } else if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) {
            file.framePosition = start
            try? file.read(into: buffer, frameCount: count)
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataRendered) { _ in done() }
        }
    }

    private func start(at scheduled: (clock: Int64, delay: TimeInterval)? = nil) {
        guard let file, let engine else { return }
        let sampleRate = file.processingFormat.sampleRate
        let expected = generation
        // La fin arrive sur un autre fil : on revient sur le fil principal, et on l'ignore si quelque chose a changé entre-temps.
        let finished: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.finish(ifGeneration: expected) }
        }
        // Rien à jouer (on est tombé pile à la fin) : on reste en pause à la durée, sans signal de fin.
        anchorFrame = AVAudioFramePosition(anchor * sampleRate)
        let programmed = schedule(on: player, from: anchorFrame, finished: finished)
        guard programmed.done else { return }
        feeder = programmed.feeder
        soundingLoop = loop
        player.volume = 1
        isPlaying = true
        startedAt = .now
        clockAnchor = anchor
        engine.refreshRunning()
        // Le moteur ne tient l'heure d'un lecteur qu'une fois qu'on la lui a demandée : celle du second servira au relais.
        _ = spare.lastRenderTime
        // Un départ programmé se compte en échantillons du lecteur, qui défilent à la vitesse de la platine.
        if let scheduled {
            player.play(at: AVAudioTime(sampleTime: scheduled.clock + AVAudioFramePosition(scheduled.delay * Double(rate) * sampleRate), atRate: sampleRate))
        } else {
            player.play()
        }
    }

    private func finish(ifGeneration expected: Int) {
        guard generation == expected, isPlaying else { return }
        stop()
        anchor = duration
        onFinished?()
    }
}
