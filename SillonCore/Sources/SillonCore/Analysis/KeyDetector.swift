import Accelerate
import Foundation

/// Détection de la tonalité d'un signal mono.
///
/// Trames de ~0,7 s → pics tonals entre 60 Hz et 2 kHz → accord global (A4 n'est pas toujours à 440 Hz) →
/// un chromagramme de 12 classes de hauteur par trame, chaque trame pesant autant → corrélation avec les 24 profils.
public enum KeyDetector {
    // Profils appris sur 277 morceaux d'une bibliothèque de DJ, dont la tonalité était déjà écrite
    // (surtout par Traktor) : moyenne des chromagrammes ramenés sur leur tonique. Validés en croisé (appris sur une
    // moitié, mesurés sur l'autre) : 54 % de tonalités identiques et 11 % de relatives, contre 43 % avec les profils
    // classiques (Temperley, Krumhansl). Indices : 0 = tonique, 1 = tonique + 1 demi-ton, etc.
    private static let majorProfile: [Float] = [0.989, 0.69, 0.91, 0.684, 0.941, 0.753, 0.69, 1.0, 0.707, 0.869, 0.687, 0.818]
    private static let minorProfile: [Float] = [1.0, 0.602, 0.783, 0.834, 0.667, 0.799, 0.624, 0.984, 0.685, 0.663, 0.829, 0.647]

    static let lowestHz = 60.0
    static let highestHz = 2000.0
    /// En deçà, le chromagramme ne ressemble à aucune tonalité : le bruit est vers 0,29, et sur les vrais morceaux
    /// mesurés, les tonalités sous 0,3 étaient presque toutes fausses (justes à 40 % entre 0,3 et 0,5, à 80 % au-delà de 0,9).
    /// Une batterie dont la grosse caisse est accordée reçoit une tonalité, comme dans les logiciels DJ.
    static let minimumCorrelation: Float = 0.35

    /// Tonalité principale, ou `nil` s'il n'y a pas de contenu tonal net (silence, bruit, batterie seule).
    public static func key(of samples: [Float], sampleRate: Double) -> MusicalKey? {
        guard let match = bestMatch(samples, sampleRate: sampleRate), match.correlation >= minimumCorrelation else { return nil }
        return match.key
    }

    /// La tonalité la mieux corrélée et sa corrélation, ou `nil` s'il n'y a aucun pic tonal.
    static func bestMatch(_ samples: [Float], sampleRate: Double) -> (key: MusicalKey, correlation: Float)? {
        guard sampleRate >= 8000, samples.count >= Int(10 * sampleRate) else { return nil }
        guard let chroma = chromagram(samples, sampleRate: sampleRate) else { return nil }
        return bestKey(for: chroma)
    }

    private struct Peak { var frame: Int; var semitones: Double; var weight: Float }

    /// Chromagramme (do = 0), somme des chromagrammes de chaque trame ramenés à 1, ou `nil` s'il n'y a aucun pic.
    private static func chromagram(_ samples: [Float], sampleRate: Double) -> [Float]? {
        let size = Spectrum.powerOfTwo(atLeast: 0.6 * sampleRate)
        let hop = size / 2
        let spectrum = Spectrum(size: size)
        let binHz = sampleRate / Double(size)
        let low = max(2, Int(lowestHz / binHz)), high = min(spectrum.bins - 3, Int(highestHz / binHz))
        let frames = (samples.count - size) / hop + 1
        var magnitudes = [Float](repeating: 0, count: spectrum.bins)
        var peaks: [Peak] = []

        samples.withUnsafeBufferPointer { input in
            magnitudes.withUnsafeMutableBufferPointer { m in
                for frame in 0..<frames {
                    spectrum.magnitudes(of: input.baseAddress! + frame * hop, into: m.baseAddress!)
                    // Un pic tonal dépasse ses deux voisins de chaque côté et deux fois le niveau moyen de la trame.
                    var mean: Float = 0
                    vDSP_meanv(m.baseAddress! + low, 1, &mean, vDSP_Length(high - low + 1))
                    guard mean > 1e-7 else { continue }
                    for k in low...high {
                        let value = m[k]
                        guard value > 2 * mean, value > m[k - 1], value >= m[k + 1], value > m[k - 2], value >= m[k + 2] else { continue }
                        let denominator = m[k - 1] - 2 * value + m[k + 1]
                        let shift = denominator < 0 ? Double(0.5 * (m[k - 1] - m[k + 1]) / denominator) : 0
                        let frequency = (Double(k) + shift) * binHz
                        peaks.append(Peak(frame: frame, semitones: 12 * log2(frequency / 440), weight: value.squareRoot()))
                    }
                }
            }
        }
        guard !peaks.isEmpty else { return nil }

        // Accord global : moyenne circulaire de l'écart des pics à la note la plus proche.
        var sine = 0.0, cosine = 0.0
        for peak in peaks {
            let angle = 2 * Double.pi * (peak.semitones - peak.semitones.rounded())
            sine += Double(peak.weight) * Foundation.sin(angle)
            cosine += Double(peak.weight) * Foundation.cos(angle)
        }
        let tuning = atan2(sine, cosine) / (2 * Double.pi)

        var chroma = [Float](repeating: 0, count: 12)
        var frameChroma = [Float](repeating: 0, count: 12)
        var current = peaks[0].frame
        func addFrame() {
            let sum = frameChroma.reduce(0, +)
            if sum > 0 { for i in 0..<12 { chroma[i] += frameChroma[i] / sum } }
            frameChroma = [Float](repeating: 0, count: 12)
        }
        for peak in peaks {
            if peak.frame != current { addFrame(); current = peak.frame }
            let semitone = Int((peak.semitones - tuning).rounded())
            frameChroma[((semitone % 12) + 12 + 9) % 12] += peak.weight   // la = 9
        }
        addFrame()
        return chroma
    }

    /// La tonalité dont le profil est le mieux corrélé au chromagramme.
    private static func bestKey(for chroma: [Float]) -> (key: MusicalKey, correlation: Float) {
        var best = (key: MusicalKey(tonic: 0, isMinor: false), correlation: -Float.infinity)
        for isMinor in [false, true] {
            let profile = isMinor ? minorProfile : majorProfile
            for tonic in 0..<12 {
                let rotated = (0..<12).map { profile[($0 - tonic + 12) % 12] }
                let value = correlation(chroma, rotated)
                if value > best.correlation { best = (MusicalKey(tonic: tonic, isMinor: isMinor), value) }
            }
        }
        return best
    }

    private static func correlation(_ a: [Float], _ b: [Float]) -> Float {
        let meanA = a.reduce(0, +) / Float(a.count), meanB = b.reduce(0, +) / Float(b.count)
        var dot: Float = 0, normA: Float = 0, normB: Float = 0
        for i in a.indices {
            let x = a[i] - meanA, y = b[i] - meanB
            dot += x * y
            normA += x * x
            normB += y * y
        }
        return dot / max((normA * normB).squareRoot(), 1e-12)
    }
}
