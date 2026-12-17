import Foundation

/// Ce qui a changé sur l'appareil depuis la dernière synchronisation, à proposer de ramener dans la bibliothèque.
///
/// Les notes et les compteurs d'écoute ne sont pas lisibles : les baladeurs les gardent dans leur
/// propre base, dans un format qu'ils ne publient pas.
public struct DeviceChanges: Sendable {
    public struct PlaylistChange: Sendable, Identifiable, Hashable {
        public var id: String { file }
        /// Le fichier lu, relatif à la racine de l'appareil.
        public var file: String
        /// La playlist de Sillon dont c'est une version modifiée ; `nil` : une playlist faite sur l'appareil.
        public var playlistID: Playlist.ID?
        public var name: String
        /// Les morceaux mis par Sillon qu'elle contient, dans l'ordre.
        public var trackIDs: [Track.ID]
        /// Ses autres entrées (fichiers ajoutés à la main, fichiers disparus) : elles ne sont pas ramenées.
        public var otherEntries: Int
    }

    public var playlists: [PlaylistChange] = []
    /// Les fichiers de musique ajoutés sur l'appareil hors de Sillon, relatifs à la racine.
    public var newFiles: [String] = []

    public var isEmpty: Bool { playlists.isEmpty && newFiles.isEmpty }

    /// Ce qui ne vient pas de Sillon (playlists faites sur l'appareil, musique ajoutée à la main), sous la forme
    /// de `DeviceMemory.ignoredPaths` : une fois ramené ou laissé de côté, cela n'est plus proposé.
    public var foreignPaths: [String] {
        playlists.filter { $0.playlistID == nil }.map { $0.file.lowercased() } + newFiles.map { DeviceNaming.normalized($0) }
    }

    /// Le nouveau contenu d'une playlist de la bibliothèque modifiée sur l'appareil : l'ordre de l'appareil, plus
    /// les morceaux qui n'y ont jamais été (fichier indisponible…), gardés à leur place. Rien ne se perd ainsi.
    /// - `device` : la playlist lue sur l'appareil ; `library` : la playlist actuelle de la bibliothèque ;
    ///   `onDevice` : les morceaux que Sillon a mis sur l'appareil.
    public static func merged(device: [Track.ID], library: [Track.ID], onDevice: Set<Track.ID>) -> [Track.ID] {
        var result = device
        for (index, id) in library.enumerated() where !onDevice.contains(id) {
            result.insert(id, at: min(index, result.count))
        }
        return result
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "ogg", "opus",
                                                "wma", "ape", "wv", "dsf", "dff"]
    /// Les dossiers de la racine que Sillon ne fouille pas : ceux de rekordbox et des systèmes.
    static let skippedFolders: Set<String> = ["pioneer", "contents", "system volume information", "lost.dir",
                                              "$recycle.bin", "android", DeviceNaming.shanlingFolder.lowercased()]

    /// Compare l'appareil dont `root` est la racine avec ce que Sillon y a mis (`memory`).
    public static func scan(root: URL, memory: DeviceMemory) -> DeviceChanges {
        let fileManager = FileManager.default
        let ignored = Set(memory.ignoredPaths)
        let byPath = Dictionary(memory.exported.map { (DeviceNaming.normalized($0.path), $0.trackID) },
                                uniquingKeysWith: { first, _ in first })
        var changes = DeviceChanges()

        func read(_ file: String) -> (trackIDs: [Track.ID], others: Int)? {
            guard let data = fileManager.contents(atPath: root.appending(path: file).path) else { return nil }
            let folder = (file as NSString).deletingLastPathComponent
            var trackIDs: [Track.ID] = []
            var others = 0
            for path in DeviceNaming.m3uPaths(data) {
                if let id = byPath[DeviceNaming.normalized(path, folder: folder)] { trackIDs.append(id) } else { others += 1 }
            }
            return (trackIDs, others)
        }

        // Les playlists de Sillon modifiées : le fichier Shanling d'abord, c'est là que le baladeur exporte.
        for written in memory.writtenPlaylists {
            let files = written.files.filter { $0.hasPrefix(DeviceNaming.shanlingFolder + "/") }
                + written.files.filter { !$0.hasPrefix(DeviceNaming.shanlingFolder + "/") }
            for file in files {
                guard let content = read(file), content.trackIDs != written.trackIDs || content.others > 0 else { continue }
                changes.playlists.append(PlaylistChange(file: file, playlistID: written.playlistID, name: written.name,
                                                        trackIDs: content.trackIDs, otherEntries: content.others))
                break
            }
        }

        // Les playlists faites sur l'appareil, à la racine ou exportées par un Shanling.
        let sillonFiles = Set(memory.playlistFiles.map { $0.lowercased() })
        var names = Set<String>()
        for folder in ["", DeviceNaming.shanlingFolder] {
            let url = folder.isEmpty ? root : root.appending(path: folder)
            let entries = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
            for name in entries.sorted() where !name.hasPrefix(".") && ["m3u", "m3u8"].contains((name as NSString).pathExtension.lowercased()) {
                let file = folder.isEmpty ? name : folder + "/" + name
                let stem = (name as NSString).deletingPathExtension
                guard !sillonFiles.contains(file.lowercased()), !ignored.contains(file.lowercased()),
                      let content = read(file), !content.trackIDs.isEmpty,
                      names.insert(stem.lowercased()).inserted else { continue }
                changes.playlists.append(PlaylistChange(file: file, playlistID: nil, name: stem,
                                                        trackIDs: content.trackIDs, otherEntries: content.others))
            }
        }

        // La musique ajoutée à la main.
        let rootPath = root.standardizedFileURL.path
        let topLevel = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles])) ?? []
        for item in topLevel.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if skippedFolders.contains(item.lastPathComponent.lowercased()) { continue }
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let files: [URL]
            if isDirectory {
                let enumerator = fileManager.enumerator(at: item, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants])
                files = (enumerator?.allObjects as? [URL] ?? []).sorted { $0.path < $1.path }
            } else {
                files = [item]
            }
            for file in files where audioExtensions.contains(file.pathExtension.lowercased()) {
                let path = file.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { continue }
                let relative = String(path.dropFirst(rootPath.count + 1))
                let key = DeviceNaming.normalized(relative)
                guard byPath[key] == nil, !ignored.contains(key), !relative.contains(".sillon-tmp") else { continue }
                changes.newFiles.append(relative)
            }
        }
        return changes
    }
}
