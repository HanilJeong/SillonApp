import Foundation

/// Cherche la fiche d'un disque sur Discogs (avec le jeton personnel de l'utilisateur) et sur MusicBrainz (sans compte).
/// Rien n'est appliqué ici : on propose, il vérifie, il choisit.
public enum ReleaseSearch {
    public static let resultsPerSource = 8

    /// Les sorties qui portent ce nom ; vide si la source ne répond pas, ou si c'est Discogs sans jeton.
    /// Les noms d'album d'une bibliothèque sont rarement ceux des sources (« Blu - EP », « JRVA001 - Jelly Red ») :
    /// on essaie plusieurs façons de demander (`attempts`), de la plus précise à la plus large.
    public static func search(_ source: Release.Source, artist: String?, album: String, trackTitle: String? = nil,
                              trackArtist: String? = nil, discogsToken: String?) async -> [ReleaseCandidate] {
        let token = discogsToken?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        guard source == .musicBrainz || (source == .discogs && token != nil) else { return [] }
        var found: [ReleaseCandidate] = []
        for attempt in attempts(artist: artist, album: album, trackTitle: trackTitle, trackArtist: trackArtist) {
            let request = source == .discogs ? discogsSearchRequest(attempt, token: token ?? "") : musicBrainzSearchRequest(attempt)
            guard let data = await CoverSearch.data(for: request) else { continue }
            let results: [ReleaseCandidate] = switch (source, attempt.kind) {
            case (.discogs, _): parseDiscogsSearch(data)
            case (_, .track): parseMusicBrainzRecordings(data)
            default: parseMusicBrainzSearch(data)
            }
            // Une demande large ramène aussi des disques sans rapport : on ne garde que ceux qui ressemblent.
            let kept = results.filter { isPlausible($0, for: attempt, artist: artist ?? trackArtist, album: album) }
            found += kept.filter { result in !found.contains { $0.id == result.id } }
            // Un numéro de catalogue peut être un faux ami : on demande aussi par le nom.
            if attempt.kind != .catalogNumber, !kept.isEmpty { break }
        }
        return found
    }

    /// Ce résultat peut-il être le disque cherché ? Une demande par le nom exact est crue sur parole ; pour les autres,
    /// il faut le bon artiste (et, pour une demande par mots, un nom d'album proche), ou à défaut le même nom d'album.
    static func isPlausible(_ candidate: ReleaseCandidate, for attempt: Attempt, artist: String?, album: String) -> Bool {
        /// `part` : la part du nom le plus long que le plus court doit couvrir pour qu'être contenu suffise.
        func close(_ a: String, _ b: String, _ floor: Double, part: Double = 0) -> Bool {
            let x = ReleaseMatcher.normalized(a), y = ReleaseMatcher.normalized(b)
            guard !x.isEmpty, !y.isEmpty else { return false }
            if min(x.count, y.count) >= 4, Double(min(x.count, y.count)) >= part * Double(max(x.count, y.count)), (" " + x + " ").contains(" " + y + " ") || (" " + y + " ").contains(" " + x + " ") { return true }
            return ReleaseMatcher.similarity(a, b) >= floor
        }
        let sameArtist = (attempt.artist ?? artist).map { close($0, candidate.artist, 0.75) } ?? false
        let sameAlbum = close(cleanAlbum(album), candidate.title, 0.6, part: 0.5)
        switch attempt.kind {
        case .exact: return true
        case .catalogNumber: return sameArtist || sameAlbum
        case .loose:
            // Sans le bon artiste, seul un nom d'album assez long pour ne pas être celui de dix autres disques.
            let distinctive = ReleaseMatcher.normalized(cleanAlbum(album)).count >= 12
            return sameAlbum && (sameArtist || attempt.artist == nil && distinctive && close(cleanAlbum(album), candidate.title, 0.85))
        case .track: return sameArtist
        }
    }

    /// Une façon de demander une sortie à une source.
    struct Attempt: Hashable {
        enum Kind { case catalogNumber, exact, loose, track }
        var kind: Kind
        var artist: String?
        /// Le numéro de catalogue, le nom de l'album ou le titre du morceau, selon `kind`.
        var text: String
    }

