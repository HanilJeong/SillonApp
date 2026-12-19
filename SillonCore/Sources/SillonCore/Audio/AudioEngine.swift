import AVFoundation

/// Le moteur audio : une seule sortie, partagée par les platines.
@MainActor
public final class AudioEngine {

    public enum Mode: Sendable {
        /// La sortie son du Mac.
        case device
        /// Rendu hors ligne, sans carte son : pour les tests.
        case offline(sampleRate: Double)
    }

    public enum RenderError: Error {
        /// `render` n'existe qu'en mode hors ligne.
        case notOffline
        /// Le moteur n'a pas pu calculer le son demandé.
        case failed
    }

    let avEngine = AVAudioEngine()
    /// Le mélange des platines, avant le volume général : c'est là que le visualiseur écoute,
    /// pour réagir même le volume baissé.
    let mix = AVAudioMixerNode()
    private var decks: [Deck] = []
    private var meter: AudioMeter?
    let isOffline: Bool
    /// Tests seulement : hors ligne, la platine passe quand même par le fil qui décode d'avance (`DeckFeeder`),
    /// comme sur la carte son, pour vérifier au son près ce qu'il programme (la lecture sans blanc).
    var feedsOffline = false

    public init(mode: Mode = .device) {
        switch mode {
        case .device:
            isOffline = false
            // Quand la sortie change (casque, carte son), le système arrête le moteur :
            // on relance les platines qui jouaient, là où elles en étaient.
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: avEngine, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resumeAfterConfigurationChange() }
            }
        case .offline(let sampleRate):
            isOffline = true
            // Sans carte son : c'est `render` qui fait avancer le temps.
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
            try! avEngine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        }
        avEngine.attach(mix)
        avEngine.connect(mix, to: avEngine.mainMixerNode, format: nil)
    }

    /// Commence à mesurer le son pour le visualiseur et le spectrogramme.
    public func startMetering() {
        guard meter == nil else { return }
        let meter = AudioMeter()
        mix.installTap(onBus: 0, bufferSize: 2048, format: nil, block: Self.tap(into: meter))
        self.meter = meter
    }

    /// Le bloc appelé par macOS à chaque paquet de son, sur un fil audio : il ne doit pas appartenir au fil principal.
    nonisolated private static func tap(into meter: AudioMeter) -> AVAudioNodeTapBlock {
        { buffer, _ in meter.process(buffer) }
    }

    public func stopMetering() {
        guard meter != nil else { return }
        mix.removeTap(onBus: 0)
        meter = nil
    }

    /// Le son qui sort à l'instant ; silencieux si la mesure n'est pas lancée.
    public var spectrum: AudioSpectrum {
        meter?.spectrum ?? .silent
    }

    /// Crée une platine branchée sur la sortie ; `variableSpeed` lui donne un réglage de vitesse (`Deck.rate`).
    public func makeDeck(variableSpeed: Bool = false) -> Deck {
        let deck = Deck(engine: self, variableSpeed: variableSpeed)
        decks.append(deck)
        return deck
    }

    /// La fréquence d'échantillonnage du mélange.
    var sampleRate: Double { mix.outputFormat(forBus: 0).sampleRate }

    /// Le temps écoulé depuis l'instant où sort le dernier paquet de son calculé (négatif : il n'est pas
    /// encore sorti). `nil` hors ligne ou à l'arrêt.
    var secondsSinceLastRender: Double? {
        guard !isOffline, avEngine.isRunning, let time = avEngine.outputNode.lastRenderTime, time.isHostTimeValid else { return nil }
        let elapsed = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: time.hostTime)
        // Un moteur qui a calé ne fait pas dériver l'affichage.
        return min(max(elapsed, -0.2), 0.2)
    }

    /// Volume général, de 0 à 1.
    public var volume: Float {
        get { avEngine.mainMixerNode.outputVolume }
        set { avEngine.mainMixerNode.outputVolume = newValue }
    }

    /// Mode hors ligne seulement : calcule `seconds` secondes de son et les renvoie.
    public func render(seconds: TimeInterval) throws -> AVAudioPCMBuffer {
        guard isOffline else { throw RenderError.notOffline }
        let format = avEngine.manualRenderingFormat
        let total = AVAudioFrameCount(seconds * format.sampleRate)
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total)!
        let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: avEngine.manualRenderingMaximumFrameCount)!

        // Même chemin qu'en lecture réelle : le moteur ne tourne que le temps du calcul.
        if !avEngine.isRunning { try avEngine.start() }
        defer { refreshRunning() }

        while output.frameLength < total {
            let count = min(chunk.frameCapacity, total - output.frameLength)
            guard try avEngine.renderOffline(count, to: chunk) == .success else { throw RenderError.failed }
            for channel in 0..<Int(format.channelCount) {
                memcpy(output.floatChannelData![channel] + Int(output.frameLength), chunk.floatChannelData![channel], Int(chunk.frameLength) * MemoryLayout<Float>.size)
            }
            output.frameLength += chunk.frameLength
            // Un changement de boucle en pleine lecture se fait au fil du son (voir `Deck.stepHandOver`).
            for deck in decks { deck.stepHandOver() }
        }
        return output
    }

    /// Le moteur ne tourne que si une platine joue : au repos, plus de fil audio, 0 % de processeur.
    /// Après l'arrêt, il tourne encore un instant, le temps que les filtres de l'égaliseur se taisent ; quelques
    /// secondes si un écho ou une réverbération est en service, pour que l'effet finisse de sonner. Tout est
    /// ensuite vidé : sans cela, le reste se ferait entendre au prochain départ.
    func refreshRunning() {
        idleGeneration += 1
        if decks.contains(where: { $0.isPlaying || $0.isScratching }) {
            // Si le démarrage échoue (sortie indisponible), la platine reste muette ; le prochain changement de configuration la relancera.
            if !avEngine.isRunning {
                enlargeOutputBuffer()
                try? avEngine.start()
            }
        } else if avEngine.isRunning {
            // Hors ligne, le temps n'avance que par `render` : le repos est immédiat.
            guard !isOffline else { return rest() }
            let expected = idleGeneration
            let tail = decks.contains(where: \.hasEffectTail) ? Self.effectTail : Self.filterTail
            DispatchQueue.main.asyncAfter(deadline: .now() + tail) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.idleGeneration == expected, self.avEngine.isRunning else { return }
                    self.rest()
                }
            }
        }
    }

    /// Le temps laissé après l'arrêt aux filtres de l'égaliseur, et à un écho ou une réverbération, pour se taire.
    private static let filterTail = 0.25
    private static let effectTail = 8.0
    /// Change à chaque appel de `refreshRunning` : un repos programmé plus tôt est alors ignoré.
    private var idleGeneration = 0

    private func rest() {
        avEngine.pause()
        for deck in decks { deck.clearEffects() }
    }

    /// Des paquets de son de 1024 échantillons (23 ms à 44,1 kHz) au lieu des 256 à 512 que macOS
    /// choisit : quand le Mac est occupé (analyse, clics dans l'app), la sortie garde assez de marge
    /// pour ne pas grésiller. Le délai ajouté ne s'entend pas, même au mini mix.
    private func enlargeOutputBuffer() {
        guard !isOffline, let unit = avEngine.outputNode.audioUnit else { return }
        var frames: UInt32 = 1024
        AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    private func resumeAfterConfigurationChange() {
        for deck in decks where deck.isPlaying { deck.restart() }
    }
}
