import Foundation
import GRDB

/// Sauvegarder la bibliothèque dans un dossier choisi, et la restaurer depuis une sauvegarde.
///
/// Une sauvegarde est un dossier daté qui contient le catalogue (`Sillon.sqlite`), les réglages de Sillon
/// (`Reglages.plist`) et une fiche (`sauvegarde.json`) qui la fait reconnaître. La musique, l'archive et la
/// mémoire des baladeurs n'y sont pas : elles restent sur leurs disques.
public enum LibraryBackup {
    static let catalogName = "Sillon.sqlite"
    static let settingsName = "Reglages.plist"
    static let manifestName = "sauvegarde.json"

    /// La fiche d'une sauvegarde faite par « Sauvegarder la bibliothèque… ».
    public struct Manifest: Codable, Sendable, Equatable, Hashable {
        public var date: Date
        public var appVersion: String
        /// Les étapes de structure du catalogue sauvegardé (`Catalog.migrator`).
        public var migrations: [String]
        public var trackCount: Int
        public var playlistCount: Int
        public var hasSettings: Bool
    }

    /// Une sauvegarde que l'on peut restaurer.
    public struct Candidate: Identifiable, Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// La copie automatique du jour, ou celle faite avant une reprise ou une restauration.
            case automatic
            /// La bibliothèque d'un autre Mac, mise de côté sur le disque quand celle de ce Mac a été gardée.
            case setAside(deviceName: String)
            /// Un dossier fait par « Sauvegarder la bibliothèque… ».
            case saved(Manifest)
            /// Un fichier de catalogue choisi à la main.
            case file
        }

        public var catalogFile: URL
        public var date: Date
        public var kind: Kind
        public var size: Int64
        /// Les réglages sauvegardés avec le catalogue, s'il y en a.
        public var settingsFile: URL?
        public var id: URL { catalogFile }
    }

    public enum RestoreError: Error, LocalizedError {
        case unreadable
        case notABackup
        case readOnly

        public var errorDescription: String? {
            switch self {
            case .unreadable: localized("Cette sauvegarde est abîmée ou illisible : la bibliothèque n'a pas été remplacée.")
            case .notABackup: localized("Ce n'est pas une sauvegarde de Sillon.")
            case .readOnly: localized("La bibliothèque est en lecture seule sur ce Mac : un autre Mac a la main. Rien n'a été restauré.")
            }
        }
    }

    // MARK: - Sauvegarder

    /// Les réglages de Sillon, prêts à ranger dans une sauvegarde. Rien de secret n'en sort :
    /// la clé Discogs est dans le trousseau, et une clé dont le nom évoque un secret est écartée par prudence.
    public static func settingsData(from defaults: [String: Any]) throws -> Data {
        let kept = defaults.filter { key, _ in
            let name = key.lowercased()
            return !["token", "password", "secret", "motdepasse"].contains { name.contains($0) }
        }
        return try PropertyListSerialization.data(fromPropertyList: kept, format: .xml, options: 0)
    }

    /// Crée dans `parent` un dossier daté qui contient le catalogue, les réglages (`settings`, s'il y en a) et la fiche.
    ///
    /// Le dossier est préparé sous un nom caché et ne prend son nom qu'une fois complet et vérifié :
    /// un disque arraché en route ne laisse pas une sauvegarde à moitié écrite.
    @discardableResult
    public static func save(_ catalog: Catalog, settings: Data?, into parent: URL, appVersion: String, now: Date = Date()) throws -> URL {
        let fileManager = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let stem = "Sauvegarde Sillon \(formatter.string(from: now))"
        var final = parent.appending(path: stem, directoryHint: .isDirectory), number = 2
        while fileManager.fileExists(atPath: final.path) {
            final = parent.appending(path: "\(stem) \(number)", directoryHint: .isDirectory)
            number += 1
        }
        let building = parent.appending(path: ".\(UUID().uuidString).tmp", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: building, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: building) }

        // La copie se prépare sur le Mac puis part d'un bloc : écrite page par page sur un NAS, elle prendrait des minutes.
        let prepared = fileManager.temporaryDirectory.appending(path: "sillon-sauvegarde-\(UUID().uuidString).sqlite")
        defer { try? fileManager.removeItem(at: prepared) }
        try catalog.db.vacuum(into: prepared.path)
        let (migrations, counts) = try catalog.db.read { db in
            (try Catalog.migrator.appliedIdentifiers(db).sorted(),
             (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist") ?? 0))
        }
        try fileManager.copyItem(at: prepared, to: building.appending(path: catalogName))
        // La copie arrivée sur le disque est relue avant de compter comme sauvegarde.
        try check(building.appending(path: catalogName))
        if let settings { try settings.write(to: building.appending(path: settingsName)) }
        let manifest = Manifest(date: now, appVersion: appVersion, migrations: migrations,
                                trackCount: counts.0, playlistCount: counts.1, hasSettings: settings != nil)
        try encoder.encode(manifest).write(to: building.appending(path: manifestName))
        try fileManager.moveItem(at: building, to: final)
        return final
    }

    /// Relit un catalogue copié : lisible, intact.
    private static func check(_ file: URL) throws {
        do {
            var configuration = Configuration()
            configuration.readonly = true
            let queue = try DatabaseQueue(path: file.path, configuration: configuration)
            defer { try? queue.close() }
            guard try queue.read({ try String.fetchOne($0, sql: "PRAGMA quick_check") }) == "ok" else { throw RestoreError.unreadable }
        } catch is DatabaseError {
            throw RestoreError.unreadable
        }
    }

    // MARK: - Trouver les sauvegardes

    /// Les copies automatiques rangées dans un dossier `Sauvegardes` (celui du catalogue sur le Mac, ou celui d'un disque),
    /// de la plus récente à la plus ancienne.
    public static func automaticBackups(in folder: URL) -> [Candidate] {
        let fileManager = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        var found: [Candidate] = []
        for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".sqlite") {
            let file = folder.appending(path: name)
            let size = ((try? fileManager.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
            let stem = String(name.dropLast(".sqlite".count))
            // « Sillon-2026-12-18-143005.sqlite », « Sillon-2026-12-18-143005-2.sqlite »
            if stem.hasPrefix("Sillon-"), let date = formatter.date(from: String(stem.dropFirst("Sillon-".count).prefix(17))) {
                found.append(Candidate(catalogFile: file, date: date, kind: .automatic, size: size))
            // « Mis de côté 2026-12-18-143005 Mac de studio.sqlite »
            } else if stem.hasPrefix("Mis de côté "), case let rest = stem.dropFirst("Mis de côté ".count),
                      let date = formatter.date(from: String(rest.prefix(17))) {
                let device = rest.dropFirst(17).trimmingCharacters(in: .whitespaces)
                found.append(Candidate(catalogFile: file, date: date, kind: .setAside(deviceName: device), size: size))
            }
        }
        return found.sorted { $0.date > $1.date }
    }

    /// La sauvegarde choisie à la main : un dossier fait par « Sauvegarder la bibliothèque… », ou un fichier de catalogue.
    public static func candidate(at url: URL) throws -> Candidate {
        let fileManager = FileManager.default
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw RestoreError.notABackup }
        if isFolder.boolValue {
            let file = url.appending(path: catalogName)
            guard let data = try? Data(contentsOf: url.appending(path: manifestName)),
                  let manifest = try? decoder.decode(Manifest.self, from: data),
                  fileManager.fileExists(atPath: file.path) else { throw RestoreError.notABackup }
            let size = ((try? fileManager.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
            let settings = url.appending(path: settingsName)
            return Candidate(catalogFile: file, date: manifest.date, kind: .saved(manifest), size: size,
                             settingsFile: fileManager.fileExists(atPath: settings.path) ? settings : nil)
        }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return Candidate(catalogFile: url, date: attributes?[.modificationDate] as? Date ?? Date(), kind: .file,
                         size: (attributes?[.size] as? NSNumber)?.int64Value ?? 0)
    }

    /// Les réglages rangés dans une sauvegarde.
    public static func settings(of candidate: Candidate) throws -> [String: Any] {
        guard let file = candidate.settingsFile,
              let settings = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        else { throw RestoreError.unreadable }
        return settings
    }

    // MARK: - Restaurer

    public struct RestoreResult: Sendable, Equatable {
        public var trackCount: Int
        public var playlistCount: Int
        /// Les écritures dans les fichiers que le catalogue restauré avait en attente : retenues jusqu'à décision.
        public var pendingWrites: Int
    }

    /// Les écritures en attente d'un catalogue, par morceau : ce qu'une restauration retient.
    private static func pendingFields(in db: Database) throws -> [Int64: Int64] {
        Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT trackRowID, fields FROM pendingWrite").map { ($0[0] as Int64, $0[1] as Int64) })
    }

    /// Remplace le catalogue par la sauvegarde `file`.
    ///
    /// Dans l'ordre : la sauvegarde est copiée et vérifiée (refusée si abîmée ou d'une version plus récente),
    /// le catalogue actuel est copié dans ses `Sauvegardes`, puis remplacé d'un bloc. Si quoi que ce soit échoue
    /// avant la fin, le catalogue actuel reste tel quel. Les écritures en attente du catalogue restauré sont retenues
    /// (`arePendingWritesHeld`), et le catalogue qui voyage n'est pas déposé tout de suite (`relay`).
    @discardableResult
    public static func restore(_ file: URL, into catalog: Catalog, relay: CatalogRelay?) throws -> RestoreResult {
        guard let directory = catalog.directory else { throw RestoreError.unreadable }
        let work = { () throws -> RestoreResult in
            let copy = try CatalogCopy.prepare(from: file, at: directory.appending(path: ".restauration-\(UUID().uuidString).sqlite"))
            defer { copy.discard() }
            let restored = try copy.queue.read { try pendingFields(in: $0) }
            let expected = try copy.queue.read { db in
                RestoreResult(trackCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0,
                              playlistCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist") ?? 0,
                              pendingWrites: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pendingWrite") ?? 0)
            }
            // Retenu avant de remplacer : même après un arrêt brutal, rien ne part dans les fichiers sans décision.
            let wasHeld = catalog.arePendingWritesHeld
            if expected.pendingWrites > 0 { try catalog.holdPendingWrites(true, restored: restored) }
            do {
                let kept = try catalog.replaceAll(with: copy, keepingCopyIn: directory.appending(path: LocationFolder.backups))
                // Le remplacement est d'un bloc ; on vérifie quand même ce qui est arrivé, et l'ancien revient sinon.
                let arrived = try? catalog.db.read { db in
                    (try String.fetchOne(db, sql: "PRAGMA quick_check"), try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track"))
                }
                if arrived?.0 != "ok" || arrived?.1 != expected.trackCount {
                    if let kept {
                        let previous = try DatabaseQueue(path: kept.path)
                        defer { try? previous.close() }
                        try previous.backup(to: catalog.db)
                    }
                    throw RestoreError.unreadable
                }
            } catch {
                if !wasHeld { try? catalog.holdPendingWrites(false) }
                throw error
            }
            if expected.pendingWrites == 0 { try catalog.holdPendingWrites(false) }
            return expected
        }
        return try relay.map { try $0.holdingDeposits(work) } ?? work()
    }
}

// MARK: - Écritures retenues

extension Catalog {
    private var holdFile: URL? { directory?.appending(path: "ecritures-retenues") }

    /// Vrai quand les écritures en attente ne doivent pas partir dans les fichiers : après une restauration, tant que
    /// l'utilisateur n'a pas vu la liste et choisi. Retenu dans le dossier du catalogue, d'un lancement à l'autre.
    public var arePendingWritesHeld: Bool {
        holdFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// `restored` : les écritures que la restauration a apportées (morceau et infos), pour n'abandonner que celles-là.
    func holdPendingWrites(_ held: Bool, restored: [Int64: Int64] = [:]) throws {
        guard let holdFile else { return }
        if held {
            try JSONEncoder().encode(restored.map { [$0.key, $0.value] }).write(to: holdFile, options: .atomic)
        } else if FileManager.default.fileExists(atPath: holdFile.path) {
            try FileManager.default.removeItem(at: holdFile)
        }
    }

    /// « Écrire dans les fichiers » : les écritures retenues partiront au prochain passage de `TagSync`.
    public func releasePendingWrites() throws {
        try holdPendingWrites(false)
    }

    /// « Abandonner ces écritures » : les fichiers gardent leurs infos actuelles, le catalogue garde les siennes.
    /// Seules les écritures apportées par la restauration sont abandonnées : celles de modifications faites depuis restent
    /// en attente. (Une info restaurée puis modifiée de nouveau compte comme abandonnée.)
    public func discardPendingWrites() throws {
        let restored = holdFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([[Int64]].self, from: $0) }
        try db.write { db in
            guard let restored, !restored.isEmpty else {
                // Retenue sans liste (écrite par une version précédente) : tout est abandonné, comme avant.
                try db.execute(sql: "DELETE FROM pendingWrite")
                return
            }
            for pair in restored where pair.count == 2 {
                try db.execute(sql: "UPDATE pendingWrite SET fields = fields & ? WHERE trackRowID = ?", arguments: [~pair[1], pair[0]])
            }
            try db.execute(sql: "DELETE FROM pendingWrite WHERE fields = 0")
        }
        try holdPendingWrites(false)
    }
}

private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
}()

private let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
}()
