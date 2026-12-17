import Foundation

/// Cherche sur le Mac et les disques branchés les bibliothèques d'autres logiciels, aux endroits où
/// ils les rangent d'habitude : venir d'ailleurs ne demande alors aucun fichier à retrouver soi-même.
public enum SourceDetector {

    public enum Software: String, CaseIterable, Sendable {
        case traktor, serato, engine, swinsian
        /// Installés, mais leur bibliothèque ne se lit pas telle quelle : il faut d'abord l'exporter.
        case rekordbox, music
    }

    public struct Found: Hashable, Sendable {
        public var software: Software
        /// Le fichier ou le dossier à donner à l'importeur (pour rekordbox et Musique : leur dossier, à titre d'indice).
        public var url: URL
    }

    /// - Parameters:
    ///   - home: le dossier de départ de la personne.
    ///   - volumes: les racines des autres disques branchés.
    public static func find(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            volumes: [URL] = externalVolumes()) -> [Found] {
        let files = FileManager.default
        func existing(_ software: Software, _ url: URL) -> [Found] {
            files.fileExists(atPath: url.path) ? [Found(software: software, url: url)] : []
        }
        var found: [Found] = []
        if let collection = latestTraktorCollection(in: home.appending(path: "Documents/Native Instruments")) {
            found.append(Found(software: .traktor, url: collection))
        }
        // Serato et Engine DJ rangent une bibliothèque par disque, à sa racine (dans Musique pour celui du Mac).
        for root in [home.appending(path: "Music")] + volumes {
            if files.fileExists(atPath: root.appending(path: "_Serato_/Subcrates").path) {
                found.append(Found(software: .serato, url: root.appending(path: "_Serato_")))
            }
            found += existing(.engine, root.appending(path: "Engine Library/Database2/m.db")).map {
                Found(software: .engine, url: $0.url.deletingLastPathComponent().deletingLastPathComponent())
            }
        }
        found += existing(.swinsian, home.appending(path: "Library/Application Support/Swinsian/Library.sqlite"))
        found += existing(.rekordbox, home.appending(path: "Library/Pioneer/rekordbox"))
        found += existing(.music, home.appending(path: "Music/Music/Music Library.musiclibrary"))
        if !found.contains(where: { $0.software == .music }) {
            found += existing(.music, home.appending(path: "Music/iTunes"))
        }
        return found
    }

    /// `collection.nml` du Traktor le plus récent : chaque version garde son dossier (« Traktor 3.9.0 »).
    static func latestTraktorCollection(in folder: URL) -> URL? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return folders
            .filter { $0.lastPathComponent.hasPrefix("Traktor") }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .map { $0.appending(path: "collection.nml") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Les racines des disques branchés, sans celui du système.
    public static func externalVolumes() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path != "/" }
    }
}

extension SourceImport.Result {
    /// Le nombre de playlists, dossiers non comptés.
    public var playlistCount: Int { library.playlists.filter { $0.kind != .folder }.count }

    /// La place qu'occupent les fichiers présents sur ce Mac.
    public func fileBytes() -> Int64 {
        library.tracks.reduce(0) { total, track in
            total + Int64((try? track.sourceLocation?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}
