import Foundation
import GRDB

/// Le relais du catalogue : une copie du catalogue voyage sur le disque de la bibliothèque,
/// pour qu'un autre Mac qui branche ce disque retrouve les playlists, les notes et le reste.
///
/// Le catalogue de travail reste sur le Mac. Sur le disque, le dossier `Catalogue` contient
/// le dernier dépôt et sa fiche (`depot.json`) : quel Mac l'a déposé, et quand.
/// Un seul Mac modifie à la fois : celui qui a la main (`verrou.json`). Un dépôt venu d'un autre Mac
/// n'est jamais écrasé d'office, et le reprendre se demande toujours.
public final class CatalogRelay: @unchecked Sendable {
    /// La fiche d'un dépôt.
    public struct Deposit: Codable, Sendable, Equatable {
        public var id: UUID
        public var deviceID: UUID
        public var deviceName: String
        public var date: Date
        public var trackCount: Int
        public var playlistCount: Int
        public var appVersion: String
    }

    /// Où en est le disque par rapport à ce Mac.
    public enum State: Equatable, Sendable {
        /// Le disque ne porte aucun dépôt.
        case nothing
        /// Le disque porte ce que ce Mac a déposé ou repris en dernier ; `modified` : le catalogue a changé depuis.
        case current(modified: Bool)
        /// Le disque porte un dépôt que ce Mac n'a pas ; `localModified` : ce Mac a de son côté quelque chose à perdre.
        case other(Deposit, localModified: Bool)
    }

    /// Le Mac qui a la main sur la bibliothèque d'un disque (fichier `verrou.json`).
    public struct Holder: Codable, Sendable, Equatable {
        public var deviceID: UUID
        public var deviceName: String
        public var date: Date

