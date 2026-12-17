import Foundation

/// Le format dans lequel les morceaux sont exportés vers un appareil.
public enum ExportFormat: Codable, Hashable, Sendable {
    /// Les fichiers sont copiés tels quels.
    case original
    /// MP3 à débit constant, en kbit/s (128, 192, 256 ou 320).
    case mp3(kbps: Int)
    /// AAC (fichier `.m4a`), en kbit/s (128 ou 256).
    case aac(kbps: Int)

    public static let mp3Bitrates = [128, 192, 256, 320]
    public static let aacBitrates = [128, 256]

    /// L'extension du fichier exporté ; `source` est celle du fichier d'origine.
    func fileExtension(source: String) -> String {
        switch self {
        case .original: source.lowercased()
        case .mp3: "mp3"
        case .aac: "m4a"
        }
    }
}

/// Ce qui identifie une version d'un fichier source : s'il change, le morceau est réexporté.
public struct SourceFingerprint: Codable, Hashable, Sendable {
    public var size: Int64
    /// Date de modification, en millisecondes depuis 1970 (un entier se relit sans perte dans le JSON).
    public var modified: Int64

    public init(size: Int64, modified: Int64) {
        self.size = size
        self.modified = modified
    }

    public init(file: URL) throws {
        // Pas `resourceValues` : une URL garde en cache la taille et la date qu'elle a déjà lues.
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        modified = Int64(((attributes[.modificationDate] as? Date ?? .distantPast).timeIntervalSince1970 * 1000).rounded())
    }
}

/// Un morceau que Sillon a exporté sur l'appareil.
public struct ExportedTrack: Codable, Hashable, Sendable {
    public var trackID: Track.ID
    /// Chemin du fichier, relatif à la racine de l'appareil, avec des `/`.
    public var path: String
    /// La version du fichier source qui a été exportée.
    public var source: SourceFingerprint
    /// Le format réellement utilisé pour ce fichier.
    public var format: ExportFormat

    public init(trackID: Track.ID, path: String, source: SourceFingerprint, format: ExportFormat) {
        self.trackID = trackID
        self.path = path
        self.source = source
        self.format = format
    }
}

/// Une playlist que Sillon a écrite sur l'appareil, telle qu'il l'a écrite : de quoi voir si elle y a été modifiée.
public struct WrittenPlaylist: Codable, Hashable, Sendable {
    public var playlistID: Playlist.ID
    public var name: String
    /// Les fichiers de cette playlist, relatifs à la racine de l'appareil.
    public var files: [String]
    /// Les morceaux dans l'ordre, ceux dont l'export a échoué en moins.
    public var trackIDs: [Track.ID]

    public init(playlistID: Playlist.ID, name: String, files: [String], trackIDs: [Track.ID]) {
        self.playlistID = playlistID
        self.name = name
        self.files = files
        self.trackIDs = trackIDs
    }
}

/// Les réglages d'un appareil et la liste de ce que Sillon y a exporté.
///
/// Elle est rangée sur l'appareil lui-même (`.sillon/appareil.json`) : rebranché, même sur un
/// autre Mac, il est reconnu et seules les différences sont resynchronisées.
public struct DeviceMemory: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var format: ExportFormat
    public var syncedPlaylistIDs: [Playlist.ID]
    /// Écrire aussi une copie `.m3u` de chaque playlist, pour les vieux appareils.
    public var writesM3UCopies: Bool
    public var exported: [ExportedTrack]
    /// Les fichiers de playlists écrits par Sillon : ce sont les seuls qu'il retirera.
    public var playlistFiles: [String]
    /// Mettre toute la bibliothèque sur l'appareil, pas seulement les morceaux des playlists choisies.
    public var syncsWholeLibrary: Bool
    /// Le contenu des playlists écrites la dernière fois.
    public var writtenPlaylists: [WrittenPlaylist]
    /// Des fichiers trouvés sur l'appareil (musique, playlists) que l'on a choisi de ne pas ramener :
    /// ils ne sont plus proposés. Chemins relatifs, en minuscules.
    public var ignoredPaths: [String]
    /// La bibliothèque est toujours l'originale : ce qui change sur l'appareil n'est ni cherché ni proposé,
    /// et chaque synchronisation remet l'appareil comme la bibliothèque.
    public var libraryIsMaster: Bool

    public init(id: UUID = UUID(), name: String, format: ExportFormat = .original,
                syncedPlaylistIDs: [Playlist.ID] = [], writesM3UCopies: Bool = false,
                exported: [ExportedTrack] = [], playlistFiles: [String] = [], syncsWholeLibrary: Bool = false,
                writtenPlaylists: [WrittenPlaylist] = [], ignoredPaths: [String] = [], libraryIsMaster: Bool = false) {
        self.id = id
        self.name = name
        self.format = format
        self.syncedPlaylistIDs = syncedPlaylistIDs
        self.writesM3UCopies = writesM3UCopies
        self.exported = exported
        self.playlistFiles = playlistFiles
        self.syncsWholeLibrary = syncsWholeLibrary
        self.writtenPlaylists = writtenPlaylists
        self.ignoredPaths = ignoredPaths
        self.libraryIsMaster = libraryIsMaster
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, format, syncedPlaylistIDs, writesM3UCopies, exported, playlistFiles, syncsWholeLibrary,
             writtenPlaylists, ignoredPaths, libraryIsMaster
    }

    /// Relit aussi la mémoire écrite par une version plus ancienne de Sillon, sans les réglages venus depuis.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        format = try values.decode(ExportFormat.self, forKey: .format)
        syncedPlaylistIDs = try values.decode([Playlist.ID].self, forKey: .syncedPlaylistIDs)
        writesM3UCopies = try values.decode(Bool.self, forKey: .writesM3UCopies)
        exported = try values.decode([ExportedTrack].self, forKey: .exported)
        playlistFiles = try values.decode([String].self, forKey: .playlistFiles)
        syncsWholeLibrary = try values.decodeIfPresent(Bool.self, forKey: .syncsWholeLibrary) ?? false
        writtenPlaylists = try values.decodeIfPresent([WrittenPlaylist].self, forKey: .writtenPlaylists) ?? []
        ignoredPaths = try values.decodeIfPresent([String].self, forKey: .ignoredPaths) ?? []
        libraryIsMaster = try values.decodeIfPresent(Bool.self, forKey: .libraryIsMaster) ?? false
    }

    /// Emplacement du fichier de mémoire, relatif à la racine de l'appareil.
    public static let relativePath = ".sillon/appareil.json"

    /// La mémoire rangée sur l'appareil dont `root` est la racine ; `nil` s'il n'a jamais servi à Sillon.
    public static func load(from root: URL) throws -> DeviceMemory? {
        let file = root.appending(path: relativePath)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(DeviceMemory.self, from: Data(contentsOf: file))
    }

    /// Écrit la mémoire sur l'appareil. L'écriture passe par un fichier temporaire, puis un renommage.
    public func save(to root: URL) throws {
        let file = root.appending(path: Self.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}
