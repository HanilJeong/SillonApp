import Foundation

/// Où tombent les temps d'un morceau, d'après les attaques de son rythme, sur toute sa durée.
///
/// On connaît le tempo ; il reste à trouver la place des temps. On « replie » les attaques (`DeckDetail.onsets`)
/// sur la durée d'un temps, fenêtre après fenêtre (16 temps). On cherche d'abord une grille rigide, comme celle
/// d'un logiciel de DJ : une seule place pour tout le morceau, et un tempo à peine corrigé (un tempo légèrement
/// faux se voit comme une place qui glisse régulièrement). Autour d'elle, la place ne peut que dériver très
/// lentement, pour suivre un disque qui ne tourne pas tout à fait rond. Un break garde la grille, et un passage
/// à contretemps (intro, basse décalée) ne fait pas basculer le calage : la place ne saute jamais.
public struct BeatTrack: Sendable, Equatable {
    /// La durée d'un temps, en secondes de morceau : celle du tempo annoncé, corrigée de ce que montrent les attaques.
    public let beat: Double
    /// La place d'un temps (en secondes, à un nombre entier de temps près) autour de chaque repère ;
    /// un repère tous les `spacing` secondes, le premier à 0.
    let offsets: [Double]
    let spacing: Double
    /// La netteté du calage : combien de fois plus d'attaques sur les temps trouvés qu'en moyenne ailleurs.
    public let clarity: Double
    /// Le numéro d'un temps qui commence une mesure (de 4 temps) ; les numéros sont ceux de `beats(from:to:)`.
    public var downbeat = 0

    /// Sous cette netteté, le morceau n'a pas de rythme régulier : on ne cale pas ses temps.
    static let minimumClarity = 2.5
    private static let bins = 64
    /// Une fenêtre de 16 temps, un repère tous les 2 temps.
    private static let windowBeats = 16
    private static let hopBeats = 2
    /// La grille rigide admet un tempo faux de 0,5 % au plus.
    private static let maxTempoError = 0.005
    /// Autour d'elle, la place s'écarte de 4 cases au plus (1/16 de temps) et glisse de 0,2 % au plus.
    private static let corridor = 4
    private static let maxDrift = 0.002

