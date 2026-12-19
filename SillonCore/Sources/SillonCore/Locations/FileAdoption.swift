import AVFoundation
import Foundation

/// Fait entrer des fichiers existants dans le dossier `Sillon` et les relie aux morceaux du catalogue.
///
/// Les fichiers d'origine ne sont jamais modifiés ni déplacés : Sillon en fait
/// un clone (instantané et sans place supplémentaire sur un disque APFS) ou, à
/// défaut, une copie.
public enum FileAdoption {

    public struct Report: Sendable, Equatable {
        /// Morceaux reliés pendant cette opération.
        public var linked = 0
        /// Parmi eux, ceux retrouvés sous un autre numéro de piste.
        public var foundRenamed = 0
        /// Morceaux toujours sans fichier après l'opération.
        public var stillMissing = 0
    }

    public enum AdoptionError: Error, LocalizedError {
        /// Aucun fichier de la bibliothèque n'a été reconnu dans le dossier choisi.
        case nothingRecognized

        public var errorDescription: String? { localized("Aucun fichier de la bibliothèque n'a été reconnu dans ce dossier.") }
    }

    /// Ce que Sillon fait des fichiers de l'ancienne bibliothèque.
    public enum Mode: Sendable {
        /// Une copie dans le dossier Sillon (un clone, sans place en plus, sur un même disque APFS). L'ancienne reste intacte.
        case copy
        /// Les fichiers passent dans le dossier Sillon : pas de doublon, mais l'ancienne bibliothèque les perd.
        case move
        /// Les fichiers restent où ils sont ; `locationFolder` est alors le dossier de la bibliothèque lui-même
        /// (voir `libraryFolder(for:catalog:)`).
        case inPlace
    }

    /// Le dossier de bibliothèque réellement utilisé quand on désigne `mediaFolder` (un disque entier, par exemple).
    public static func libraryFolder(for mediaFolder: URL, catalog: Catalog) throws -> URL {
        try resolve(mediaFolder, catalog: catalog).folder
    }

