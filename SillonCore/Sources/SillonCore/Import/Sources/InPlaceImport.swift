import Foundation

/// Où Sillon range les emplacements des fichiers qu'un import laisse où ils sont.
///
/// Un emplacement est un dossier qui porte le fichier `emplacement.sillon`. Pour des fichiers dispersés (rekordbox
/// n'impose aucun rangement), on cherche, disque par disque, le dossier le plus profond qui les contient tous.
/// Jamais le dossier de départ de la personne, ni la racine d'un disque : on descend alors d'un niveau, un
/// emplacement par sous-dossier de premier niveau (`~/Downloads`, `~/Music`…).
public struct InPlaceRoots: Sendable {
    /// Le dossier de départ de la personne.
    public var home: URL
    /// La racine du disque qui contient un chemin.
    public var volumeOf: @Sendable (URL) -> URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                volumeOf: @escaping @Sendable (URL) -> URL = InPlaceRoots.volume(of:)) {
        self.home = home
        self.volumeOf = volumeOf
    }

    /// Le disque (son point de montage) qui contient `url`, lu sur le plus proche dossier existant.
    public static func volume(of url: URL) -> URL {
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return ((try? url.resourceValues(forKeys: [.volumeURLKey]).volume) ?? URL(filePath: "/")).resolvingSymlinksInPath()
    }

    /// Un dossier racine et les fichiers qu'il contient.
    public struct Root: Equatable, Sendable {
        public var folder: URL
        public var files: [URL]
    }

    public struct Grouping: Equatable, Sendable {
        public var roots: [Root] = []
        /// Fichiers qu'aucun dossier ne peut recevoir : directement dans le dossier de départ ou à la racine d'un disque.
        public var unplaced: [URL] = []
    }

    /// Regroupe `files` par dossier racine. Fonction pure : elle ne touche à aucun fichier.
    public func group(_ files: [URL]) -> Grouping {
        let homeComponents = home.resolvingSymlinksInPath().pathComponents
        var byVolume: [[String]: [(file: URL, parent: [String])]] = [:]
        for file in files {
            let resolved = file.resolvingSymlinksInPath()
            byVolume[volumeOf(resolved).resolvingSymlinksInPath().pathComponents, default: []]
                .append((file, Array(resolved.pathComponents.dropLast())))
        }

        var grouping = Grouping()
        for (volume, entries) in byVolume {
            var common = entries[0].parent
            for entry in entries.dropFirst() {
                common = Array(zip(common, entry.parent).prefix { $0 == $1 }.map(\.0))
            }
            // Le dossier de départ (ou un dossier qui le contient) et la racine d'un disque sont trop larges.
            let isTooBroad = common.count <= volume.count || homeComponents.starts(with: common)
            if !isTooBroad {
                grouping.roots.append(Root(folder: Self.url(common), files: entries.map(\.file)))
                continue
            }
            var subfolders: [[String]: [URL]] = [:]
            for entry in entries {
                guard entry.parent.count > common.count else {
                    grouping.unplaced.append(entry.file)
                    continue
                }
                subfolders[common + [entry.parent[common.count]], default: []].append(entry.file)
            }
            grouping.roots += subfolders.map { Root(folder: Self.url($0.key), files: $0.value) }
        }
        grouping.roots.sort { $0.folder.path < $1.folder.path }
        grouping.unplaced.sort { $0.path < $1.path }
        return grouping
    }

    private static func url(_ components: [String]) -> URL {
        URL(filePath: components.count > 1 ? "/" + components.dropFirst().joined(separator: "/") : "/", directoryHint: .isDirectory)
    }
}

/// Relier des fichiers laissés où ils sont : retrouve ou crée l'emplacement de chacun.
public enum InPlaceImport {

    public struct Placement: Sendable {
        /// Pour chaque fichier, l'emplacement et le chemin relatif où le catalogue le retrouvera.
        public var linked: [URL: FileReference] = [:]
        /// Les dossiers des emplacements utilisés (pour noter l'empreinte des fichiers).
        public var folders: [MusicLocation.ID: URL] = [:]
        /// Fichiers laissés de côté : aucun dossier ne peut les recevoir (voir `InPlaceRoots.Grouping.unplaced`),
        /// ou le dossier est en lecture seule.
        public var unplaced: [URL] = []
    }

    /// Trouve l'emplacement de chaque fichier : un emplacement déjà connu qui le contient, sinon le dossier racine
    /// de `InPlaceRoots` (déjà un emplacement, ou préparé sans `Musique/`). Les emplacements sont retenus dans le catalogue,
    /// comme pour l'import d'iTunes sur place : l'app les retrouve au lancement et au branchement d'un disque.
    public static func place(_ files: [URL], catalog: Catalog, roots: InPlaceRoots = InPlaceRoots()) throws -> Placement {
        var placement = Placement()
        // Seuls les emplacements dont le dossier porte bien l'identité comptent : le dernier chemin vu peut être périmé.
        let known: [(location: MusicLocation, components: [String])] = try catalog.knownLocations().compactMap { location, folder in
            LocationFolder.identity(of: folder)?.id == location.id ? (location, folder.resolvingSymlinksInPath().pathComponents) : nil
        }
        var remaining: [URL] = []
        for file in files {
            let components = file.resolvingSymlinksInPath().pathComponents
            let inside = known.filter { components.count > $0.components.count && components.starts(with: $0.components) }
                .max { $0.components.count < $1.components.count }
            if let inside {
                placement.linked[file] = FileReference(locationID: inside.location.id,
                                                       path: components.dropFirst(inside.components.count).joined(separator: "/"))
            } else {
                remaining.append(file)
            }
        }

        let grouping = roots.group(remaining)
        placement.unplaced = grouping.unplaced
        for root in grouping.roots {
            let location: MusicLocation
            do {
                location = try LocationFolder.identity(of: root.folder)
                    ?? LocationFolder.prepare(root.folder, name: root.folder.lastPathComponent, createMusicFolder: false)
            } catch {
                placement.unplaced += root.files
                continue
            }
            try catalog.saveLocation(location, folder: root.folder)
            placement.folders[location.id] = root.folder
            let base = root.folder.pathComponents.count
            for file in root.files {
                placement.linked[file] = FileReference(
                    locationID: location.id, path: file.resolvingSymlinksInPath().pathComponents.dropFirst(base).joined(separator: "/"))
            }
        }
        return placement
    }
}