    /// `nil` si le tempo est absurde ou si le morceau n'a pas de rythme régulier.
    public init?(onsets kicks: [Float], bpm: Double) {
        guard bpm > 30, bpm < 400 else { return nil }
        let bins = Self.bins
        // 1. La grille rigide : la droite (une place, et un tempo à peine corrigé) qui ramasse le plus d'attaques
        // sur tout le morceau. Elle ne peut pas basculer d'un passage à l'autre : une intro à contretemps reste
        // à contretemps de la grille, comme dans un logiciel de DJ.
        // Premier passage au tempo annoncé : il donne le tempo juste (une place qui glisse de tant de cases par
        // repère, c'est un temps plus long ou plus court d'autant). Second passage à ce tempo : les attaques se
        // replient alors bien les unes sur les autres.
        guard let rough = Self.fold(kicks, beat: 60 / bpm) else { return nil }
        let correction = Self.line(in: rough, maxTempoError: Self.maxTempoError).slope / Double(Self.hopBeats * bins)
        let beat = 60 / bpm * (1 + correction)
        guard let (folded, windowCount) = correction == 0 ? rough : Self.fold(kicks, beat: beat) else { return nil }
        let line = Self.line(in: (folded, windowCount), maxTempoError: Self.maxTempoError / 10)
        let average = folded.reduce(0, +) / Float(windowCount * bins)
        let center = Double(windowCount - 1) / 2

        // 2. Autour de la droite, dans un couloir étroit : le chemin qui ramasse le plus d'attaques sans sauter
        // (une case au plus d'un repère au suivant, et bouger coûte un peu). Il suit un disque qui ne tourne pas
        // tout à fait rond ; il ne peut pas quitter la grille.
        let reach = Self.corridor
        let states = 2 * reach + 1
        // Une case de plus de chaque côté, pour trouver le sommet de la bosse au bord du couloir.
        let width = states + 2
        var values = [Float](repeating: 0, count: windowCount * width)
        for w in 0..<windowCount {
            let origin = Double(line.place) + line.slope * (Double(w) - center) - Double(reach + 1)
            for k in 0..<width {
                let position = origin + Double(k)
                let whole = position.rounded(.down)
                let fraction = Float(position - whole)
                let b = ((Int(whole) % bins) + bins) % bins
                values[w * width + k] = folded[w * bins + b] * (1 - fraction) + folded[w * bins + (b + 1) % bins] * fraction
            }
        }
        let stepCost = average * 0.5
        var score = [Float](repeating: 0, count: windowCount * states)
        var from = [Int8](repeating: 0, count: windowCount * states)
        for k in 0..<states { score[k] = values[k + 1] }
        for w in 1..<windowCount {
            for k in 0..<states {
                var best = score[(w - 1) * states + k], move: Int8 = 0
                for delta in [-1, 1] where k - delta >= 0 && k - delta < states {
                    let candidate = score[(w - 1) * states + k - delta] - stepCost
                    if candidate > best { best = candidate; move = Int8(delta) }
                }
                score[w * states + k] = best + values[w * width + k + 1]
                from[w * states + k] = move
            }
        }
        // À égalité, au plus près de la droite.
        var state = reach
        for distance in 1...reach {
            for k in [reach - distance, reach + distance] where score[(windowCount - 1) * states + k] > score[(windowCount - 1) * states + state] { state = k }
        }
        var path = [Int](repeating: 0, count: windowCount)
        for w in stride(from: windowCount - 1, through: 0, by: -1) {
            path[w] = state
            state -= Int(from[w * states + state])
        }

        // La netteté : les attaques ramassées sur le chemin, contre la moyenne de tout le reste.
        var onPath: Float = 0
        for w in 0..<windowCount { onPath += values[w * width + path[w] + 1] }
        clarity = Double(onPath / Float(windowCount) / average)
        guard clarity >= Self.minimumClarity else { return nil }

        // 3. L'écart à la droite, en cases : entre deux cases, le sommet de la bosse. Un repère pèse ce qu'il a
        // d'attaques au-dessus de la moyenne (un break ne pèse rien).
        var gaps = [Double](repeating: 0, count: windowCount), weights = [Double](repeating: 0, count: windowCount)
        for w in 0..<windowCount {
            let k = w * width + path[w] + 1
            let left = values[k - 1], middle = values[k], right = values[k + 1]
            var fine = 0.0
            let curvature = left - 2 * middle + right
            if curvature < 0, middle >= left, middle >= right { fine = Double(0.5 * (left - right) / curvature) }
            gaps[w] = Double(path[w] - reach) + fine
            weights[w] = Double(max(middle - average, 0))
        }
        // La droite est reprise au plus juste : celle qui passe au mieux par les places trouvées.
        var weight = 0.0, sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0
        for w in 0..<windowCount {
            let x = Double(w) - center
            weight += weights[w]
            sumX += weights[w] * x
            sumY += weights[w] * gaps[w]
            sumXX += weights[w] * x * x
            sumXY += weights[w] * x * gaps[w]
        }
        var shift = 0.0, tilt = 0.0
        if weight > 0 {
            let determinant = weight * sumXX - sumX * sumX
            // Une pente ne se mesure que sur des repères assez étalés.
            if determinant > 16 * weight * weight { tilt = (weight * sumXY - sumX * sumY) / determinant }
            shift = (sumY - tilt * sumX) / weight
        }
        // Ce qui reste autour de la droite est lissé sur une quinzaine de repères ; là où il n'y a pas d'attaques
        // (break, intro), la place revient doucement sur la droite.
        let prior = Double(average) * 3
        let span = 8
        var smooth = [Double](repeating: 0, count: windowCount)
        for w in 0..<windowCount {
            var sum = 0.0, total = prior
            for other in max(0, w - span)...min(windowCount - 1, w + span) {
                let share = weights[other] * (1 - Double(abs(other - w)) / Double(span + 1))
                sum += (gaps[other] - shift - tilt * (Double(other) - center)) * share
                total += share
            }
            smooth[w] = sum / total
        }
        // Et elle ne glisse jamais vite : le suivi de Sync n'a jamais d'à-coup à rattraper.
        let maxStep = Self.maxDrift * Double(Self.hopBeats * bins)
        var forward = smooth, backward = smooth
        for w in 1..<windowCount { forward[w] = min(max(smooth[w], forward[w - 1] - maxStep), forward[w - 1] + maxStep) }
        for w in stride(from: windowCount - 2, through: 0, by: -1) { backward[w] = min(max(smooth[w], backward[w + 1] - maxStep), backward[w + 1] + maxStep) }
        let places = (0..<windowCount).map { w in
            (Double(line.place) + shift + (line.slope + tilt) * (Double(w) - center) + (forward[w] + backward[w]) / 2) / Double(bins) * beat
        }
        self.beat = beat
        // Vérifié sur une grosse caisse de synthèse : la place trouvée est à 2 ms de son vrai début.
        offsets = places
        spacing = Double(Self.hopBeats) * beat
    }

