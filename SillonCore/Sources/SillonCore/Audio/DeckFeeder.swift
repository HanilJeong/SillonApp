import AVFoundation

/// Décode un morceau en avance, par paquets d'une seconde, et les donne au lecteur : il en a toujours
/// quelques secondes d'avance, prêtes à jouer. Tout se passe sur un fil à part, jamais sur le fil audio.
final class DeckFeeder: @unchecked Sendable {
    /// Secondes décodées en avance.
    private static let aheadChunks = 8
    private let queue = DispatchQueue(label: "app.sillon.deck-feeder", qos: .userInitiated)
    /// Le fichier en cours de décodage : après un enchaînement sans blanc, celui du morceau suivant.
    private var file: SoundFile
    private let player: AVAudioPlayerNode
    private let chunkFrames: AVAudioFrameCount
    /// La boucle (en échantillons) : le dernier paquet avant `end` s'arrête pile là, et le suivant repart de `start`.
    private let loop: (start: AVAudioFramePosition, end: AVAudioFramePosition)?
    /// La fin choisie du morceau (en échantillons, avant la fin du fichier), ou `nil` : le dernier paquet s'y
    /// arrête, s'éteint en douceur, et porte le signal de fin (voir `PlayRange`).
    private var end: AVAudioFramePosition?
    private let onFinished: @Sendable () -> Void
    /// Le morceau suivant a pris la suite : appelé quand son premier échantillon sort, avec l'échantillon où
    /// s'est arrêté le fichier précédent.
    private let onTrackChanged: @Sendable (AVAudioFramePosition) -> Void
    /// Lu et écrit sur `queue` seulement, sauf `cancelled` (verrou).
    private var nextFrame: AVAudioFramePosition
    /// Vrai tant que le premier paquet n'est pas décodé.
    private var isAtStart = true
    private var queued = 0
    private var endScheduled = false
    /// Le morceau à enchaîner sans blanc (voir `setFollowing`), le nombre d'enchaînements faits, et si le dernier
    /// paquet du fichier est programmé en attendant la suite.
    private var following: Following?
    private var joins = 0
    private var awaitsFollowing = false
    /// Les derniers échantillons du fichier qui vient de finir, par canal, et vrai tant que le premier paquet du
    /// morceau enchaîné n'est pas décodé : de quoi voir si le raccord fait une marche (voir `removeJoinStep`).
    private var joinTail: [[Float]] = []
    private var isAtJoin = false
    /// Les paquets du morceau enchaîné programmés avant que son premier échantillon sorte : encore muets possibles
    /// (voir `silenceFollowing`). Vidé quand il prend la suite dans le son.
    private var followingBuffers: [AVAudioPCMBuffer] = []
    /// Vrai une fois le morceau enchaîné rendu muet : plus rien n'est programmé.
    private var isSilenced = false
    /// Les enchaînements dont le premier échantillon est sorti (`joins` compte ceux qui sont programmés).
    private var startedJoins = 0
    private var awaitsFollowingStart: Bool { startedJoins < joins }
    /// Les échantillons programmés que le lecteur n'a pas encore pris.
    private var pendingFrames: AVAudioFramePosition = 0
    private let lock = NSLock()
    private var cancelledFlag = false
    /// Quand la fin d'un fichier est signalée : quand son dernier échantillon est sorti. Hors ligne (tests),
    /// rien ne « sort » : quand il est calculé.
    private let endCallback: AVAudioPlayerNodeCompletionCallbackType

    /// Le morceau qui suit sans blanc : son fichier, et sa fin choisie (en échantillons) s'il en a une.
    struct Following: Sendable {
        let url: URL
        let end: AVAudioFramePosition?
    }

    /// Le premier paquet du morceau suivant n'est programmé que quand il reste au plus ce temps du morceau
    /// en cours : jusque-là, la suite peut encore changer sans rien couper (voir `setFollowing`).
    static let followingLead: TimeInterval = 3

