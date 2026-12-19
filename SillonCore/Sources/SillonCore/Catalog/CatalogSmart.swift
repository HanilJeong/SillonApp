import Foundation
import GRDB

/// Les règles d'une playlist intelligente : son contenu se calcule à partir de la bibliothèque,
/// et se tient à jour tout seul.
public struct SmartRules: Codable, Hashable, Sendable {
    public enum Match: String, Codable, Sendable {
        /// Toutes les conditions doivent être vraies.
        case all
        /// Une seule suffit.
        case any
    }

    /// Les morceaux gardés quand la playlist est limitée en nombre.
    public enum LimitOrder: String, Codable, CaseIterable, Sendable {
        case recentlyAdded, mostPlayed, recentlyPlayed, highestRated

        var sql: String {
            switch self {
            case .recentlyAdded: "track.dateAdded DESC"
            case .mostPlayed: "track.playCount DESC"
            case .recentlyPlayed: "track.lastPlayed IS NULL, track.lastPlayed DESC"
            case .highestRated: "track.rating DESC, track.playCount DESC"
            }
        }
    }

    public var match: Match
    public var conditions: [SmartCondition]
    /// Au plus ce nombre de morceaux ; `nil` : tous ceux qui correspondent.
    public var limit: Int?
    public var limitOrder: LimitOrder

    public init(match: Match = .all, conditions: [SmartCondition] = [], limit: Int? = nil,
                limitOrder: LimitOrder = .recentlyAdded) {
        self.match = match
        self.conditions = conditions
        self.limit = limit
        self.limitOrder = limitOrder
    }
}

/// Une condition d'une playlist intelligente : « le genre contient Techno », « le BPM est entre 124 et 128 »…
public struct SmartCondition: Codable, Hashable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable {
        case title, artist, album, genre, comments, year, bpm, key, rating, playCount
        case dateAdded, lastPlayed, duration, format, bitRate, quality
        case label, catalogNumber, country
        case remixer, featuring, mixName
        case sampleRate, bitDepth, composer, grouping
        /// Le cœur (« J'adore » d'iTunes et de Musique) : est aimé, ou ne l'est pas.
        case loved

        public enum Kind: Sendable { case text, number, date, key, quality, flag }

        public var kind: Kind {
            switch self {
            case .title, .artist, .album, .genre, .comments, .format, .label, .catalogNumber, .country, .composer, .grouping, .remixer, .featuring, .mixName: .text
            case .year, .bpm, .rating, .playCount, .duration, .bitRate, .sampleRate, .bitDepth: .number
            case .dateAdded, .lastPlayed: .date
            case .key: .key
            case .quality: .quality
            case .loved: .flag
            }
        }

        /// Les opérateurs qui ont un sens pour ce champ.
        public var operators: [Operator] {
            switch kind {
            case .text: [.contains, .doesNotContain, .is, .isNot, .startsWith]
            case .number: [.is, .isNot, .greaterThan, .lessThan, .between]
            case .date: [.inLast, .notInLast]
            case .key: [.is, .isNot, .compatibleWith]
            case .quality: [.hasIssue, .hasNoIssue]
            case .flag: [.is, .isNot]
            }
        }
    }

    public enum Operator: String, Codable, CaseIterable, Sendable {
        case contains, doesNotContain, `is`, isNot, startsWith
        case greaterThan, lessThan, between
        /// Dans les `number` derniers jours.
        case inLast, notInLast
        /// Les tonalités voisines sur la roue Camelot : même numéro, ou un numéro de plus ou de moins.
        case compatibleWith
        /// Un défaut précis (`text` = `QualityReport.Issue`), ou n'importe lequel si `text` est vide.
        case hasIssue, hasNoIssue
    }

    public var field: Field
    public var op: Operator
    /// Pour un champ texte et pour la qualité.
    public var text: String
    /// Pour un nombre (la note en étoiles, la durée en secondes, le débit en kbit/s),
    /// un nombre de jours, ou une tonalité (`MusicalKey.index`).
    public var number: Double
    /// La borne haute de « entre ».
    public var number2: Double

    public init(_ field: Field, _ op: Operator, text: String = "", number: Double = 0, number2: Double = 0) {
        self.field = field
        self.op = op
        self.text = text
        self.number = number
        self.number2 = number2
    }
}

