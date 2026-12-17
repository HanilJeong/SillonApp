import Foundation

/// Un morceau à exporter : sa fiche, son fichier source et l'empreinte de ce fichier.
public struct ExportSource: Sendable {
    public var track: Track
    public var file: URL
    public var fingerprint: SourceFingerprint
    /// Débit du fichier source en kbit/s, s'il est connu.
    public var bitRate: Int?

    public init(track: Track, file: URL, fingerprint: SourceFingerprint, bitRate: Int? = nil) {
        self.track = track
        self.file = file
        self.fingerprint = fingerprint
        self.bitRate = bitRate
    }

    /// Lit l'empreinte et le débit sur le disque.
    public init(track: Track, file: URL) throws {
        self.init(track: track, file: file, fingerprint: try SourceFingerprint(file: file),
                  bitRate: (try? AudioQuality(file: file))?.bitRate)
    }

    /// Le format à utiliser pour ce morceau : un MP3 ou un AAC déjà à un débit égal ou inférieur à celui
    /// demandé dans le même format est copié tel quel, car le réencoder ne ferait que l'abîmer.
    func effectiveFormat(_ wanted: ExportFormat) -> ExportFormat {
        let ext = file.pathExtension.lowercased()
        // Quelques kbit/s de marge : le débit mesuré d'un MP3 à 320 tombe parfois un peu au-dessus.
        switch wanted {
        case .mp3(let kbps) where ext == "mp3": if let bitRate, bitRate <= kbps + 8 { return .original }
        case .aac(let kbps) where ext == "m4a" || ext == "aac": if let bitRate, bitRate <= kbps + 8 { return .original }
        default: break
        }
        return wanted
    }
}

/// Une playlist à écrire sur l'appareil.
public struct ExportPlaylist: Sendable {
    public var id: Playlist.ID
    public var name: String
    /// Les dossiers Sillon qui la contiennent, du plus haut au plus bas.
    public var folders: [String]
    /// Les morceaux dans l'ordre ; un même morceau peut y figurer plusieurs fois.
    public var trackIDs: [Track.ID]

    public init(id: Playlist.ID = UUID(), name: String, folders: [String] = [], trackIDs: [Track.ID]) {
        self.id = id
        self.name = name
        self.folders = folders
        self.trackIDs = trackIDs
    }

    /// La playlist `playlist` du catalogue, avec le chemin de ses dossiers.
    public init(_ playlist: Playlist, in library: Library) {
        var folders: [String] = []
        var parent = playlist.parentID
        while let id = parent, let folder = library.playlists.first(where: { $0.id == id }), folders.count < 32 {
            folders.insert(folder.name, at: 0)
            parent = folder.parentID
        }
        self.init(id: playlist.id, name: playlist.name, folders: folders, trackIDs: playlist.trackIDs)
    }
}

/// Ce qu'une synchronisation va faire, calculé sans toucher au disque.
public struct SyncPlan: Sendable {
    /// Un fichier à écrire sur l'appareil.
    public struct Job: Sendable {
        public var source: ExportSource
        /// Chemin de destination, relatif à la racine de l'appareil.
        public var path: String
        public var format: ExportFormat
        /// L'ancienne version de ce morceau sur l'appareil, si elle porte un autre nom : elle est retirée une fois la nouvelle écrite.
        public var replaces: ExportedTrack?
    }

    /// Une playlist à écrire.
    public struct PlannedPlaylist: Sendable {
        public var playlistID: Playlist.ID
        public var name: String
        /// Nom du fichier `.m3u8`, à la racine de l'appareil.
        public var fileName: String
        /// La copie que les baladeurs Shanling importent (menu Playlist → Importer), dans `_explaylist_data`.
        public var shanlingFileName: String {
            DeviceNaming.shanlingFolder + "/" + (fileName as NSString).deletingPathExtension + ".m3u"
        }
        /// Les morceaux dans l'ordre.
        public var tracks: [Track]
    }

