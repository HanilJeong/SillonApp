import Foundation
import GRDB

/// Le catalogue : la base SQLite qui retient les morceaux et les playlists.
///
/// La musique elle-même n'est pas ici, seulement ce que Sillon sait d'elle.
public final class Catalog: Sendable {
    let db: any DatabaseWriter

    /// Ouvre (ou crée) le catalogue rangé dans `directory`.
    ///
    /// Avant toute mise à jour de structure, et une fois par jour, une copie
    /// est déposée dans le sous-dossier `Sauvegardes`.
    public init(directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "Sillon.sqlite")
        let existed = fileManager.fileExists(atPath: file.path)

        var configuration = Configuration()
        configuration.prepareDatabase { db in
            // Sûr avec le mode WAL ; un cache plus large et les tables temporaires en mémoire.
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA cache_size = -65536")
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        let pool = try DatabasePool(path: file.path, configuration: configuration)
        if existed {
            // Un catalogue écrit par une version plus récente de Sillon : cette version-ci ne le connaît pas, elle n'y touche pas.
            guard try !pool.read({ try Self.migrator.hasBeenSuperseded($0) }) else { throw OpenError.newerVersion }
            let upToDate = try pool.read { try Self.migrator.hasCompletedMigrations($0) }
            let backups = directory.appending(path: "Sauvegardes")
            // Avant une mise à jour de structure, la copie est obligatoire ; la copie du jour, elle, ne doit pas empêcher d'ouvrir.
            if upToDate { try? Self.backUp(pool, into: backups, force: false) } else { try Self.backUp(pool, into: backups, force: true) }
        }
        try Self.migrator.migrate(pool)
        db = pool
    }

    public enum OpenError: Error, LocalizedError {
        case newerVersion

        public var errorDescription: String? {
            localized("Cette bibliothèque a été ouverte par une version plus récente de Sillon. Installer la dernière version pour la retrouver.")
        }
    }

    /// Un catalogue en mémoire, pour les tests.
    public static func inMemory() throws -> Catalog {
        try Catalog(writer: DatabaseQueue())
    }

    private init(writer: any DatabaseWriter) throws {
        try Self.migrator.migrate(writer)
        db = writer
    }

    // MARK: - Structure de la base

    /// Chaque évolution de la structure est une étape numérotée, appliquée une
    /// seule fois. Pour changer la base, on ajoute une étape : on ne modifie
    /// jamais une étape déjà publiée.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1 : morceaux et playlists") { db in
            try db.create(table: "track") { t in
                t.autoIncrementedPrimaryKey("rowID")
                t.column("id", .text).notNull().unique()
                t.column("title", .text).notNull()
                t.column("artist", .text)
                t.column("albumArtist", .text)
                t.column("album", .text)
                t.column("composer", .text)
                t.column("genre", .text)
                t.column("grouping", .text)
                t.column("comments", .text)
                t.column("year", .integer)
                t.column("trackNumber", .integer)
                t.column("trackCount", .integer)
                t.column("discNumber", .integer)
                t.column("discCount", .integer)
                t.column("isCompilation", .boolean).notNull()
                t.column("duration", .double)
                t.column("rating", .integer).notNull()
                t.column("isLoved", .boolean).notNull()
                t.column("playCount", .integer).notNull()
                t.column("skipCount", .integer).notNull()
                t.column("lastPlayed", .datetime)
                t.column("dateAdded", .datetime)
                t.column("sourceLocation", .text)
                t.column("externalIDs", .text).notNull()
            }

            // Index de recherche plein texte, tenu à jour automatiquement.
            // Il ignore la casse et les accents : « cafe » trouve « Café ».
            try db.create(virtualTable: "trackSearch", using: FTS5()) { t in
                t.synchronize(withTable: "track")
                t.tokenizer = .unicode61()
                t.column("title")
                t.column("artist")
                t.column("albumArtist")
                t.column("album")
                t.column("composer")
                t.column("genre")
                t.column("grouping")
                t.column("comments")
            }