extension SmartRules {
    /// La condition SQL sur la table `track`, et ses arguments. Un morceau pas encore analysé
    /// ne remplit aucune condition sur le BPM, la tonalité, le format, le débit ni la qualité.
    func filter(now: Date = Date()) -> (sql: String, arguments: StatementArguments) {
        var parts: [String] = []
        var arguments: StatementArguments = []
        for condition in conditions {
            let (sql, args) = condition.filter(now: now)
            parts.append("(\(sql))")
            arguments += args
        }
        guard !parts.isEmpty else { return ("1", []) }
        return (parts.joined(separator: match == .all ? " AND " : " OR "), arguments)
    }

    /// La condition complète, limite comprise.
    func trackFilter(now: Date = Date()) -> (sql: String, arguments: StatementArguments) {
        let (sql, arguments) = filter(now: now)
        guard let limit else { return (sql, arguments) }
        return ("track.rowID IN (SELECT track.rowID FROM track WHERE \(sql) ORDER BY \(limitOrder.sql), track.rowID LIMIT \(max(0, limit)))",
                arguments)
    }
}

extension SmartCondition {
    private static func analysis(_ column: String) -> String {
        "(SELECT \(column) FROM analysis WHERE analysis.trackRowID = track.rowID)"
    }

    var column: String {
        switch field {
        case .title: "track.title"
        case .artist: "COALESCE(track.artist, '')"
        case .album: "COALESCE(track.album, '')"
        case .genre: "COALESCE(track.genre, '')"
        case .comments: "COALESCE(track.comments, '')"
        case .year: "track.year"
        case .bpm: Self.analysis("bpm")
        case .key: Self.analysis("key")
        case .rating: "track.rating"
        case .playCount: "track.playCount"
        case .dateAdded: "track.dateAdded"
        case .lastPlayed: "track.lastPlayed"
        case .duration: "track.duration"
        case .format: "(\(Catalog.formatSQL))"
        case .bitRate: Self.analysis(Catalog.qualityField("bitRate"))
        case .quality: Self.analysis("qualityIssues")
        case .label: "COALESCE(track.label, '')"
        case .catalogNumber: "COALESCE(track.catalogNumber, '')"
        case .country: "COALESCE(track.country, '')"
        case .remixer: "COALESCE(track.remixer, '')"
        case .featuring: "COALESCE(track.featuring, '')"
        case .mixName: "COALESCE(track.mixName, '')"
        case .sampleRate: Self.analysis(Catalog.qualityField("sampleRate"))
        case .bitDepth: Self.analysis(Catalog.qualityField("bitDepth"))
        case .composer: "COALESCE(track.composer, '')"
        case .grouping: "COALESCE(track.grouping, '')"
        case .loved: "track.isLoved"
        }
    }

    func filter(now: Date) -> (sql: String, arguments: StatementArguments) {
        let column = column
        let collation = "COLLATE \(DatabaseCollation.localizedCaseInsensitiveCompare.name)"
        func like(_ pattern: String) -> String {
            pattern.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        }
        // Le genre « est Electro » quand Electro est l'un de ses genres (« Electro, Acid House »).
        if field == .genre, op == .is || op == .isNot {
            let listed = "\(Catalog.genreList) LIKE ? ESCAPE '\\'"
            return (op == .is ? listed : "NOT \(listed)", ["%,\(like(text.trimmingCharacters(in: .whitespaces))),%"])
        }
        // Une valeur démesurée (règle écrite à la main, ou par une IA) ne doit pas arrêter l'app.
        let keyIndex = number.isFinite ? Int(max(-1, min(number, 1000))) : -1
        switch (field.kind, op) {
        case (.text, .contains): return ("\(column) LIKE ? ESCAPE '\\'", ["%\(like(text))%"])
        case (.text, .doesNotContain): return ("COALESCE(\(column), '') NOT LIKE ? ESCAPE '\\'", ["%\(like(text))%"])
        case (.text, .startsWith): return ("\(column) LIKE ? ESCAPE '\\'", ["\(like(text))%"])
        case (.text, .is): return ("\(column) \(collation) = ?", [text])
        case (.text, .isNot): return ("COALESCE(\(column), '') \(collation) <> ?", [text])

        case (.number, .is): return ("ABS(\(column) - ?) < 0.5", [number])
        case (.number, .isNot): return ("ABS(\(column) - ?) >= 0.5", [number])
        case (.number, .greaterThan): return ("\(column) > ?", [number])
        case (.number, .lessThan): return ("\(column) < ?", [number])
        case (.number, .between): return ("\(column) BETWEEN ? AND ?", [min(number, number2), max(number, number2)])

        case (.date, .inLast): return ("\(column) >= ?", [now.addingTimeInterval(-number * 86_400)])
        case (.date, .notInLast): return ("(\(column) IS NULL OR \(column) < ?)", [now.addingTimeInterval(-number * 86_400)])

        case (.key, .is): return ("\(column) = ?", [keyIndex])
        case (.key, .isNot): return ("\(column) <> ?", [keyIndex])
        case (.key, .compatibleWith):
            let keys = MusicalKey(index: keyIndex).map(Self.compatibleKeys(with:)) ?? []
            return ("\(column) IN (\(keys.map { String($0.index) }.joined(separator: ",")))", [])

        // « est aimé » / « n'est pas aimé » : pas de valeur à donner.
        case (.flag, .is): return ("\(column) = 1", [])
        case (.flag, .isNot): return ("\(column) = 0", [])

        case (.quality, .hasIssue):
            if let issue = QualityReport.Issue(rawValue: text) { return ("(\(column) & \(issue.bit)) <> 0", []) }
            return ("\(column) > 0", [])
        case (.quality, .hasNoIssue):
            if let issue = QualityReport.Issue(rawValue: text) { return ("(\(column) & \(issue.bit)) = 0", []) }
            return ("\(column) = 0", [])

        default:
            // Un opérateur qui n'a pas de sens pour ce champ ne retient rien.
            return ("0", [])
        }
    }