    /// `nil` si le fichier ne s'ouvre pas.
    init?(url: URL, player: AVAudioPlayerNode, from frame: AVAudioFramePosition,
          loop: (start: AVAudioFramePosition, end: AVAudioFramePosition)? = nil, end: AVAudioFramePosition? = nil,
          following: Following? = nil, endCallback: AVAudioPlayerNodeCompletionCallbackType = .dataPlayedBack,
          onFinished: @escaping @Sendable () -> Void,
          onTrackChanged: @escaping @Sendable (AVAudioFramePosition) -> Void = { _ in }) {
        // Un fichier à lui : celui de la platine sert au fil principal.
        guard let file = try? SoundFile(forReading: url) else { return nil }
        self.file = file
        self.player = player
        self.onFinished = onFinished
        self.onTrackChanged = onTrackChanged
        self.following = following
        self.endCallback = endCallback
        self.loop = loop
        self.end = end.flatMap { $0 < file.length ? $0 : nil }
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

    /// Donne (ou, avec `nil`, retire) le morceau à enchaîner sans blanc à la fin du fichier en cours.
    /// `joinsSeen` : les enchaînements que la platine a déjà vus passer. Faux quand c'est trop tard : le premier
    /// paquet du morceau préparé est déjà programmé (il jouera), ou, pour en donner un, la fin est déjà signalée.
    func setFollowing(_ next: Following?, joinsSeen: Int) -> Bool {
        let accepted = queue.sync { () -> Bool in
            guard joins == joinsSeen else { return false }
            if next != nil, endScheduled || isCancelled { return false }
            following = next
            return true
        }
        if accepted, next != nil { queue.async { self.fill() } }
        return accepted
    }

    private func fill() {
        while !isCancelled, !endScheduled, !isSilenced, queued < Self.aheadChunks, !waitsForFollowing { scheduleNext() }
    }

    /// Le dernier paquet du fichier est programmé : la suite attend qu'on la donne, ou que le son en cours
    /// arrive assez près de sa fin.
    private var waitsForFollowing: Bool {
        awaitsFollowing && (following == nil
            || pendingFrames > AVAudioFramePosition(Self.followingLead * file.processingFormat.sampleRate))
    }

    /// Passe au fichier du morceau suivant : son premier échantillon suit le dernier du fichier en cours,
    /// sans silence et sans adoucissement du départ. Faux s'il ne s'ouvre pas ou n'a pas le même format :
    /// le morceau en cours finit alors comme d'habitude.
    private func takeFollowing() -> Bool {
        guard let next = following else { return false }
        following = nil
        guard let opened = try? SoundFile(forReading: next.url), opened.processingFormat == file.processingFormat,
              opened.length > 0 else { return false }
        // Un fichier qui s'ouvre mais ne se décode pas ne prend pas la suite : le raccord ne serait que du silence,
        // annoncé comme un morceau joué. Le morceau en cours finit alors comme d'habitude.
        guard let probe = AVAudioPCMBuffer(pcmFormat: opened.processingFormat, frameCapacity: 1),
              (try? opened.read(into: probe, frameCount: 1)) != nil, probe.frameLength > 0 else { return false }
        opened.framePosition = 0
        file = opened
        end = next.end.flatMap { $0 > 0 && $0 < opened.length ? $0 : nil }
        nextFrame = 0
        isAtStart = false
        isAtJoin = true
        awaitsFollowing = false
        joins += 1
        followingBuffers = []
        return true
    }

    /// « Arrêter après ce morceau » arrivé trop tard pour retirer le morceau enchaîné : ses paquets déjà programmés
    /// deviennent du silence, et plus rien n'est programmé. Le morceau en cours finit entier ; le suivant ne s'entend
    /// pas, et `onTrackChanged` vient quand même à la fin (la platine s'arrête alors sur lui). Faux si rien n'est
    /// enchaîné, ou s'il sort déjà. À n'appeler que s'il reste assez du morceau en cours pour que le lecteur
    /// n'ait pas encore lu ces paquets (voir `Deck.silenceFollowing`).
    func silenceFollowing() -> Bool {
        queue.sync {
            guard awaitsFollowingStart, !followingBuffers.isEmpty, !isSilenced else { return false }
            for buffer in followingBuffers {
                guard let data = buffer.floatChannelData else { continue }
                for channel in 0..<Int(buffer.format.channelCount) {
                    data[channel].update(repeating: 0, count: Int(buffer.frameLength))
                }
            }
            isSilenced = true
            return true
        }
    }

    /// Décode et programme le paquet suivant (sur `queue`).
    private func scheduleNext() {
        guard !isCancelled, !endScheduled, !isSilenced else { return }
        if awaitsFollowing {
            // Ouvert ou pas, le fichier en cours a fini : sans suite, le dernier paquet signalera la fin.
            guard takeFollowing() else { return }
        }
        let last = end ?? file.length
        var remaining = last - nextFrame
        // Un paquet ne passe jamais la fin de la boucle.
        if let loop { remaining = min(remaining, max(loop.end - nextFrame, 0)) }
        var size = min(AVAudioFramePosition(chunkFrames), remaining)
        // Avant une fin choisie, le dernier bout prend le reste avec lui : le dernier paquet est toujours assez
        // long pour s'éteindre en entier (voir `fadeOutEnd`).
        if end != nil, loop == nil, remaining - size < Self.fadeFrames(file) { size = remaining }
        var buffer: AVAudioPCMBuffer?
        if remaining > 0, let fresh = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(size)) {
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
        if isAtJoin { buffer.removeJoinStep(after: joinTail) }
        isAtJoin = false
        nextFrame += AVAudioFramePosition(buffer.frameLength)
        if let loop, nextFrame >= loop.end {
            Self.splice(buffer, before: loop.start, from: file)
            nextFrame = loop.start
        }
        // Sans boucle ni fin choisie, le fichier peut s'enchaîner sans blanc sur le suivant. Une lecture plus
        // courte que demandé (la longueur d'un MP3 n'est qu'une estimation) est alors aussi la fin du fichier.
        let chains = loop == nil && end == nil
        let isLast = loop == nil && (nextFrame >= last || (chains && following != nil && AVAudioFramePosition(buffer.frameLength) < size))
        // Couper le son à une fin choisie, en plein morceau, claquerait : il s'éteint en quelques millisecondes.
        if isLast, end != nil { buffer.fadeOutEnd() }
        if isLast, chains {
            awaitsFollowing = true
            joinTail = buffer.tail(AVAudioPCMBuffer.joinNeighbours + 1)
            scheduleFileEnd(buffer, endFrame: nextFrame)
        } else {
            schedule(buffer, isLast: isLast)
        }
    }

    /// La longueur de l'extinction à une fin choisie, en échantillons du fichier.
    static func fadeFrames(_ file: SoundFile) -> AVAudioFramePosition {
        AVAudioFramePosition(IsolatorKernel.fadeTime * file.processingFormat.sampleRate)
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
        // Les paquets du morceau enchaîné, tant que le précédent sort encore : `scheduleFileEnd` du précédent est en attente.
        if awaitsFollowingStart { followingBuffers.append(buffer) }
        queued += 1
        let frames = AVAudioFramePosition(buffer.frameLength)
        pendingFrames += frames
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: isLast ? endCallback : .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.queued -= 1
                self.pendingFrames -= frames
                guard !self.isCancelled else { return }
                if isLast { self.onFinished() } else { self.fill() }
            }
        }
    }

    /// Le dernier paquet d'un fichier qui peut s'enchaîner. Comme la fin d'aujourd'hui, il signale quand il est
    /// vraiment sorti ; ce qu'il signale se décide à cet instant : si le premier paquet du suivant a été
    /// programmé derrière lui, son premier échantillon sort juste maintenant (« morceau changé ») ; sinon,
    /// c'est la fin, comme sans suite.
    private func scheduleFileEnd(_ buffer: AVAudioPCMBuffer, endFrame: AVAudioFramePosition) {
        if awaitsFollowingStart { followingBuffers.append(buffer) }
        queued += 1
        let frames = AVAudioFramePosition(buffer.frameLength)
        pendingFrames += frames
        let join = joins + 1
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: endCallback) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.queued -= 1
                self.pendingFrames -= frames
                guard !self.isCancelled else { return }
                if self.joins >= join {
                    self.startedJoins = join
                    self.followingBuffers = []
                    self.onTrackChanged(endFrame)
                    self.fill()
                } else {
                    // Trop tard pour enchaîner : plus rien ne sera programmé après ce paquet.
                    self.awaitsFollowing = false
                    self.following = nil
                    self.endScheduled = true
                    self.onFinished()
                }
            }
        }
    }
}