            try db.create(table: "playlist") { t in
                t.autoIncrementedPrimaryKey("rowID")
                t.column("id", .text).notNull().unique()
                t.column("name", .text).notNull()
                t.column("parentRowID", .integer).indexed().references("playlist", onDelete: .cascade)
                t.column("isFolder", .boolean).notNull()
                t.column("position", .integer).notNull()
                t.column("externalIDs", .text).notNull()
            }

            // Une ligne par apparition d'un morceau dans une playlist : le même
            // morceau peut y figurer plusieurs fois, à des positions différentes.
            try db.create(table: "playlistEntry") { t in
                t.column("playlistRowID", .integer).notNull().references("playlist", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.column("trackRowID", .integer).notNull().indexed().references("track", onDelete: .cascade)
                t.primaryKey(["playlistRowID", "position"])
            }
        }

        migrator.registerMigration("v2 : emplacements et fichiers") { db in
            try db.create(table: "location") { t in
                t.autoIncrementedPrimaryKey("rowID")
                t.column("id", .text).notNull().unique()
                t.column("name", .text).notNull()
                // Dernier dossier où cet emplacement a été vu.
                t.column("lastPath", .text)
            }
            // Le fichier d'un morceau, séparé du morceau lui-même : on pourra
            // remplacer le fichier sans toucher au morceau ni aux playlists.
            try db.create(table: "trackFile") { t in
                t.column("trackRowID", .integer).primaryKey().references("track", onDelete: .cascade)
                t.column("locationRowID", .integer).notNull().references("location", onDelete: .cascade)
                t.column("path", .text).notNull()
            }
            // Pas d'unicité : deux morceaux du catalogue peuvent partager un même fichier.
            try db.create(index: "trackFile_location_path", on: "trackFile", columns: ["locationRowID", "path"])
        }

        migrator.registerMigration("v3 : écritures en attente") { db in
            // Les morceaux modifiés dans le catalogue dont le fichier audio n'a pas encore été
            // mis à jour, par exemple parce que son disque était débranché. `fields` dit quelles
            // infos écrire (voir `TagFields`) : le reste du fichier n'est pas touché.
            try db.create(table: "pendingWrite") { t in
                t.column("trackRowID", .integer).primaryKey().references("track", onDelete: .cascade)
                t.column("fields", .integer).notNull()
            }
        }

        migrator.registerMigration("v4 : analyse du son") { db in
            // Ce que l'analyse a appris de chaque morceau. `version` est celle de l'analyse
            // (`TrackAnalyzer.version`) ; 0 force une nouvelle analyse (fichier remplacé, par exemple).
            // `bpmEdited` : le BPM a été corrigé à la main, une nouvelle analyse le garde.
            try db.create(table: "analysis") { t in
                t.column("trackRowID", .integer).primaryKey().references("track", onDelete: .cascade)
                t.column("version", .integer).notNull()
                t.column("bpm", .double)
                t.column("bpmEdited", .boolean).notNull().defaults(to: false)
                t.column("key", .integer)
                t.column("waveform", .blob)
            }
        }

        migrator.registerMigration("v5 : contrôle qualité") { db in
            // `qualityIssues` : le masque des défauts (`QualityReport.mask`), pour trier et filtrer vite ;
            // `quality` : le verdict complet, en JSON, pour l'expliquer.
            try db.alter(table: "analysis") { t in
                t.add(column: "qualityIssues", .integer)
                t.add(column: "quality", .blob)
            }
        }

        migrator.registerMigration("v6 : playlists intelligentes") { db in
            // Les règles d'une playlist intelligente, en JSON ; son contenu se calcule, il n'a pas d'entrées.
            try db.alter(table: "playlist") { t in
                t.add(column: "smartRules", .blob)
            }
        }

        migrator.registerMigration("v7 : pochettes présentes") { db in
            // Si le fichier d'un morceau porte une pochette, vu par un passage en arrière-plan.
            // Pas de ligne : pas encore regardé (ou fichier changé depuis).
            try db.create(table: "cover") { t in
                t.primaryKey("trackRowID", .integer).references("track", onDelete: .cascade)
                t.column("hasCover", .boolean).notNull()
            }
        }

