import Accelerate
import Foundation

/// Détection du tempo d'un signal mono.
///
/// 1. Enveloppe des attaques : flux spectral (différence positive des log-amplitudes), graves et aigus pesés à égalité.
/// 2. Estimation grossière : autocorrélation de l'enveloppe, avec un léger a priori vers 128 BPM pour départager les octaves.
/// 3. Affinage : on « replie » l'enveloppe sur une période candidate ; plus la période est juste, plus les attaques
///    s'empilent au même endroit. On cherche de plus en plus finement, sur une part de plus en plus grande du signal.
/// 4. Grille : le repli sur un temps donne la place des temps ; les graves, la place du premier temps de la mesure.
///
/// Mesuré le 2026-12-11 sur 361 morceaux analysés par rekordbox : 302 au même BPM (267 avant), 14 à la moitié ou au double,
/// 21 aux 4/3 ou 3/2 (42 avant). Sur 283 morceaux au BPM écrit dans le fichier : 229 identiques (225 avant).
/// Grille, comparée à celle de rekordbox (décalée chez lui de ≈ 40 ms, sans doute le délai du décodeur MP3 / AAC) :
/// à 20 ms pour 54 % des morceaux, à 40 ms pour 67 %, sur le contretemps pour 20 %.
public enum TempoDetector {
    static let minBPM = 78.0
    static let maxBPM = 180.0
    /// Sous cette confiance, le BPM est signalé « à vérifier » : 15 % des morceaux de rekordbox, dont plus de la moitié
    /// ont vraiment un BPM faux ; la moitié des BPM faux sont ainsi signalés.
    public static let doubtfulConfidence = 1.15

    public struct Result: Hashable, Sendable {
        /// Arrondi à 2 décimales, dans [78, 180[.
        public var bpm: Double
        /// Le score du tempo trouvé, divisé par celui du meilleur tempo « cousin » (×2/3, ×3/4, ×4/3, ×3/2, ×2, ×1/2).
        public var confidence: Double
        /// Le premier temps de la grille, en secondes depuis le début de `samples` (entre 0 et un temps).
        public var firstBeat: Double
        /// Le temps (0 à 3, compté depuis `firstBeat`) qui commence la mesure.
        public var downbeat: Int
    }

    /// Tempo en BPM (arrondi à 2 décimales, dans [78, 180[), ou `nil` si le signal n'a pas de pulsation nette.
    public static func bpm(of samples: [Float], sampleRate: Double) -> Double? {
        analyze(samples, sampleRate: sampleRate)?.bpm
    }

    /// Tempo, confiance et grille ; `nil` si le signal n'a pas de pulsation nette.
    public static func analyze(_ samples: [Float], sampleRate: Double) -> Result? {
        guard sampleRate >= 8000, samples.count >= Int(10 * sampleRate) else { return nil }
        let size = Spectrum.powerOfTwo(atLeast: 0.023 * sampleRate)
        let hop = size / 2
        let framesPerSecond = sampleRate / Double(hop)

        var (envelope, low) = onsetEnvelope(samples, size: size, hop: hop, sampleRate: sampleRate)
        guard prepare(&envelope) else { return nil }

        guard let coarse = coarseTempo(envelope, framesPerSecond: framesPerSecond) else { return nil }
        let refined = refine(coarse.bpm, envelope: envelope, framesPerSecond: framesPerSecond)
        let bpm = (min(max(refined, minBPM), maxBPM - 0.01) * 100).rounded() / 100
        let lowUsable = prepare(&low)
        let grid = grid(envelope, low: lowUsable ? low : envelope, bpm: bpm, framesPerSecond: framesPerSecond)
        return Result(bpm: bpm, confidence: coarse.confidence, firstBeat: grid.first, downbeat: grid.downbeat)
    }

    // MARK: Enveloppe des attaques