extension AVAudioPCMBuffer {
    /// Éteint la fin du son en quelques millisecondes (une demi-cosinusoïde, comme `removeStartStep`) :
    /// une fin de lecture placée en plein morceau ne claque pas.
    func fadeOutEnd() {
        guard let data = floatChannelData, !format.isInterleaved else { return }
        let length = min(Int(frameLength), Int(IsolatorKernel.fadeTime * format.sampleRate))
        guard length > 0 else { return }
        let base = Int(frameLength) - length
        for channel in 0..<Int(format.channelCount) {
            let samples = data[channel]
            for index in 0..<length {
                samples[base + index] *= Float(0.5 * (1 + cos(Double.pi * Double(index + 1) / Double(length))))
            }
        }
    }

    /// Efface la marche du départ. Un morceau lancé en plein milieu d'une onde commence par un saut, du
    /// silence à son premier échantillon : on l'entend comme un clic, et la vitesse comme le changement de
    /// fréquence, plus loin, « sonnent » autour. Ce saut est retiré, puis rendu peu à peu en quelques
    /// millisecondes : le son part de zéro, et ses attaques (un kick posé sur le repère) restent entières.
    /// Les échantillons voisins regardés de chaque côté d'un raccord sans blanc (voir `removeJoinStep`).
    static let joinNeighbours = 32

