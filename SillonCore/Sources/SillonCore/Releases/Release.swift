import Foundation

/// Une piste de la fiche d'un disque.
public struct ReleaseTrack: Hashable, Sendable {
    /// Sa place telle que la source l'écrit : « 3 », « A1 », « 2-05 ».
    public var position: String
    public var disc: Int
    /// Son numéro sur son disque, à partir de 1.
    public var number: Int
    public var title: String
    /// L'artiste de la piste quand il diffère de celui du disque (compilations).
    public var artist: String?
    public var duration: TimeInterval?

    public init(position: String, disc: Int = 1, number: Int, title: String, artist: String? = nil, duration: TimeInterval? = nil) {
        self.position = position
        self.disc = disc
        self.number = number
        self.title = title
        self.artist = artist
        self.duration = duration
    }
}

/// La fiche d'un disque, telle qu'une source en ligne la décrit.
public struct Release: Hashable, Sendable {
    public enum Source: String, Sendable, CaseIterable {
        case discogs = "Discogs", musicBrainz = "MusicBrainz", bandcamp = "Bandcamp", khinsider = "KHInsider"

        /// La clé sous laquelle l'identifiant de la fiche est gardé dans `Track.externalIDs`.
        public var externalIDKey: String { rawValue.lowercased() }
    }

    public var source: Source
    /// L'identifiant de la sortie chez la source ; pour une page, son adresse.
    public var id: String
    public var title: String
    public var artist: String
    public var year: Int?
    public var country: String?
    public var label: String?
    public var catalogNumber: String?
    /// Les styles (Electro, Acid House…), du plus précis que la source donne.
    public var genres: [String] = []
    public var tracks: [ReleaseTrack] = []

    public init(source: Source, id: String, title: String, artist: String) {
        self.source = source
        self.id = id
        self.title = title
        self.artist = artist
    }

    /// Un disque de plusieurs artistes : Discogs et MusicBrainz le nomment « Various » ou « Various Artists ».
    public var isCompilation: Bool {
        ["various", "various artists"].contains(artist.lowercased())
    }

    public var discCount: Int { tracks.map(\.disc).max() ?? 1 }

    public func trackCount(onDisc disc: Int) -> Int { tracks.count { $0.disc == disc } }
}

/// Une sortie trouvée par la recherche : de quoi la reconnaître, avant d'en lire la fiche.
public struct ReleaseCandidate: Identifiable, Hashable, Sendable {
    public var id: String { source.rawValue + ":" + releaseID }
    public var source: Release.Source
    public var releaseID: String
    public var artist: String
    public var title: String
    public var year: Int?
    public var country: String?
    public var label: String?
    public var catalogNumber: String?
    /// « CD », « Vinyl »…
    public var format: String?
    /// Connu chez MusicBrainz dès la recherche ; chez Discogs, seulement une fois la fiche lue.
    public var trackCount: Int?

    public init(source: Release.Source, releaseID: String, artist: String, title: String) {
        self.source = source
        self.releaseID = releaseID
        self.artist = artist
        self.title = title
    }
}

/// Ce que l'on garde d'une fiche au moment de l'appliquer.
public struct ReleaseChoices: Hashable, Sendable {
    /// Les genres retenus ; vide : le genre du morceau ne change pas.
    public var genres: [String]
    public var label = true
    public var catalogNumber = true
    public var country = true
    public var year = false
    /// Titres, artistes, album et numéros de piste repris de la fiche.
    public var trackInfo = false

    public init(genres: [String]) { self.genres = genres }
}

extension Release {
    /// Reporte la fiche sur un morceau. `releaseTrack` : la piste de la fiche qui lui correspond, si on l'a trouvée.
    public func apply(to track: inout Track, as releaseTrack: ReleaseTrack?, choices: ReleaseChoices) {
        if let genre = Track.genreText(choices.genres) { track.genre = genre }
        if choices.label, let label { track.label = label }
        if choices.catalogNumber, let catalogNumber { track.catalogNumber = catalogNumber }
        if choices.country, let country { track.country = country }
        if choices.year, let year { track.year = year }
        if choices.trackInfo {
            track.album = title
            track.isCompilation = isCompilation
            if !isCompilation, !artist.isEmpty { track.albumArtist = artist }
            if let releaseTrack {
                track.title = releaseTrack.title
                if let artist = releaseTrack.artist ?? (isCompilation || artist.isEmpty ? nil : artist) { track.artist = artist }
                track.trackNumber = releaseTrack.number
                track.trackCount = trackCount(onDisc: releaseTrack.disc)
                if discCount > 1 {
                    track.discNumber = releaseTrack.disc
                    track.discCount = discCount
                }
            }
        }
        track.externalIDs[source.externalIDKey] = id
        track.releaseState = .done
    }
}