    /// Relie les morceaux aux fichiers d'un dossier de bibliothèque (par exemple `iTunes Media`).
    ///
    /// - Parameters:
    ///   - mediaFolder: le dossier, là où il se trouve aujourd'hui.
    ///   - locationFolder: le dossier `Sillon` qui reçoit les fichiers (ou, en `.inPlace`, le dossier de la bibliothèque).
    ///
    /// Une opération interrompue se reprend : un fichier déjà copié ou déplacé est retrouvé à sa nouvelle place.
    public static func adoptLibraryCopy(
        at mediaFolder: URL, into locationFolder: URL, location: MusicLocation, catalog: Catalog, mode: Mode = .copy,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) throws -> Report {
        let pending = try catalog.tracksWithoutFile()
        let (mediaFolder, originalRoot) = try resolve(mediaFolder, catalog: catalog)
        let fileManager = FileManager.default

        var usedPaths = try catalog.usedPaths(in: location.id)
        var files: [Int64: FileReference] = [:]
        var report = Report()

        // Premier passage : les fichiers qui sont exactement là où le catalogue les attend.
        // Deux morceaux peuvent pointer vers le même fichier (un doublon dans iTunes) : ils le partagent.
        var notFound: [(row: Int64, relative: [String])] = []
        for (index, (row, track)) in pending.sorted(by: { $0.key < $1.key }).enumerated() {
            // Arrêt demandé : les fichiers déjà traités restent reliés, les autres attendent la prochaine fois.
            if Task.isCancelled { break }
            progress(index, pending.count)
            guard let components = track.sourceLocation?.pathComponents,
                  components.count > originalRoot.count, Array(components.prefix(originalRoot.count)) == originalRoot
            else { continue }

            let relative = Array(components.dropFirst(originalRoot.count))
            let source = mediaFolder.appending(path: relative.joined(separator: "/"))
            let path = mode == .inPlace ? relative.joined(separator: "/") : destination(relative)
            // Un emplacement fabriqué (« .. ») ne doit mener ni la lecture ni l'écriture hors des dossiers choisis.
            guard isSafe(relative), isInside(source, mediaFolder), isInside(locationFolder.appending(path: path), locationFolder)
            else { continue }
            guard fileManager.fileExists(atPath: source.path) else {
                // Déjà déplacé (un doublon qui partage le fichier, ou une opération interrompue) : il est à sa nouvelle place.
                if mode != .inPlace, fileManager.fileExists(atPath: locationFolder.appending(path: path).path) {
                    usedPaths.insert(path)
                    files[row] = FileReference(locationID: location.id, path: path)
                } else {
                    notFound.append((row, relative))
                }
                continue
            }
            usedPaths.insert(path)
            try transfer(source, to: locationFolder.appending(path: path), mode: mode)
            files[row] = FileReference(locationID: location.id, path: path)
        }

        // Second passage : un fichier absent a peut-être seulement changé de numéro de piste.
        // On ne prend que des fichiers qui n'appartiennent à aucun autre morceau.
        for (row, relative) in notFound {
            if Task.isCancelled { break }
            let expected = mediaFolder.appending(path: relative.joined(separator: "/"))
            guard isInside(expected, mediaFolder), let renamed = renamedSibling(of: expected) else { continue }
            let actual = relative.dropLast() + [renamed.lastPathComponent]
            let path = mode == .inPlace ? actual.joined(separator: "/") : destination(Array(actual))
            guard isSafe(Array(actual)), isInside(renamed, mediaFolder), isInside(locationFolder.appending(path: path), locationFolder)
            else { continue }
            guard usedPaths.insert(path).inserted else { continue }
            try transfer(renamed, to: locationFolder.appending(path: path), mode: mode)
            files[row] = FileReference(locationID: location.id, path: path)
            report.foundRenamed += 1
        }

        try catalog.setFiles(files, stampingIn: [location.id: locationFolder])
        report.linked = files.count
        report.stillMissing = pending.count - files.count
        progress(pending.count, pending.count)
        return report
    }

    /// Le dossier de bibliothèque réellement utilisé, et la part de l'ancien chemin qu'il remplace.
    ///
    /// On a peut-être désigné un dossier plus haut que la bibliothèque (le disque entier, par exemple).
    /// On descend alors jusqu'au dossier qui contient « Music » : le rangement ne dépend pas du choix.
    static func resolve(_ mediaFolder: URL, catalog: Catalog) throws -> (folder: URL, originalRoot: [String]) {
        let sources = try catalog.sourceLocations(limit: 200)
        guard var originalRoot = originalRoot(of: sources, in: mediaFolder) else {
            throw AdoptionError.nothingRecognized
        }
        var mediaFolder = mediaFolder
        while let next = sharedComponent(of: sources, after: originalRoot),
              FileManager.default.fileExists(atPath: mediaFolder.appending(path: "\(next)/Music").path) {
            mediaFolder.append(path: next)
            originalRoot.append(next)
        }
        return (mediaFolder, originalRoot)
    }

