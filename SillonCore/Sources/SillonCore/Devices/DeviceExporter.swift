import Foundation

/// Le bilan d'une synchronisation.
public struct ExportReport: Sendable {
    public struct Failure: Sendable {
        public var title: String
        public var reason: String
    }

    public var copied = 0
    public var converted = 0
    public var removed = 0
    public var unchanged = 0
    public var failures: [Failure] = []
    /// L'export a été interrompu : la mémoire de l'appareil est à jour de ce qui a été fait, pas les playlists.
    public var cancelled = false
}

/// Exécute un `SyncPlan` sur un appareil.
public enum DeviceExporter {
    public enum ExportError: Error, LocalizedError {
        case rootMissing

        public var errorDescription: String? { localized("Le disque de destination n'est plus là : il a peut-être été débranché.") }
    }

    /// Le plan pour `root`, en vérifiant sur le disque que les fichiers déjà exportés y sont toujours.
    public static func plan(memory: DeviceMemory, sources: [ExportSource], playlists: [ExportPlaylist],
                            on root: URL) -> SyncPlan {
        // Ce que la carte porte déjà dans son dossier de musique et que Sillon n'y a pas mis : à ne jamais écraser.
        let music = root.appending(path: DeviceNaming.musicFolder)
        let prefix = music.standardizedFileURL.path + "/"
        var foreign = Set<String>()
        if let enumerator = FileManager.default.enumerator(at: music, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let path = url.standardizedFileURL.path
                if path.hasPrefix(prefix) { foreign.insert((DeviceNaming.musicFolder + "/" + path.dropFirst(prefix.count)).lowercased()) }
            }
        }
        foreign.subtract(memory.exported.map { $0.path.lowercased() })
        // De même pour les playlists que la carte porte déjà (à sa racine, et dans le dossier des Shanling) et que
        // Sillon n'a pas écrites : une playlist de Sillon du même nom prendra un autre nom.
        var foreignPlaylists = Set<String>()
        for folder in ["", DeviceNaming.shanlingFolder] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? []
            for name in names where ["m3u", "m3u8"].contains((name as NSString).pathExtension.lowercased()) {
                foreignPlaylists.insert(((folder.isEmpty ? "" : folder + "/") + name).lowercased())
            }
        }
        foreignPlaylists.subtract(memory.playlistFiles.map { $0.lowercased() })
        return SyncPlan(memory: memory, sources: sources, playlists: playlists, foreignPaths: foreign, foreignPlaylists: foreignPlaylists) {
            FileManager.default.fileExists(atPath: root.appending(path: $0).path)
        }
    }

    /// Exécute `plan` sur l'appareil dont `root` est la racine, et renvoie sa nouvelle mémoire (déjà écrite sur l'appareil).
    ///
    /// Chaque fichier est écrit sous un nom temporaire puis renommé : un débranchement ne laisse jamais un
    /// fichier à moitié écrit sous son vrai nom. `progress` reçoit (fichiers faits, total, octets écrits sur l'appareil). L'annulation de la
    /// tâche arrête l'export entre deux fichiers.
    public static func run(_ plan: SyncPlan, on root: URL, memory: DeviceMemory,
                           progress: (@Sendable (Int, Int, Int64) -> Void)? = nil) async throws -> (memory: DeviceMemory, report: ExportReport) {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ExportError.rootMissing
        }
        var memory = memory
        memory.format = plan.format
        var report = ExportReport(unchanged: plan.unchanged.count)

        removeLeftovers(in: root)

        // Les suppressions d'abord : sur une carte presque pleine, elles font de la place.
        // Seuls des fichiers que la mémoire dit avoir exportés sont supprimés.
        for removed in plan.removals {
            deleteExported(removed.path, root: root)
            report.removed += 1
        }
        memory.exported.removeAll { entry in plan.removals.contains { $0.trackID == entry.trackID } }
        for name in plan.obsoletePlaylistFiles where isPlaylistFile(name) {
            try? fileManager.removeItem(at: root.appending(path: name))
        }

        let total = plan.jobCount
        var done = 0
        var written: Int64 = 0
        // Les anciennes versions des morceaux convertis : retirées une fois toutes les conversions finies, pour
        // ne jamais vider un dossier où une autre conversion est en train d'écrire.
        var replaced: [ExportedTrack] = []
        func finish(_ job: SyncPlan.Job, converts: Bool, _ result: Result<Int64, Error>) {
            switch result {
            case .success(let bytes):
                written += bytes
                let entry = ExportedTrack(trackID: job.source.track.id, path: job.path,
                                          source: job.source.fingerprint, format: job.format)
                memory.exported.removeAll { $0.trackID == entry.trackID }
                memory.exported.append(entry)
                if let old = job.replaces {
                    if converts { replaced.append(old) } else { deleteExported(old.path, root: root) }
                }
                if converts { report.converted += 1 } else { report.copied += 1 }
            case .failure(let error):
                report.failures.append(.init(title: job.source.track.title, reason: error.localizedDescription))
            }
            done += 1
            progress?(done, total, written)
        }

        progress?(0, total, 0)
        // Les copies une à une : c'est la carte qui limite leur vitesse.
        for job in plan.copies {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            finish(job, converts: false, await attempt(job, converts: false, root: root))
        }
        // Les conversions plusieurs à la fois : c'est le processeur qui les limite.
        if !report.cancelled {
            await withTaskGroup(of: (SyncPlan.Job, Result<Int64, Error>).self) { group in
                var pending = plan.conversions.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let job = pending.next() else { return }
                    group.addTask(priority: .userInitiated) { (job, await attempt(job, converts: true, root: root)) }
                }
                for _ in 0..<parallelConversions { addNext() }
                for await (job, result) in group {
                    finish(job, converts: true, result)
                    addNext()
                }
            }
            if done < total { report.cancelled = true }
        }
        for old in replaced { deleteExported(old.path, root: root) }

        if !report.cancelled {
            // Un morceau dont l'export a échoué est simplement absent des playlists.
            let paths = Dictionary(memory.exported.map { ($0.trackID, $0.path) }, uniquingKeysWith: { first, _ in first })
            var written: [String] = []
            memory.writtenPlaylists = []
            for playlist in plan.playlists {
                let entries = playlist.tracks.compactMap { track in paths[track.id].map { (track: track, path: $0) } }
                let data = Data(DeviceNaming.m3u(entries: entries).utf8)
                let shanling = Data(DeviceNaming.m3u(entries: entries.map { ($0.track, DeviceNaming.shanlingPath($0.path)) }).utf8)
                var files: [(String, Data)] = [(playlist.fileName, data), (playlist.shanlingFileName, shanling)]
                if plan.writesM3UCopies { files.append(((playlist.fileName as NSString).deletingPathExtension + ".m3u", data)) }
                var playlistFiles: [String] = []
                for (name, data) in files {
                    do {
                        let file = root.appending(path: name)
                        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: file, options: .atomic)
                        playlistFiles.append(name)
                    } catch {
                        report.failures.append(.init(title: name, reason: error.localizedDescription))
                    }
                }
                written += playlistFiles
                memory.writtenPlaylists.append(WrittenPlaylist(playlistID: playlist.playlistID, name: playlist.name,
                                                               files: playlistFiles, trackIDs: entries.map(\.track.id)))
            }
            memory.playlistFiles = written
        }

        try memory.save(to: root)
        return (memory, report)
    }

    private struct ExportFailure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Le nombre de conversions menées en même temps, comme pour la conversion de fichiers : de quoi aller vite
    /// sans prendre tout le processeur à la lecture en cours.
    static let parallelConversions = 4

    /// Écrit un morceau sur l'appareil, en refusant un chemin qui sortirait de l'appareil ; rend la taille écrite.
    private static func attempt(_ job: SyncPlan.Job, converts: Bool, root: URL) async -> Result<Int64, Error> {
        do {
            guard isSafe(job.path) else { throw ExportFailure(localized("Chemin refusé : \(job.path).")) }
            try await write(job, converts: converts, to: root)
            let size = try? FileManager.default.attributesOfItem(atPath: root.appending(path: job.path).path)[.size] as? NSNumber
            return .success(size?.int64Value ?? 0)
        } catch {
            return .failure(error)
        }
    }

    /// Écrit un fichier exporté : copie ou conversion vers un nom temporaire, puis renommage.
    private static func write(_ job: SyncPlan.Job, converts: Bool, to root: URL) async throws {
        let fileManager = FileManager.default
        let destination = root.appending(path: job.path)
        let folder = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).sillon-tmp.\(destination.pathExtension)")
        defer { try? fileManager.removeItem(at: temporary) }

        if converts {
            let cover = await ArtworkReader.thumbnail(of: job.source.file, maxPixelSize: 1000)
            try await ExportConverter.convert(source: job.source.file, to: temporary, format: job.format,
                                              track: job.source.track, cover: cover)
        } else {
            try fileManager.copyItem(at: job.source.file, to: temporary)
        }
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    /// Un chemin exporté par Sillon : relatif, sans `..`.
    private static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// Un fichier de playlist que Sillon a pu écrire : à la racine, ou dans le dossier des playlists Shanling.
    private static func isPlaylistFile(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        let fileName = parts.last.map(String.init) ?? ""
        let folderOK = parts.count == 1 || (parts.count == 2 && parts[0] == DeviceNaming.shanlingFolder)
        return folderOK && !fileName.isEmpty && fileName != ".." && fileName != "."
    }

    /// Supprime un fichier exporté, puis les dossiers que cela laisse vides (jusqu'à `Music`).
    private static func deleteExported(_ path: String, root: URL) {
        guard isSafe(path) else { return }
        let fileManager = FileManager.default
        var file = root.appending(path: path)
        // Seulement un vrai fichier : jamais un dossier ni un lien, même si la mémoire de l'appareil a été trafiquée.
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? fileManager.removeItem(at: file)
        let music = root.appending(path: DeviceNaming.musicFolder).standardizedFileURL.path
        file = file.deletingLastPathComponent()
        while file.standardizedFileURL.path.hasPrefix(music + "/"),
              let contents = try? fileManager.contentsOfDirectory(atPath: file.path), contents.isEmpty {
            try? fileManager.removeItem(at: file)
            file = file.deletingLastPathComponent()
        }
    }

    /// Efface les fichiers temporaires qu'un export interrompu (débranchement…) a pu laisser.
    private static func removeLeftovers(in root: URL) {
        let fileManager = FileManager.default
        // La racine seule (pas ses sous-dossiers, qui ne sont pas à Sillon) et le dossier de musique en entier.
        let scans: [(URL, FileManager.DirectoryEnumerationOptions)] = [(root, .skipsSubdirectoryDescendants),
                     (root.appending(path: DeviceNaming.musicFolder), [])]
        for (folder, options) in scans {
            guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: nil, options: options) else { continue }
            for case let url as URL in enumerator where url.lastPathComponent.contains(".sillon-tmp") {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}
