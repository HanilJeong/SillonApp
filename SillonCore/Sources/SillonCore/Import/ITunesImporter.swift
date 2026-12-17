import Foundation

/// Lit l'export XML d'iTunes / Musique (Fichier → Bibliothèque → Exporter la bibliothèque…).
public enum ITunesImporter {

    public struct Result: Sendable {
        public var library: Library
        /// Le dossier « iTunes Media » de la bibliothèque d'origine.
        public var musicFolder: URL?
        /// Playlists non reprises : celles créées par iTunes et les playlists intelligentes.
        public var skippedPlaylists: [String]
        /// Entrées de playlists qui pointaient vers un morceau absent du XML.
        public var danglingEntries: Int
    }

    public enum ImportError: Error, LocalizedError {
        case unreadable(underlying: Error)

        public var errorDescription: String? { localized("Ce fichier n'est pas un export de bibliothèque iTunes lisible.") }
    }

    public static func importLibrary(at url: URL) throws -> Result {
        try importLibrary(from: Data(contentsOf: url))
    }

    public static func importLibrary(from data: Data) throws -> Result {
        let raw: RawLibrary
        do {
            raw = try PropertyListDecoder().decode(RawLibrary.self, from: data)
        } catch {
            throw ImportError.unreadable(underlying: error)
        }

        // Morceaux, dans l'ordre de leur numéro iTunes pour un résultat stable.
        var tracks: [Track] = []
        var trackIDByITunesID: [Int: Track.ID] = [:]
        for rawTrack in raw.tracks.values.sorted(by: { $0.trackID < $1.trackID }) {
            let track = rawTrack.makeTrack()
            tracks.append(track)
            trackIDByITunesID[rawTrack.trackID] = track.id
        }

        // Playlists : on écarte celles d'iTunes (Bibliothèque, Musique, Années 90…)
        // et les intelligentes, dont les règles ne sont pas lisibles.
        var playlists: [Playlist] = []
        var skipped: [String] = []
        var dangling = 0
        var playlistIDByPersistentID: [String: Playlist.ID] = [:]
        for rawPlaylist in raw.playlists {
            if rawPlaylist.isSystemOrSmart {
                skipped.append(rawPlaylist.name)
                continue
            }
            let kind: Playlist.Kind
            if rawPlaylist.folder == true {
                kind = .folder
            } else {
                var ids: [Track.ID] = []
                for item in rawPlaylist.items ?? [] {
                    if let id = trackIDByITunesID[item.trackID] {
                        ids.append(id)
                    } else {
                        dangling += 1
                    }
                }
                kind = .list(trackIDs: ids)
            }
            var playlist = Playlist(name: rawPlaylist.name, kind: kind)
            playlist.externalIDs["itunes"] = rawPlaylist.persistentID
            playlistIDByPersistentID[rawPlaylist.persistentID] = playlist.id
            playlists.append(playlist)
        }
        // Les parents se résolvent après coup : un dossier peut apparaître après ses enfants.
        for (index, rawPlaylist) in raw.playlists.filter({ !$0.isSystemOrSmart }).enumerated() {
            if let parent = rawPlaylist.parentPersistentID {
                playlists[index].parentID = playlistIDByPersistentID[parent]
            }
        }

        return Result(
            library: Library(tracks: tracks, playlists: playlists),
            musicFolder: raw.musicFolder.flatMap(URL.init(string:)),
            skippedPlaylists: skipped,
            danglingEntries: dangling
        )
    }
}

// MARK: - Structure du XML iTunes

private struct RawLibrary: Decodable {
    var musicFolder: String?
    var tracks: [String: RawTrack]
    var playlists: [RawPlaylist]

    enum CodingKeys: String, CodingKey {
        case musicFolder = "Music Folder"
        case tracks = "Tracks"
        case playlists = "Playlists"
    }
}

private struct RawTrack: Decodable {
    var trackID: Int
    var persistentID: String?
    var name: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var composer: String?
    var genre: String?
    var grouping: String?
    var comments: String?
    var year: Int?
    var trackNumber: Int?
    var trackCount: Int?
    var discNumber: Int?
    var discCount: Int?
    var compilation: Bool?
    var totalTime: Int?
    var rating: Int?
    var ratingComputed: Bool?
    var loved: Bool?
    var favorited: Bool?
    var playCount: Int?
    var skipCount: Int?
    var playDateUTC: Date?
    var dateAdded: Date?
    var location: String?

    enum CodingKeys: String, CodingKey {
        case trackID = "Track ID"
        case persistentID = "Persistent ID"
        case name = "Name"
        case artist = "Artist"
        case albumArtist = "Album Artist"
        case album = "Album"
        case composer = "Composer"
        case genre = "Genre"
        case grouping = "Grouping"
        case comments = "Comments"
        case year = "Year"
        case trackNumber = "Track Number"
        case trackCount = "Track Count"
        case discNumber = "Disc Number"
        case discCount = "Disc Count"
        case compilation = "Compilation"
        case totalTime = "Total Time"
        case rating = "Rating"
        case ratingComputed = "Rating Computed"
        case loved = "Loved"
        case favorited = "Favorited"
        case playCount = "Play Count"
        case skipCount = "Skip Count"
        case playDateUTC = "Play Date UTC"
        case dateAdded = "Date Added"
        case location = "Location"
    }

    func makeTrack() -> Track {
        var track = Track(title: name ?? "")
        track.artist = artist
        track.albumArtist = albumArtist
        track.album = album
        track.composer = composer
        track.genre = genre
        track.grouping = grouping
        track.comments = comments
        track.year = year
        track.trackNumber = trackNumber
        track.trackCount = trackCount
        track.discNumber = discNumber
        track.discCount = discCount
        track.isCompilation = compilation ?? false
        track.duration = totalTime.map { TimeInterval($0) / 1000 }
        // iTunes note sur 100 (20 par étoile). Une note « calculée » est déduite
        // de celle de l'album : ce n'est pas une note donnée au morceau.
        if let rating, ratingComputed != true {
            track.rating = min(5, max(0, (rating + 10) / 20))
        }
        track.isLoved = loved == true || favorited == true
        track.playCount = playCount ?? 0
        track.skipCount = skipCount ?? 0
        track.lastPlayed = playDateUTC
        track.dateAdded = dateAdded
        track.sourceLocation = location.flatMap(URL.init(string:))
        if let persistentID {
            track.externalIDs["itunes"] = persistentID
        }
        return track
    }
}

private struct RawPlaylist: Decodable {
    var name: String
    var persistentID: String
    var parentPersistentID: String?
    var master: Bool?
    var distinguishedKind: Int?
    var smartInfo: Data?
    var folder: Bool?
    var items: [RawPlaylistItem]?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case persistentID = "Playlist Persistent ID"
        case parentPersistentID = "Parent Persistent ID"
        case master = "Master"
        case distinguishedKind = "Distinguished Kind"
        case smartInfo = "Smart Info"
        case folder = "Folder"
        case items = "Playlist Items"
    }

    var isSystemOrSmart: Bool {
        master == true || distinguishedKind != nil || smartInfo != nil
    }
}

private struct RawPlaylistItem: Decodable {
    var trackID: Int
    enum CodingKeys: String, CodingKey { case trackID = "Track ID" }
}