        /// Personne de connu : le verrou du disque n'a pu être ni lu ni écrit (disque protégé, plein, verrou abîmé).
        /// Dans le doute, ce Mac se tient en lecture seule.
        public static let unknown = Holder(deviceID: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), deviceName: "", date: Date(timeIntervalSince1970: 0))
        public var isUnknown: Bool { deviceID == Holder.unknown.deviceID }
    }

    public enum RelayError: Error, LocalizedError {
        case unreadable
        /// Le dépôt de l'autre Mac n'a pas pu être mis de côté : il reste en place, rien n'est remplacé.
        case backupFailed
        /// Des écritures restaurées attendent une décision : le catalogue ne part pas sur le disque avant.
        case writesHeld

        public var errorDescription: String? {
            switch self {
            case .unreadable: localized("Le catalogue déposé sur le disque n'a pas pu être lu.")
            case .writesHeld: localized("Des écritures restaurées attendent une décision (écrire ou abandonner) : la bibliothèque n'a pas été déposée.")
            case .backupFailed: localized("La bibliothèque de l'autre Mac n'a pas pu être mise de côté dans les sauvegardes du disque : rien n'a été remplacé.")
            }
        }
    }

    /// Ce que ce Mac retient du relais, dans `relais.json` à côté du catalogue.
    private struct Memory: Codable {
        var deviceID = UUID()
        /// Le numéro de l'état actuel du catalogue ; il avance à la première modification qui suit une copie.
        var revision = 0
        /// Une copie de l'état actuel a été prise (dépôt ou reprise).
        var frozen = false
        /// Par emplacement : le dernier dépôt fait ou repris, et l'état du catalogue à ce moment-là.
        var seen: [String: Seen] = [:]
        /// Après une restauration : pas de dépôt automatique avant la prochaine modification du catalogue.
        /// Facultatif, pour que la mémoire écrite par une version précédente se relise telle quelle.
        var depositHeld: Bool?

        struct Seen: Codable {
            var deposit: UUID
            var revision: Int
        }
    }

    private let catalog: Catalog
    private let directory: URL
    private let deviceName: String
    private let appVersion: String
    private let lock = NSLock()
    /// Un dépôt ou une reprise à la fois.
    private let work = NSLock()
    private var memory: Memory
    private var readOnly = false
    private var watch: ChangeWatch?

    /// - Parameter directory: le dossier du catalogue de travail ; la mémoire du relais y est rangée.
    public init(catalog: Catalog, directory: URL, deviceName: String, appVersion: String) {
        self.catalog = catalog
        self.directory = directory
        self.deviceName = deviceName
        self.appVersion = appVersion
        let saved = try? JSONDecoder().decode(Memory.self, from: Data(contentsOf: directory.appending(path: "relais.json")))
        memory = saved ?? Memory()
        if saved == nil { save() }

        let watch = ChangeWatch { [weak self] in self?.noteChange(byUser: $0) }
        catalog.db.add(transactionObserver: watch, extent: .observerLifetime)
        self.watch = watch
    }

    public var deviceID: UUID { lock.withLock { memory.deviceID } }

    // MARK: - Avoir la main

    /// Le Mac qui a la main sur l'emplacement, s'il y en a un.
    public static func holder(in location: URL) -> Holder? {
        guard let data = try? Data(contentsOf: folder(in: location).appending(path: "verrou.json")) else { return nil }
        return try? decoder.decode(Holder.self, from: data)
    }

    /// Prend la main sur l'emplacement ; `nil` : ce Mac l'a. Si un autre Mac l'a déjà, elle lui reste et c'est lui
    /// qui est rendu, sauf avec `force` (l'autre Mac a été quitté de travers, ou l'utilisateur veut modifier ici).
    /// Si le verrou ne peut être ni écrit ni lu, c'est `Holder.unknown` qui est rendu : la main n'est pas prise.
    @discardableResult
    public func take(in location: URL, force: Bool = false) -> Holder? {
        let mine = deviceID
        let folder = Self.folder(in: location), file = folder.appending(path: "verrou.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? Self.encoder.encode(Holder(deviceID: mine, deviceName: deviceName, date: Date())) else { return .unknown }
        for _ in 0..<5 {
            let existing = Self.holder(in: location)
            if let existing, existing.deviceID != mine, !force { return existing }
            if existing != nil || force {
                // Déjà à ce Mac, ou pris de force : le verrou est remplacé d'un bloc.
                if (try? data.write(to: file, options: .atomic)) == nil { return existing?.deviceID == mine ? nil : .unknown }
            } else {
                // Personne : le fichier est créé en refusant qu'il existe déjà. De deux Mac qui arrivent ensemble,
                // un seul réussit ; l'autre relit qui l'a eu.
                let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                if descriptor < 0 {
                    guard errno == EEXIST else { return .unknown }
                    // Il existe mais ne se lisait pas : en cours d'écriture par l'autre Mac, peut-être.
                    usleep(50_000)
                    continue
                }
                let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                close(descriptor)
                guard written == data.count else {
                    try? FileManager.default.removeItem(at: file)
                    return .unknown
                }
            }
            // La preuve : le verrou relu porte bien le nom de ce Mac.
            guard let now = Self.holder(in: location) else { return .unknown }
            return now.deviceID == mine ? nil : now
        }
        // Un verrou présent mais illisible : seul « Prendre la main » le remplace.
        return .unknown
    }

    /// Rend la main, si c'est bien ce Mac qui l'a.
    public func release(in location: URL) {
        guard Self.holder(in: location)?.deviceID == deviceID else { return }
        try? FileManager.default.removeItem(at: Self.folder(in: location).appending(path: "verrou.json"))
    }

    /// En lecture seule, le catalogue de ce Mac refuse toute modification : un autre Mac a la main.
    public var isReadOnly: Bool {
        get { lock.withLock { readOnly } }
        set {
            lock.withLock { readOnly = newValue }
            try? catalog.db.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only = \(newValue ? 1 : 0)") }
        }
    }

    // MARK: - Lire le disque

    private static func folder(in location: URL) -> URL { location.appending(path: LocationFolder.catalogue) }

    /// La fiche du dépôt porté par l'emplacement `location`, s'il y en a un de complet.
    public static func deposit(in location: URL) -> Deposit? {
        let folder = folder(in: location)
        guard let data = try? Data(contentsOf: folder.appending(path: "depot.json")),
              let deposit = try? decoder.decode(Deposit.self, from: data),
              FileManager.default.fileExists(atPath: folder.appending(path: "\(deposit.id.uuidString).sqlite").path)
        else { return nil }
        return deposit
    }

    public func state(of location: URL, id: MusicLocation.ID) -> State {
        let deposit = Self.deposit(in: location)
        let (seen, revision) = lock.withLock { (memory.seen[id.uuidString], memory.revision) }
        guard let deposit else { return .nothing }
        guard let seen else { return .other(deposit, localModified: !isEmpty) }
        let modified = seen.revision != revision
        return seen.deposit == deposit.id ? .current(modified: modified) : .other(deposit, localModified: modified)
    }

    /// Un catalogue sans morceau ni playlist : il n'y a rien à déposer, et rien à perdre en reprenant.
    private var isEmpty: Bool {
        (try? catalog.db.read { try Int.fetchOne($0, sql: "SELECT (SELECT COUNT(*) FROM track) + (SELECT COUNT(*) FROM playlist)") }) == 0
    }

    // MARK: - Déposer

    /// Dépose le catalogue sur l'emplacement s'il y a du nouveau, et rend l'état du disque après coup.
    ///
    /// Le dépôt d'un autre Mac n'est pas remplacé, sauf avec `replacing` : c'est alors le choix de l'utilisateur,
    /// et le dépôt écarté est rangé dans les `Sauvegardes` du disque.
    @discardableResult
    public func deposit(onto location: URL, id: MusicLocation.ID, replacing: Bool = false) throws -> State {
        try work.withLock {
            // Un autre Mac a la main : on n'écrit rien sur son disque.
            if let holder = Self.holder(in: location), holder.deviceID != deviceID { return state(of: location, id: id) }
            // Juste après une restauration, le catalogue restauré ne part pas sur le disque tout seul.
            if !replacing, lock.withLock({ memory.depositHeld == true }) { return state(of: location, id: id) }
            // Des écritures restaurées pas encore décidées : un autre Mac qui reprendrait ce catalogue les enverrait dans les fichiers.
            // Un dépôt demandé le dit ; un dépôt automatique attend.
            if catalog.arePendingWritesHeld {
                if replacing { throw RelayError.writesHeld }
                return state(of: location, id: id)
            }
            var replaced: Deposit?
            switch state(of: location, id: id) {
            case .current(modified: false): return .current(modified: false)
            case .other where !replacing: return state(of: location, id: id)
            case .other(let other, _): replaced = other
            case .nothing where isEmpty: return .nothing
            default: break
            }

            let fileManager = FileManager.default
            let folder = Self.folder(in: location)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

            // Tout ce qui change à partir d'ici comptera comme « modifié depuis le dépôt ».
            let revision = lock.withLock {
                memory.frozen = true
                return memory.revision
            }
            let counts = try catalog.db.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist") ?? 0)
            }
            let deposit = Deposit(id: UUID(), deviceID: deviceID, deviceName: deviceName, date: Date(),
                                  trackCount: counts.0, playlistCount: counts.1, appVersion: appVersion)

            // Sous un nom provisoire d'abord : un disque arraché en route ne laisse pas un dépôt à moitié écrit.
            // La copie se prépare sur le Mac puis part d'un bloc : écrite page par page sur un NAS, elle prendrait des minutes.
            let prepared = directory.appending(path: ".depot-\(deposit.id.uuidString).sqlite")
            defer { try? fileManager.removeItem(at: prepared) }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try catalog.db.vacuum(into: prepared.path)
            let provisional = folder.appending(path: ".\(deposit.id.uuidString).tmp")
            try? fileManager.removeItem(at: provisional)
            try fileManager.copyItem(at: prepared, to: provisional)
            let placed = folder.appending(path: "\(deposit.id.uuidString).sqlite")
            try fileManager.moveItem(at: provisional, to: placed)

            // Le dépôt de l'autre Mac, écarté par choix, n'est pas jeté : il est d'abord copié dans les sauvegardes du
            // disque, et la copie vérifiée. Si cela échoue, rien n'est remplacé : son dépôt reste celui du disque.
            if let replaced {
                do {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "yyyy-MM-dd-HHmmss"
                    let stem = "Mis de côté \(formatter.string(from: replaced.date)) \(replaced.deviceName)"
                        .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                    let backups = location.appending(path: LocationFolder.backups)
                    try fileManager.createDirectory(at: backups, withIntermediateDirectories: true)
                    // Jamais par-dessus une sauvegarde déjà là.
                    var kept = backups.appending(path: stem + ".sqlite"), number = 2
                    while fileManager.fileExists(atPath: kept.path) {
                        kept = backups.appending(path: "\(stem) \(number).sqlite")
                        number += 1
                    }
                    let original = folder.appending(path: "\(replaced.id.uuidString).sqlite")
                    try fileManager.copyItem(at: original, to: kept)
                    let sizes = try [original, kept].map { try fileManager.attributesOfItem(atPath: $0.path)[.size] as? NSNumber }
                    guard sizes[0] != nil, sizes[0] == sizes[1] else {
                        try? fileManager.removeItem(at: kept)
                        throw RelayError.backupFailed
                    }
                } catch {
                    try? fileManager.removeItem(at: placed)
                    throw RelayError.backupFailed
                }
            }
            // La fiche en dernier : c'est elle qui désigne le dépôt valable.
            do {
                try Self.encoder.encode(deposit).write(to: folder.appending(path: "depot.json"), options: .atomic)
            } catch {
                try? fileManager.removeItem(at: placed)
                throw error
            }
            for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            where (name.hasSuffix(".sqlite") || name.hasSuffix(".tmp")) && !name.hasPrefix(deposit.id.uuidString) {
                try? fileManager.removeItem(at: folder.appending(path: name))
            }

            lock.withLock {
                memory.seen[id.uuidString] = Memory.Seen(deposit: deposit.id, revision: revision)
                memory.depositHeld = nil
                save()
            }
            return state(of: location, id: id)
        }
    }

    // MARK: - Reprendre

    /// Remplace le catalogue de ce Mac par le dépôt du disque.
    ///
    /// Une copie du catalogue actuel est d'abord déposée dans ses `Sauvegardes`.
    /// Le dépôt est copié sur le Mac et vérifié avant de toucher au catalogue :
    /// s'il est illisible ou vient d'une version plus récente de Sillon, rien ne change.
    @discardableResult
    public func adopt(from location: URL, id: MusicLocation.ID) throws -> Deposit {
        try work.withLock {
            guard let deposit = Self.deposit(in: location) else { throw RelayError.unreadable }
            // Un dépôt d'une version plus ancienne est mis à niveau avant d'entrer.
            let copy: CatalogCopy
            do {
                copy = try CatalogCopy.prepare(from: Self.folder(in: location).appending(path: "\(deposit.id.uuidString).sqlite"),
                                               at: directory.appending(path: ".reprise-\(deposit.id.uuidString).sqlite"))
            } catch LibraryBackup.RestoreError.unreadable, LibraryBackup.RestoreError.notABackup {
                throw RelayError.unreadable
            }
            defer { copy.discard() }

            // Reprendre reste permis en lecture seule : c'est ainsi que ce Mac suit celui qui a la main.
            let wasReadOnly = isReadOnly
            isReadOnly = false
            defer { isReadOnly = wasReadOnly }
            try catalog.replaceAll(with: copy, keepingCopyIn: directory.appending(path: LocationFolder.backups))
            // Des écritures retenues après une restauration concernaient le catalogue remplacé : celles du dépôt partent comme avant.
            try? catalog.holdPendingWrites(false)

            lock.withLock {
                memory.revision += 1
                memory.frozen = true
                memory.depositHeld = nil
                memory.seen[id.uuidString] = Memory.Seen(deposit: deposit.id, revision: memory.revision)
                save()
            }
            return deposit
        }
    }

    // MARK: - Restaurer

    /// Fait `body` (le remplacement du catalogue par une sauvegarde) sans dépôt ni reprise en même temps, puis retient
    /// que le catalogue a changé sans le déposer : le dépôt attend la prochaine modification, ou un dépôt demandé
    /// (`replacing`). Refusé en lecture seule : un autre Mac a la main. Si `body` échoue, la mémoire du relais ne change pas.
    func holdingDeposits<T>(_ body: () throws -> T) throws -> T {
        try work.withLock {
            guard !isReadOnly else { throw LibraryBackup.RestoreError.readOnly }
            let before = lock.withLock {
                let before = memory
                // Retenu avant de remplacer : un arrêt brutal juste après ne laisse pas partir le catalogue restauré.
                memory.revision += 1
                memory.frozen = true
                memory.depositHeld = true
                save()
                return before
            }
            do {
                return try body()
            } catch {
                lock.withLock {
                    memory = before
                    save()
                }
                throw error
            }
        }
    }

    // MARK: - Mémoire

    /// `byUser` : autre chose que ce que Sillon calcule seul (analyse, pochettes présentes).
    private func noteChange(byUser: Bool) {
        lock.withLock {
            // L'analyse qui reprend après une restauration ne vaut pas modification : le dépôt reste retenu.
            if byUser, memory.depositHeld != nil {
                memory.depositHeld = nil
                if !memory.frozen { save() }
            }
            guard memory.frozen else { return }
            memory.revision += 1
            memory.frozen = false
            save()
        }
    }

    /// À appeler sous `lock`.
    private func save() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Self.encoder.encode(memory).write(to: directory.appending(path: "relais.json"), options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Prévient quand une transaction modifie le catalogue.
///
/// La table des emplacements ne compte pas : elle retient où chaque disque a été vu sur ce Mac,
/// et s'écrit à chaque branchement sans que la bibliothèque ait changé.
private final class ChangeWatch: TransactionObserver {
    private let onChange: @Sendable (_ byUser: Bool) -> Void
    private var changed = false
    private var changedByUser = false

    /// Ce que Sillon remplit seul en arrière-plan : n'en change pas, ce n'est pas une modification de l'utilisateur.
    private static let automaticTables: Set<String> = ["analysis", "cover"]

    init(onChange: @escaping @Sendable (_ byUser: Bool) -> Void) {
        self.onChange = onChange
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        // Noter l'empreinte d'un fichier (taille, date) est un calcul de Sillon, pas une modification de la bibliothèque.
        if case .update("trackFile", let columns) = eventKind, columns.isSubset(of: ["size", "modified"]) { return false }
        return eventKind.tableName != "location"
    }

    func databaseDidChange(with event: DatabaseEvent) {
        changed = true
        if !Self.automaticTables.contains(event.tableName) {
            changedByUser = true
            stopObservingDatabaseChangesUntilNextTransaction()
        }
    }

    // Avant l'écriture : si l'app s'arrête juste après, la modification est quand même retenue.
    func databaseWillCommit() throws {
        guard changed else { return }
        let byUser = changedByUser
        changed = false
        changedByUser = false
        onChange(byUser)
    }

    func databaseDidCommit(_ db: Database) {
        changed = false
        changedByUser = false
    }

    func databaseDidRollback(_ db: Database) {
        changed = false
        changedByUser = false
    }
}
