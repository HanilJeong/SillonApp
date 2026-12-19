import Foundation
import GRDB

extension Catalog {

    /// Applique `change` aux morceaux `rows`. Rend les anciennes valeurs de ceux qui ont
    /// vraiment changé : les redonner à `restore` annule la modification.
    /// Le registre garde une ligne par info changée (`kind` et `detail` disent d'où vient le changement).
    /// `inPlaceFiles` à `false` : les fichiers laissés où ils sont (hors du dossier « Musique » de Sillon) ne suivent
    /// pas, pour une info que leur logiciel a déjà (la note reprise de rekordbox, par exemple).
    @discardableResult
    public func edit(rows: [Int64], kind: TrackEvent.Kind = .edited, detail: [String: String]? = nil, inPlaceFiles: Bool = true,
                     _ change: (inout Track) -> Void) throws -> [Int64: Track] {
        let now = Date()
        return try db.write { db in
            var old: [Int64: Track] = [:]
            for var record in try TrackRecord.fetchAll(db, keys: rows) {
                guard let row = record.rowID else { continue }
                let before = record.track
                change(&record.track)
                guard record.track != before else { continue }
                old[row] = before
                try record.update(db)
                try Self.record(db, row: row, from: before, to: record.track, kind: kind, detail: detail, date: now)
                // Les noms des champs à soi sont retenus pour toujours : un champ retiré d'un morceau doit aussi
                // l'être de son fichier, qui ne dit pas quels noms sont ceux de Sillon.
                for name in record.track.customFields.keys where before.customFields[name] == nil {
                    try db.execute(sql: "INSERT OR IGNORE INTO customFieldName (name) VALUES (?)", arguments: [name])
                    try db.execute(sql: "DELETE FROM customFieldRemoval WHERE trackRowID = ? AND name = ?", arguments: [row, name])
                }
                // Un champ retiré de ce morceau sera retiré de son fichier, et seulement de celui-là.
                for name in before.customFields.keys where record.track.customFields[name] == nil {
                    try db.execute(sql: "INSERT OR IGNORE INTO customFieldRemoval (trackRowID, name) VALUES (?, ?)", arguments: [row, name])
                }
                // Le fichier audio devra suivre, dès que son disque sera branché.
                if try inPlaceFiles || Self.isInSillonMusic(db, row: row) {
                    try Self.queueWrite(db, row: row, fields: record.track.tagFields(differingFrom: before))
                }
            }
            return old
        }
    }

    /// Met `fields` en attente d'écriture dans le fichier du morceau `row`, en plus de ce qui attend déjà.
    static func queueWrite(_ db: Database, row: Int64, fields: TagFields) throws {
        guard !fields.isEmpty else { return }
        try db.execute(sql: """
            INSERT INTO pendingWrite (trackRowID, fields, generation) VALUES (?, ?, 1)
            ON CONFLICT (trackRowID) DO UPDATE SET fields = fields | excluded.fields, generation = generation + 1
            """, arguments: [row, fields.rawValue])
    }

    /// « Écrire les infos dans les fichiers » : met en attente le BPM, la tonalité, la note et le cœur de tous les
    /// morceaux reliés à un fichier qui en ont. Les autres champs suivent déjà chaque modification. Rend leur nombre.
    @discardableResult
    public func queueDJInfoWrites() throws -> Int {
        try db.write { db in
            // Seulement ce que Sillon a : une note à zéro ou un BPM absent n'effacent pas ceux qu'un autre
            // logiciel a mis dans le fichier.
            let rows = try Row.fetchAll(db, sql: """
                SELECT track.rowID, analysis.bpm IS NOT NULL OR analysis.key IS NOT NULL, track.rating > 0, track.isLoved
                FROM track
                JOIN trackFile ON trackFile.trackRowID = track.rowID
                LEFT JOIN analysis ON analysis.trackRowID = track.rowID
                WHERE analysis.bpm IS NOT NULL OR analysis.key IS NOT NULL OR track.rating > 0 OR track.isLoved
                """)
            for row in rows {
                var fields: TagFields = []
                if row[1] as Bool? == true { fields.formUnion(.analysis) }
                if row[2] as Bool? == true { fields.insert(.rating) }
                if row[3] as Bool? == true { fields.insert(.loved) }
                try Self.queueWrite(db, row: row[0], fields: fields)
            }
            return rows.count
        }
    }

