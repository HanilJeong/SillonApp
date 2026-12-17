import Foundation

/// Lit l'export XML de rekordbox (Fichier → Exporter la collection au format xml).
///
/// On lit l'arbre `PLAYLISTS`, puis toute la collection : fichier, titre, artiste, album, genre, durée,
/// note, écoutes, date d'ajout, commentaire. Les cues, BPM et tonalités sont volontairement ignorés.
public enum RekordboxImporter {

    public static func importLibrary(at url: URL) throws -> SourceImport.Result {
        try importLibrary(from: readFile(url), url: url)
    }

    public static func importLibrary(from data: Data, url: URL = URL(fileURLWithPath: "rekordbox.xml")) throws -> SourceImport.Result {
        let reader = Reader()
        try parseXML(data, url: url, delegate: reader)
        guard reader.sawRoot else { throw SourceImport.ImportError.invalid(url, reason: localized("pas de DJ_PLAYLISTS")) }

        var builder = SourceLibraryBuilder()
        var dangling = 0
        // Collection indexée par emplacement, pour les playlists qui référencent par chemin (KeyType="1").
        var rawByPath: [String: RawTrack] = [:]
        for raw in reader.collection.values {
            if let file = raw.fileURL { rawByPath[SourceLibraryBuilder.key(for: file)] = raw }
        }

        func resolve(_ key: String, byLocation: Bool) -> Track.ID? {
            let raw: RawTrack?
            let file: URL?
            if byLocation {
                file = SourceImport.fileURL(fromURLString: key)
                raw = file.flatMap { rawByPath[SourceLibraryBuilder.key(for: $0)] }
            } else {
                raw = reader.collection[key]
                file = raw?.fileURL
            }
            guard let file else { dangling += 1; return nil }
            return add(raw, at: file)
        }

        func add(_ raw: RawTrack?, at file: URL) -> Track.ID {
            builder.track(at: file, title: raw?.name, artist: raw?.artist, album: raw?.album,
                          genre: raw?.genre, duration: raw?.duration, rating: raw?.rating ?? 0,
                          playCount: raw?.playCount ?? 0, dateAdded: raw?.dateAdded, comments: raw?.comments)
        }

        func emit(_ node: Node, parent: Playlist.ID?) {
            if node.isFolder {
                let id = builder.addFolder(node.name, parent: parent)
                for child in node.children { emit(child, parent: id) }
            } else {
                let ids = node.keys.compactMap { resolve($0, byLocation: node.keyType == "1") }
                builder.addList(node.name, parent: parent, trackIDs: ids)
            }
        }

        for top in reader.tops {
            // Le nœud racine (ROOT) est un conteneur, pas une playlist.
            if top.isFolder {
                for child in top.children { emit(child, parent: nil) }
            } else {
                emit(top, parent: nil)
            }
        }
        // Le reste de la collection : les morceaux qui ne sont dans aucune playlist.
        for id in reader.order {
            if let raw = reader.collection[id], let file = raw.fileURL { _ = add(raw, at: file) }
        }
        if dangling > 0 {
            builder.skipped.append(localized("rekordbox : \(dangling) entrée(s) de playlist sans fichier connu dans la collection"))
        }
        return builder.finish()
    }

    // MARK: - Lecture du XML

    private struct RawTrack {
        var name, artist, album, genre: String?
        var duration: TimeInterval?
        var location: String?
        var rating = 0
        var playCount = 0
        var dateAdded: Date?
        var comments: String?
        var fileURL: URL? { location.flatMap(SourceImport.fileURL(fromURLString:)) }
    }

    private final class Node {
        var name: String
        var isFolder: Bool
        var keyType: String
        var keys: [String] = []
        var children: [Node] = []
        init(name: String, isFolder: Bool, keyType: String) {
            self.name = name; self.isFolder = isFolder; self.keyType = keyType
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var sawRoot = false
        var collection: [String: RawTrack] = [:]
        /// Les identifiants dans l'ordre du fichier.
        var order: [String] = []
        var tops: [Node] = []
        private var stack: [String] = []
        private var nodes: [Node] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String]) {
            switch name {
            case "DJ_PLAYLISTS":
                sawRoot = true
            case "TRACK" where stack.last == "COLLECTION":
                guard let id = a["TrackID"] else { break }
                if collection[id] == nil { order.append(id) }
                collection[id] = RawTrack(name: a["Name"], artist: a["Artist"], album: a["Album"], genre: a["Genre"],
                                          duration: a["TotalTime"].flatMap(TimeInterval.init), location: a["Location"],
                                          rating: SourceImport.stars(from255: a["Rating"]),
                                          playCount: a["PlayCount"].flatMap(Int.init) ?? 0,
                                          dateAdded: SourceImport.day(a["DateAdded"]), comments: a["Comments"])
            case "NODE":
                let node = Node(name: a["Name"] ?? "", isFolder: a["Type"] == "0", keyType: a["KeyType"] ?? "0")
                if let parent = nodes.last { parent.children.append(node) } else { tops.append(node) }
                nodes.append(node)
            case "TRACK" where stack.last == "NODE":
                if let key = a["Key"] { nodes.last?.keys.append(key) }
            default:
                break
            }
            stack.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            if name == "NODE" { nodes.removeLast() }
        }
    }
}
