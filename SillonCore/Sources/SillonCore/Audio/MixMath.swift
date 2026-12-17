import Foundation

/// Les calculs du mini mix.
public enum MixMath {
    /// La plus grande variation de vitesse acceptée pour synchroniser : ±50 %.
    public static let maxTempo = 0.5

    /// Le réglage de tempo qui donne à un morceau de `bpm` le tempo `target`. On cale sur le BPM, son double
    /// ou sa moitié, au plus proche (un morceau à 87 se cale sur un autre à 174). `nil` au-delà de ±50 %.
    public static func syncedTempo(bpm: Double, target: Double) -> (tempo: Double, factor: Double)? {
        guard bpm > 0, target > 0 else { return nil }
        let factor = [1.0, 2, 0.5].min { abs(target / (bpm * $0) - 1) < abs(target / (bpm * $1) - 1) }!
        let tempo = target / (bpm * factor) - 1
        return abs(tempo) <= maxTempo ? (tempo, factor) : nil
    }

    /// Le volume de chaque platine pour une position du crossfader, de −1 (tout A) à 1 (tout B).
    /// Une courbe de table DJ : au milieu, les deux passent en entier ; vers un bord, l'autre s'éteint en douceur.
    public static func crossfaderGains(_ position: Float) -> (a: Float, b: Float) {
        let t = Double((min(max(position, -1), 1) + 1) / 2)
        return (Float(cos(max(0, t - 0.5) * .pi)), Float(cos(max(0, 0.5 - t) * .pi)))
    }

    /// Une boucle de `length` temps (0,5 ; 1 ; 2 ; 4…) posée sur la grille : elle commence sur le temps qui vient
    /// de passer à `position`, ou sur le prochain s'il est à moins d'un huitième de temps. `nil` si elle sortirait du morceau.
    public static func loopRange(on beats: BeatTrack, at position: TimeInterval, length: Double, duration: TimeInterval)
        -> (start: TimeInterval, end: TimeInterval)? {
        let count = beats.beats(at: position)
        var whole = count.rounded(.down)
        if whole + 1 - count < 1.0 / 8 { whole += 1 }
        let start = beats.time(near: position + (whole - count) * beats.beat, phase: 0)
        return loopEnd(on: beats, start: start, length: length, duration: duration).map { (start, $0) }
    }

    /// La fin d'une boucle de `length` temps qui commence à `start` (un temps de la grille) ; `nil` hors du morceau.
    public static func loopEnd(on beats: BeatTrack, start: TimeInterval, length: Double, duration: TimeInterval) -> TimeInterval? {
        guard length > 0, start >= 0 else { return nil }
        let end = beats.time(near: start + length * beats.beat, phase: length - length.rounded(.down))
        return end > start && end <= duration ? end : nil
    }
}
