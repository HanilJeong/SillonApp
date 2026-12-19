import Foundation
import GRDB

/// Un autre catalogue (dépôt du disque, sauvegarde), copié sur le Mac et vérifié avant de remplacer le catalogue de travail.
///
/// Partagé par la reprise du catalogue qui voyage (`CatalogRelay.adopt`) et la restauration (`LibraryBackup.restore`).
final class CatalogCopy {
    let queue: DatabaseQueue
    private let file: URL

    private init(queue: DatabaseQueue, file: URL) {
        self.queue = queue
        self.file = file
    }

    /// Copie `source` à l'emplacement `file`, puis la vérifie : illisible, abîmée, étrangère à Sillon ou écrite par une version
    /// plus récente de Sillon, elle est refusée et la copie effacée. Une copie d'une version plus ancienne est mise à niveau.
    ///
    /// Le journal `-wal` de la source (les dernières transactions d'un catalogue resté ouvert ou arrêté net) est copié avec elle :
    /// SQLite le rejoue à l'ouverture de la copie, rien de validé n'est perdu.
    static func prepare(from source: URL, at file: URL) throws -> CatalogCopy {
        let fileManager = FileManager.default
        func removeFiles() {
            for suffix in ["", "-wal", "-shm"] { try? fileManager.removeItem(atPath: file.path + suffix) }
        }
        try? fileManager.removeItem(at: file)
        do {
            try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: file)
            let journal = URL(fileURLWithPath: source.path + "-wal")
            if fileManager.fileExists(atPath: journal.path) { try fileManager.copyItem(at: journal, to: URL(fileURLWithPath: file.path + "-wal")) }

            let queue: DatabaseQueue
            do {
                queue = try DatabaseQueue(path: file.path)
                guard try queue.read({ try String.fetchOne($0, sql: "PRAGMA quick_check") }) == "ok" else {
                    try? queue.close()
                    throw LibraryBackup.RestoreError.unreadable
                }
            } catch is DatabaseError {
                throw LibraryBackup.RestoreError.unreadable
            }
            do {
                // Avant toute migration : une base vide ou d'un autre logiciel ne devient pas la bibliothèque.
                guard try queue.read({ try Catalog.isSillonCatalog($0) }) else { throw LibraryBackup.RestoreError.notABackup }
                guard try !queue.read({ try Catalog.migrator.hasBeenSuperseded($0) }) else { throw Catalog.OpenError.newerVersion }
                // Une copie d'une version plus ancienne est mise à niveau avant d'entrer.
                try Catalog.migrator.migrate(queue)
            } catch {
                try? queue.close()
                throw error
            }
            return CatalogCopy(queue: queue, file: file)
        } catch {
            removeFiles()
            throw error
        }
    }

    /// Ferme la copie et l'efface.
    func discard() {
        try? queue.close()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
    }
}

extension Catalog {
    /// Vrai si la base porte la première étape de structure de Sillon et ses deux tables de base.
    static func isSillonCatalog(_ db: Database) throws -> Bool {
        guard try db.tableExists("grdb_migrations"), try db.tableExists("track"), try db.tableExists("playlist") else { return false }
        return try migrator.appliedIdentifiers(db).contains(firstMigration)
    }

    /// Remplace tout le contenu du catalogue par celui de `copy`, d'un bloc.
    ///
    /// Une copie du catalogue actuel est d'abord déposée dans `backups` : si elle échoue, rien n'est remplacé.
    /// Le remplacement passe par une seule transaction SQLite : s'il échoue en route, le catalogue reste tel qu'il était.
    /// Rend la copie de l'ancien catalogue.
    @discardableResult
    func replaceAll(with copy: CatalogCopy, keepingCopyIn backups: URL) throws -> URL? {
        let kept = try Self.backUp(db, into: backups, force: true)
        try copy.queue.backup(to: db)
        return kept
    }
}
