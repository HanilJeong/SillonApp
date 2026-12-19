import Foundation
import GRDB

extension TrackEvent.Kind {
    /// Des cues, une grille, un BPM ou une tonalité d'un autre logiciel ont été rattachés au morceau.
    public static let sourceCues = TrackEvent.Kind(rawValue: "cues")
}

/// Les cues et grilles venus d'un autre logiciel (rekordbox) : gardés, jamais perdus en silence.
///
/// En 1.2 ils ne sont ni affichés ni modifiables. Ils partent avec leur morceau (cascade) ; tout ce qui retire un
/// morceau ou en remplace le contenu les met d'abord dans `cueStash`, d'où ils pourront être rattachés plus tard.
extension Catalog {

    // MARK: - Lire

    /// Les cues, la grille, le BPM et la tonalité de `source` pour ce morceau (vide s'il n'en a pas).
    public func cues(row: Int64, source: String = "rekordbox") throws -> SourceCues {
        try db.read { try Self.cues($0, row: row, source: source) }
    }

    /// Le nombre de hot cues de chaque morceau ; un morceau sans hot cue n'est pas dans le résultat.
    public func hotCueCounts(rows: [Int64]) throws -> [Int64: Int] {
        guard !rows.isEmpty else { return [:] }
        return try db.read { db in
            var counts: [Int64: Int] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT trackRowID, COUNT(*) FROM cue WHERE slot >= 0 AND trackRowID IN (\(Self.list(rows))) GROUP BY trackRowID
                """) {
                counts[row[0]] = row[1]
            }
            return counts
        }
    }

    /// Le nombre de morceaux qui portent des cues ou une grille d'un autre logiciel ; parmi `rows` si donné.
    public func cueTrackCount(rows: [Int64]? = nil) throws -> Int {
        if let rows, rows.isEmpty { return 0 }
        let filter = rows.map { "WHERE trackRowID IN (\(Self.list($0)))" } ?? ""
        return try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT trackRowID FROM cue \(filter) UNION SELECT trackRowID FROM gridAnchor \(filter))
                """) ?? 0
        }
    }

    /// Le nombre de mises de côté (une par entrée ou par morceau retiré).
    public func cueStashCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cueStash") ?? 0 }
    }

    static func cues(_ db: Database, row: Int64, source: String) throws -> SourceCues {
        let cues = try Row.fetchAll(db, sql: """
            SELECT type, slot, start, "end", name, color FROM cue WHERE trackRowID = ? AND source = ? ORDER BY id
            """, arguments: [row, source]).map {
            SourceCue(type: $0[0], slot: $0[1], start: $0[2], end: $0[3], name: $0[4], color: $0[5])
        }
        let anchors = try Row.fetchAll(db, sql: """
            SELECT time, bpm, meter, beat FROM gridAnchor WHERE trackRowID = ? AND source = ? ORDER BY id
            """, arguments: [row, source]).map {
            SourceGridAnchor(time: $0[0], bpm: $0[1], meter: $0[2], beat: $0[3])
        }
        let analysis = try Row.fetchOne(db, sql: "SELECT bpm, key FROM sourceAnalysis WHERE trackRowID = ? AND source = ?",
                                        arguments: [row, source])
        return SourceCues(cues: cues, anchors: anchors, bpm: analysis?[0], key: analysis?[1])
    }

    static func list(_ rows: [Int64]) -> String {
        rows.map(String.init).joined(separator: ",")
    }

    // MARK: - Écrire (import)

    /// Rattache des cues à leurs morceaux et met les autres de côté, en une seule transaction, après une copie du
    /// catalogue dans `backups`. Rend le nombre de morceaux rattachés qui portent des cues ou une grille.
    ///
    /// Pour chaque morceau, les cues de la source ne sont remplacés que si l'entrée en a (de même pour la grille, le
    /// BPM et la tonalité) : un export sans cues n'efface rien. Refaire le même import ne double rien.
    func storeSourceCues(attaching attached: [(row: Int64, entry: SourceCueEntry)],
                         settingAside setAside: [(entry: SourceCueEntry, reason: CueStashReason)],
                         backups: URL?) throws {
        let setAside = setAside.filter { $0.entry.marks.hasMarks }
        guard !attached.isEmpty || !setAside.isEmpty else { return }
        if let backups { try backUp(into: backups, force: true) }
        let now = Date()
        try db.write { db in
            for (row, entry) in attached { try Self.attach(entry, to: row, db, date: now) }
            for (entry, reason) in setAside {
                try Self.insertStash(db, source: entry.source, path: entry.location, title: entry.title, artist: entry.artist,
                                     duration: entry.duration, reason: reason, date: now, marks: entry.marks)
            }
        }
    }

    private static func attach(_ entry: SourceCueEntry, to row: Int64, _ db: Database, date: Date) throws {
        let source = entry.source, marks = entry.marks
        let existing = try cues(db, row: row, source: source)
        var changed = false
        // Un ensemble remplacé par un autre est d'abord mis de côté : le nouveau peut être incomplet.
        if (!marks.cues.isEmpty && !existing.cues.isEmpty && marks.cues != existing.cues)
            || (!marks.anchors.isEmpty && !existing.anchors.isEmpty && marks.anchors != existing.anchors) {
            let track = try Row.fetchOne(db, sql: "SELECT title, artist, duration FROM track WHERE rowID = ?", arguments: [row])
            let location = try String.fetchOne(db, sql: "SELECT location FROM sourceAnalysis WHERE trackRowID = ? AND source = ?",
                                               arguments: [row, source])
            try insertStash(db, source: source, path: location, title: track?[0], artist: track?[1], duration: track?[2],
                            reason: .replaced, date: date, marks: existing)
        }
        if !marks.cues.isEmpty, marks.cues != existing.cues {
            try db.execute(sql: "DELETE FROM cue WHERE trackRowID = ? AND source = ?", arguments: [row, source])
            for cue in marks.cues {
                try db.execute(sql: """
                    INSERT INTO cue (trackRowID, type, slot, start, "end", name, color, source) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [row, cue.type, cue.slot, cue.start, cue.end, cue.name, cue.color, source])
            }
            changed = true
        }
        if !marks.anchors.isEmpty, marks.anchors != existing.anchors {
            try db.execute(sql: "DELETE FROM gridAnchor WHERE trackRowID = ? AND source = ?", arguments: [row, source])
            for anchor in marks.anchors {
                try db.execute(sql: """
                    INSERT INTO gridAnchor (trackRowID, time, bpm, meter, beat, source) VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [row, anchor.time, anchor.bpm, anchor.meter, anchor.beat, source])
            }
            changed = true
        }
        if (marks.bpm != nil && marks.bpm != existing.bpm) || (marks.key != nil && marks.key != existing.key) { changed = true }
        // La ligne existe toujours pour un morceau rattaché : elle retient d'où viennent ses cues.
        try db.execute(sql: """
            INSERT INTO sourceAnalysis (trackRowID, source, bpm, key, location) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (trackRowID, source) DO UPDATE SET
                bpm = COALESCE(excluded.bpm, bpm), key = COALESCE(excluded.key, key), location = COALESCE(excluded.location, location)
            """, arguments: [row, source, marks.bpm, marks.key, entry.location])
        // Rattachés : une mise de côté identique d'un import précédent n'a plus lieu d'être.
        try db.execute(sql: "DELETE FROM cueStash WHERE source = ? AND path IS ? AND data = ?",
                       arguments: [source, entry.location, marks.stashData])
        guard changed else { return }
        let now = try cues(db, row: row, source: source)
        var detail = ["software": source, "cues": String(now.cues.count), "hotCues": String(now.cues.count { $0.isHotCue }),
                      "anchors": String(now.anchors.count)]
        if let bpm = now.bpm { detail["bpm"] = String(bpm) }
        if let key = now.key { detail["key"] = key }
        try record(db, row: row, kind: .sourceCues, detail: detail, date: date)
    }

    /// Ajoute une mise de côté, sauf si la même (même source, même emplacement, mêmes cues) y est déjà.
    private static func insertStash(_ db: Database, source: String, path: String?, title: String?, artist: String?,
                                    duration: Double?, reason: CueStashReason, date: Date, marks: SourceCues) throws {
        let data = marks.stashData
        let exists = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM cueStash WHERE source = ? AND path IS ? AND data = ?)",
                                       arguments: [source, path, data]) ?? false
        guard !exists else { return }
        try db.execute(sql: """
            INSERT INTO cueStash (source, path, title, artist, duration, reason, date, data) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [source, path, title, artist, duration, reason.rawValue, date, data])
    }

    // MARK: - Mettre de côté avant un retrait

    /// Les morceaux (parmi `rows`, ou tous) qui portent des cues ou une grille, avec leur source.
    private static func cueBundles(_ db: Database, rows: [Int64]?) throws -> [(row: Int64, source: String)] {
        let filter = rows.map { "WHERE trackRowID IN (\(list($0)))" } ?? ""
        return try Row.fetchAll(db, sql: """
            SELECT trackRowID, source FROM cue \(filter) UNION SELECT trackRowID, source FROM gridAnchor \(filter)
            ORDER BY trackRowID, source
            """).map { (row: $0[0], source: $0[1]) }
    }

    /// Met dans `cueStash` les cues et la grille de ces morceaux (tous si `rows` est `nil`), avec leur titre, leur
    /// artiste, leur durée et l'emplacement d'origine, puis les retire des morceaux.
    static func stashCues(_ db: Database, rows: [Int64]?, reason: CueStashReason, date: Date = Date()) throws {
        if let rows, rows.isEmpty { return }
        for (row, source) in try cueBundles(db, rows: rows) {
            try stashBundle(db, row: row, source: source, reason: reason, date: date)
        }
    }

    private static func stashBundle(_ db: Database, row: Int64, source: String, reason: CueStashReason, date: Date) throws {
        let marks = try cues(db, row: row, source: source)
        let track = try Row.fetchOne(db, sql: "SELECT title, artist, duration FROM track WHERE rowID = ?", arguments: [row])
        let location = try String.fetchOne(db, sql: "SELECT location FROM sourceAnalysis WHERE trackRowID = ? AND source = ?",
                                           arguments: [row, source])
        try insertStash(db, source: source, path: location, title: track?[0], artist: track?[1], duration: track?[2],
                        reason: reason, date: date, marks: marks)
        for table in ["cue", "gridAnchor", "sourceAnalysis"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE trackRowID = ? AND source = ?", arguments: [row, source])
        }
    }

    /// Fusion de doublons : les cues des morceaux retirés passent au morceau gardé s'il n'en a pas de cette source ;
    /// sinon ils sont mis de côté. Le premier de `others` qui en a l'emporte, les suivants sont mis de côté.
    static func mergeCues(_ db: Database, keeping keep: Int64, removing others: [Int64], date: Date = Date()) throws {
        var held = Set(try cueBundles(db, rows: [keep]).map(\.source))
        let bundles = try cueBundles(db, rows: others)
        for other in others {
            for bundle in bundles where bundle.row == other {
                if held.contains(bundle.source) {
                    try stashBundle(db, row: other, source: bundle.source, reason: .merged, date: date)
                } else {
                    try db.execute(sql: "DELETE FROM sourceAnalysis WHERE trackRowID = ? AND source = ?", arguments: [keep, bundle.source])
                    for table in ["cue", "gridAnchor", "sourceAnalysis"] {
                        try db.execute(sql: "UPDATE \(table) SET trackRowID = ? WHERE trackRowID = ? AND source = ?",
                                       arguments: [keep, other, bundle.source])
                    }
                    held.insert(bundle.source)
                }
            }
        }
        // Un BPM ou une tonalité seuls (sans cues) passent au morceau gardé s'il n'en a pas ; sinon ils partent avec les doublons.
        try db.execute(sql: "UPDATE OR IGNORE sourceAnalysis SET trackRowID = ? WHERE trackRowID IN (\(list(others)))", arguments: [keep])
    }
}
