import AVFoundation

/// Décode un morceau en avance, par paquets d'une seconde, et les donne au lecteur : il en a toujours
/// quelques secondes d'avance, prêtes à jouer. Tout se passe sur un fil à part, jamais sur le fil audio.
final class DeckFeeder: @unchecked Sendable {
    /// Secondes décodées en avance.
    private static let aheadChunks = 8
    private let queue = DispatchQueue(label: "app.sillon.deck-feeder", qos: .userInitiated)
    private let file: SoundFile
    private let player: AVAudioPlayerNode
    private let chunkFrames: AVAudioFrameCount
    /// La boucle (en échantillons) : le dernier paquet avant `end` s'arrête pile là, et le suivant repart de `start`.
    private let loop: (start: AVAudioFramePosition, end: AVAudioFramePosition)?
    private let onFinished: @Sendable () -> Void
    /// Lu et écrit sur `queue` seulement, sauf `cancelled` (verrou).
    private var nextFrame: AVAudioFramePosition
    /// Vrai tant que le premier paquet n'est pas décodé.
    private var isAtStart = true
    private var queued = 0
    private var endScheduled = false
    private let lock = NSLock()
    private var cancelledFlag = false

    /// `nil` si le fichier ne s'ouvre pas.
    init?(url: URL, player: AVAudioPlayerNode, from frame: AVAudioFramePosition,
          loop: (start: AVAudioFramePosition, end: AVAudioFramePosition)? = nil, onFinished: @escaping @Sendable () -> Void) {
        // Un fichier à lui : celui de la platine sert au fil principal.
        guard let file = try? SoundFile(forReading: url) else { return nil }
        self.file = file
        self.player = player
        self.onFinished = onFinished
        self.loop = loop
        chunkFrames = AVAudioFrameCount(file.processingFormat.sampleRate)
        nextFrame = frame
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledFlag
    }

    /// Arrête de programmer des paquets. Attend la fin d'un paquet en cours de décodage : sans cela, il pourrait
    /// arriver au lecteur après un saut, et faire entendre un bout de l'ancienne position. Le lecteur est arrêté
    /// juste après, ce qui retire tout ce qui était programmé. Les complétions qui arrivent ensuite sont ignorées.
    func cancel() {
        queue.sync {
            lock.lock(); cancelledFlag = true; lock.unlock()
        }
    }

    /// Programme le premier paquet tout de suite (la lecture démarre sans attendre), le reste en arrière-plan.
    func start() {
        queue.sync { scheduleNext() }
        queue.async { self.fill() }
    }

    private func fill() {
        while !isCancelled, !endScheduled, queued < Self.aheadChunks { scheduleNext() }
    }

    /// Décode et programme le paquet suivant (sur `queue`).
    private func scheduleNext() {
        guard !isCancelled, !endScheduled else { return }
        var remaining = file.length - nextFrame
        // Un paquet ne passe jamais la fin de la boucle.
        if let loop { remaining = min(remaining, max(loop.end - nextFrame, 0)) }
        var buffer: AVAudioPCMBuffer?
        if remaining > 0, let fresh = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                       frameCapacity: AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), remaining))) {
            file.framePosition = nextFrame
            if (try? file.read(into: fresh, frameCount: fresh.frameCapacity)) != nil, fresh.frameLength > 0 { buffer = fresh }
        }
        guard let buffer else {
            // Le fichier s'arrête (sa longueur annoncée, pour un MP3, n'est qu'une estimation) : un court
            // silence porte le signal de fin.
            guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 64) else { return }
            silence.frameLength = 64
            schedule(silence, isLast: true)
            return
        }
        if isAtStart { buffer.removeStartStep() }
        isAtStart = false
        nextFrame += AVAudioFramePosition(buffer.frameLength)
        if let loop, nextFrame >= loop.end {
            Self.splice(buffer, before: loop.start, from: file)
            nextFrame = loop.start
        }
        schedule(buffer, isLast: loop == nil && nextFrame >= file.length)
    }

    /// Adoucit le tour de boucle : la fin de `buffer` (qui s'arrête à la fin de la boucle) glisse en quelques
    /// millisecondes vers le son juste avant `start`, qui se raccorde alors sans saut au début de la boucle.
    static func splice(_ buffer: AVAudioPCMBuffer, before start: AVAudioFramePosition, from file: SoundFile) {
        let count = min(Int(buffer.frameLength), Int(start), Int(0.003 * file.processingFormat.sampleRate))
        guard count > 1, let data = buffer.floatChannelData,
              let lead = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
        file.framePosition = start - AVAudioFramePosition(count)
        guard (try? file.read(into: lead, frameCount: AVAudioFrameCount(count))) != nil, Int(lead.frameLength) == count,
              let before = lead.floatChannelData else { return }
        let base = Int(buffer.frameLength) - count
        for channel in 0..<Int(buffer.format.channelCount) {
            for index in 0..<count {
                let weight = Float(index + 1) / Float(count)
                data[channel][base + index] = data[channel][base + index] * (1 - weight) + before[channel][index] * weight
            }
        }
    }

    /// Le dernier paquet signale la fin quand il est vraiment sorti ; les autres, dès qu'ils sont pris, font décoder le suivant.
    private func schedule(_ buffer: AVAudioPCMBuffer, isLast: Bool) {
        if isLast { endScheduled = true }
        queued += 1
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: isLast ? .dataPlayedBack : .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.queued -= 1
                guard !self.isCancelled else { return }
                if isLast { self.onFinished() } else { self.fill() }
            }
        }
    }
}

extension AVAudioPCMBuffer {
    /// Efface la marche du départ. Un morceau lancé en plein milieu d'une onde commence par un saut, du
    /// silence à son premier échantillon : on l'entend comme un clic, et la vitesse comme le changement de
    /// fréquence, plus loin, « sonnent » autour. Ce saut est retiré, puis rendu peu à peu en quelques
    /// millisecondes : le son part de zéro, et ses attaques (un kick posé sur le repère) restent entières.
    func removeStartStep() {
        guard let data = floatChannelData, !format.isInterleaved else { return }
        let length = min(Int(frameLength), Int(IsolatorKernel.fadeTime * format.sampleRate))
        guard length > 0 else { return }
        for channel in 0..<Int(format.channelCount) {
            let samples = data[channel]
            let step = samples[0]
            guard step != 0 else { continue }
            for index in 0..<length {
                samples[index] -= step * Float(0.5 * (1 + cos(Double.pi * Double(index) / Double(length))))
            }
        }
    }
}