    /// Une grille régulière : un temps à `firstBeat`, puis tous les `60 / bpm` secondes.
    public init?(firstBeat: Double, bpm: Double) {
        guard bpm > 30, bpm < 400 else { return nil }
        beat = 60 / bpm
        offsets = [firstBeat]
        spacing = 1
        clarity = 0
    }

    /// La grille régulière `grid` à `bpm`, avec ses débuts de mesure.
    public init?(grid: BeatGrid, bpm: Double) {
        self.init(firstBeat: grid.firstBeat, bpm: bpm)
        downbeat = grid.downbeat
    }

    /// Le repli des attaques à raison d'un temps toutes les `beat` secondes : pour chaque repère (un tous les
    /// 2 temps), la force des attaques dans chacune des `bins` cases du temps, sommée sur les 16 temps autour.
    /// `nil` si le morceau est trop court ou muet.
    private static func fold(_ kicks: [Float], beat: Double) -> (folded: [Float], windowCount: Int)? {
        let beatCount = Int(Double(kicks.count) / DeckDetail.frameRate / beat)
        guard beatCount >= windowBeats else { return nil }
        // Chaque temps du morceau, découpé en `bins` cases.
        var rows = [Float](repeating: 0, count: beatCount * bins)
        for n in 0..<beatCount {
            for b in 0..<bins {
                rows[n * bins + b] = DeckDetail.value(kicks, at: (Double(n) + Double(b) / Double(bins)) * beat)
            }
        }
        let windowCount = (beatCount - 1) / hopBeats + 1
        var folded = [Float](repeating: 0, count: windowCount * bins)
        for w in 0..<windowCount {
            let center = w * hopBeats
            let first = max(0, center - windowBeats / 2), last = min(beatCount, center + windowBeats / 2)
            for n in first..<last {
                for b in 0..<bins { folded[w * bins + b] += rows[n * bins + b] }
            }
        }
        guard folded.contains(where: { $0 > 0 }) else { return nil }
        return (folded, windowCount)
    }

