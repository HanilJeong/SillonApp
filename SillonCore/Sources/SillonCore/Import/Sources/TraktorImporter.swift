import Foundation

/// Lit la collection de Traktor (`collection.nml`).
///
/// On reprend les playlists et leurs dossiers, puis toute la collection (note, écoutes, date d'ajout,
/// commentaire), pas l'historique ni les playlists internes de Traktor (boucles, enregistrements, préparation).
public enum TraktorImporter {

    /// Nom du volume de démarrage de ce Mac (« Macintosh HD » par défaut), que Traktor écrit
    /// dans les chemins de ses fichiers. Les autres volumes sont montés sous `/Volumes`.
    public static var defaultStartupVolume: String {
        (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
    }

    /// Playlists et dossiers propres à Traktor, à la racine de l'arbre.
    private static let specialNames: Set<String> = ["_LOOPS", "_RECORDINGS", "Preparation", "HISTORY", "$HISTORY"]

    public static func importLibrary(at url: URL, startupVolume: String = defaultStartupVolume) throws -> SourceImport.Result {
        try importLibrary(from: readFile(url), url: url, startupVolume: startupVolume)
    }

    public static func importLibrary(from data: Data, url: URL = URL(fileURLWithPath: "collection.nml"),
                                     startupVolume: String = defaultStartupVolume) throws -> SourceImport.Result {
        let reader = Reader()
        try parseXML(data, url: url, delegate: reader)
        guard reader.sawRoot else { throw SourceImport.ImportError.invalid(url, reason: localized("pas de NML")) }

        var builder = SourceLibraryBuilder()

        @discardableResult
        func resolve(_ key: String) -> Track.ID? {
            // Clé = volume + dossiers + fichier, séparés par « /: ».
            let parts = key.components(separatedBy: "/:")
            guard parts.count >= 2 else { return nil }
            let volume = parts[0]
            let path = parts.dropFirst().filter { !$0.isEmpty }.joined(separator: "/")
            let file = volume == startupVolume
                ? URL(fileURLWithPath: "/" + path)
                : URL(fileURLWithPath: "/Volumes/\(volume)/" + path)
            let raw = reader.collection[key]
            return builder.track(at: file, title: raw?.title, artist: raw?.artist, album: raw?.album, genre: raw?.genre,
                                 duration: raw?.duration, rating: raw?.rating ?? 0, playCount: raw?.playCount ?? 0,
                                 lastPlayed: raw?.lastPlayed, dateAdded: raw?.dateAdded, comments: raw?.comments)
        }

        func emit(_ node: Node, parent: Playlist.ID?) {
            if node.isFolder {
                let id = builder.addFolder(node.name, parent: parent)
                for child in node.children { emit(child, parent: id) }
            } else if node.isSmart {
                builder.skipped.append(localized("Traktor : playlist intelligente « \(node.name) » non reprise"))
            } else {
                builder.addList(node.name, parent: parent, trackIDs: node.keys.compactMap(resolve))
            }
        }

        for top in reader.tops {
            // « $ROOT » est le conteneur de tout l'arbre, pas un dossier de l'utilisateur.
            let children = top.isFolder ? top.children : [top]
            for child in children {
                if specialNames.contains(child.name) {
                    builder.skipped.append(localized("Traktor : « \(child.name) » est interne à Traktor, non repris"))
                } else {
                    emit(child, parent: nil)
                }
            }
        }
        // Le reste de la collection : les morceaux qui ne sont dans aucune playlist.
        for key in reader.order { resolve(key) }
        return builder.finish()
    }

    // MARK: - Lecture du XML

    private struct RawEntry {
        var title, artist, album, genre, comments: String?
        var duration: TimeInterval?
        var rating = 0
        var playCount = 0
        var lastPlayed, dateAdded: Date?
    }

    private final class Node {
        var name: String
        var isFolder: Bool
        var isSmart = false
        var keys: [String] = []
        var children: [Node] = []
        init(name: String, isFolder: Bool) { self.name = name; self.isFolder = isFolder }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var sawRoot = false
        /// Entrées de la collection, indexées par la clé que les playlists utilisent (volume + dossier + fichier).
        var collection: [String: RawEntry] = [:]
        /// Les clés dans l'ordre du fichier.
        var order: [String] = []
        var tops: [Node] = []
        private var stack: [String] = []
        private var nodes: [Node] = []
        private var entry: RawEntry?
        private var entryKey = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String]) {
            switch name {
            case "NML":
                sawRoot = true
            case "ENTRY" where stack.last == "COLLECTION":
                entry = RawEntry(title: a["TITLE"], artist: a["ARTIST"])
                entryKey = ""
            case "LOCATION" where entry != nil:
                entryKey = (a["VOLUME"] ?? "") + (a["DIR"] ?? "") + (a["FILE"] ?? "")
            case "ALBUM" where entry != nil:
                entry?.album = a["TITLE"]
            case "INFO" where entry != nil:
                entry?.duration = a["PLAYTIME"].flatMap(TimeInterval.init)
                entry?.genre = a["GENRE"]
                entry?.comments = a["COMMENT"]
                entry?.rating = SourceImport.stars(from255: a["RANKING"])
                entry?.playCount = a["PLAYCOUNT"].flatMap(Int.init) ?? 0
                entry?.lastPlayed = SourceImport.day(a["LAST_PLAYED"])
                entry?.dateAdded = SourceImport.day(a["IMPORT_DATE"])
            case "NODE" where stack.contains("PLAYLISTS"):
                let node = Node(name: a["NAME"] ?? "", isFolder: a["TYPE"] == "FOLDER")
                node.isSmart = a["TYPE"] == "SMARTLIST"
                if let parent = nodes.last { parent.children.append(node) } else { tops.append(node) }
                nodes.append(node)
            case "PRIMARYKEY" where stack.contains("PLAYLISTS"):
                if let key = a["KEY"] { nodes.last?.keys.append(key) }
            default:
                break
            }
            stack.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            if name == "ENTRY", stack.last == "COLLECTION", let e = entry {
                if !entryKey.isEmpty {
                    if collection[entryKey] == nil { order.append(entryKey) }
                    collection[entryKey] = e
                }
                entry = nil
            } else if name == "NODE", stack.contains("PLAYLISTS") {
                nodes.removeLast()
            }
        }
    }
}
