import Foundation

/// Une pochette trouvée en ligne.
public struct CoverCandidate: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable, CaseIterable {
        case discogs = "Discogs", itunes = "iTunes", deezer = "Deezer", musicBrainz = "MusicBrainz"
    }

    public var id: URL { image }
    public var source: Source
    /// « Artiste — Album », tel que la source le nomme.
    public var title: String
    /// Ce qui aide à choisir : année, format, label…
    public var detail: String?
    public var thumbnail: URL
    public var image: URL
}

/// Cherche des pochettes d'album en ligne : iTunes, Deezer et MusicBrainz sans compte,
/// Discogs avec le jeton personnel de l'utilisateur. Rien n'est appliqué : on propose, il choisit.
public enum CoverSearch {
    /// Le nom sous lequel Sillon se présente aux services (MusicBrainz et Discogs le demandent).
    /// MusicBrainz souhaite aussi un moyen de contact : le site de l'auteur (pas d'adresse e-mail dans les requêtes).
    static let userAgentContact: String? = "https://hanil.garden"
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Sillon/\(version) (macOS" + (userAgentContact.map { "; \($0)" } ?? "") + ")"
    }()
    public static let resultsPerSource = 8

    /// Les propositions d'une source ; vide si elle ne répond pas, ou si c'est Discogs sans jeton.
    public static func search(_ source: CoverCandidate.Source, artist: String?, album: String, discogsToken: String?) async -> [CoverCandidate] {
        let artist = artist?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let album = album.trimmingCharacters(in: .whitespaces)
        guard !album.isEmpty else { return [] }
        switch source {
        case .discogs:
            guard let token = discogsToken?.trimmingCharacters(in: .whitespaces).nilIfEmpty else { return [] }
            return await fetch(discogsRequest(artist: artist, album: album, token: token), parseDiscogs)
        case .itunes: return await fetch(itunesRequest(artist: artist, album: album), parseITunes)
        case .deezer: return await fetch(deezerRequest(artist: artist, album: album), parseDeezer)
        case .musicBrainz: return await fetch(musicBrainzRequest(artist: artist, album: album), parseMusicBrainz)
        }
    }

    /// Taille maximale d'une image téléchargée : au-delà, ce n'est pas une pochette.
    static let maxImageBytes = 20_000_000

    /// Télécharge une image (une proposition choisie, ou un lien glissé depuis le navigateur).
    /// La lecture s'arrête au-delà de 20 Mo, et une réponse qui se dit autre chose qu'une image est refusée.
    public static func download(_ url: URL, session: URLSession = .shared) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            if let type = http.value(forHTTPHeaderField: "Content-Type"), !type.lowercased().hasPrefix("image/") {
                throw URLError(.cannotDecodeContentData)
            }
        }
        if response.expectedContentLength > Int64(maxImageBytes) { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxImageBytes { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    private static func fetch(_ request: URLRequest?, _ parse: (Data) -> [CoverCandidate]) async -> [CoverCandidate] {
        guard let data = await data(for: request) else { return [] }
        return Array(parse(data).prefix(resultsPerSource))
    }

    /// La réponse d'un service ; `nil` s'il ne répond pas ou refuse.
    static func data(for request: URLRequest?) async -> Data? {
        guard let request else { return nil }
        // MusicBrainz répond « occupé » (503) au-delà d'une requête par seconde : on réessaie un peu plus tard.
        for attempt in 0..<3 {
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            if status == 200 { return data }
            guard status == 503, attempt < 2 else { return nil }
            try? await Task.sleep(for: .milliseconds(1_200))
        }
        return nil
    }

    static func request(_ base: String, _ query: [(String, String)], headers: [String: String] = [:]) -> URLRequest? {
        var components = URLComponents(string: base)
        components?.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    // MARK: Sources

    static func itunesRequest(artist: String?, album: String) -> URLRequest? {
        request("https://itunes.apple.com/search",
                [("term", [artist, album].compactMap(\.self).joined(separator: " ")), ("entity", "album"), ("limit", "\(resultsPerSource)")])
    }

    static func parseITunes(_ data: Data) -> [CoverCandidate] {
        struct Response: Decodable {
            struct Album: Decodable { let collectionName: String?; let artistName: String?; let artworkUrl100: String?; let releaseDate: String? }
            let results: [Album]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.results.compactMap { album in
            // L'adresse de la vignette donne aussi la grande image : il suffit d'y changer la taille.
            guard let small = album.artworkUrl100, let thumbnail = URL(string: small.replacingOccurrences(of: "100x100bb", with: "300x300bb")),
                  let image = URL(string: small.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")) else { return nil }
            return CoverCandidate(source: .itunes, title: name(album.artistName, album.collectionName),
                                  detail: album.releaseDate.map { String($0.prefix(4)) }, thumbnail: thumbnail, image: image)
        }
    }

    static func deezerRequest(artist: String?, album: String) -> URLRequest? {
        let query = artist.map { "artist:\"\($0)\" album:\"\(album)\"" } ?? album
        return request("https://api.deezer.com/search/album", [("q", query), ("limit", "\(resultsPerSource)")])
    }

    static func parseDeezer(_ data: Data) -> [CoverCandidate] {
        struct Response: Decodable {
            struct Album: Decodable {
                struct Artist: Decodable { let name: String? }
                let title: String?; let artist: Artist?; let cover_medium: String?; let cover_xl: String?
            }
            let data: [Album]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.data.compactMap { album in
            guard let thumbnail = album.cover_medium.flatMap(URL.init(string:)), let image = album.cover_xl.flatMap(URL.init(string:)) else { return nil }
            return CoverCandidate(source: .deezer, title: name(album.artist?.name, album.title), detail: nil, thumbnail: thumbnail, image: image)
        }
    }

    static func musicBrainzRequest(artist: String?, album: String) -> URLRequest? {
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "") + "\"" }
        let query = "releasegroup:\(quoted(album))" + (artist.map { " AND artist:\(quoted($0))" } ?? "")
        return request("https://musicbrainz.org/ws/2/release-group/", [("query", query), ("fmt", "json"), ("limit", "\(resultsPerSource)")])
    }

    /// MusicBrainz ne donne que les albums : leurs pochettes sont dans le Cover Art Archive, quand elles existent.
    static func parseMusicBrainz(_ data: Data) -> [CoverCandidate] {
        struct Response: Decodable {
            struct Group: Decodable {
                struct Credit: Decodable { let name: String? }
                let id: String; let title: String?; let artistCredit: [Credit]?; let firstReleaseDate: String?; let primaryType: String?
                enum CodingKeys: String, CodingKey {
                    case id, title, artistCredit = "artist-credit", firstReleaseDate = "first-release-date", primaryType = "primary-type"
                }
            }
            let releaseGroups: [Group]
            enum CodingKeys: String, CodingKey { case releaseGroups = "release-groups" }
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.releaseGroups.compactMap { group in
            let base = "https://coverartarchive.org/release-group/\(group.id)/front"
            guard let thumbnail = URL(string: base + "-250"), let image = URL(string: base + "-1200") else { return nil }
            let detail = [group.firstReleaseDate.map { String($0.prefix(4)) }, group.primaryType].compactMap(\.self).joined(separator: " · ")
            return CoverCandidate(source: .musicBrainz, title: name(group.artistCredit?.first?.name, group.title),
                                  detail: detail.nilIfEmpty, thumbnail: thumbnail, image: image)
        }
    }

    static func discogsRequest(artist: String?, album: String, token: String) -> URLRequest? {
        var query = [("type", "release"), ("release_title", album), ("per_page", "\(resultsPerSource)")]
        if let artist { query.append(("artist", artist)) }
        return request("https://api.discogs.com/database/search", query, headers: ["Authorization": "Discogs token=\(token)"])
    }

    static func parseDiscogs(_ data: Data) -> [CoverCandidate] {
        struct Response: Decodable {
            struct Release: Decodable {
                let title: String?; let thumb: String?; let cover_image: String?; let year: String?; let format: [String]?; let label: [String]?
            }
            let results: [Release]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.results.compactMap { release in
            // Une image de remplacement (« spacer.gif ») quand la sortie n'a pas de pochette.
            guard let cover = release.cover_image, !cover.hasSuffix(".gif"), let image = URL(string: cover),
                  let thumbnail = release.thumb.flatMap(URL.init(string:)) ?? URL(string: cover) else { return nil }
            let detail = [release.year, release.format?.first, release.label?.first].compactMap { $0?.nilIfEmpty }.joined(separator: " · ")
            // Discogs nomme déjà « Artiste - Album ».
            return CoverCandidate(source: .discogs, title: (release.title ?? "").replacingOccurrences(of: " - ", with: " — "),
                                  detail: detail.nilIfEmpty, thumbnail: thumbnail, image: image)
        }
    }

    private static func name(_ artist: String?, _ album: String?) -> String {
        [artist, album].compactMap { $0?.nilIfEmpty }.joined(separator: " — ")
    }
}
