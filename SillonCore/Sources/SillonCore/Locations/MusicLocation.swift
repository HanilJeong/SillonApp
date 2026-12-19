import Foundation

/// Un emplacement où vit de la musique : le dossier `Sillon` d'un disque externe ou du Mac.
///
/// Son identifiant est écrit dans un petit fichier du dossier. C'est lui qui
/// permet de reconnaître un disque qu'on rebranche, même s'il a changé de nom.
public struct MusicLocation: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// Où se trouve le fichier d'un morceau : quel emplacement, et quel chemin à l'intérieur.
public struct FileReference: Hashable, Sendable {
    public var locationID: MusicLocation.ID
    /// Chemin relatif au dossier `Sillon`, par exemple `Musique/Artiste/Album/01 Titre.mp3`.
    public var path: String

    public init(locationID: MusicLocation.ID, path: String) {
        self.locationID = locationID
        self.path = path
    }
}

/// L'organisation du dossier `Sillon` sur un disque.
public enum LocationFolder {
    public static let folderName = "Sillon"
    public static let music = "Musique"
    public static let archive = "Archive"
    public static let backups = "Sauvegardes"
    /// Le catalogue déposé pour les autres Mac (voir `CatalogRelay`).
    public static let catalogue = "Catalogue"
    static let identityFile = "emplacement.sillon"

    /// Où créer le dossier `Sillon` pour une copie de bibliothèque : à côté d'elle,
    /// ou dedans si c'est un disque entier qui a été désigné.
    public static func folder(forLibraryCopy copy: URL) -> URL {
        let volume = try? copy.resourceValues(forKeys: [.volumeURLKey]).volume
        let isWholeDisk = volume?.standardizedFileURL.path == copy.standardizedFileURL.path
        return (isWholeDisk ? copy : copy.deletingLastPathComponent()).appending(path: folderName)
    }

    /// Prépare le dossier `folder` (sous-dossiers et fichier d'identité).
    /// S'il est déjà un emplacement Sillon, on le retrouve tel quel.
    ///
    /// `createMusicFolder` à `false` : pas de `Musique/` (un dossier de musique laissé où il est n'en a pas besoin).
    public static func prepare(_ folder: URL, name: String, createMusicFolder: Bool = true) throws -> MusicLocation {
        let fileManager = FileManager.default
        for subfolder in (createMusicFolder ? [music] : []) + [archive, backups] {
            try fileManager.createDirectory(at: folder.appending(path: subfolder), withIntermediateDirectories: true)
        }
        if let existing = identity(of: folder) { return existing }
        let location = MusicLocation(name: name)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(location).write(to: folder.appending(path: identityFile), options: .atomic)
        return location
    }

    /// L'emplacement décrit par le dossier `folder`, s'il en est un.
    public static func identity(of folder: URL) -> MusicLocation? {
        guard let data = try? Data(contentsOf: folder.appending(path: identityFile)) else { return nil }
        return try? JSONDecoder().decode(MusicLocation.self, from: data)
    }

    /// Les emplacements joignables en ce moment, avec leur dossier.
    ///
    /// On regarde le dossier `Sillon` à la racine de chaque disque monté, puis
    /// les dossiers où l'on a déjà vu un emplacement.
    ///
    /// Une même bibliothèque peut se trouver à deux endroits (l'original et une copie, sur un NAS par exemple) :
    /// `preferred`, l'original choisi par l'utilisateur, passe alors devant.
    public static func available(volumes: [URL], knownFolders: [URL], preferred: URL? = nil) -> [MusicLocation.ID: URL] {
        var found: [MusicLocation.ID: URL] = [:]
        for folder in (preferred.map { [$0] } ?? []) + volumes.map({ $0.appending(path: folderName) }) + knownFolders {
            if let location = identity(of: folder), found[location.id] == nil {
                found[location.id] = folder
            }
        }
        return found
    }
}
