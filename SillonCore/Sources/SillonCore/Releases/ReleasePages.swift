import Foundation

/// Une adresse collée par l'utilisateur pour désigner la fiche d'un disque.
public enum ReleaseLink: Hashable, Sendable {
    case discogsRelease(String)
    /// L'œuvre chez Discogs, toutes éditions confondues : on en prend la sortie principale.
    case discogsMaster(String)
    case musicBrainz(String)
    /// Une page à lire telle quelle : Bandcamp, khinsider.
    case page(URL)

    /// `nil` si le texte n'est pas une adresse web.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host()?.lowercased() else { return nil }
        let path = url.path()
        if host.hasSuffix("discogs.com") {
            if let match = path.firstMatch(of: /\/release\/(\d+)/) { self = .discogsRelease(String(match.1)); return }
            if let match = path.firstMatch(of: /\/master\/(\d+)/) { self = .discogsMaster(String(match.1)); return }
            return nil
        }
        if host.hasSuffix("musicbrainz.org") {
            guard let match = path.firstMatch(of: /\/release\/([0-9a-fA-F-]{36})/) else { return nil }
            self = .musicBrainz(String(match.1).lowercased())
            return
        }
        self = .page(url)
    }
}

/// Lit la fiche d'un disque dans une page web (Bandcamp, khinsider). Ces sites n'offrent pas d'accès
/// officiel : la page est chargée comme dans un navigateur, `script` y relève ce qui nous sert, et
/// `release(fromPageJSON:)` le met en forme. Si le site change sa page, la lecture ne donne plus rien.
public enum ReleasePages {
    /// À exécuter dans la page une fois chargée ; rend un texte JSON pour `release(fromPageJSON:)`.
    public static let script = """
        (() => {
            const out = { url: location.href, ld: Array.from(document.querySelectorAll('script[type="application/ld+json"]')).map(s => s.textContent) };
            const table = document.querySelector('#songlist');
            if (table) {
                const cells = tr => tr ? Array.from(tr.children).map(c => c.innerText.trim()) : [];
                const info = document.querySelector('#pageContent p[align=left]');
                const title = document.querySelector('#pageContent h2');
                out.kh = {
                    title: title ? title.innerText.trim() : '',
                    info: info ? info.innerText : '',
                    header: cells(table.querySelector('#songlist_header')),
                    tracks: Array.from(table.querySelectorAll('tr')).filter(tr => tr.id !== 'songlist_header' && tr.id !== 'songlist_footer').map(cells)
                };
            }
            return JSON.stringify(out);
        })()
        """

    public static func release(fromPageJSON json: String) -> Release? {
        guard let page = try? JSONDecoder().decode(Page.self, from: Data(json.utf8)) else { return nil }
        if let table = page.kh, let release = khinsider(table, url: page.url) { return release }
        for text in page.ld ?? [] {
            if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let release = bandcamp(object, url: page.url) { return release }
        }
        return nil
    }

    private struct Page: Decodable {
        struct Table: Decodable { let title: String; let info: String; let header: [String]; let tracks: [[String]] }
        let url: String
        let ld: [String]?
        let kh: Table?
    }

    // MARK: Bandcamp