        migrator.registerMigration("v8 : pochettes des vidéos et morceaux protégés") { db in
            // Les .m4v, .m4p et .m4b n'étaient pas lus : à regarder de nouveau.
            try db.execute(sql: """
                DELETE FROM cover WHERE trackRowID IN (
                    SELECT trackRowID FROM trackFile
                    WHERE lower(path) LIKE '%.m4v' OR lower(path) LIKE '%.m4p' OR lower(path) LIKE '%.m4b')
                """)
        }

        migrator.registerMigration("v9 : confiance du BPM et grille des temps") { db in
            // `gridEdited` : la grille a été recalée à la main, une nouvelle analyse la garde.
            try db.alter(table: "analysis") { t in
                t.add(column: "bpmConfidence", .double)
                t.add(column: "firstBeat", .double)
                t.add(column: "downbeat", .integer)
                t.add(column: "gridEdited", .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v10 : index de vitesse") { db in
            // Détection des doublons à l'import, et compte des morceaux à défaut sans lire toute la table `analysis`.
            // Pas d'index sur `analysis.version` : le compteur d'arriéré parcourt `trackFile` et cherche
            // chaque analyse par sa clé, un index n'y change rien (vérifié par `EXPLAIN QUERY PLAN`).
            try db.create(index: "track_duration", on: "track", columns: ["duration"])
            try db.execute(sql: "CREATE INDEX analysis_quality ON analysis(qualityIssues) WHERE qualityIssues > 0")
        }

        migrator.registerMigration("v11 : fiches de disque") { db in
            // Ce que la fiche d'un disque apporte, et où en est sa recherche (`ReleaseState`).
            try db.alter(table: "track") { t in
                t.add(column: "label", .text)
                t.add(column: "catalogNumber", .text)
                t.add(column: "country", .text)
                t.add(column: "releaseState", .integer)
            }
            try db.execute(sql: "CREATE INDEX track_releaseState ON track(releaseState) WHERE releaseState = 1")
            // La recherche trouve aussi un label ou un numéro de catalogue : l'index est refait avec ces deux colonnes.
            try db.dropFTS5SynchronizationTriggers(forTable: "trackSearch")
            try db.drop(table: "trackSearch")
            try db.create(virtualTable: "trackSearch", using: FTS5()) { t in
                t.synchronize(withTable: "track")
                t.tokenizer = .unicode61()
                for column in ["title", "artist", "albumArtist", "album", "composer", "genre", "grouping", "comments",
                               "label", "catalogNumber"] {
                    t.column(column)
                }
            }
        }

        return migrator
    }

    // MARK: - Sauvegardes

    static let backupsKept = 10

    /// Dépose une copie du catalogue dans `folder`, au plus une par jour.
    public func backUp(into folder: URL) throws {
        try Self.backUp(db, into: folder, force: false)
    }

    /// Copie le catalogue dans `folder` s'il n'y a pas encore de copie du jour
    /// (ou dans tous les cas si `force`), puis ne garde que les plus récentes.
    static func backUp(_ pool: any DatabaseWriter, into folder: URL, force: Bool) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date())
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())

        var backups = try fileManager.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("Sillon-") && $0.hasSuffix(".sqlite") }
            .sorted()
        if force || !backups.contains(where: { $0.hasPrefix("Sillon-\(day)") }) {
            // Deux copies dans la même seconde (deux reprises de suite) ne prennent pas le même nom.
            var name = "Sillon-\(stamp).sqlite", extra = 2
            while backups.contains(name) {
                name = "Sillon-\(stamp)-\(extra).sqlite"
                extra += 1
            }
            try pool.vacuum(into: folder.appending(path: name).path)
            backups.append(name)
        }
        for old in backups.dropLast(backupsKept) {
            try fileManager.removeItem(at: folder.appending(path: old))
        }
    }
}
