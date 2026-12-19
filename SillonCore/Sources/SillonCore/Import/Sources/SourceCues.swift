import Foundation

/// Un repère posé dans un autre logiciel (rekordbox) : un cue, une boucle, un fondu…
///
/// Le type et l'emplacement sont séparés : une boucle peut être un hot cue ou un memory cue.
public struct SourceCue: Codable, Hashable, Sendable {
    /// Dans rekordbox : 0 cue, 1 fondu d'entrée, 2 fondu de sortie, 3 chargement, 4 boucle. Une autre valeur
    /// est gardée telle quelle ; `nil` : type absent ou illisible dans l'export.
    public var type: Int?
    /// -1 : memory cue ; 0 à 7 : hot cue A à H.
    public var slot: Int
    /// En secondes depuis le début du fichier.
    public var start: Double
    /// La fin d'une boucle, en secondes.
    public var end: Double?
    public var name: String?
    /// La couleur en 0xRRVVBB, si le logiciel en donne une.
    public var color: Int?

    public init(type: Int?, slot: Int, start: Double, end: Double? = nil, name: String? = nil, color: Int? = nil) {
        self.type = type
        self.slot = slot
        self.start = start
        self.end = end
        self.name = name
        self.color = color
    }

    public var isHotCue: Bool { slot >= 0 }
}

/// Une ancre de la grille rythmique d'un autre logiciel : à partir de `time`, `bpm` battements par minute.
public struct SourceGridAnchor: Codable, Hashable, Sendable {
    public var time: Double
    public var bpm: Double
    /// La mesure telle que le logiciel l'écrit (« 4/4 »).
    public var meter: String?
    /// Le temps de la mesure à `time`, à partir de 1.
    public var beat: Int?

    public init(time: Double, bpm: Double, meter: String? = nil, beat: Int? = nil) {
        self.time = time
        self.bpm = bpm
        self.meter = meter
        self.beat = beat
    }
}

/// Ce qu'un autre logiciel sait du placement dans un morceau : cues, grille, et son propre BPM et sa tonalité.
/// Gardé tel quel, jamais appliqué à l'analyse de Sillon.
public struct SourceCues: Codable, Hashable, Sendable {
    public var cues: [SourceCue] = []
    public var anchors: [SourceGridAnchor] = []
    public var bpm: Double?
    /// La tonalité telle que le logiciel l'écrit (« Am », « 8A »…).
    public var key: String?

    public init(cues: [SourceCue] = [], anchors: [SourceGridAnchor] = [], bpm: Double? = nil, key: String? = nil) {
        self.cues = cues
        self.anchors = anchors
        self.bpm = bpm
        self.key = key
    }

    /// Des cues ou une grille : ce qu'un DJ prépare, et qui ne doit jamais partir en silence.
    /// Un BPM ou une tonalité seuls se recalculent : ils ne sont pas mis de côté.
    public var hasMarks: Bool { !cues.isEmpty || !anchors.isEmpty }
    public var isEmpty: Bool { !hasMarks && bpm == nil && key == nil }

    /// Le JSON gardé dans `cueStash` : toujours écrit pareil, pour reconnaître une même mise de côté.
    var stashData: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

/// Une entrée de la collection d'un autre logiciel qui porte des cues, une grille, un BPM ou une tonalité.
public struct SourceCueEntry: Sendable {
    /// Le logiciel (« rekordbox »).
    public var source: String
    /// L'emplacement tel que le logiciel l'écrit (« file://localhost/… »).
    public var location: String?
    public var title: String?
    public var artist: String?
    /// La durée annoncée par le logiciel, en secondes entières.
    public var duration: Double?
    /// Le morceau de l'import qui correspond à ce fichier.
    public var trackID: Track.ID?
    public var marks: SourceCues
    /// L'entrée est incomplète (un repère sans position lisible) ou ambiguë (un identifiant en double dans l'export) :
    /// elle ne remplace jamais des cues déjà gardés, elle est mise de côté.
    public var isDoubtful = false
}

/// Pourquoi des cues ont été mis de côté (table `cueStash`) au lieu d'être rattachés à un morceau.
public struct CueStashReason: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// L'emplacement de l'export ne se lit pas comme un fichier.
    public static let unreadableLocation = CueStashReason(rawValue: "emplacement illisible")
    /// Aucun morceau de la bibliothèque n'est sûrement ce fichier.
    public static let noCertainTrack = CueStashReason(rawValue: "aucun morceau sûr")
    /// L'entrée correspond à plusieurs morceaux.
    public static let severalTracks = CueStashReason(rawValue: "plusieurs morceaux")
    /// Plusieurs entrées de l'export visent le même morceau.
    public static let sharedTrack = CueStashReason(rawValue: "plusieurs entrées pour un morceau")
    /// L'entrée de l'export est incomplète ou ambiguë : elle ne doit pas remplacer des cues déjà gardés.
    public static let doubtfulEntry = CueStashReason(rawValue: "entrée douteuse")
    /// Un nouvel import a remplacé ces cues : l'ancien ensemble est gardé ici.
    public static let replaced = CueStashReason(rawValue: "cues remplacés par un import")
    /// Fusion de doublons : le morceau gardé avait déjà ses cues.
    public static let merged = CueStashReason(rawValue: "fusion de doublons")
    /// Le morceau a été retiré de la bibliothèque.
    public static let removed = CueStashReason(rawValue: "morceau retiré")
    /// La bibliothèque a été remplacée par un export iTunes.
    public static let iTunesReimport = CueStashReason(rawValue: "réimport iTunes")
}
