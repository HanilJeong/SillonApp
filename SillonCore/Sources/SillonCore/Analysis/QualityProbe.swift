import AVFoundation
import Accelerate

/// Mesure la qualité d'un fichier pendant qu'on le décode, à sa fréquence d'origine :
/// où s'arrête son spectre, combien de fois il sature, s'il est en faux stéréo ou en faux 24 bits.
/// Il reçoit chaque morceau lu ; le calcul du spectre ne porte que sur une quarantaine de passages.
final class QualityProbe {
    static let spectrumSize = 4096
    /// Le nombre de passages de 4096 échantillons dont on moyenne le spectre.
    static let spectrumFrames = 48
    /// Un passage écrêté : au moins 3 échantillons de suite au maximum.
    static let clipRun = 3
    static let clipLevel: Float = 0.999

    private let sampleRate: Double
    private let channels: Int
    private let checksBitDepth: Bool
    private let spectrumEvery: Int
    private let spectrum = Spectrum(size: spectrumSize)
    private var power: [Double]
    private var spectrumCount = 0
    private var chunkIndex = 0
    private var clipRuns: [Int]
    private var clipEvents = 0
    private var differenceSum: Float = 0
    private var levelSum: Float = 0
    private var isPadded = true
    private(set) var frames = 0
    var readFailed = false

    /// `totalFrames` : la longueur annoncée ; `chunkFrames` : la taille des morceaux reçus ;
    /// `checksBitDepth` : vrai pour un fichier sans perte de plus de 16 bits.
    init(format: AVAudioFormat, totalFrames: Int64, chunkFrames: Int, checksBitDepth: Bool) {
        sampleRate = format.sampleRate
        channels = Int(format.channelCount)
        self.checksBitDepth = checksBitDepth
        let chunks = max(1, Int(totalFrames) / chunkFrames)
        // Quatre passages par morceau reçu : on en prend un morceau sur `spectrumEvery`.
        spectrumEvery = max(1, chunks * 4 / Self.spectrumFrames)
        power = [Double](repeating: 0, count: Self.spectrumSize / 2)
        clipRuns = [Int](repeating: 0, count: channels)
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0, let data = buffer.floatChannelData else { return }
        defer {
            frames += count
            chunkIndex += 1
        }

        // Saturation : des suites d'échantillons collés au maximum, canal par canal.
        for channel in 0..<channels {
            let samples = data[channel]
            var run = clipRuns[channel]
            for i in 0..<count {
                if abs(samples[i]) >= Self.clipLevel {
                    run += 1
                    if run == Self.clipRun { clipEvents += 1 }
                } else {
                    run = 0
                }
            }
            clipRuns[channel] = run
        }

        // Faux stéréo : la différence entre les canaux, comparée au niveau.
        if channels >= 2 {
            var difference = [Float](repeating: 0, count: count)
            vDSP_vsub(data[1], 1, data[0], 1, &difference, 1, vDSP_Length(count))
            var sum: Float = 0
            vDSP_svemg(difference, 1, &sum, vDSP_Length(count))
            differenceSum += sum
            var level: Float = 0
            vDSP_svemg(data[0], 1, &level, vDSP_Length(count))
            levelSum += level
        }

        // Faux 24 bits : tous les échantillons tombent sur la grille des 16 bits.
        if checksBitDepth && isPadded {
            outer: for channel in 0..<channels {
                let samples = data[channel]
                for i in stride(from: 0, to: count, by: 7) {
                    let value = Double(samples[i]) * 32_768
                    if abs(value - value.rounded()) > 1e-3 {
                        isPadded = false
                        break outer
                    }
                }
            }
        }

        // Spectre : quelques passages, répartis sur tout le fichier, en mono.
        if chunkIndex % spectrumEvery == 0 {
            let size = Self.spectrumSize
            var mono = [Float](repeating: 0, count: size)
            var magnitudes = [Float](repeating: 0, count: size / 2)
            var start = 0
            while start + size <= count {
                for channel in 0..<channels {
                    vDSP_vadd(mono, 1, data[channel] + start, 1, &mono, 1, vDSP_Length(size))
                }
                spectrum.magnitudes(of: mono, into: &magnitudes)
                for k in 0..<magnitudes.count { power[k] += Double(magnitudes[k] * magnitudes[k]) }
                spectrumCount += 1
                for k in 0..<size { mono[k] = 0 }
                start += count / 4
            }
        }
    }

    func measurements(expectedFrames: Int64) -> QualityReport.Measurements {
        QualityReport.Measurements(
            cutoff: cutoff(),
            clipEvents: clipEvents,
            isPadded16Bit: checksBitDepth && isPadded && frames > 0,
            isMono: channels >= 2 && levelSum > 0 && differenceSum < 1e-4 * levelSum,
            decodedSeconds: Double(frames) / sampleRate,
            expectedSeconds: Double(expectedFrames) / sampleRate,
            readFailed: readFailed)
    }

    /// La fréquence où le spectre moyen tombe d'un coup (au moins 20 dB sur quelques centaines de Hz)
    /// sans jamais remonter au-dessus ; `nil` si le son va jusqu'au bout du spectre ou s'il n'y a rien à mesurer.
    /// La recherche commence à 11 kHz : en dessous, une baisse est celle de la musique elle-même.
    func cutoff() -> Double? {
        guard spectrumCount > 0 else { return nil }
        let binHz = sampleRate / Double(Self.spectrumSize)
        // Bandes d'environ 200 Hz, en dB.
        let width = max(1, Int(200 / binHz))
        let bands = stride(from: 1, to: power.count - width, by: width).map { start -> Double in
            let mean = power[start..<(start + width)].reduce(0, +) / Double(width * spectrumCount)
            return 10 * log10(mean + 1e-30)
        }
        let bandHz = Double(width) * binHz
        let first = Int(11_000 / bandHz), side = 3
        guard bands.count > first + 2 * side else { return nil }
        // Ce qui reste tout en haut du spectre : le niveau le plus fort au-dessus de chaque bande.
        var highestAbove = [Double](repeating: -.infinity, count: bands.count + 1)
        for b in stride(from: bands.count - 1, through: 0, by: -1) { highestAbove[b] = max(bands[b], highestAbove[b + 1]) }

        var best: (band: Int, drop: Double)?
        for b in max(first, side)..<(bands.count - side) {
            let below = bands[(b - side)..<b].reduce(0, +) / Double(side)
            let above = bands[(b + 1)...(b + side)].reduce(0, +) / Double(side)
            let drop = below - above
            // Le son ne doit pas revenir plus haut dans le spectre : une vraie coupure, pas un creux.
            guard drop >= 20, highestAbove[b + 1] < below - 15 else { continue }
            if best == nil || drop > best!.drop { best = (b, drop) }
        }
        guard let best else { return nil }
        // La coupure est au milieu de la bande où le niveau plonge.
        return (Double(best.band) + 0.5) * bandHz + binHz
    }
}
