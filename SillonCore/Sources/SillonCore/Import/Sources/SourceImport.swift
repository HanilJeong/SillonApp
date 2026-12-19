import Foundation

/// Import depuis d'autres logiciels (rekordbox, Traktor, Serato, M3U, dossier…).
///
/// On reprend toute la collection, les playlists (contenu, ordre, dossiers) et ce que le logiciel
/// sait d'un morceau sans que son fichier le dise : note, écoutes, date d'ajout, commentaire.
/// Les cues, la grille, le BPM et la tonalité de rekordbox sont gardés à part (`cueEntries`), jamais appliqués
/// à l'analyse de Sillon. Chaque importeur produit le même résultat, pour que l'interface les traite tous de la même façon.
public enum SourceImport {

    public struct Result: Sendable {
        /// Les morceaux (un seul par fichier) et les playlists dans l'ordre d'affichage.
        public var library: Library
        /// Ce qui n'a pas été repris, en phrases lisibles.
        public var skipped: [String]
        /// Morceaux dont le fichier n'existe pas sur ce Mac. Ils restent dans la
        /// bibliothèque : c'est à la personne de décider.
        public var missingFiles: Int
        /// Les entrées de la collection qui portent des cues, une grille, un BPM ou une tonalité (rekordbox seulement).
        public var cueEntries: [SourceCueEntry] = []
    }

