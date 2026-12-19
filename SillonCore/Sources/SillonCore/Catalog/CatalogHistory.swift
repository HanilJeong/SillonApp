import Foundation
import GRDB

/// Une ligne du registre de provenance : ce qui est arrivé à un morceau, quand, et d'où cela vient.
public struct TrackEvent: Identifiable, Hashable, Sendable {
    /// La nature de l'événement. Une valeur de plus se déclare par une extension (lots suivants) ;
    /// le texte lisible est construit par l'app.
    public struct Kind: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// Le morceau est entré dans la bibliothèque (ou sa première ligne a été reconstituée).
        public static let added = Kind(rawValue: "ajout")
        /// Une info a changé (infos, note, BPM ou grille corrigés à la main).
        public static let edited = Kind(rawValue: "modification")
        /// Une annulation ou un rétablissement (⌘Z) a remis des infos.
        public static let undone = Kind(rawValue: "annulation")
        /// Le morceau a été relié à un autre fichier.
        public static let file = Kind(rawValue: "fichier")
        /// Le fichier a été remplacé ; l'ancien est dans `Archive/`.
        public static let replaced = Kind(rawValue: "remplacement")
        /// Des infos reprises d'un autre logiciel.
        public static let sourceImport = Kind(rawValue: "import")
        /// Une pochette a été écrite dans le fichier.
        public static let cover = Kind(rawValue: "pochette")
        /// Une fiche de disque (Discogs, MusicBrainz) a été appliquée.
        public static let release = Kind(rawValue: "fiche")
        /// Des doublons ont été fusionnés dans ce morceau.
        public static let merged = Kind(rawValue: "fusion")
    }

    public let id: Int64
    public let date: Date
    public let kind: Kind
    /// L'info concernée (nom de la propriété de `Track`, ou « bpm », « grid »), s'il y en a une.
    public let field: String?
    public let old: String?
    public let new: String?
    /// Précisions : le logiciel d'origine, l'emplacement de l'ancien fichier, l'identifiant de la fiche…
    public let detail: [String: String]
}

extension Catalog {

    /// LE point d'entrée du registre : écrit une ligne pour le morceau `row`.
    ///
    /// Elle prend la `Database` de la transaction en cours, pour que la ligne soit écrite en même temps
    /// que le changement qu'elle raconte : les deux ou aucun. La requête est préparée une fois, écrire
    /// des milliers de lignes d'un coup reste rapide.
    public static func record(_ db: Database, row: Int64, kind: TrackEvent.Kind, field: String? = nil,
                              old: String? = nil, new: String? = nil, detail: [String: String]? = nil,
                              date: Date = Date()) throws {
        let json = detail.flatMap { $0.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            .flatMap { String(data: $0, encoding: .utf8) }
        let statement = try db.cachedStatement(sql: """
            INSERT INTO trackEvent (trackRowID, date, kind, field, old, new, detail) VALUES (?, ?, ?, ?, ?, ?, ?)
            """)
        try statement.execute(arguments: [row, date, kind.rawValue, field, old, new, json])
    }

    /// L'historique d'un morceau, du plus récent au plus ancien.
    public func history(row: Int64, limit: Int = 500) throws -> [TrackEvent] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, date, kind, field, old, new, detail FROM trackEvent
                WHERE trackRowID = ? ORDER BY date DESC, id DESC LIMIT ?
                """, arguments: [row, limit]).map { found in
                let detail = (found["detail"] as String?)
                    .flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
                return TrackEvent(id: found["id"], date: found["date"], kind: TrackEvent.Kind(rawValue: found["kind"]),
                                  field: found["field"], old: found["old"], new: found["new"], detail: detail)
            }
        }
    }

    /// Pose, pour chaque morceau dont le fichier vient de recevoir une pochette, une ligne « pochette ».
    public func recordCover(rows: [Int64], detail: [String: String]? = nil) throws {
        let now = Date()
        try db.write { db in
            for row in rows { try Self.record(db, row: row, kind: .cover, detail: detail, date: now) }
        }
    }

    /// Comme `recordCover(rows:)`, pour les morceaux que `CoverWriter.Report.writtenTracks` nomme.
    public func recordCover(tracks ids: [Track.ID]) throws {
        guard !ids.isEmpty else { return }
        try recordCover(rows: Array(try rows(ofTrackIDs: ids).values))
    }

    /// Une ligne par info qui diffère entre `before` et `after`. Les compteurs d'écoutes, la dernière écoute
    /// et les sauts ne sont pas suivis : c'est du bruit, pas de la provenance.
    static func record(_ db: Database, row: Int64, from before: Track, to after: Track, kind: TrackEvent.Kind,
                       detail: [String: String]?, date: Date) throws {
        for (field, value) in Self.loggedFields {
            let old = value(before), new = value(after)
            if old != new { try record(db, row: row, kind: kind, field: field, old: old, new: new, detail: detail, date: date) }
        }
    }

    private static let loggedFields: [(String, @Sendable (Track) -> String?)] = [
        ("title", { $0.title }), ("artist", { $0.artist }), ("albumArtist", { $0.albumArtist }),
        ("album", { $0.album }), ("composer", { $0.composer }), ("genre", { $0.genre }),
        ("grouping", { $0.grouping }), ("comments", { $0.comments }), ("year", { $0.year.map(String.init) }),
        ("trackNumber", { $0.trackNumber.map(String.init) }), ("trackCount", { $0.trackCount.map(String.init) }),
        ("discNumber", { $0.discNumber.map(String.init) }), ("discCount", { $0.discCount.map(String.init) }),
        ("isCompilation", { $0.isCompilation ? "1" : "0" }), ("label", { $0.label }),
        ("catalogNumber", { $0.catalogNumber }), ("country", { $0.country }),
        ("remixer", { $0.remixer }), ("featuring", { $0.featuring }), ("mixName", { $0.mixName }),
        ("lyrics", { $0.lyrics }),
        ("customFields", { $0.customFields.isEmpty ? nil : $0.customFields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }),
        ("rating", { String($0.rating) }), ("isLoved", { $0.isLoved ? "1" : "0" }),
        ("dateAdded", { $0.dateAdded?.formatted(.iso8601) }),
        ("startTime", { $0.startTime.map { "\($0)" } }), ("stopTime", { $0.stopTime.map { "\($0)" } }),
    ]
}