    /// Les demandes à essayer dans l'ordre : le numéro de catalogue écrit dans le nom de l'album, le nom tel quel,
    /// le nom nettoyé, les mots sans exiger l'ordre, l'album sans l'artiste, enfin le titre d'un morceau.
    static func attempts(artist: String?, album: String, trackTitle: String?, trackArtist: String?) -> [Attempt] {
        func tidy(_ text: String?) -> String? { text?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
        func real(_ artist: String?) -> String? {
            // « Various Artists » n'est l'artiste d'aucune fiche.
            tidy(artist).flatMap { ["various", "various artists", "va", "v.a.", "v/a"].contains($0.lowercased()) ? nil : $0 }
        }
        let artist = real(artist), album = tidy(album) ?? ""
        var attempts: [Attempt] = []
        func add(_ kind: Attempt.Kind, _ artist: String?, _ text: String?) {
            guard let text = tidy(text) else { return }
            let attempt = Attempt(kind: kind, artist: artist, text: text)
            if !attempts.contains(attempt) { attempts.append(attempt) }
        }
        add(.catalogNumber, nil, catalogNumber(in: album))
        let clean = cleanAlbum(album)
        add(.exact, artist, album)
        add(.exact, artist, clean)
        add(.loose, artist, clean)
        if artist != nil { add(.loose, nil, clean) }
        if let title = tidy(trackTitle) { add(.track, real(trackArtist) ?? artist, cleanTitle(title)) }
        return attempts
    }

    /// Le numéro de catalogue écrit dans un nom d'album : « JRVA001 - Jelly Red », « Santa Claude Vol. 4 [DKOHS08] », « RM12012 ».
    static func catalogNumber(in album: String) -> String? {
        guard let range = album.range(of: #"(?<![A-Za-z0-9])[A-Z]{2,8}[-_]?[0-9]{2,6}[A-Z]?(?![A-Za-z0-9])"#, options: .regularExpression) else { return nil }
        // En tête ou entre crochets : ailleurs, c'est un mot du titre.
        let before = album[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        guard before.isEmpty || before.hasSuffix("[") || before.hasSuffix("(") else { return nil }
        let found = String(album[range])
        return found
    }

    /// Le nom d'un album sans ce que les bibliothèques y ajoutent : numéro de catalogue en tête, « Various - »,
    /// parenthèses et crochets de fin, « - EP », « - Single ».
    static func cleanAlbum(_ album: String) -> String {
        var text = album
        if let number = catalogNumber(in: album), text.hasPrefix(number) {
            text = String(text.dropFirst(number.count))
        }
        for pattern in [#"\s*[\[(][^\])]*[\])]\s*$"#, #"^\s*[-–:]\s*"#, #"^\s*(various( artists)?|va|v\.a\.)\s*[-–:]\s*"#,
                        #"\s*[-–]\s*(various( artists)?|va)\s*$"#, #"\s*[-–]\s*(ep|e\.p\.|single)\s*$"#, #"\s*[\[(][^\])]*[\])]\s*$"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? album : text
    }

    /// Le titre d'un morceau sans numéro de piste en tête ni « (Original Mix) », « (feat. …) » en fin.
    static func cleanTitle(_ title: String) -> String {
        var text = title.replacingOccurrences(of: #"^\s*\d{1,3}\s*[-._)]\s*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*[\[(]\s*(original|feat|ft)[^\])]*[\])]\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return text.isEmpty ? title : text
    }

    /// La fiche complète d'une sortie Discogs ou MusicBrainz ; `nil` si la source ne la donne pas
    /// (Discogs ne répond pas sans jeton).
    public static func release(_ source: Release.Source, id: String, discogsToken: String?) async -> Release? {
        switch source {
        case .discogs:
            guard let token = discogsToken?.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                  let data = await CoverSearch.data(for: discogsRequest("releases/\(id)", token: token)) else { return nil }
            return parseDiscogsRelease(data)
        case .musicBrainz:
            guard let data = await CoverSearch.data(for: musicBrainzReleaseRequest(id: id)) else { return nil }
            return parseMusicBrainzRelease(data)
        case .bandcamp, .khinsider: return nil
        }
    }

    /// La sortie principale d'un « master » Discogs (l'œuvre, toutes éditions confondues).
    public static func discogsMainRelease(ofMaster id: String, discogsToken: String?) async -> Release? {
        struct Master: Decodable { let main_release: Int }
        guard let token = discogsToken?.trimmingCharacters(in: .whitespaces).nilIfEmpty,
              let data = await CoverSearch.data(for: discogsRequest("masters/\(id)", token: token)),
              let master = try? JSONDecoder().decode(Master.self, from: data) else { return nil }
        return await release(.discogs, id: String(master.main_release), discogsToken: token)
    }

    // MARK: Discogs

    static func discogsRequest(_ path: String, _ query: [(String, String)] = [], token: String) -> URLRequest? {
        CoverSearch.request("https://api.discogs.com/" + path, query, headers: ["Authorization": "Discogs token=\(token)"])
    }

    static func discogsSearchRequest(_ attempt: Attempt, token: String) -> URLRequest? {
        var query = [("type", "release"), ("per_page", "\(resultsPerSource)")]
        switch attempt.kind {
        case .catalogNumber: query.append(("catno", attempt.text))
        case .exact: query.append(("release_title", attempt.text))
        case .loose: query.append(("q", [attempt.artist, attempt.text].compactMap(\.self).joined(separator: " ")))
        case .track: query.append(("track", attempt.text))
        }
        if attempt.kind != .loose, let artist = attempt.artist { query.append(("artist", artist)) }
        return discogsRequest("database/search", query, token: token)
    }

    static func parseDiscogsSearch(_ data: Data) -> [ReleaseCandidate] {
        struct Response: Decodable {
            struct Result: Decodable {
                let id: Int; let title: String?; let year: String?; let country: String?
                let format: [String]?; let label: [String]?; let catno: String?
            }
            let results: [Result]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.results.map { result in
            // Discogs nomme « Artiste - Album ».
            let name = result.title ?? ""
            let parts = name.range(of: " - ").map { (String(name[..<$0.lowerBound]), String(name[$0.upperBound...])) } ?? ("", name)
            var candidate = ReleaseCandidate(source: .discogs, releaseID: String(result.id), artist: discogsName(parts.0), title: parts.1)
            candidate.year = result.year.flatMap { Int($0) }
            candidate.country = result.country?.nilIfEmpty
            candidate.label = result.label?.first.map(discogsName)
            candidate.catalogNumber = catalogNumber(result.catno)
            candidate.format = result.format?.first
            return candidate
        }
    }

    static func parseDiscogsRelease(_ data: Data) -> Release? {
        struct Response: Decodable {
            struct Artist: Decodable { let name: String; let anv: String?; let join: String? }
            struct Label: Decodable { let name: String; let catno: String? }
            struct Item: Decodable {
                let position: String?; let type_: String?; let title: String?; let duration: String?; let artists: [Artist]?
            }
            let id: Int; let title: String; let artists: [Artist]?; let year: Int?; let country: String?
            let labels: [Label]?; let genres: [String]?; let styles: [String]?; let tracklist: [Item]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        /// « Artiste A & Artiste B » : chaque nom, suivi du mot qui le relie au suivant.
        func credit(_ artists: [Response.Artist]?) -> String? {
            guard let artists, !artists.isEmpty else { return nil }
            var text = ""
            for (index, artist) in artists.enumerated() {
                text += discogsName(artist.anv?.nilIfEmpty ?? artist.name)
                guard index < artists.count - 1 else { break }
                let join = artist.join?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? ","
                text += join == "," ? ", " : " \(join) "
            }
            return text
        }
        var release = Release(source: .discogs, id: String(response.id), title: response.title, artist: credit(response.artists) ?? "")
        release.year = response.year.flatMap { $0 > 0 ? $0 : nil }
        release.country = response.country?.nilIfEmpty
        release.label = response.labels?.first.map { discogsName($0.name) }
        release.catalogNumber = catalogNumber(response.labels?.first?.catno)
        // Les styles sont plus précis que les genres (« Electronic ») : ceux-ci ne servent que faute de mieux.
        release.genres = response.styles?.nilIfEmpty ?? response.genres ?? []
        // Les titres de face ou de section (« heading ») ne sont pas des pistes.
        let items = (response.tracklist ?? []).filter { ($0.type_ ?? "track") == "track" }
        release.tracks = numbered(items.map { item in
            (item.position ?? "", item.title ?? "", credit(item.artists), seconds(item.duration))
        })
        return release
    }

    /// Discogs distingue les homonymes par un numéro : « Bicep (2) ».
    static func discogsName(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s\(\d+\)$"#, with: "", options: .regularExpression)
    }

    private static func catalogNumber(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).nilIfEmpty, text.lowercased() != "none" else { return nil }
        return text
    }

    /// Range des pistes par disque d'après leur position : « 2-05 », « CD2-5 » ou « 2.05 » nomment le disque ;
    /// les faces d'un vinyle (« A1 », « B2 ») se suivent sur un seul disque.
    static func numbered(_ items: [(position: String, title: String, artist: String?, duration: TimeInterval?)]) -> [ReleaseTrack] {
        var counts: [Int: Int] = [:]
        return items.map { item in
            var disc = 1
            if let match = item.position.wholeMatch(of: /(?:CD|DVD|LP)?\s*(\d+)[-.](\d+)/.ignoresCase()), let number = Int(match.1) {
                disc = max(1, number)
            }
            counts[disc, default: 0] += 1
            return ReleaseTrack(position: item.position, disc: disc, number: counts[disc]!, title: item.title,
                                artist: item.artist, duration: item.duration)
        }
    }

    /// « 5:12 » ou « 1:02:03 » en secondes.
    static func seconds(_ text: String?) -> TimeInterval? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        var total = 0.0
        for part in text.split(separator: ":") {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total > 0 ? total : nil
    }

    // MARK: MusicBrainz

    static func musicBrainzSearchRequest(_ attempt: Attempt) -> URLRequest? {
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "") + "\"" }
        // Les mots sans exiger leur ordre ni qu'ils y soient tous : MusicBrainz range les plus proches en tête.
        func words(_ text: String) -> String { "(" + text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + ")" }
        let query: String
        switch attempt.kind {
        case .catalogNumber: query = "catno:\(quoted(attempt.text))"
        case .exact: query = "release:\(quoted(attempt.text))" + (attempt.artist.map { " AND artist:\(quoted($0))" } ?? "")
        case .loose: query = "release:\(words(attempt.text))" + (attempt.artist.map { " AND artist:\(quoted($0))" } ?? "")
        case .track: query = "recording:\(quoted(attempt.text))" + (attempt.artist.map { " AND artist:\(words($0))" } ?? "")
        }
        let kind = attempt.kind == .track ? "recording" : "release"
        return CoverSearch.request("https://musicbrainz.org/ws/2/\(kind)/", [("query", query), ("fmt", "json"), ("limit", "\(resultsPerSource)")])
    }

    static func musicBrainzReleaseRequest(id: String) -> URLRequest? {
        CoverSearch.request("https://musicbrainz.org/ws/2/release/\(id)",
                            [("inc", "recordings+artist-credits+labels+release-groups+genres"), ("fmt", "json")])
    }

    private struct MBCredit: Decodable {
        let name: String?; let joinphrase: String?
    }

    private struct MBLabelInfo: Decodable {
        struct Label: Decodable { let name: String? }
        let catalogNumber: String?; let label: Label?
        enum CodingKeys: String, CodingKey { case catalogNumber = "catalog-number", label }
    }

    private static func credit(_ credits: [MBCredit]?) -> String? {
        guard let credits, !credits.isEmpty else { return nil }
        return credits.map { ($0.name ?? "") + ($0.joinphrase ?? "") }.joined().nilIfEmpty
    }

    /// Une sortie telle que MusicBrainz la donne dans une recherche.
    private struct MBFound: Decodable {
        struct Medium: Decodable { let format: String?; let trackCount: Int?; enum CodingKeys: String, CodingKey { case format, trackCount = "track-count" } }
        let id: String; let title: String?; let date: String?; let country: String?
        let artistCredit: [MBCredit]?; let labelInfo: [MBLabelInfo]?; let trackCount: Int?; let media: [Medium]?
        enum CodingKeys: String, CodingKey {
            case id, title, date, country, media, artistCredit = "artist-credit", labelInfo = "label-info", trackCount = "track-count"
        }

        func candidate(artist fallback: String? = nil) -> ReleaseCandidate {
            var candidate = ReleaseCandidate(source: .musicBrainz, releaseID: id, artist: credit(artistCredit) ?? fallback ?? "", title: title ?? "")
            candidate.year = date.flatMap { Int($0.prefix(4)) }
            candidate.country = countryName(country)
            candidate.label = labelInfo?.first?.label?.name
            candidate.catalogNumber = labelInfo?.first?.catalogNumber?.nilIfEmpty
            candidate.format = media?.first?.format
            candidate.trackCount = trackCount ?? media.flatMap { media in media.isEmpty ? nil : media.compactMap(\.trackCount).reduce(0, +) }.flatMap { $0 > 0 ? $0 : nil }
            return candidate
        }
    }

    static func parseMusicBrainzSearch(_ data: Data) -> [ReleaseCandidate] {
        struct Response: Decodable { let releases: [MBFound] }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return response.releases.map { $0.candidate() }
    }

    /// Les sorties où figure un morceau : la recherche par titre, quand le nom de l'album ne donne rien.
    static func parseMusicBrainzRecordings(_ data: Data) -> [ReleaseCandidate] {
        struct Response: Decodable {
            struct Recording: Decodable {
                let artistCredit: [MBCredit]?; let releases: [MBFound]?
                enum CodingKeys: String, CodingKey { case releases, artistCredit = "artist-credit" }
            }
            let recordings: [Recording]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        var found: [ReleaseCandidate] = []
        for recording in response.recordings {
            for release in recording.releases ?? [] where !found.contains(where: { $0.releaseID == release.id }) {
                found.append(release.candidate(artist: credit(recording.artistCredit)))
            }
        }
        return Array(found.prefix(resultsPerSource * 2))
    }

    static func parseMusicBrainzRelease(_ data: Data) -> Release? {
        struct Response: Decodable {
            struct Genre: Decodable { let name: String; let count: Int? }
            struct Group: Decodable { let genres: [Genre]? }
            struct Medium: Decodable {
                struct Track: Decodable {
                    let number: String?; let title: String?; let length: Double?; let artistCredit: [MBCredit]?
                    enum CodingKeys: String, CodingKey { case number, title, length, artistCredit = "artist-credit" }
                }
                let position: Int?; let tracks: [Track]?
            }
            let id: String; let title: String; let date: String?; let country: String?
            let artistCredit: [MBCredit]?; let labelInfo: [MBLabelInfo]?; let media: [Medium]?
            let genres: [Genre]?; let releaseGroup: Group?
            enum CodingKeys: String, CodingKey {
                case id, title, date, country, media, genres
                case artistCredit = "artist-credit", labelInfo = "label-info", releaseGroup = "release-group"
            }
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        var release = Release(source: .musicBrainz, id: response.id, title: response.title, artist: credit(response.artistCredit) ?? "")
        release.year = response.date.flatMap { Int($0.prefix(4)) }
        release.country = countryName(response.country)
        release.label = response.labelInfo?.first?.label?.name
        release.catalogNumber = response.labelInfo?.first?.catalogNumber?.nilIfEmpty
        // Les genres viennent des votes des contributeurs : on garde les mieux notés, souvent rangés sur l'album plutôt que sur la sortie.
        let genres = (response.genres?.nilIfEmpty ?? response.releaseGroup?.genres ?? [])
            .sorted { ($0.count ?? 0, $1.name) > ($1.count ?? 0, $0.name) }
        release.genres = genres.prefix(4).map { tidyGenre($0.name) }
        let media = response.media ?? []
        for (index, medium) in media.enumerated() {
            let disc = medium.position ?? index + 1
            for (offset, track) in (medium.tracks ?? []).enumerated() {
                let artist = credit(track.artistCredit)
                release.tracks.append(ReleaseTrack(
                    position: media.count > 1 ? "\(disc)-\(track.number ?? "\(offset + 1)")" : track.number ?? "\(offset + 1)",
                    disc: disc, number: offset + 1, title: track.title ?? "",
                    artist: artist == release.artist ? nil : artist, duration: track.length.map { $0 / 1000 }))
            }
        }
        return release
    }

    /// Le nom d'un pays d'après son code (« JP »), en anglais comme chez Discogs ; « XW » et « XE » sont des codes propres à MusicBrainz.
    static func countryName(_ code: String?) -> String? {
        guard let code = code?.nilIfEmpty else { return nil }
        switch code {
        case "XW": return "Worldwide"
        case "XE": return "Europe"
        default: return Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
        }
    }

    /// « french house » ou « DISCO » : une majuscule à chaque mot, comme les styles de Discogs.
    static func tidyGenre(_ name: String) -> String {
        name == name.lowercased() || name == name.uppercased() ? name.capitalized : name
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}
