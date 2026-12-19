import Foundation

/// Ce que l'analyse d'un morceau apprend de son son : forme d'onde, tempo et tonalité.
public struct TrackAnalysis: Hashable, Sendable {
    public var waveform: Waveform
    /// Battements par minute ; `nil` si aucun tempo net n'a été trouvé (morceau sans rythme).
    public var bpm: Double?
    public var key: MusicalKey?
    /// Le contrôle qualité du fichier ; `nil` si son format n'est pas reconnu.
    public var quality: QualityReport?
    /// La confiance dans le BPM (voir `TempoDetector.Result.confidence`) et la grille des temps.
    public var bpmConfidence: Double?
    public var grid: BeatGrid?

    public init(waveform: Waveform, bpm: Double?, key: MusicalKey?, quality: QualityReport? = nil,
                bpmConfidence: Double? = nil, grid: BeatGrid? = nil) {
        self.waveform = waveform
        self.bpm = bpm
        self.key = key
        self.quality = quality
        self.bpmConfidence = bpmConfidence
        self.grid = grid
    }
}

/// La grille des temps d'un morceau : où tombe le premier temps, et lequel des quatre premiers commence la mesure.
/// Les temps suivants se déduisent du BPM.
public struct BeatGrid: Hashable, Sendable {
    /// Le premier temps, en secondes depuis le début du morceau (moins d'un temps).
    public var firstBeat: Double
    /// Le temps (0 à 3, compté depuis `firstBeat`) qui commence la première mesure.
    public var downbeat: Int

    public init(firstBeat: Double, downbeat: Int) {
        self.firstBeat = firstBeat
        self.downbeat = ((downbeat % 4) + 4) % 4
    }

    /// La grille calée pour qu'un temps tombe pile à `time`, et que ce temps commence une mesure.
    public static func downbeat(at time: Double, bpm: Double) -> BeatGrid {
        let beat = 60 / bpm
        let first = (time.truncatingRemainder(dividingBy: beat) + beat).truncatingRemainder(dividingBy: beat)
        let index = Int(((time - first) / beat).rounded())
        return BeatGrid(firstBeat: first, downbeat: index)
    }
}

/// L'enveloppe d'un morceau, découpée en tranches égales du début à la fin.
public struct Waveform: Hashable, Sendable {
    /// Niveau de chaque tranche, de 0 (silence) à 255 (le plus fort du morceau).
    public var levels: [UInt8]

    public init(levels: [UInt8]) {
        self.levels = levels
    }

    /// Les tranches d'un passage du morceau, de `from` à `to` (fractions de sa durée) : la barre du lecteur
    /// ne montre que ce qu'il joue, quand un début ou une fin sont choisis.
    public func cropped(from: Double, to: Double) -> Waveform {
        let count = Double(levels.count)
        let first = Int((min(max(from, 0), 1) * count).rounded(.down))
        let last = Int((min(max(to, 0), 1) * count).rounded(.up))
        guard last > first else { return self }
        return Waveform(levels: Array(levels[first..<last]))
    }
}

/// Une tonalité : sa tonique et son mode.
public struct MusicalKey: Hashable, Sendable {
    /// La tonique, en demi-tons au-dessus de do : 0 = do, 1 = do♯, … 9 = la, 11 = si.
    public let tonic: Int
    public let isMinor: Bool

    public init(tonic: Int, isMinor: Bool) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.isMinor = isMinor
    }

    /// Un nombre de 0 à 23 pour le catalogue : les majeures de 0 à 11, les mineures de 12 à 23.
    public var index: Int { tonic + (isMinor ? 12 : 0) }

    public init?(index: Int) {
        guard (0..<24).contains(index) else { return nil }
        self.init(tonic: index % 12, isMinor: index >= 12)
    }

    /// La notation Camelot (« 8A » = la mineur), qui range les tonalités sur une roue :
    /// deux voisines se mixent bien ensemble.
    public var camelot: String {
        // Position sur la roue des quintes : do majeur = 8B, la mineur = 8A.
        let relativeMajor = isMinor ? (tonic + 3) % 12 : tonic
        let number = (relativeMajor * 7 % 12 + 7) % 12 + 1
        return "\(number)\(isMinor ? "A" : "B")"
    }

    /// Le numéro Camelot seul (1 à 12), pour trier en suivant la roue.
    public var camelotNumber: Int { Int(camelot.dropLast())! }

    /// La notation classique : « Am », « F♯ », « B♭m ».
    public var classic: String {
        let major = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        let minor = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]
        return isMinor ? minor[tonic] + "m" : major[tonic]
    }

    /// La notation classique écrite dans les fichiers, en caractères simples : « Am », « F#m », « Bb ».
    public var fileNotation: String {
        classic.replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
    }
}