    /// La description que Bandcamp range dans sa page pour les moteurs de recherche (schema.org).
    private static func bandcamp(_ album: [String: Any], url: String) -> Release? {
        func name(_ value: Any?) -> String? { ((value as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
        guard let type = album["@type"] as? String, ["MusicAlbum", "MusicRecording"].contains(type),
              let title = (album["name"] as? String)?.nilIfEmpty else { return nil }
        let artist = name(album["byArtist"]) ?? ""
        var release = Release(source: .bandcamp, id: url, title: title, artist: artist)
        release.year = (album["datePublished"] as? String)?.firstMatch(of: /\b(19|20)\d\d\b/).flatMap { Int($0.0) }
        // Le label, quand la page est celle d'un label ou qu'elle le nomme ; un artiste qui se publie lui-même n'en a pas.
        let releases = album["albumRelease"] as? [[String: Any]] ?? []
        let publisher = album["publisher"] as? [String: Any]
        release.label = releases.lazy.compactMap { name($0["recordLabel"]) }.first
            ?? name(publisher).flatMap { $0.caseInsensitiveCompare(artist) == .orderedSame ? nil : $0 }
        // Les mots-clés mêlent les styles et la ville de l'artiste : la ville est écartée.
        let place = Set((name(publisher?["foundingLocation"]) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let keywords = album["keywords"] as? [String] ?? (album["keywords"] as? String)?.split(separator: ",").map(String.init) ?? []
        release.genres = keywords.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !place.contains($0.lowercased()) }.map(ReleaseSearch.tidyGenre)

        if type == "MusicRecording" {
            // La page d'un seul morceau.
            release.tracks = [ReleaseTrack(position: "1", number: 1, title: title, duration: isoDuration(album["duration"] as? String))]
            return release
        }
        let items = ((album["track"] as? [String: Any])?["itemListElement"] as? [[String: Any]] ?? [])
            .sorted { ($0["position"] as? Int ?? 0) < ($1["position"] as? Int ?? 0) }
        for (index, entry) in items.enumerated() {
            guard let item = entry["item"] as? [String: Any], let trackTitle = (item["name"] as? String)?.nilIfEmpty else { continue }
            let trackArtist = name(item["byArtist"])
            release.tracks.append(ReleaseTrack(position: "\(index + 1)", number: index + 1, title: trackTitle,
                                               artist: trackArtist == artist ? nil : trackArtist,
                                               duration: isoDuration(item["duration"] as? String)))
        }
        return release.tracks.isEmpty ? nil : release
    }

    /// « P00H05M48S » (ou « PT5M48S ») en secondes.
    static func isoDuration(_ text: String?) -> TimeInterval? {
        guard let text, text.hasPrefix("P") else { return nil }
        func part(_ unit: Character) -> Double {
            text.firstMatch(of: try! Regex("(\\d+(?:\\.\\d+)?)\(unit)")).flatMap { Double(String($0.output[1].substring ?? "")) } ?? 0
        }
        let total = part("H") * 3600 + part("M") * 60 + part("S")
        return total > 0 ? total : nil
    }

    // MARK: khinsider

    /// Le tableau des pistes d'un album khinsider et les lignes d'infos au-dessus (« Year: 2016 »).
    private static func khinsider(_ table: Page.Table, url: String) -> Release? {
        var info: [String: String] = [:]
        for line in table.info.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { info[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = value }
        }
        // khinsider ne nomme pas d'artiste : le compositeur n'est pas sur la page.
        var release = Release(source: .khinsider, id: url, title: table.title, artist: "")
        release.year = info["year"].flatMap { Int($0.prefix(4)) }
        release.catalogNumber = info["catalog number"].flatMap { $0.uppercased() == "N/A" ? nil : $0 }
        release.label = info["published by"] ?? info["developed by"]

        let discColumn = table.header.firstIndex(of: "CD")
        let titleColumn = table.header.firstIndex { $0.lowercased() == "song name" }
        var counts: [Int: Int] = [:]
        for cells in table.tracks {
            let isTime: (String) -> Bool = { $0.wholeMatch(of: /\d+:\d\d(:\d\d)?/) != nil }
            // Le titre est dans la colonne « Song Name » ; à défaut, juste avant la durée.
            guard let time = cells.firstIndex(where: isTime), time > 0 else { continue }
            let title = titleColumn.flatMap { cells.indices.contains($0) ? cells[$0] : nil }?.nilIfEmpty ?? cells[time - 1]
            guard !title.isEmpty else { continue }
            let disc = discColumn.flatMap { cells.indices.contains($0) ? Int(cells[$0]) : nil } ?? 1
            counts[disc, default: 0] += 1
            release.tracks.append(ReleaseTrack(position: discColumn == nil ? "\(counts[disc]!)" : "\(disc)-\(counts[disc]!)", disc: disc,
                                               number: counts[disc]!, title: title, duration: ReleaseSearch.seconds(cells[time])))
        }
        return release.title.isEmpty || release.tracks.isEmpty ? nil : release
    }
}