    /// La droite qui ramasse le plus d'attaques : sa place au milieu du morceau (en cases) et sa pente (en cases
    /// par repère), pour un tempo faux de `maxTempoError` au plus. À égalité, la plus petite pente gagne.
    private static func line(in fold: (folded: [Float], windowCount: Int), maxTempoError: Double) -> (place: Int, slope: Double) {
        let (folded, windowCount) = fold
        let center = Double(windowCount - 1) / 2
        let slopeStep = 1 / Double(windowCount)
        let slopeCount = Int((maxTempoError * Double(hopBeats * bins) / slopeStep).rounded(.up))
        var best: (score: Float, place: Int, slope: Double) = (-1, 0, 0)
        var sums = [Float](repeating: 0, count: bins)
        for step in 0...(2 * slopeCount) {
            // 0, +1, −1, +2, −2… : les petites pentes d'abord.
            let slope = Double(step.isMultiple(of: 2) ? -step / 2 : (step + 1) / 2) * slopeStep
            for b in 0..<bins { sums[b] = 0 }
            // Des fenêtres qui ne se recouvrent pas : chaque temps compte une fois.
            for w in stride(from: 0, to: windowCount, by: windowBeats / hopBeats) {
                let shift = slope * (Double(w) - center)
                let whole = shift.rounded(.down)
                let fraction = Float(shift - whole)
                let base = ((Int(whole) % bins) + bins) % bins
                for b in 0..<bins {
                    let first = (b + base) % bins
                    sums[b] += folded[w * bins + first] * (1 - fraction) + folded[w * bins + (first + 1) % bins] * fraction
                }
            }
            for b in 0..<bins where sums[b] > best.score { best = (sums[b], b, slope) }
        }
        return (best.place, best.slope)
    }

    /// La place d'un temps (à un nombre entier de temps près) autour de `time`.
    func offset(at time: Double) -> Double {
        guard offsets.count > 1 else { return offsets[0] }
        let position = min(max(time / spacing, 0), Double(offsets.count - 1))
        let index = min(Int(position), offsets.count - 2)
        let fraction = position - Double(index)
        return offsets[index] * (1 - fraction) + offsets[index + 1] * fraction
    }

    /// Le compte des temps à `time` : un nombre entier pile sur un temps, 0,5 à mi-chemin entre deux.
    public func beats(at time: Double) -> Double {
        (time - offset(at: time)) / beat
    }

    /// L'instant le plus proche de `time` où le compte des temps a pour partie fractionnaire `phase` (0 : pile sur un temps).
    public func time(near time: Double, phase: Double) -> Double {
        var result = time
        // La place des temps glisse à peine : deux passes suffisent.
        for _ in 0..<2 {
            let now = beats(at: result)
            var delta = phase - (now - now.rounded(.down))
            delta -= delta.rounded()
            result += delta * beat
        }
        return result
    }

    /// Les temps de `start` à `end` (en secondes), dans l'ordre : l'instant de chacun et son numéro.
    public func beats(from start: Double, to end: Double) -> [(time: Double, index: Int)] {
        var result: [(time: Double, index: Int)] = []
        var time = self.time(near: start, phase: 0)
        if time < start { time = self.time(near: time + beat, phase: 0) }
        while time <= end, result.count < 2048 {
            result.append((time, Int(beats(at: time).rounded())))
            let next = self.time(near: time + beat, phase: 0)
            guard next > time + beat / 2 else { break }
            time = next
        }
        return result
    }

    /// Vrai si le temps numéro `index` commence une mesure.
    public func isDownbeat(_ index: Int) -> Bool {
        ((index - downbeat) % 4 + 4) % 4 == 0
    }

    /// L'instant du début de mesure le plus proche de `time`.
    public func downbeatTime(near time: Double) -> Double {
        let nearest = self.time(near: time, phase: 0)
        let past = ((Int(beats(at: nearest).rounded()) - downbeat) % 4 + 4) % 4
        return self.time(near: nearest + Double(past <= 2 ? -past : 4 - past) * beat, phase: 0)
    }

    /// Les mêmes temps, avec les débuts de mesure de `grid` (la grille régulière de l'analyse, à `bpm`) :
    /// les deux suites de temps sont rapprochées autour de `time`.
    public func withDownbeats(of grid: BeatGrid, bpm: Double, around time: Double) -> BeatTrack {
        var result = self
        result.downbeat = grid.downbeat + Int((beats(at: time) - (time - grid.firstBeat) * bpm / 60).rounded())
        return result
    }
}