    /// Un chemin relatif venu d'un export iTunes : aucun composant vide, « . » ou « .. », ni contenant « / ».
    static func isSafe(_ relative: [String]) -> Bool {
        !relative.isEmpty && !relative.contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("/") }
    }

    /// `url`, une fois les « .. » résolus, reste strictement sous `folder`.
    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let base = folder.standardizedFileURL.path
        return url.standardizedFileURL.path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Le chemin, dans le dossier Sillon, d'un fichier de la copie.
    /// iTunes range la musique dans un sous-dossier « Music » : il devient notre « Musique ».
    static func destination(_ relative: [String]) -> String {
        ([LocationFolder.music] + (relative.first == "Music" ? Array(relative.dropFirst()) : relative))
            .joined(separator: "/")
    }

    /// Ce que montre la vérification d'une copie de bibliothèque.
    public struct CopyCheck: Sendable {
        /// Le dossier de l'ancienne bibliothèque (par exemple `iTunes Media`).
        public var folder: URL
        /// Fichiers trouvés dans ce dossier.
        public var checked = 0
        /// Fichiers sans copie identique (même taille) dans le dossier Sillon, chemins relatifs au dossier.
        public var uncopied: [String] = []
        /// Place occupée par l'ancien dossier, en octets.
        public var bytes: Int64 = 0
        /// Tout a sa copie : on peut proposer de mettre l'ancien dossier à la corbeille.
        public var isComplete: Bool { checked > 0 && uncopied.isEmpty }
    }

    /// Vérifie, fichier par fichier, que tout le dossier de l'ancienne bibliothèque a sa copie dans le dossier Sillon.
    /// Un fichier qui n'est pas dans la bibliothèque (balado, sonnerie, livret…) n'a pas de copie : il compte comme manquant.
    public static func checkCopies(of mediaFolder: URL, into locationFolder: URL, catalog: Catalog) throws -> CopyCheck {
        let folder = try resolve(mediaFolder, catalog: catalog).folder.resolvingSymlinksInPath()
        var check = CopyCheck(folder: folder)
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return check }
        let base = folder.pathComponents.count
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            check.checked += 1
            check.bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            let relative = Array(file.resolvingSymlinksInPath().pathComponents.dropFirst(base))
            let copy = locationFolder.appending(path: destination(relative))
            let copySize = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            if copySize == nil || copySize != values.fileSize {
                check.uncopied.append(relative.joined(separator: "/"))
            }
        }
        return check
    }

    /// Place qu'occupent les fichiers d'un dossier, en octets.
    public static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// Cherche dans `folder` (et ses sous-dossiers) les fichiers des morceaux
    /// encore sans fichier, reconnus à leur nom et à leur durée.
    public static func adoptMissingFiles(
        from folder: URL, into locationFolder: URL, location: MusicLocation, catalog: Catalog,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) throws -> Report {
        let pending = try catalog.tracksWithoutFile()

        var candidates: [String: [URL]] = [:]
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            candidates[key(for: url.lastPathComponent), default: []].append(url)
        }

        var usedPaths = try catalog.usedPaths(in: location.id)
        var files: [Int64: FileReference] = [:]
        var report = Report()

        for (index, (row, track)) in pending.sorted(by: { $0.key < $1.key }).enumerated() {
            // Arrêt demandé : les fichiers déjà traités restent reliés, les autres attendent la prochaine fois.
            if Task.isCancelled { break }
            progress(index, pending.count)
            guard let name = track.sourceLocation?.lastPathComponent else { continue }
            // Un nom de fichier peut être banal (« 03 Untitled.mp3 ») : la durée confirme.
            let matches = (candidates[key(for: name)] ?? []).filter { sameDuration($0, as: track) }
            guard matches.count == 1, let source = matches.first else { continue }

            let path = [LocationFolder.music, folderName(track.albumArtist ?? track.artist, fallback: "Artiste inconnu"),
                        folderName(track.album, fallback: "Album inconnu"), source.lastPathComponent]
                .joined(separator: "/")
            guard isInside(locationFolder.appending(path: path), locationFolder), usedPaths.insert(path).inserted else { continue }

            try clone(source, to: locationFolder.appending(path: path))
            files[row] = FileReference(locationID: location.id, path: path)
        }

        try catalog.setFiles(files, stampingIn: [location.id: locationFolder])
        report.linked = files.count
        report.stillMissing = pending.count - files.count
        progress(pending.count, pending.count)
        return report
    }

    // MARK: - Reconnaître les fichiers

    /// Devine à quel dossier d'origine correspond `mediaFolder`.
    ///
    /// Les morceaux connaissent leur ancien emplacement complet
    /// (`/Users/x/Music/iTunes/iTunes Media/Music/…`). On cherche combien de
    /// dossiers il faut retirer au début pour retomber sur un fichier de la copie.
    static func originalRoot(of sources: [URL], in mediaFolder: URL) -> [String]? {
        var votes: [[String]: Int] = [:]
        for source in sources {
            let components = source.pathComponents
            for depth in 1..<max(1, components.count - 1) {
                let candidate = mediaFolder.appending(path: components.dropFirst(depth).joined(separator: "/"))
                if FileManager.default.fileExists(atPath: candidate.path) {
                    votes[Array(components.prefix(depth)), default: 0] += 1
                    break
                }
            }
        }
        return votes.max { $0.value < $1.value }?.key
    }

    /// Le dossier par lequel passent tous les anciens emplacements situés sous `root`, s'il n'y en a qu'un.
    static func sharedComponent(of sources: [URL], after root: [String]) -> String? {
        let next = Set(sources.map(\.pathComponents)
            .filter { $0.count > root.count + 1 && Array($0.prefix(root.count)) == root }
            .map { $0[root.count] })
        return next.count == 1 ? next.first : nil
    }

    /// Un fichier du même dossier qui porte le même nom à un numéro de piste près.
    static func renamedSibling(of file: URL) -> URL? {
        let folder = file.deletingLastPathComponent()
        let wanted = withoutTrackNumber(file.lastPathComponent)
        let siblings = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let matches = siblings.filter { withoutTrackNumber($0.lastPathComponent) == wanted }
        return matches.count == 1 ? matches.first : nil
    }

    /// « 1-02 Titre.mp3 » et « 25 Titre.mp3 » donnent tous deux « titre.mp3 ».
    static func withoutTrackNumber(_ name: String) -> String {
        key(for: name.replacing(/^\d+([-.]\d+)?\.?[ _-]+/, with: ""))
    }

    /// Forme de comparaison d'un nom de fichier : sans majuscules, accents écrits d'une seule façon.
    private static func key(for name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func sameDuration(_ file: URL, as track: Track) -> Bool {
        guard let expected = track.duration else { return true }
        guard let audio = try? SoundFile(forReading: file) else { return false }
        let duration = Double(audio.length) / audio.processingFormat.sampleRate
        return abs(duration - expected) <= max(2, expected * 0.01)
    }

    /// Un nom de dossier sûr sur tous les disques.
    static func folderName(_ name: String?, fallback: String) -> String {
        let cleaned = (name ?? "")
            .replacing(/[\/:\\?*"<>|]/, with: "_")
            .trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        return cleaned.isEmpty ? fallback : cleaned
    }

    // MARK: - Copier

    /// Copie, déplace ou laisse en place un fichier de l'ancienne bibliothèque.
    static func transfer(_ source: URL, to destination: URL, mode: Mode) throws {
        switch mode {
        case .copy: try clone(source, to: destination)
        case .inPlace: break
        case .move:
            let fileManager = FileManager.default
            guard !fileManager.fileExists(atPath: destination.path) else { return }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Sur le même disque, un simple changement de nom ; sinon une copie, puis l'original est retiré.
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    /// Clone `source` vers `destination`. Un fichier déjà présent est laissé tel quel.
    static func clone(_ source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: destination.path) else { return }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if clonefile(source.path, destination.path, 0) != 0 {
            // Clonage impossible (autre disque, ou disque non APFS) : copie classique, sous un nom provisoire.
            // Une copie interrompue (disque plein ou débranché) ne laisse ainsi jamais un fichier tronqué à la place du vrai.
            let temporary = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).sillon-tmp")
            do {
                try fileManager.copyItem(at: source, to: temporary)
                try fileManager.moveItem(at: temporary, to: destination)
            } catch {
                try? fileManager.removeItem(at: temporary)
                throw error
            }
        }
    }
}