    public var format: ExportFormat
    public var writesM3UCopies: Bool
    /// À copier tels quels.
    public var copies: [Job] = []
    /// À convertir.
    public var conversions: [Job] = []
    /// Exportés autrefois, qui ne sont plus voulus : leurs fichiers seront supprimés.
    public var removals: [ExportedTrack] = []
    public var unchanged: [ExportedTrack] = []
    public var playlists: [PlannedPlaylist] = []
    /// Fichiers de playlists écrits par une synchronisation précédente et qui n'ont plus lieu d'être.
    public var obsoletePlaylistFiles: [String] = []

    /// Le nombre de fichiers à écrire, base de la progression.
    public var jobCount: Int { copies.count + conversions.count }

    /// Calcule le plan.
    ///
    /// - `sources` : tous les morceaux qui doivent se trouver sur l'appareil.
    /// - `foreignPaths` : les fichiers déjà sur l'appareil qui ne viennent pas de Sillon (chemins en minuscules) ;
    ///   un nouveau morceau ne prend jamais leur nom.
    /// - `fileExists` : dit si un chemin déjà exporté est toujours sur l'appareil ; un fichier disparu est refait.
    ///
    /// Seuls des fichiers de `memory.exported` peuvent être supprimés. Un morceau dont le fichier
    /// source ou le format demandé a changé est refait.
    public init(memory: DeviceMemory, sources: [ExportSource], playlists: [ExportPlaylist],
                foreignPaths: Set<String> = [], foreignPlaylists: Set<String> = [], fileExists: (String) -> Bool = { _ in true }) {
        format = memory.format
        writesM3UCopies = memory.writesM3UCopies

        var seen = Set<Track.ID>()
        let wanted = sources.filter { seen.insert($0.track.id).inserted }
        let existing = Dictionary(memory.exported.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        removals = memory.exported.filter { !seen.contains($0.trackID) }

        // Les noms déjà portés par un morceau qui reste sont réservés, y compris ceux des morceaux à refaire :
        // un nouveau morceau ne doit jamais prendre le nom d'un fichier qui sera supprimé plus tard.
        var taken = Set(wanted.compactMap { existing[$0.track.id]?.path.lowercased() }).union(foreignPaths)

        for source in wanted {
            let id = source.track.id
            let old = existing[id]
            let format = source.effectiveFormat(self.format)
            if let old, old.source == source.fingerprint, old.format == format, fileExists(old.path) {
                unchanged.append(old)
                continue
            }
            let fileExtension = format.fileExtension(source: source.file.pathExtension)
            let path: String
            if let old, (old.path as NSString).pathExtension.lowercased() == fileExtension {
                path = old.path
            } else {
                path = DeviceNaming.path(for: source.track, fileExtension: fileExtension, taken: &taken)
            }
            let replaces = old.flatMap { $0.path == path ? nil : $0 }
            let job = Job(source: source, path: path, format: format, replaces: replaces)
            if format == .original { copies.append(job) } else { conversions.append(job) }
        }

        let byID = Dictionary(wanted.map { ($0.track.id, $0.track) }, uniquingKeysWith: { first, _ in first })
        // Le nom d'une playlist étrangère à Sillon est réservé sous toutes ses formes (.m3u8, .m3u, copie Shanling).
        var names = Set(foreignPlaylists.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.precomposedStringWithCanonicalMapping + ".m3u8" })
        var plannedNames: [String] = []
        for playlist in playlists {
            let fileName = DeviceNaming.unique(folder: "", stem: DeviceNaming.playlistName(playlist),
                                               fileExtension: "m3u8", taken: &names)
            let planned = PlannedPlaylist(playlistID: playlist.id, name: playlist.name, fileName: fileName,
                                          tracks: playlist.trackIDs.compactMap { byID[$0] })
            self.playlists.append(planned)
            plannedNames += [fileName, planned.shanlingFileName]
            if memory.writesM3UCopies { plannedNames.append((fileName as NSString).deletingPathExtension + ".m3u") }
        }
        let planned = Set(plannedNames.map { $0.lowercased() })
        obsoletePlaylistFiles = memory.playlistFiles.filter { !planned.contains($0.lowercased()) }
    }
}
