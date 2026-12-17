import Foundation
import GRDB

/// Une photo de l'arbre des playlists, pour pouvoir y revenir (annuler, rétablir).
public struct PlaylistsSnapshot: Sendable {
    var playlists: [PlaylistRecord]
    /// Le contenu des playlists que le retour en arrière fera réapparaître.
    var entries: [PlaylistEntryRecord]
}

/// Modifier les playlists. Chaque modification de l'arbre rend de quoi l'annuler.
extension Catalog {
    public enum PlaylistError: Error, LocalizedError {
        case unknownPlaylist
        /// On ne range que dans un dossier, et jamais un dossier dans lui-même.
        case invalidParent
        /// Le contenu d'une playlist intelligente se calcule : on ne le modifie pas à la main.
        case smartPlaylist
        /// Seule une playlist intelligente a des règles.
        case notSmart
        /// Un dossier ne se duplique pas : seul le contenu d'une playlist se recopie.
        case folder

        public var errorDescription: String? {
            switch self {
            case .unknownPlaylist: localized("Cette playlist n'existe plus.")
            case .invalidParent: localized("Une playlist ne se range que dans un dossier, et jamais un dossier dans lui-même.")
            case .smartPlaylist: localized("Le contenu d'une playlist intelligente se calcule tout seul : il ne se modifie pas à la main.")
            case .notSmart: localized("Seule une playlist intelligente a des règles.")
            case .folder: localized("Un dossier ne se duplique pas.")
            }
        }
    }

    /// Crée une playlist (ou un dossier), à la racine ou dans le dossier `parent`.
    public func createPlaylist(named name: String, in parent: Playlist.ID? = nil, isFolder: Bool = false) throws -> (id: Playlist.ID, undo: PlaylistsSnapshot) {
        try db.write { db in
            let before = try Self.snapshot(db)
            let parentRow = try parent.map { try Self.folderRow(of: $0, db) }
            let position = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM playlist") ?? -1) + 1
            var record = PlaylistRecord(id: UUID(), name: name, parentRowID: parentRow, isFolder: isFolder,
                                        position: position, externalIDs: [:])
            try record.insert(db)
            return (record.id, before)
        }
    }

    public func renamePlaylist(_ id: Playlist.ID, to name: String) throws -> PlaylistsSnapshot {
        try db.write { db in
            let before = try Self.snapshot(db)
            try db.execute(sql: "UPDATE playlist SET name = ? WHERE rowID = ?", arguments: [name, try Self.row(of: id, db)])
            return before
        }
    }

    /// Range une playlist ou un dossier dans le dossier `parent` (`nil` : à la racine).
    public func movePlaylist(_ id: Playlist.ID, into parent: Playlist.ID?) throws -> PlaylistsSnapshot {
        try db.write { db in
            let before = try Self.snapshot(db)
            let row = try Self.row(of: id, db)
            let parentRow = try parent.map { try Self.folderRow(of: $0, db) }
            if let parentRow, try Self.subtree(of: row, db).contains(parentRow) { throw PlaylistError.invalidParent }
            try db.execute(sql: "UPDATE playlist SET parentRowID = ? WHERE rowID = ?", arguments: [parentRow, row])
            return before
        }
    }

    /// Duplique une playlist (intelligente comprise : ses règles sont recopiées) dans le même dossier,
    /// sous le nom `name`, avec les mêmes morceaux dans le même ordre.
    public func duplicatePlaylist(_ id: Playlist.ID, named name: String) throws -> (id: Playlist.ID, undo: PlaylistsSnapshot) {
        try db.write { db in
            let before = try Self.snapshot(db)
            let row = try Self.row(of: id, db)
            guard let original = try PlaylistRecord.fetchOne(db, key: row) else { throw PlaylistError.unknownPlaylist }
            guard !original.isFolder else { throw PlaylistError.folder }
            let position = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM playlist") ?? -1) + 1
            var copy = PlaylistRecord(id: UUID(), name: name, parentRowID: original.parentRowID, isFolder: false,
                                      position: position, externalIDs: [:], smartRules: original.smartRules)
            try copy.insert(db)
            try db.execute(sql: """
                INSERT INTO playlistEntry (playlistRowID, position, trackRowID)
                SELECT ?, position, trackRowID FROM playlistEntry WHERE playlistRowID = ?
                """, arguments: [copy.rowID, row])
            return (copy.id, before)
        }
    }

