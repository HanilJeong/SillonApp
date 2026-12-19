import DiskArbitration
import Foundation

/// Les opérations sur les fichiers que fait la mise en place d'une mise à jour. Les tests en passent une qui
/// échoue à l'endroit voulu, pour vérifier que l'ancienne app revient toujours.
protocol UpdateFileOperations: Sendable {
    func copy(_ source: URL, to destination: URL) throws
    func move(_ source: URL, to destination: URL) throws
    func remove(_ url: URL) throws
    func createFolder(_ url: URL) throws
    /// Échange d'un coup, sans état intermédiaire, ce qui se trouve à `first` et à `second` (même disque).
    func swap(_ first: URL, _ second: URL) throws
}

struct SystemFileOperations: UpdateFileOperations {
    // `copyItem` recopie les liens tels quels (sans les suivre), les droits et les attributs : rien n'est retiré du paquet.
    func copy(_ source: URL, to destination: URL) throws { try FileManager.default.copyItem(at: source, to: destination) }
    func move(_ source: URL, to destination: URL) throws { try FileManager.default.moveItem(at: source, to: destination) }
    func remove(_ url: URL) throws { try FileManager.default.removeItem(at: url) }
    func createFolder(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func swap(_ first: URL, _ second: URL) throws {
        // Échange atomique : à aucun moment l'un des deux emplacements n'est vide. Certains disques ne le permettent pas.
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

/// Qui est une app à un moment donné : le fichier lui-même (disque et numéro), l'identifiant du paquet et sa version.
public struct AppIdentity: Sendable, Equatable {
    public var device: Int
    public var fileNumber: Int
    public var identifier: String
    public var version: String
    public var build: String

    /// `nil` si ce n'est pas un paquet lisible.
    static func read(_ app: URL) -> AppIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: app.path),
              let device = attributes[.systemNumber] as? Int, let fileNumber = attributes[.systemFileNumber] as? Int,
              let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return AppIdentity(device: device, fileNumber: fileNumber, identifier: info["CFBundleIdentifier"] as? String ?? "",
                           version: info["CFBundleShortVersionString"] as? String ?? "", build: info["CFBundleVersion"] as? String ?? "")
    }
}

/// Ce qu'on sait du disque où se trouve l'app.
public struct UpdateVolumeInfo: Sendable, Equatable {
    public var isReadOnly: Bool
    public var isDiskImage: Bool

    public init(isReadOnly: Bool, isDiskImage: Bool) {
        self.isReadOnly = isReadOnly
        self.isDiskImage = isDiskImage
    }

    /// Le disque réel, demandé à macOS (DiskArbitration dit si c'est une image disque montée).
    public static func of(_ url: URL) -> UpdateVolumeInfo {
        let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeURLKey])
        var isDiskImage = false
        if let volume = values?.volume, let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume as CFURL),
           let description = DADiskCopyDescription(disk) as? [CFString: Any],
           let model = description[kDADiskDescriptionDeviceModelKey] as? String {
            isDiskImage = model.trimmingCharacters(in: .whitespaces) == "Disk Image"
        }
        // Dans le doute (disque qui ne répond pas), on le tient pour non modifiable.
        return UpdateVolumeInfo(isReadOnly: values?.volumeIsReadOnly ?? true, isDiskImage: isDiskImage)
    }
}

/// Remplacer l'app installée par la nouvelle, sans jamais laisser l'utilisateur sans app.
///
/// 1. La nouvelle app est copiée à côté de l'installée, sous un nom caché (même disque), puis revérifiée.
/// 2. Juste avant l'échange, l'installée et la copie sont revérifiées : si l'une a changé, rien n'est remplacé.
/// 3. Les deux sont échangées d'un coup (`renamex_np`, atomique) : il y a toujours une app à l'emplacement. Si le
///    disque ne sait pas échanger, rien n'est remplacé.
/// 4. L'ancienne, qui se trouve alors à l'emplacement de la copie, part dans `archiveFolder` (`~/Library/Application Support/Sillon/Anciennes versions/`), sous le nom
///    « Sillon <version>.app ».
/// 5. Seules les `keptVersions` anciennes versions les plus récentes sont gardées.
public struct AppReplacement: Sendable {
    public var currentApp: URL
    public var currentVersion: String
    public var currentBuild: String
    public var archiveFolder: URL
    public var keptVersions = 2
    var files: any UpdateFileOperations = SystemFileOperations()
    var volumeInfo: @Sendable (URL) -> UpdateVolumeInfo = UpdateVolumeInfo.of

    public init(currentApp: URL, currentVersion: String, currentBuild: String, archiveFolder: URL) {
        self.currentApp = currentApp
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.archiveFolder = archiveFolder
    }