    /// Tous les noms de champs à soi que la bibliothèque a connus, dans l'ordre alphabétique.
    public func customFieldNames() throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT name FROM customFieldName ORDER BY name COLLATE NOCASE") }
    }

    /// Remet des morceaux dans un état rendu par `edit` (annuler, puis rétablir).
    /// Les compteurs de lecture, eux, ne reviennent pas en arrière.
    @discardableResult
    public func restore(_ tracks: [Int64: Track]) throws -> [Int64: Track] {
        let saved = Dictionary(uniqueKeysWithValues: tracks.values.map { ($0.id, $0) })
        return try edit(rows: Array(tracks.keys), kind: .undone) { track in
            guard var restored = saved[track.id] else { return }
            restored.playCount = track.playCount
            restored.skipCount = track.skipCount
            restored.lastPlayed = track.lastPlayed
            track = restored
        }
    }

    /// Les morceaux dont des infos ont changé dans le catalogue et pas encore dans le fichier,
    /// avec les infos à écrire.
    /// `generation` augmente à chaque nouvelle mise en attente : à rendre à `clearPendingWrite` après l'écriture.
    public func pendingWrites() throws -> [Int64: (stored: StoredTrack, fields: TagFields, generation: Int64)] {
        let fields = try db.read { db in
            try Row.fetchAll(db, sql: "SELECT trackRowID, fields, generation FROM pendingWrite")
                .map { ($0[0] as Int64, TagFields(rawValue: $0[1]), $0[2] as Int64) }
        }
        guard !fields.isEmpty else { return [:] }
        let stored = try tracks(rows: fields.map(\.0))
        return Dictionary(uniqueKeysWithValues: fields.compactMap { row, fields, generation in
            stored[row].map { (row, ($0, fields, generation)) }
        })
    }

    /// Les noms des champs à écrire dans le fichier du morceau `row` : les siens, et ceux qu'on lui a retirés
    /// depuis la dernière écriture (à effacer du fichier).
    public func customFieldNamesToWrite(row: Int64, track: Track) throws -> [String] {
        let removed = try db.read {
            try String.fetchAll($0, sql: "SELECT name FROM customFieldRemoval WHERE trackRowID = ?", arguments: [row])
        }
        // Les retraits d'abord : le fichier compare les noms sans la casse, et retirer « ambiance » après avoir écrit
        // « Ambiance » effacerait la valeur qu'on vient d'écrire.
        let kept = Set(track.customFields.keys)
        return Set(removed).subtracting(kept).sorted() + kept.sorted()
    }

    /// Les champs retirés `names` sont maintenant retirés du fichier aussi.
    func forgetCustomFieldRemovals(row: Int64, names: [String]) throws {
        guard !names.isEmpty else { return }
        try db.write { db in
            for name in names {
                try db.execute(sql: "DELETE FROM customFieldRemoval WHERE trackRowID = ? AND name = ?", arguments: [row, name])
            }
        }
    }

    public func clearPendingWrite(row: Int64) throws {
        try db.write { try $0.execute(sql: "DELETE FROM pendingWrite WHERE trackRowID = ?", arguments: [row]) }
    }

    /// Acquitte une écriture faite dans le fichier avec `written` (les infos du morceau et les champs lus avant
    /// l'écriture). Si le catalogue a changé pendant ce temps (un autre champ, ou le même une seconde fois),
    /// la ligne reste : la prochaine passe écrira les valeurs à jour.
    /// Avec `generation` (rendu par `pendingWrites`), une nouvelle mise en attente du même champ pendant
    /// l'écriture (un BPM corrigé une seconde fois) garde aussi la ligne.
    public func clearPendingWrite(row: Int64, written track: Track, fields: TagFields, generation: Int64? = nil) throws {
        try db.write { db in
            guard let current = try TrackRecord.fetchOne(db, key: row)?.track,
                  current.tagFields(differingFrom: track).isEmpty else { return }
            if let generation {
                try db.execute(sql: "DELETE FROM pendingWrite WHERE trackRowID = ? AND fields = ? AND generation = ?",
                               arguments: [row, fields.rawValue, generation])
            } else {
                try db.execute(sql: "DELETE FROM pendingWrite WHERE trackRowID = ? AND fields = ?", arguments: [row, fields.rawValue])
            }
        }
    }
}

extension Track {
    /// Les infos du fichier audio qui diffèrent entre ce morceau et `other`. Le reste (compteurs,
    /// dates) ne vit que dans le catalogue.
    func tagFields(differingFrom other: Track) -> TagFields {
        var fields: TagFields = []
        if title != other.title { fields.insert(.title) }
        if artist != other.artist { fields.insert(.artist) }
        if albumArtist != other.albumArtist { fields.insert(.albumArtist) }
        if album != other.album { fields.insert(.album) }
        if composer != other.composer { fields.insert(.composer) }
        if genre != other.genre { fields.insert(.genre) }
        if grouping != other.grouping { fields.insert(.grouping) }
        if comments != other.comments { fields.insert(.comments) }
        if year != other.year { fields.insert(.year) }
        if trackNumber != other.trackNumber || trackCount != other.trackCount { fields.insert(.track) }
        if discNumber != other.discNumber || discCount != other.discCount { fields.insert(.disc) }
        if isCompilation != other.isCompilation { fields.insert(.compilation) }
        if label != other.label { fields.insert(.label) }
        if catalogNumber != other.catalogNumber { fields.insert(.catalogNumber) }
        if rating != other.rating { fields.insert(.rating) }
        if isLoved != other.isLoved { fields.insert(.loved) }
        if remixer != other.remixer { fields.insert(.remixer) }
        if featuring != other.featuring { fields.insert(.featuring) }
        if mixName != other.mixName { fields.insert(.mixName) }
        if lyrics != other.lyrics { fields.insert(.lyrics) }
        if customFields != other.customFields { fields.insert(.customFields) }
        return fields
    }
}