    /// Supprime une playlist, ou un dossier avec tout ce qu'il contient. Aucun morceau n'est touché.
    public func deletePlaylist(_ id: Playlist.ID) throws -> PlaylistsSnapshot {
        try deletePlaylists([id])
    }

    /// Supprime plusieurs playlists ou dossiers d'un coup : une seule photo pour tout faire revenir.
    public func deletePlaylists(_ ids: [Playlist.ID]) throws -> PlaylistsSnapshot {
        try db.write { db in
            let rows = try ids.map { try Self.row(of: $0, db) }
            var subtrees: [Int64] = []
            for row in rows { subtrees += try Self.subtree(of: row, db) }
            let before = try Self.snapshot(db, withEntriesOf: subtrees)
            // Les enfants et les contenus partent avec (suppression en cascade).
            for row in rows {
                try db.execute(sql: "DELETE FROM playlist WHERE rowID = ?", arguments: [row])
            }
            return before
        }
    }

    /// Remet l'arbre des playlists dans l'état de la photo, et rend la photo de l'état quitté.
    public func restorePlaylists(_ snapshot: PlaylistsSnapshot) throws -> PlaylistsSnapshot {
        try db.write { db in
            let kept = Set(snapshot.playlists.compactMap(\.rowID))
            let extra = try Int64.fetchAll(db, sql: "SELECT rowID FROM playlist").filter { !kept.contains($0) }
            let before = try Self.snapshot(db, withEntriesOf: extra)
            for row in extra {
                try db.execute(sql: "DELETE FROM playlist WHERE rowID = ?", arguments: [row])
            }
            // D'abord toutes les lignes sans parent, puis les parents : un enfant peut précéder son dossier.
            for var record in snapshot.playlists {
                record.parentRowID = nil
                try record.save(db)
            }
            for record in snapshot.playlists where record.parentRowID != nil {
                try db.execute(sql: "UPDATE playlist SET parentRowID = ? WHERE rowID = ?",
                               arguments: [record.parentRowID, record.rowID])
            }
            for entry in snapshot.entries {
                try entry.insert(db)
            }
            return before
        }
    }

    /// Remplace le contenu d'une playlist par ces morceaux (numéros de ligne), dans cet ordre.
    /// Un même morceau peut y figurer plusieurs fois.
    public func setEntries(_ trackRows: [Int64], of id: Playlist.ID) throws {
        try db.write { db in
            let row = try Self.row(of: id, db)
            guard try Self.smartRules(ofRow: row, db) == nil else { throw PlaylistError.smartPlaylist }
            try db.execute(sql: "DELETE FROM playlistEntry WHERE playlistRowID = ?", arguments: [row])
            for (position, trackRow) in trackRows.enumerated() {
                try PlaylistEntryRecord(playlistRowID: row, position: position, trackRowID: trackRow).insert(db)
            }
        }
    }

    // MARK: - Rouages

    private static func snapshot(_ db: Database, withEntriesOf rows: [Int64] = []) throws -> PlaylistsSnapshot {
        PlaylistsSnapshot(
            playlists: try PlaylistRecord.fetchAll(db),
            entries: try PlaylistEntryRecord.fetchAll(db, sql: """
                SELECT * FROM playlistEntry WHERE playlistRowID IN (\(rows.map(String.init).joined(separator: ",")))
                """))
    }

    private static func row(of id: Playlist.ID, _ db: Database) throws -> Int64 {
        guard let row = try Int64.fetchOne(db, sql: "SELECT rowID FROM playlist WHERE id = ?", arguments: [id.uuidString]) else {
            throw PlaylistError.unknownPlaylist
        }
        return row
    }

    private static func folderRow(of id: Playlist.ID, _ db: Database) throws -> Int64 {
        guard let row = try Int64.fetchOne(db, sql: "SELECT rowID FROM playlist WHERE id = ? AND isFolder", arguments: [id.uuidString]) else {
            throw PlaylistError.invalidParent
        }
        return row
    }

    /// La playlist `row` et, pour un dossier, tout ce qu'il contient.
    private static func subtree(of row: Int64, _ db: Database) throws -> [Int64] {
        try Int64.fetchAll(db, sql: """
            WITH RECURSIVE sub(rowID) AS (
                SELECT ?
                UNION ALL SELECT playlist.rowID FROM playlist JOIN sub ON playlist.parentRowID = sub.rowID
            )
            SELECT rowID FROM sub
            """, arguments: [row])
    }
}