    /// Une valeur par trame : somme du flux des graves (< 200 Hz) et du flux des aigus (jusqu'à 5 kHz), chacun moyenné ;
    /// et le flux des graves seuls (la grosse caisse), pour trouver le début des mesures.
    private static func onsetEnvelope(_ samples: [Float], size: Int, hop: Int, sampleRate: Double) -> (all: [Float], low: [Float]) {
        let spectrum = Spectrum(size: size)
        let binHz = sampleRate / Double(size)
        let first = max(1, Int(30 / binHz))
        let split = max(first + 1, Int(200 / binHz))
        let end = min(spectrum.bins, max(split + 2, Int(5000 / binHz)))
        let count = end - first
        let frames = (samples.count - size) / hop + 1

        var magnitudes = [Float](repeating: 0, count: spectrum.bins)
        var scaled = [Float](repeating: 0, count: count)
        var logs = [Float](repeating: 0, count: count)
        var previous = [Float](repeating: 0, count: count)
        var diff = [Float](repeating: 0, count: count)
        var envelope = [Float](repeating: 0, count: frames)
        var lowEnvelope = [Float](repeating: 0, count: frames)
        let lowCount = split - first, highCount = end - split
        var gain: Float = 100
        var zero: Float = 0
        var n = Int32(count)

        samples.withUnsafeBufferPointer { input in
            magnitudes.withUnsafeMutableBufferPointer { magnitudes in
                for frame in 0..<frames {
                    spectrum.magnitudes(of: input.baseAddress! + frame * hop, into: magnitudes.baseAddress!)
                    vDSP_vsmul(magnitudes.baseAddress! + first, 1, &gain, &scaled, 1, vDSP_Length(count))
                    vvlog1pf(&logs, scaled, &n)
                    if frame == 0 { previous = logs }   // pas d'attaque fictive sur la première trame
                    vDSP_vsub(previous, 1, logs, 1, &diff, 1, vDSP_Length(count))
                    vDSP_vthres(diff, 1, &zero, &diff, 1, vDSP_Length(count))
                    var low: Float = 0, high: Float = 0
                    vDSP_sve(diff, 1, &low, vDSP_Length(lowCount))
                    diff.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + lowCount, 1, &high, vDSP_Length(highCount)) }
                    envelope[frame] = low / Float(lowCount) + high / Float(highCount)
                    lowEnvelope[frame] = low / Float(lowCount)
                    swap(&previous, &logs)
                }
            }
        }
        return (envelope, lowEnvelope)
    }

    /// Retire la moyenne locale (± 0,5 s) et les valeurs négatives, puis centre l'enveloppe.
    /// Renvoie `false` si l'enveloppe est quasi plate (silence, son soutenu).
    private static func prepare(_ envelope: inout [Float]) -> Bool {
        let n = envelope.count
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + Double(envelope[i]) }
        let radius = 20
        var peak: Float = 0
        for i in 0..<n {
            let a = max(0, i - radius), b = min(n, i + radius + 1)
            let mean = Float((prefix[b] - prefix[a]) / Double(b - a))
            envelope[i] = max(0, envelope[i] - mean)
            peak = max(peak, envelope[i])
        }
        // Un accord soutenu ou un souffle ne fait que de petites ondulations (< 0,1) ; une vraie attaque dépasse 1.
        guard peak > 0.3 else { return false }
        // Léger lissage : une attaque tombe rarement pile sur une trame, et l'autocorrélation aime les pics un peu larges.
        let raw = envelope
        for i in 1..<(n - 1) { envelope[i] = 0.25 * raw[i - 1] + 0.5 * raw[i] + 0.25 * raw[i + 1] }
        var mean: Float = 0
        vDSP_meanv(envelope, 1, &mean, vDSP_Length(n))
        var negated = -mean
        vDSP_vsadd(envelope, 1, &negated, &envelope, 1, vDSP_Length(n))
        return true
    }

    // MARK: Estimation grossière

    /// Tempo (BPM) donnant le meilleur score d'autocorrélation, avec sa confiance, ou `nil` si aucune périodicité nette.
    /// On cherche jusqu'à 360 BPM pour qu'un tempo de 90 (doublé : 180) soit repéré ; le résultat est ramené dans [78, 180[.
    /// Le score d'un tempo est la somme de l'autocorrélation à ses 8 premiers multiples (comme un repli de l'enveloppe) :
    /// une grille qui accueille plus d'attaques que sa moitié ou ses 3/2 l'emporte. Le même nombre de multiples pour
    /// tous les tempos : avec « tous les multiples jusqu'à 4 s », les tempos rapides en avaient plus et prenaient le
    /// dessus (105 BPM lu 140, les 4/3, sur 40 morceaux de 361).
    private static func coarseTempo(_ envelope: [Float], framesPerSecond fps: Double) -> (bpm: Double, confidence: Double)? {
        let n = envelope.count
        let multiples = 8
        let maxLag = Int(Double(multiples) * 60 / minBPM * fps) + 2
        guard n > 2 * maxLag else { return nil }

        var energy: Float = 0
        vDSP_svesq(envelope, 1, &energy, vDSP_Length(n))
        guard energy > 0 else { return nil }
        var correlation = [Double](repeating: 0, count: maxLag + 2)
        envelope.withUnsafeBufferPointer { e in
            for lag in 1...maxLag {
                var dot: Float = 0
                vDSP_dotpr(e.baseAddress!, 1, e.baseAddress! + lag, 1, &dot, vDSP_Length(n - lag))
                correlation[lag] = Double(dot) / Double(n - lag) / (Double(energy) / Double(n))
            }
        }

        var best: (bpm: Double, weighted: Double, mean: Double)?
        var scores: [(bpm: Double, weighted: Double, raw: Double)] = []
        var bpm = minBPM
        while bpm < 2 * maxBPM {
            let period = 60 * fps / bpm
            var sum = 0.0
            for m in 1...multiples {
                let lag = Double(m) * period
                let i = Int(lag)
                sum += correlation[i] * (1 - (lag - Double(i))) + correlation[i + 1] * (lag - Double(i))
            }
            // A priori doux : une gaussienne (en octaves) autour de 128 BPM.
            let octaves = log2(bpm / 128) / 0.7
            let weighted = sum * exp(-0.5 * octaves * octaves)
            scores.append((bpm, weighted, sum))
            if best == nil || weighted > best!.weighted { best = (bpm, weighted, sum / Double(multiples)) }
            bpm += 0.25
        }
        guard let best, best.mean >= 0.1 else { return nil }
        var rival = 0.0
        for ratio in [2.0 / 3, 0.75, 4.0 / 3, 1.5, 2, 0.5] {
            let target = best.bpm * ratio
            for score in scores where abs(score.bpm - target) <= 1.5 { rival = max(rival, score.weighted) }
        }
        var tempo = best.bpm
        // Un tempo rapide (drum & bass, 174) se lit parfois aux 2/3 (116), que l'a priori vers 128 avantage : si les 3/2
        // accueillent presque autant d'attaques (90 %) sans l'a priori, on les prend.
        let bestRaw = scores.filter { abs($0.bpm - best.bpm) <= 0.3 }.map(\.raw).max() ?? 0
        if best.bpm * 1.5 < maxBPM,
           let faster = scores.filter({ abs($0.bpm - best.bpm * 1.5) <= 1 }).max(by: { $0.raw < $1.raw }),
           faster.raw > 0.9 * bestRaw {
            tempo = faster.bpm
        }
        while tempo >= maxBPM { tempo /= 2 }   // la recherche va jusqu'à 2 × 180 : au-delà de 180, on prend la moitié
        return (tempo, rival > 0 ? best.weighted / rival : 10)
    }

    // MARK: Grille

    /// Le premier temps (en secondes, entre 0 et un temps) et le temps (0 à 3) qui commence la mesure.
    /// Le repli de l'enveloppe sur un temps montre où tombent les attaques ; la mesure commence sur le temps qui porte
    /// le plus de grosse caisse. Le flux d'une trame mesure le son jusqu'à sa fin : une attaque y apparaît environ une
    /// trame (12 ms) trop tôt, vérifié sur une grosse caisse de synthèse.
    private static func grid(_ envelope: [Float], low: [Float], bpm: Double, framesPerSecond fps: Double) -> (first: Double, downbeat: Int) {
        let period = 60 * fps / bpm
        let bins = 96
        var histogram = [Double](repeating: 0, count: bins + 1)
        var position = 0.0
        let step = Double(bins) / period
        for value in envelope {
            let b = Int(position), w = position - Double(b)
            let v = Double(max(value, 0))
            histogram[b] += v * (1 - w)
            histogram[b + 1] += v * w
            position += step
            if position >= Double(bins) { position -= Double(bins) }
        }
        histogram[0] += histogram[bins]
        var smooth = [Double](repeating: 0, count: bins)
        for b in 0..<bins {
            smooth[b] = 0.25 * histogram[(b + bins - 1) % bins] + 0.5 * histogram[b] + 0.25 * histogram[(b + 1) % bins]
        }
        let top = smooth.indices.max { smooth[$0] < smooth[$1] }!
        let (a, b, c) = (smooth[(top + bins - 1) % bins], smooth[top], smooth[(top + 1) % bins])
        let denominator = a - 2 * b + c
        let offset = denominator < 0 ? max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) : 0
        let phase = (Double(top) + offset) / Double(bins) * period
        var first = (phase + 1) / fps
        let beat = period / fps
        var shift = 0
        while first >= beat { first -= beat; shift += 1 }

        var sums = [Double](repeating: 0, count: 4)
        var k = 0
        var t = phase
        while t < Double(low.count - 2) {
            let i = Int(t.rounded())
            var v = 0.0
            for j in max(0, i - 1)...min(low.count - 1, i + 1) { v = max(v, Double(low[j])) }
            sums[k % 4] += v
            k += 1
            t += period
        }
        let strongest = sums.indices.max { sums[$0] < sums[$1] }!
        return (first, (strongest + shift) % 4)
    }

    // MARK: Affinage

    /// Cherche le tempo qui empile le mieux les attaques, en trois passes de plus en plus fines sur des fenêtres de plus en plus longues.
    private static func refine(_ start: Double, envelope: [Float], framesPerSecond fps: Double) -> Double {
        var tempo = start
        var histogram = [Double](repeating: 0, count: 600)
        // (longueur de la fenêtre en trames, demi-largeur de la recherche en BPM, pas en BPM) : le tempo grossier est
        // juste à ±0,5 près, et chaque passe, sur une fenêtre plus longue, resserre la recherche. Une première passe trop
        // large sur 9 s dérivait vers le haut (126,15 au lieu de 124 sur de vrais morceaux).
        let stages: [(Int, Double, Double)] = [(Int(30 * fps), 0.8, 0.02), (Int(120 * fps), 0.25, 0.01), (envelope.count, 0.08, 0.004)]
        envelope.withUnsafeBufferPointer { e in
            for (window, half, step) in stages {
                let length = min(e.count, window)
                let reach = Int(half / step)
                let bins = min(histogram.count - 1, max(8, Int(2 * 60 * fps / tempo)))
                var scores = [Double](repeating: 0, count: 2 * reach + 1)
                for k in 0..<scores.count {
                    let candidate = tempo + Double(k - reach) * step
                    scores[k] = foldScore(e, count: length, period: 60 * fps / candidate, bins: bins, histogram: &histogram)
                }
                let top = scores.indices.max { scores[$0] < scores[$1] }!
                var offset = 0.0
                if top > 0, top < scores.count - 1 {
                    let (a, b, c) = (scores[top - 1], scores[top], scores[top + 1])
                    let denominator = a - 2 * b + c
                    if denominator < 0 { offset = max(-0.5, min(0.5, 0.5 * (a - c) / denominator)) }
                }
                tempo += (Double(top - reach) + offset) * step
            }
        }
        return tempo
    }

    /// Replie les `count` premières valeurs sur `period` trames (en `bins` cases) ; plus le repli est « pointu », plus le score est haut.
    private static func foldScore(
        _ e: UnsafeBufferPointer<Float>, count: Int, period: Double, bins: Int, histogram: inout [Double]
    ) -> Double {
        for i in 0...bins { histogram[i] = 0 }
        let step = Double(bins) / period
        let limit = Double(bins)
        var position = 0.0
        for i in 0..<count {
            let b = Int(position)
            let w = position - Double(b)
            let value = Double(e[i])
            histogram[b] += value * (1 - w)
            histogram[b + 1] += value * w
            position += step
            if position >= limit { position -= limit }
        }
        histogram[0] += histogram[bins]   // la dernière case se rabat sur la première
        var sum = 0.0
        for b in 0..<bins { sum += histogram[b] * histogram[b] }
        return sum
    }
}
