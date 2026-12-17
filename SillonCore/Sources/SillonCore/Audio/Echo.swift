import AVFoundation
import os

/// L'écho d'une platine du mixeur, calculé sur le fil du son à la suite de l'égaliseur.
///
/// Une ligne à retard : le son revient après un délai, moins fort et plus sourd à chaque retour (un passe-bas
/// dans la boucle). Mêmes dosages que l'écho de macOS qu'il remplace (mélange à puissance égale, passe-bas du
/// premier ordre), mais tous les réglages glissent : tourner le potard, le remettre à zéro d'un double-clic
/// ou changer de tempo ne fait plus de clic. Quand le délai change, la tête de lecture glisse jusqu'à sa
/// nouvelle place, comme sur un écho à bande : la hauteur des répétitions bouge un instant, au lieu de sauter.
///
/// La ligne écoute toujours, même potard à zéro : dès qu'on l'ouvre, l'écho répète ce qui vient de jouer.
final class EchoKernel: @unchecked Sendable {
    /// Ce que demande le potard.
    struct Settings: Equatable {
        /// La part de l'écho dans le son, de 0 (aucun) à 1.
        var mix: Float = 0
        /// Ce qui repart dans la ligne à chaque retour, de 0 à 1.
        var feedback: Float = 0
        /// Le délai entre deux retours, en secondes.
        var time: TimeInterval = 0.375
    }

    let targets = OSAllocatedUnfairLock(initialState: Settings())

    /// Les bornes du délai, en secondes.
    static let timeRange = 0.05...2.0
    /// Au-dessus de cette fréquence, chaque retour perd de ses aigus.
    private static let lowPassCutoff = 9000.0
    private static let maxChannels = 2

    // Tout ce qui suit n'est lu et écrit que sur le fil du son (ou moteur au repos).
    /// La ligne à retard : `size` échantillons par canal, une puissance de deux. `nil` sur une platine sans écho.
    private var line: UnsafeMutablePointer<Float>?
    private var size = 0
    private var writeIndex = 0
    private var sampleRate = 44_100.0
    private var wanted = Settings()
    /// Les réglages en cours de glissement : le délai (en échantillons), les deux volumes et le retour.
    private var delay = 0.0
    private var dryGain: Float = 1
    private var wetGain: Float = 0
    private var feedback: Float = 0
    private var smoothing: Float = 0.002
    private var glide = 0.0001
    private var lowPass: Float = 0.7
    private let filtered = UnsafeMutablePointer<Float>.allocate(capacity: maxChannels)

    init() {
        filtered.initialize(repeating: 0, count: Self.maxChannels)
    }

    deinit {
        line?.deallocate()
        filtered.deallocate()
    }

    /// Réserve la ligne à retard pour `sampleRate` et la vide. Jamais pendant le rendu.
    func prepare(sampleRate: Double) {
        self.sampleRate = sampleRate
        line?.deallocate()
        size = 1
        while Double(size) < (Self.timeRange.upperBound + 0.05) * sampleRate { size *= 2 }
        let fresh = UnsafeMutablePointer<Float>.allocate(capacity: size * Self.maxChannels)
        fresh.initialize(repeating: 0, count: size * Self.maxChannels)
        line = fresh
        // Un volume rejoint sa cible en ~10 ms, le délai en une demi-seconde environ.
        smoothing = Float(1 - exp(-1 / (0.003 * sampleRate)))
        glide = 1 - exp(-1 / (0.15 * sampleRate))
        lowPass = Float(1 - exp(-2 * Double.pi * Self.lowPassCutoff / sampleRate))
        wanted = targets.withLock { $0 }
        delay = wantedDelay
        dryGain = (1 - wanted.mix).squareRoot()
        wetGain = wanted.mix.squareRoot()
        feedback = wanted.feedback
        reset()
    }

    func reset() {
        line?.update(repeating: 0, count: size * Self.maxChannels)
        filtered.update(repeating: 0, count: Self.maxChannels)
    }

    /// Le délai demandé, en échantillons entiers : une fois en place, la tête lit la ligne telle quelle.
    private var wantedDelay: Double {
        // Écrit ainsi, un délai qui n'est pas un nombre donne le plus court, au lieu d'arrêter l'app plus bas.
        let time = wanted.time >= Self.timeRange.lowerBound ? min(wanted.time, Self.timeRange.upperBound) : Self.timeRange.lowerBound
        return (time * sampleRate).rounded()
    }

    /// Ajoute l'écho à `frames` échantillons de chaque canal, sur place.
    func process(_ channels: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard let line else { return }
        if let fresh = targets.withLockIfAvailable({ $0 }) { wanted = fresh }
        let mix = min(max(wanted.mix, 0), 1)
        let wantedDry = (1 - mix).squareRoot(), wantedWet = mix.squareRoot()
        let wantedFeedback = min(max(wanted.feedback, 0), 0.95)
        let wantedDelay = wantedDelay
        let mask = size - 1
        let count = min(channels.count, Self.maxChannels)
        for frame in 0..<frames {
            dryGain += (wantedDry - dryGain) * smoothing
            wetGain += (wantedWet - wetGain) * smoothing
            feedback += (wantedFeedback - feedback) * smoothing
            // La tête glisse vers sa place : au plus une demi-fois plus vite ou plus lentement que le son.
            let gap = wantedDelay - delay
            delay = abs(gap) < 0.01 ? wantedDelay : delay + min(max(gap * glide, -0.5), 0.5)
            let position = Double(writeIndex) - delay
            let whole = position.rounded(.down)
            let fraction = Float(position - whole)
            let first = Int(whole) & mask, second = (first + 1) & mask
            for channel in 0..<count {
                guard let samples = channels[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let tape = line + channel * size
                var echo = filtered[channel] + (tape[first] + (tape[second] - tape[first]) * fraction - filtered[channel]) * lowPass
                // Un écho qui n'en finit pas de s'éteindre laisse des nombres minuscules, chers à calculer.
                if abs(echo) < 1e-15 { echo = 0 }
                filtered[channel] = echo
                let input = samples[frame]
                tape[writeIndex] = input + echo * feedback
                samples[frame] = input * dryGain + echo * wetGain
            }
            writeIndex = (writeIndex + 1) & mask
        }
    }
}
