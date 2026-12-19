import Foundation

/// Un morceau du catalogue Sillon.
///
/// Son identifiant `id` appartient à Sillon et ne change jamais, même si le
/// fichier est remplacé ou déplacé : c'est lui que les playlists référencent.
public struct Track: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public var title: String
    public var artist: String?
    public var albumArtist: String?
    public var album: String?
    public var composer: String?
    public var genre: String?
    public var grouping: String?
    public var comments: String?
    public var year: Int?
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var isCompilation = false
    /// La maison de disques, son numéro de catalogue pour ce disque, et le pays de la sortie.
    public var label: String?
    public var catalogNumber: String?
    public var country: String?
    /// Le remixeur, les artistes invités (« feat. ») et la version du mix (« Extended Mix »), à part du titre.
    public var remixer: String?
    public var featuring: String?
    public var mixName: String?
    /// Les paroles, en texte libre.
    public var lyrics: String?
    /// Les champs créés par l'utilisateur : nom du champ → valeur.
    public var customFields: [String: String] = [:]
    /// Où en est la recherche de la fiche du disque ; `nil` pour un morceau qui n'est pas concerné
    /// (ajouté avant que Sillon ne cherche les fiches).
    public var releaseState: ReleaseState?
    /// Durée en secondes.
    public var duration: TimeInterval?
    /// Le début et la fin choisis pour la lecture, en secondes du fichier (`nil` : début ou fin du fichier).
    /// Propres à Sillon : jamais écrits dans le fichier. Seul le lecteur les suit (voir `PlayRange`).
    public var startTime: TimeInterval?
    public var stopTime: TimeInterval?
    /// Note de 0 à 5 étoiles (0 = pas de note).
    public var rating = 0
    public var isLoved = false
    public var playCount = 0
    public var skipCount = 0
    public var lastPlayed: Date?
    public var dateAdded: Date?
    /// Emplacement du fichier tel que le logiciel d'origine le connaissait.
    public var sourceLocation: URL?
    /// Identifiants du morceau dans d'autres logiciels, par exemple `["itunes": "3F2A…"]`.
    public var externalIDs: [String: String] = [:]

    public init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }
}

extension Track {
    /// Les genres d'un texte de genre : « Electro, Acid House » en donne deux.
    public static func genres(in text: String?) -> [String] {
        (text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Le texte de genre de plusieurs genres, sans doublon. Une virgule dans un nom le couperait en deux : elle est retirée.
    public static func genreText(_ genres: [String]) -> String? {
        var seen: Set<String> = []
        let names = genres.map { $0.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
}

/// Où en est la recherche de la fiche du disque d'un morceau.
public enum ReleaseState: Int, Codable, Sendable {
    /// Ajouté à la bibliothèque, fiche pas encore cherchée : il figure dans « Fiches à chercher ».
    case toLookUp = 1
    /// Une fiche a été appliquée.
    case done = 2
    /// Mis de côté à la main : ce disque n'a pas de fiche.
    case setAside = 3
}

/// Une playlist ou un dossier de playlists.
public struct Playlist: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Un dossier : ses enfants sont les playlists dont `parentID` vaut son `id`.
        case folder
        /// Une liste ordonnée de morceaux ; un même morceau peut y figurer plusieurs fois.
        case list(trackIDs: [Track.ID])
    }

    public let id: UUID
    public var name: String
    /// Dossier qui contient cette playlist (`nil` = à la racine).
    public var parentID: Playlist.ID?
    public var kind: Kind
    public var externalIDs: [String: String] = [:]

    public init(id: UUID = UUID(), name: String, parentID: Playlist.ID? = nil, kind: Kind) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.kind = kind
    }

    /// Les morceaux dans l'ordre (vide pour un dossier).
    public var trackIDs: [Track.ID] {
        if case .list(let ids) = kind { ids } else { [] }
    }
}

/// Le catalogue : morceaux et playlists. Les playlists sont dans l'ordre d'affichage.
public struct Library: Sendable {
    public var tracks: [Track]
    public var playlists: [Playlist]

    public init(tracks: [Track] = [], playlists: [Playlist] = []) {
        self.tracks = tracks
        self.playlists = playlists
    }
}
