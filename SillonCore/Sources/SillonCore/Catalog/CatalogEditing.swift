import Foundation
import GRDB

extension Catalog {

    /// Applique `change` aux morceaux `rows`. Rend les anciennes valeurs de ceux qui ont
    /// vraiment changé : les redonner à `restore` annule la modification.
    @discardableResult
    public func edit(rows: [Int64], _ change: (inout Track) -> Void) throws -> [Int64: Track] {
        try db.write { db in
            var old: [Int64: Track] = [:]
            for var record in try TrackRecord.fetchAll(db, keys: rows) {
                guard let row = record.rowID else { continue }
                let before = record.track
                change(&record.track)
                guard record.track != before else { continue }
                old[row] = before
                try record.update(db)
                // Le fichier audio devra suivre, dès que son disque sera branché.
                let fields = record.track.tagFields(differingFrom: before)
                if !fields.isEmpty {
                    try db.execute(sql: """
                        INSERT INTO pendingWrite (trackRowID, fields) VALUES (?, ?)
                        ON CONFLICT (trackRowID) DO UPDATE SET fields = fields | excluded.fields
                        """, arguments: [row, fields.rawValue])
                }
            }
            return old
        }
    }

    /// Remet des morceaux dans un état rendu par `edit` (annuler, puis rétablir).
    /// Les compteurs de lecture, eux, ne reviennent pas en arrière.
    @discardableResult
    public func restore(_ tracks: [Int64: Track]) throws -> [Int64: Track] {
        let saved = Dictionary(uniqueKeysWithValues: tracks.values.map { ($0.id, $0) })
        return try edit(rows: Array(tracks.keys)) { track in
            guard var restored = saved[track.id] else { return }
            restored.playCount = track.playCount
            restored.skipCount = track.skipCount
            restored.lastPlayed = track.lastPlayed
            track = restored
        }
    }

    /// Les morceaux dont des infos ont changé dans le catalogue et pas encore dans le fichier,
    /// avec les infos à écrire.
    public func pendingWrites() throws -> [Int64: (stored: StoredTrack, fields: TagFields)] {
        let fields = try db.read { db in
            try Row.fetchAll(db, sql: "SELECT trackRowID, fields FROM pendingWrite").map { ($0[0] as Int64, TagFields(rawValue: $0[1])) }
        }
        guard !fields.isEmpty else { return [:] }
        let stored = try tracks(rows: fields.map(\.0))
        return Dictionary(uniqueKeysWithValues: fields.compactMap { row, fields in stored[row].map { (row, ($0, fields)) } })
    }

    public func clearPendingWrite(row: Int64) throws {
        try db.write { try $0.execute(sql: "DELETE FROM pendingWrite WHERE trackRowID = ?", arguments: [row]) }
    }
}

extension Track {
    /// Les infos du fichier audio qui diffèrent entre ce morceau et `other`. Le reste (note,
    /// compteurs, dates) ne vit que dans le catalogue.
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
        return fields
    }
}