    /// La tonalité, ses deux voisines sur la roue Camelot (un numéro de plus ou de moins)
    /// et sa relative (même numéro, l'autre lettre).
    static func compatibleKeys(with key: MusicalKey) -> [MusicalKey] {
        (0..<24).compactMap(MusicalKey.init(index:)).filter { other in
            let distance = (other.camelotNumber - key.camelotNumber + 12) % 12
            return other.isMinor == key.isMinor ? [0, 1, 11].contains(distance) : distance == 0
        }
    }
}

extension Catalog {
    /// Crée une playlist intelligente, à la racine ou dans le dossier `parent`.
    public func createSmartPlaylist(named name: String, in parent: Playlist.ID? = nil,
                                    rules: SmartRules) throws -> (id: Playlist.ID, undo: PlaylistsSnapshot) {
        let created = try createPlaylist(named: name, in: parent)
        try db.write { db in
            try db.execute(sql: "UPDATE playlist SET smartRules = ? WHERE id = ?",
                           arguments: [try JSONEncoder().encode(rules), created.id.uuidString])
        }
        return created
    }

    /// Les règles d'une playlist ; `nil` pour une playlist faite à la main ou un dossier.
    public func smartRules(of id: Playlist.ID) throws -> SmartRules? {
        try db.read { db in try Self.smartRules(of: id, db) }
    }

    /// Change les règles d'une playlist intelligente.
    public func setSmartRules(_ rules: SmartRules, of id: Playlist.ID) throws -> PlaylistsSnapshot {
        try db.write { db in
            guard try Self.smartRules(of: id, db) != nil else { throw PlaylistError.notSmart }
            let before = PlaylistsSnapshot(playlists: try PlaylistRecord.fetchAll(db), entries: [])
            try db.execute(sql: "UPDATE playlist SET smartRules = ? WHERE id = ?",
                           arguments: [try JSONEncoder().encode(rules), id.uuidString])
            return before
        }
    }

    static func smartRules(of id: Playlist.ID, _ db: Database) throws -> SmartRules? {
        try Data.fetchOne(db, sql: "SELECT smartRules FROM playlist WHERE id = ?", arguments: [id.uuidString])
            .flatMap { try? JSONDecoder().decode(SmartRules.self, from: $0) }
    }

    static func smartRules(ofRow row: Int64, _ db: Database) throws -> SmartRules? {
        try Data.fetchOne(db, sql: "SELECT smartRules FROM playlist WHERE rowID = ?", arguments: [row])
            .flatMap { try? JSONDecoder().decode(SmartRules.self, from: $0) }
    }

    /// Les morceaux d'une playlist intelligente, dans l'ordre artiste puis album.
    static func smartTrackRows(_ rules: SmartRules, _ db: Database) throws -> [Int64] {
        let (filter, arguments) = rules.trackFilter()
        return try Int64.fetchAll(db, sql: "SELECT track.rowID FROM track WHERE \(filter) ORDER BY \(order(by: .artist, ascending: true))",
                                  arguments: arguments)
    }
}
