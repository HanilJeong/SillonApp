import Foundation
import GRDB

/// Le catalogue : la base SQLite qui retient les morceaux et les playlists.
///
/// La musique elle-même n'est pas ici, seulement ce que Sillon sait d'elle.
public final class Catalog: Sendable {
    let db: any DatabaseWriter
    /// Le dossier du catalogue ; `nil` pour un catalogue en mémoire.
    let directory: URL?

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
            if upToDate { _ = try? Self.backUp(pool, into: backups, force: false) } else { try Self.backUp(pool, into: backups, force: true) }
        }
        try Self.migrator.migrate(pool)
        db = pool
        self.directory = directory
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
        directory = nil
    }

    // MARK: - Structure de la base

    /// Chaque évolution de la structure est une étape numérotée, appliquée une
    /// seule fois. Pour changer la base, on ajoute une étape : on ne modifie
    /// jamais une étape déjà publiée.
    /// La première étape de structure : ce qui fait reconnaître un catalogue de Sillon.
    static let firstMigration = "v1 : morceaux et playlists"

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration(firstMigration) { db in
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

        migrator.registerMigration("v12 : registre de provenance") { db in
            // Ce qui est arrivé à chaque morceau (`Catalog.record`). L'historique part avec le morceau
            // (suppression en cascade) ; une fusion de doublons le reporte avant de retirer les morceaux.
            try db.create(table: "trackEvent") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("trackRowID", .integer).notNull().indexed().references("track", onDelete: .cascade)
                t.column("date", .datetime).notNull()
                t.column("kind", .text).notNull()
                t.column("field", .text)
                t.column("old", .text)
                t.column("new", .text)
                t.column("detail", .text)
            }
            // Les morceaux d'avant la 1.2 : une première ligne reconstituée, à leur date d'ajout. Une seule requête
            // (la vraie bibliothèque compte des dizaines de milliers de morceaux).
            try db.execute(sql: """
                INSERT INTO trackEvent (trackRowID, date, kind, detail)
                SELECT rowID, COALESCE(dateAdded, strftime('%Y-%m-%d %H:%M:%f', 'now')), 'ajout',
                       CASE WHEN sourceLocation IS NULL THEN json_object('reconstitue', '1')
                            ELSE json_object('reconstitue', '1', 'sourceLocation', sourceLocation) END
                FROM track ORDER BY rowID
                """)
        }

        migrator.registerMigration("v13 : cues de rekordbox") { db in
            // Les cues, la grille, le BPM et la tonalité d'un autre logiciel (`source` : « rekordbox »), gardés tels quels :
            // l'analyse de Sillon (`analysis`) n'est pas touchée. Ils partent avec le morceau (cascade), mais chaque
            // retrait les met d'abord dans `cueStash` (`Catalog.stashCues`).
            try db.create(table: "cue") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("trackRowID", .integer).notNull().indexed().references("track", onDelete: .cascade)
                // Type (cue, fondu, chargement, boucle) et emplacement (-1 memory, 0 à 7 hot cue) séparés.
                t.column("type", .integer)
                t.column("slot", .integer).notNull()
                t.column("start", .double).notNull()
                t.column("end", .double)
                t.column("name", .text)
                t.column("color", .integer)
                t.column("source", .text).notNull()
            }
            try db.create(table: "gridAnchor") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("trackRowID", .integer).notNull().indexed().references("track", onDelete: .cascade)
                t.column("time", .double).notNull()
                t.column("bpm", .double).notNull()
                t.column("meter", .text)
                t.column("beat", .integer)
                t.column("source", .text).notNull()
            }
            // `location` : l'emplacement du fichier dans l'autre logiciel, tel qu'il l'écrit ; une mise de côté le
            // reprend, pour qu'un rattachement plus tard n'ait pas besoin de l'export.
            try db.create(table: "sourceAnalysis") { t in
                t.column("trackRowID", .integer).notNull().references("track", onDelete: .cascade)
                t.column("source", .text).notNull()
                t.column("bpm", .double)
                t.column("key", .text)
                t.column("location", .text)
                t.primaryKey(["trackRowID", "source"])
            }
            // Les cues qu'aucun morceau ne porte : pas rattachés avec certitude, ou dont le morceau est parti.
            // `data` : `SourceCues` en JSON, de quoi les rattacher plus tard sans l'export.
            try db.create(table: "cueStash") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("source", .text).notNull()
                t.column("path", .text)
                t.column("title", .text)
                t.column("artist", .text)
                t.column("duration", .double)
                t.column("reason", .text).notNull()
                t.column("date", .datetime).notNull()
                t.column("data", .text).notNull()
            }
            try db.create(index: "cueStash_path", on: "cueStash", columns: ["source", "path"])
        }

        migrator.registerMigration("v14 : empreintes de fichiers") { db in
            // Taille et date de modification de chaque fichier tels que Sillon les a laissés (`FileFingerprint`) : si l'un
            // des deux change sans que Sillon y soit pour quelque chose, le fichier a été modifié ailleurs.
            // `NULL` veut dire « pas encore connue », jamais « modifié » : la première passe les note sans rien relire.
            try db.alter(table: "trackFile") { t in
                t.add(column: "size", .integer)
                t.add(column: "modified", .double)
            }
        }

        migrator.registerMigration("v15 : début et fin") { db in
            // Le début et la fin de lecture choisis pour un morceau (secondes), propres à Sillon.
            try db.alter(table: "track") { t in
                t.add(column: "startTime", .double)
                t.add(column: "stopTime", .double)
            }
        }

        migrator.registerMigration("v16 : remixeur, invités, version, paroles, champs à soi") { db in
            try db.alter(table: "track") { t in
                t.add(column: "remixer", .text)
                t.add(column: "featuring", .text)
                t.add(column: "mixName", .text)
                t.add(column: "lyrics", .text)
                t.add(column: "customFields", .text).notNull().defaults(to: "{}")
            }
            try db.create(table: "customFieldName") { t in
                t.column("name", .text).primaryKey()
            }
            // La recherche trouve aussi un remixeur, un invité ou une version : l'index est refait avec ces colonnes.
            try db.dropFTS5SynchronizationTriggers(forTable: "trackSearch")
            try db.drop(table: "trackSearch")
            try db.create(virtualTable: "trackSearch", using: FTS5()) { t in
                t.synchronize(withTable: "track")
                t.tokenizer = .unicode61()
                for column in ["title", "artist", "albumArtist", "album", "composer", "genre", "grouping", "comments",
                               "label", "catalogNumber", "remixer", "featuring", "mixName"] {
                    t.column(column)
                }
            }
        }

        migrator.registerMigration("v17 : recettes de nettoyage") { db in
            try db.create(table: "cleanupRecipe") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("actions", .text).notNull()
            }
        }

        migrator.registerMigration("v18 : écritures numérotées, champs à soi retirés") { db in
            // Chaque mise en attente augmente le numéro : une écriture n'acquitte que ce qu'elle a vraiment écrit.
            try db.alter(table: "pendingWrite") { t in
                t.add(column: "generation", .integer).notNull().defaults(to: 0)
            }
            // Les champs à soi retirés d'un morceau, à retirer aussi de son fichier à la prochaine écriture.
            try db.create(table: "customFieldRemoval") { t in
                t.column("trackRowID", .integer).notNull().references("track", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.primaryKey(["trackRowID", "name"])
            }
        }

        return migrator
    }

    // MARK: - Sauvegardes

    static let backupsKept = 10

    /// Dépose une copie du catalogue dans `folder`, au plus une par jour (ou dans tous les cas si `force`,
    /// juste avant une opération qui touche beaucoup de choses d'un coup).
    public func backUp(into folder: URL, force: Bool = false) throws {
        try Self.backUp(db, into: folder, force: force)
    }

    /// Copie le catalogue dans `folder` s'il n'y a pas encore de copie du jour
    /// (ou dans tous les cas si `force`), puis ne garde que les plus récentes. Rend la copie faite, s'il y en a une.
    @discardableResult
    static func backUp(_ pool: any DatabaseWriter, into folder: URL, force: Bool) throws -> URL? {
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
        var made: URL?
        if force || !backups.contains(where: { $0.hasPrefix("Sillon-\(day)") }) {
            // Deux copies dans la même seconde (deux reprises de suite) ne prennent pas le même nom.
            var name = "Sillon-\(stamp).sqlite", extra = 2
            while backups.contains(name) {
                name = "Sillon-\(stamp)-\(extra).sqlite"
                extra += 1
            }
            try pool.vacuum(into: folder.appending(path: name).path)
            backups.append(name)
            made = folder.appending(path: name)
        }
        for old in backups.dropLast(backupsKept) {
            try fileManager.removeItem(at: folder.appending(path: old))
        }
        return made
    }
}