    /// Les `count` derniers échantillons, par canal.
    func tail(_ count: Int) -> [[Float]] {
        guard let data = floatChannelData, !format.isInterleaved else { return [] }
        let kept = min(count, Int(frameLength))
        return (0..<Int(format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0] + Int(frameLength) - kept, count: kept)) }
    }

    /// Efface la marche d'un raccord sans blanc. Deux morceaux d'un album continu se suivent à l'échantillon
    /// près : il n'y a rien à toucher, et rien n'est touché. Deux morceaux sans rapport peuvent se raccorder par
    /// un saut (la fin de l'un coupée net, le début de l'autre posé en pleine onde), qu'on entendrait comme un
    /// clic. Le saut se reconnaît à ce qu'il dépasse nettement tous ceux du son autour, de chaque côté ; il est
    /// alors retiré, puis rendu peu à peu, comme au départ d'un morceau (`removeStartStep`).
    /// `tail` : les derniers échantillons du morceau qui finit, par canal.
    func removeJoinStep(after tail: [[Float]]) {
        guard let data = floatChannelData, !format.isInterleaved else { return }
        let length = min(Int(frameLength), Int(IsolatorKernel.fadeTime * format.sampleRate))
        guard length > 0 else { return }
        for channel in 0..<min(Int(format.channelCount), tail.count) {
            let samples = data[channel], before = tail[channel]
            guard let last = before.last else { continue }
            let step = samples[0] - last
            var usual: Float = 0
            for index in before.indices.dropFirst() { usual = max(usual, abs(before[index] - before[index - 1])) }
            for index in 1..<max(min(Self.joinNeighbours + 1, Int(frameLength)), 1) { usual = max(usual, abs(samples[index] - samples[index - 1])) }
            guard abs(step) > 2 * usual + 1e-4 else { continue }
            for index in 0..<length {
                samples[index] -= step * Float(0.5 * (1 + cos(Double.pi * Double(index) / Double(length))))
            }
        }
    }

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