    /// Le dossier des anciennes versions, à côté du catalogue.
    public static var defaultArchiveFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Sillon/Anciennes versions", directoryHint: .isDirectory)
    }

    /// Lance une erreur si l'app ne peut pas être remplacée là où elle est : on propose alors la page de téléchargement.
    public func checkReplaceable() throws {
        // macOS lance depuis un dossier provisoire en lecture seule une app ouverte sans avoir été déplacée.
        guard !currentApp.path.contains("/AppTranslocation/") else { throw UpdateError.translocated }
        let volume = volumeInfo(currentApp)
        guard !volume.isDiskImage else { throw UpdateError.runningFromDiskImage }
        guard !volume.isReadOnly else { throw UpdateError.readOnlyVolume }
        let values = try? currentApp.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isSymbolicLink == false, values?.isDirectory == true else { throw UpdateError.folderNotWritable }
        // Déplacer un dossier vers un autre dossier demande d'écrire dans son dossier parent et dans le dossier lui-même.
        let fileManager = FileManager.default
        guard fileManager.isWritableFile(atPath: currentApp.deletingLastPathComponent().path),
              fileManager.isWritableFile(atPath: currentApp.path) else { throw UpdateError.folderNotWritable }
    }

    /// Copie l'app contrôlée à côté de l'installée et revérifie la copie (le disque d'arrivée n'est pas l'image).
    /// Rend la copie ; rien n'est encore remplacé.
    func stage(_ app: UpdateBundle.Checked, codeCheck: (URL) -> Bool) throws -> URL {
        let staged = currentApp.deletingLastPathComponent().appending(path: ".Sillon-mise-a-jour-\(UUID().uuidString).app",
                                                                      directoryHint: .isDirectory)
        do {
            try files.copy(app.url, to: staged)
            let copy = try UpdateBundle.check(app: staged, newerThan: currentVersion, build: currentBuild, codeCheck: codeCheck)
            guard copy.version == app.version, copy.build == app.build else { throw UpdateError.codeSignatureInvalid }
        } catch {
            try? files.remove(staged)
            if let error = error as? UpdateError { throw error }
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace { throw UpdateError.notEnoughSpace }
            throw UpdateError.installFailed
        }
        return staged
    }

    /// L'échange : ce qui ne s'annule plus. Rend l'emplacement de l'ancienne version rangée.
    ///
    /// `installed` et `stagedIdentity` sont ce qu'on savait des deux apps au départ et à la pose de la copie. Elles sont
    /// revérifiées ici ; si quelque chose a changé, rien n'est remplacé (`UpdateError.changedMeanwhile`).
    /// L'échange des deux apps est atomique : ensuite l'ancienne se trouve à l'emplacement de la copie, d'où elle part
    /// dans `archiveFolder` (peut-être sur un autre disque). Si ce rangement échoue, elle reste à côté, sous son nom caché.
    @discardableResult
    func install(staged: URL, stagedIdentity: AppIdentity, installed: AppIdentity, codeCheck: (URL) -> Bool) throws -> URL {
        guard let now = AppIdentity.read(currentApp), now.device == installed.device, now.fileNumber == installed.fileNumber,
              now.identifier == UpdateBundle.identifier,
              !AppVersion.isNewer(installed.version, build: installed.build, than: now.version, build: now.build),
              AppIdentity.read(staged) == stagedIdentity,
              (try? UpdateBundle.check(app: staged, newerThan: now.version, build: now.build, codeCheck: codeCheck)) != nil else {
            try? files.remove(staged)
            throw UpdateError.changedMeanwhile
        }
        do {
            try files.createFolder(archiveFolder)
            try files.swap(currentApp, staged)
        } catch {
            try? files.remove(staged)
            throw UpdateError.installFailed
        }
        // `staged` désigne maintenant l'ancienne app.
        let archived = archiveFolder.appending(path: "Sillon \(Self.safeVersion(currentVersion)).app", directoryHint: .isDirectory)
        do {
            // Une ancienne copie de la même version (une réinstallation) laisse la place à celle-ci.
            if FileManager.default.fileExists(atPath: archived.path) { try files.remove(archived) }
            try files.move(staged, to: archived)
        } catch {
            return staged
        }
        pruneArchive()
        return archived
    }

    /// Une version rangée qu'on ne garde plus est supprimée : seulement les « Sillon <version>.app » de ce dossier.
    func pruneArchive() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: archiveFolder.path)) ?? []
        let versions = names.compactMap { name -> (name: String, numbers: [Int])? in
            guard name.hasPrefix("Sillon "), name.hasSuffix(".app") else { return nil }
            let numbers = AppVersion.numbers(String(name.dropFirst(7).dropLast(4)))
            return numbers.isEmpty ? nil : (name, numbers)
        }
        let sorted = versions.sorted { AppVersion.compare($0.numbers, $1.numbers) == .orderedDescending }
        for old in sorted.dropFirst(max(keptVersions, 1)) {
            try? files.remove(archiveFolder.appending(path: old.name, directoryHint: .isDirectory))
        }
    }

    /// Le numéro de version dans un nom de dossier : chiffres et points seulement.
    static func safeVersion(_ version: String) -> String {
        let kept = version.filter { $0.isASCII && ($0.isNumber || $0 == ".") }
        return kept.isEmpty || kept.allSatisfy({ $0 == "." }) ? "ancienne" : kept
    }
}