    public enum ImportError: Error, LocalizedError {
        /// Le fichier ou le dossier source n'a pas pu être lu.
        case unreadable(URL, underlying: any Error)
        /// Le contenu n'a pas le format attendu.
        case invalid(URL, reason: String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let url, let error):
                localized("Impossible de lire « \(url.lastPathComponent) » : \(error.localizedDescription)")
            case .invalid(let url, let reason):
                localized("« \(url.lastPathComponent) » n'a pas le format attendu : \(reason)")
            }
        }
    }

    /// Transforme une URL `file://…` (avec ou sans `localhost`, encodée en pourcentage) en URL de fichier.
    static func fileURL(fromURLString string: String) -> URL? {
        // rekordbox écrit « # » et « ? » tels quels dans un nom de fichier : lus comme une adresse, ils couperaient le chemin.
        let string = string.replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "?", with: "%3F")
        let url = URL(string: string)
            ?? string.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(CharacterSet(charactersIn: ":%/")))
                .flatMap { URL(string: $0) }
        guard let url, url.isFileURL, !url.path.isEmpty else { return nil }
        return URL(fileURLWithPath: url.path)
    }

    /// Une note de 0 à 255 (rekordbox, Traktor) en étoiles : 51 par étoile.
    static func stars(from255 value: String?) -> Int {
        guard let value = value.flatMap(Double.init) else { return 0 }
        return min(5, max(0, Int((value / 51).rounded())))
    }

    /// Une date « année, mois, jour » quel que soit le séparateur (« 2023-06-05 », « 2018/8/29 »), à midi.
    static func day(_ text: String?) -> Date? {
        let parts = (text ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count >= 3, parts[0] > 1900, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// Un nœud de l'arborescence à créer : un dossier, une playlist, ou les deux.
struct PlaylistTreeNode {
    var name: String
    /// Les morceaux de la playlist de ce nœud ; `nil` = pas de playlist propre (dossier seul).
    var trackIDs: [Track.ID]?
    var children: [PlaylistTreeNode] = []
}

/// Assemble une `Library` : un seul `Track` par fichier, playlists dans l'ordre d'ajout.
struct SourceLibraryBuilder {
    private(set) var tracks: [Track] = []
    private(set) var playlists: [Playlist] = []
    var skipped: [String] = []
    private var idByKey: [String: Track.ID] = [:]
    private var indexByKey: [String: Int] = [:]

    /// Clé d'un fichier : chemin normalisé (« .. » résolus, accents composés), pour que
    /// deux écritures du même chemin donnent un seul morceau.
    static func key(for url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }

    /// Le morceau de ce fichier, créé à la première rencontre (les infos suivantes sont ignorées).
    @discardableResult
    mutating func track(at url: URL, title: String? = nil, artist: String? = nil, album: String? = nil,
                        genre: String? = nil, duration: TimeInterval? = nil, rating: Int = 0, playCount: Int = 0,
                        lastPlayed: Date? = nil, dateAdded: Date? = nil, comments: String? = nil) -> Track.ID {
        let key = Self.key(for: url)
        if let id = idByKey[key] { return id }
        let fileTitle = url.deletingPathExtension().lastPathComponent
        var track = Track(title: Self.nonEmpty(title) ?? fileTitle)
        track.artist = Self.nonEmpty(artist)
        track.album = Self.nonEmpty(album)
        track.genre = Self.nonEmpty(genre)
        if let duration, duration > 0 { track.duration = duration }
        track.rating = min(5, max(0, rating))
        track.playCount = max(0, playCount)
        track.lastPlayed = lastPlayed
        track.dateAdded = dateAdded
        track.comments = Self.nonEmpty(comments)
        track.sourceLocation = url.standardizedFileURL
        indexByKey[key] = tracks.count
        tracks.append(track)
        idByKey[key] = track.id
        return track.id
    }

    /// Complète avec toute la collection d'une source : un morceau déjà connu reçoit les infos qui lui
    /// manquent, les autres sont ajoutés à la suite.
    mutating func merge(collection: [Track]) {
        for other in collection {
            guard let url = other.sourceLocation else { continue }
            let key = Self.key(for: url)
            if let index = indexByKey[key] {
                if tracks[index].rating == 0 { tracks[index].rating = other.rating }
                if tracks[index].playCount == 0 { tracks[index].playCount = other.playCount }
                tracks[index].lastPlayed = tracks[index].lastPlayed ?? other.lastPlayed
                tracks[index].dateAdded = tracks[index].dateAdded ?? other.dateAdded
                tracks[index].comments = tracks[index].comments ?? other.comments
            } else {
                indexByKey[key] = tracks.count
                tracks.append(other)
                idByKey[key] = other.id
            }
        }
    }

    @discardableResult
    mutating func addFolder(_ name: String, parent: Playlist.ID?) -> Playlist.ID {
        let playlist = Playlist(name: name, parentID: parent, kind: .folder)
        playlists.append(playlist)
        return playlist.id
    }

    mutating func addList(_ name: String, parent: Playlist.ID?, trackIDs: [Track.ID]) {
        playlists.append(Playlist(name: name, parentID: parent, kind: .list(trackIDs: trackIDs)))
    }

    /// Ajoute un nœud et ses descendants. Un nœud qui a des enfants ET sa propre liste devient un
    /// dossier contenant d'abord une playlist du même nom (un dossier ne peut pas avoir de morceaux).
    mutating func add(_ node: PlaylistTreeNode, parent: Playlist.ID?) {
        if node.children.isEmpty {
            addList(node.name, parent: parent, trackIDs: node.trackIDs ?? [])
            return
        }
        let folder = addFolder(node.name, parent: parent)
        if let ids = node.trackIDs { addList(node.name, parent: folder, trackIDs: ids) }
        for child in node.children { add(child, parent: folder) }
    }

    func finish() -> SourceImport.Result {
        let missing = tracks.filter { track in
            guard let url = track.sourceLocation else { return true }
            return !FileManager.default.fileExists(atPath: url.path)
        }.count
        return SourceImport.Result(library: Library(tracks: tracks, playlists: playlists), skipped: skipped, missingFiles: missing)
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

/// Lit un fichier XML avec `XMLParser` en traduisant l'échec en erreur claire.
func parseXML(_ data: Data, url: URL, delegate: some XMLParserDelegate) throws {
    let parser = XMLParser(data: data)
    parser.delegate = delegate
    parser.shouldResolveExternalEntities = false
    if !parser.parse() {
        throw SourceImport.ImportError.invalid(url, reason: parser.parserError?.localizedDescription ?? "XML illisible")
    }
}

func readFile(_ url: URL) throws -> Data {
    do { return try Data(contentsOf: url) } catch { throw SourceImport.ImportError.unreadable(url, underlying: error) }
}
