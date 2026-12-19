import Foundation

/// Un champ texte d'un morceau que le nettoyage sait lire et écrire.
public enum CleanupField: String, Codable, CaseIterable, Sendable {
    case title, artist, albumArtist, album, composer, genre, grouping, comments, label, remixer, featuring, mixName

    public var name: String {
        switch self {
        case .title: localized("Titre")
        case .artist: localized("Artiste")
        case .albumArtist: localized("Artiste de l'album")
        case .album: localized("Album")
        case .composer: localized("Compositeur")
        case .genre: localized("Genre")
        case .grouping: localized("Regroupement")
        case .comments: localized("Commentaires")
        case .label: localized("Label")
        case .remixer: localized("Remixeur")
        case .featuring: localized("Invités")
        case .mixName: localized("Version")
        }
    }

    public func value(of track: Track) -> String? {
        switch self {
        case .title: track.title
        case .artist: track.artist
        case .albumArtist: track.albumArtist
        case .album: track.album
        case .composer: track.composer
        case .genre: track.genre
        case .grouping: track.grouping
        case .comments: track.comments
        case .label: track.label
        case .remixer: track.remixer
        case .featuring: track.featuring
        case .mixName: track.mixName
        }
    }

    /// Écrit `text`. Un texte vide vide le champ ; le titre, lui, ne devient jamais vide (la valeur reste alors telle quelle).
    func set(_ text: String?, on track: inout Track) {
        let text = text.flatMap { $0.isEmpty ? nil : $0 }
        switch self {
        case .title: if let text { track.title = text }
        case .artist: track.artist = text
        case .albumArtist: track.albumArtist = text
        case .album: track.album = text
        case .composer: track.composer = text
        case .genre: track.genre = text
        case .grouping: track.grouping = text
        case .comments: track.comments = text
        case .label: track.label = text
        case .remixer: track.remixer = text
        case .featuring: track.featuring = text
        case .mixName: track.mixName = text
        }
    }
}

/// Un genre à remplacer par un autre (« Drum & Bass » → « Drum and Bass »). `to` vide : le genre est retiré.
public struct GenreRename: Codable, Hashable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// Une action de nettoyage : une transformation pure d'un morceau, sans rien lire ni écrire d'autre.
public enum CleanupAction: Codable, Hashable, Sendable {
    /// « feat. », « ft. », « featuring » sortis du titre et de l'artiste, vers les invités.
    case extractFeaturing
    /// « (X Remix) », « [X Remix] », « - X Remix » sortis du titre, vers le remixeur.
    case extractRemixer
    /// « (Extended Mix) », « (Radio Edit) », « (Dub) »… sortis du titre, vers la version.
    case extractMixName
    /// Majuscule à chaque mot, dans les champs choisis.
    case titleCase(fields: [CleanupField])
    /// Espaces en double et espaces autour retirés, dans tous les champs texte.
    case trimSpaces
    /// Adresses web et mentions de pub retirées du titre et des commentaires.
    case removeAds
    /// Genres regroupés selon une table « ancien → nouveau ».
    case mergeGenres(renames: [GenreRename])
    /// Chercher / remplacer dans un champ, en texte simple ou en expression régulière (modèle `$1` pour un groupe).
    case replace(field: CleanupField, find: String, with: String, isRegex: Bool, caseSensitive: Bool)

    /// Le nom lisible de l'action.
    public var name: String {
        switch self {
        case .extractFeaturing: localized("Sortir les invités (feat.) du titre et de l'artiste")
        case .extractRemixer: localized("Sortir le remixeur du titre")
        case .extractMixName: localized("Sortir la version (Extended Mix…) du titre")
        case .titleCase(let fields):
            localized("Majuscule à chaque mot : \(fields.map(\.name).joined(separator: ", "))")
        case .trimSpaces: localized("Retirer les espaces en double et autour")
        case .removeAds: localized("Retirer les adresses web et les pubs")
        case .mergeGenres(let renames): localized("Regrouper les genres (\(renames.count) règles)")
        case .replace(let field, let find, let with, _, _):
            localized("Remplacer « \(find) » par « \(with) » : \(field.name)")
        }
    }

    /// Vrai si les réglages de l'action sont utilisables (une expression régulière doit se compiler).
    public var isValid: Bool {
        switch self {
        case .replace(_, let find, _, let isRegex, let caseSensitive):
            guard !find.isEmpty else { return false }
            return !isRegex || (try? NSRegularExpression(pattern: find, options: caseSensitive ? [] : [.caseInsensitive])) != nil
        case .titleCase(let fields): return !fields.isEmpty
        case .mergeGenres(let renames): return !renames.isEmpty
        default: return true
        }
    }

    /// Le morceau après l'action. Le même morceau, sans rien changer, si elle n'a rien à y faire.
    public func applied(to track: Track) -> Track {
        var track = track
        switch self {
        case .extractFeaturing: Self.extractFeaturing(&track)
        case .extractRemixer: Self.extractRemixer(&track)
        case .extractMixName: Self.extractMixName(&track)
        case .titleCase(let fields):
            for field in fields { if let text = field.value(of: track) { field.set(TextRules.titleCased(text), on: &track) } }
        case .trimSpaces: Self.trimSpaces(&track)
        case .removeAds: Self.removeAds(&track)
        case .mergeGenres(let renames): Self.mergeGenres(renames, &track)
        case .replace(let field, let find, let with, let isRegex, let caseSensitive):
            guard let text = field.value(of: track), !find.isEmpty,
                  let result = TextRules.replace(find, with: with, in: text, isRegex: isRegex, caseSensitive: caseSensitive)
            else { break }
            field.set(result, on: &track)
        }
        return track
    }

    // MARK: - Invités, remixeur, version

    private static func extractFeaturing(_ track: inout Track) {
        var guests: [String] = []
        let cleanTitle = TextRules.extract(from: track.title, into: &guests, group: TextRules.featuringGroup, plain: TextRules.featuringRegex)
        if let cleanTitle { track.title = cleanTitle }
        if let artist = track.artist,
           let clean = TextRules.extract(from: artist, into: &guests, group: TextRules.featuringGroup, plain: TextRules.featuringRegex) {
            track.artist = clean
        }
        track.featuring = TextRules.merged(track.featuring, guests)
    }

    private static func extractRemixer(_ track: inout Track) {
        var remixers: [String] = []
        if let clean = TextRules.extract(from: track.title, into: &remixers, group: TextRules.remixerGroup, plain: nil) {
            track.title = clean
        }
        track.remixer = TextRules.merged(track.remixer, remixers)
    }

    private static func extractMixName(_ track: inout Track) {
        // Une version déjà saisie et différente reste : le titre garde alors ce qu'il dit.
        var found: [String] = []
        guard let clean = TextRules.extract(from: track.title, into: &found, group: TextRules.mixNameGroup, plain: nil),
              let mix = TextRules.merged(nil, found) else { return }
        if let current = track.mixName, !current.isEmpty, current.caseInsensitiveCompare(mix) != .orderedSame { return }
        track.title = clean
        track.mixName = mix
    }

    // MARK: - Espaces, pubs, genres

    private static func trimSpaces(_ track: inout Track) {
        for field in CleanupField.allCases {
            guard let text = field.value(of: track) else { continue }
            field.set(TextRules.tidy(text, multiline: field == .comments, stripSeparators: false), on: &track)
        }
        // Les champs à soi et les paroles ne sont pas touchés : leur mise en forme est celle de l'utilisateur.
    }

    private static func removeAds(_ track: inout Track) {
        for field in [CleanupField.title, .comments] {
            guard let text = field.value(of: track) else { continue }
            field.set(TextRules.removingAds(from: text, multiline: field == .comments), on: &track)
        }
    }

    private static func mergeGenres(_ renames: [GenreRename], _ track: inout Track) {
        let table = Dictionary(renames.map { ($0.from.trimmingCharacters(in: .whitespaces).lowercased(), $0.to) }, uniquingKeysWith: { first, _ in first })
        let genres = Track.genres(in: track.genre)
        guard genres.contains(where: { table[$0.lowercased()] != nil }) else { return }
        track.genre = Track.genreText(genres.map { table[$0.lowercased()] ?? $0 })
    }
}

/// Une suite d'actions nommée, gardée dans le catalogue.
public struct CleanupRecipe: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var actions: [CleanupAction]

    public init(id: UUID = UUID(), name: String, actions: [CleanupAction] = []) {
        self.id = id
        self.name = name
        self.actions = actions
    }

    /// Le morceau après toutes les actions, dans l'ordre. Une action dont les réglages sont inutilisables est sautée.
    public func applied(to track: Track) -> Track {
        actions.filter(\.isValid).reduce(track) { $1.applied(to: $0) }
    }
}

extension CleanupRecipe {
    /// Les morceaux que la recette change, avec leur état avant et après.
    public func changes(in tracks: [Int64: Track]) -> [Int64: (before: Track, after: Track)] {
        var changes: [Int64: (before: Track, after: Track)] = [:]
        for (row, track) in tracks {
            let after = applied(to: track)
            if after != track { changes[row] = (track, after) }
        }
        return changes
    }
}

// MARK: - Règles de texte

/// Les règles de texte partagées par les actions. Les expressions régulières sont compilées une fois.
enum TextRules {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let dashes = "-–—"

    // « feat. X », « ft. X », « featuring X » : le mot, puis au moins un espace.
    private static let featuringWord = "(?:feat\\.?|ft\\.?|featuring)"
    private static let featuringInside = regex("^\(featuringWord)\\s+(.+)$")
    /// « feat. X » sans parenthèses : de l'espace qui précède jusqu'à un crochet, un tiret entouré d'espaces ou la fin.
    static let featuringRegex = regex("\\s+\(featuringWord)\\s+([^()\\[\\]]+?)(?=\\s+[\(dashes)]\\s|\\s*[(\\[]|$)")
    private static let remixInside = regex("^(.+?)\\s+(?:remix|rmx)$")
    /// Les mots qui décrivent une version et non une personne : « Club Remix » n'a pas de remixeur.
    private static let notAPerson: Set<String> = ["club", "radio", "extended", "original", "dub", "vocal", "instrumental", "acoustic",
                                                  "official", "short", "long", "full", "main", "vip", "new", "old", "re", "the"]
    private static let mixNames: Set<String> = [
        "original mix", "extended mix", "extended version", "extended", "radio edit", "radio mix", "radio version",
        "club mix", "club edit", "club version", "dub", "dub mix", "dub version", "instrumental", "instrumental mix",
        "vocal mix", "vocal version", "album version", "album mix", "short mix", "long mix", "vip mix", "main mix",
        "original version", "edit", "a cappella", "acapella", "acoustic version",
    ]

    static func featuringGroup(_ inside: String) -> String? { firstGroup(featuringInside, in: inside) }

    static func remixerGroup(_ inside: String) -> String? {
        guard let name = firstGroup(remixInside, in: inside) else { return nil }
        let words = name.lowercased().split(separator: " ").map(String.init)
        return words.allSatisfy(notAPerson.contains) ? nil : name
    }

    static func mixNameGroup(_ inside: String) -> String? {
        let name = collapsed(inside)
        return mixNames.contains(name.lowercased()) ? name : nil
    }

    private static func firstGroup(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), let group = Range(match.range(at: 1), in: text) else { return nil }
        let value = collapsed(String(text[group]))
        return value.isEmpty ? nil : value
    }

    private static let bracketGroup = try! NSRegularExpression(pattern: "\\s*[(\\[]([^()\\[\\]]*)[)\\]]")
    private static let dashSuffix = try! NSRegularExpression(pattern: "\\s+[\(dashes)]\\s+([^()\\[\\]]+)$")

    /// Sort de `text` les groupes entre parenthèses ou crochets, puis le suffixe après un tiret, puis (si `plain`)
    /// les occurrences sans parenthèses, quand `group` reconnaît leur contenu. Les valeurs trouvées s'ajoutent à `found`.
    /// Rend le texte nettoyé, ou `nil` si rien n'a été trouvé ou si le texte serait vide.
    static func extract(from text: String, into found: inout [String], group: (String) -> String?, plain: NSRegularExpression?) -> String? {
        var values: [String] = []
        var result = text
        // Groupes entre parenthèses ou crochets, de la fin au début pour garder les positions.
        for match in bracketGroup.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let inner = Range(match.range(at: 1), in: result), let whole = Range(match.range, in: result),
                  let value = group(String(result[inner])) else { continue }
            values.insert(value, at: 0)
            result.replaceSubrange(whole, with: " ")
        }
        if let match = dashSuffix.firstMatch(in: result, range: NSRange(result.startIndex..., in: result)),
           let inner = Range(match.range(at: 1), in: result), let whole = Range(match.range, in: result),
           let value = group(String(result[inner])) {
            values.append(value)
            result.replaceSubrange(whole, with: "")
        }
        if let plain {
            for match in plain.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let inner = Range(match.range(at: 1), in: result), let whole = Range(match.range, in: result) else { continue }
                values.insert(collapsed(String(result[inner])), at: 0)
                result.replaceSubrange(whole, with: " ")
            }
        }
        guard !values.isEmpty else { return nil }
        let clean = tidy(result, multiline: false) ?? ""
        guard !clean.isEmpty else { return nil }
        found.append(contentsOf: values)
        return clean
    }

    /// Ajoute `new` à une liste « A, B » sans doublon (sans tenir compte de la casse). `nil` si la liste reste vide.
    /// La liste déjà saisie est gardée telle quelle ; un nom dont toutes les personnes y sont déjà (« X » dans
    /// « X, Zoë & 東京 ») n'est pas ajouté.
    static func merged(_ current: String?, _ new: [String]) -> String? {
        guard !new.isEmpty else { return current }
        var names = (current ?? "").isEmpty ? [] : [current!]
        var known = Set(names.flatMap(people).map { $0.lowercased() })
        for name in new {
            let parts = people(in: name)
            let missing = parts.filter { !known.contains($0.lowercased()) }
            guard !missing.isEmpty else { continue }
            // Tout le groupe est nouveau : il garde sa forme (« A & B ») ; sinon, seules les personnes qui manquent.
            names.append(contentsOf: missing.count == parts.count ? [name] : missing)
            known.formUnion(missing.map { $0.lowercased() })
        }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    /// Les personnes d'une liste « A, B & C », « A and B », « A x B », « A; B », telles qu'écrites. « & » et « + »
    /// séparent seulement entourés d'espaces : « A+ » ou « A&B » sont un seul nom.
    private static func people(in list: String) -> [String] {
        list.replacingOccurrences(of: #"\s*[,;]\s*|\s+[&+]\s+|\s+(?:and|et|x|vs\.?|feat\.?|ft\.?)\s+"#, with: "\u{1F}",
                                  options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1F}")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: Espaces

    private static let spaces = try! NSRegularExpression(pattern: "[ \\t\\x{00A0}\\x{2009}\\x{200A}\\x{3000}]+")
    private static let emptyBrackets = try! NSRegularExpression(pattern: "\\s*[(\\[]\\s*[)\\]]")

    static func collapsed(_ text: String) -> String {
        spaces.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Espaces en double et autour retirés, parenthèses vides retirées, tiret orphelin au début ou à la fin retiré.
    /// `nil` quand le texte devient vide.
    static func tidy(_ text: String, multiline: Bool, stripSeparators: Bool = true) -> String? {
        func tidyLine(_ line: String) -> String {
            var line = line
            if stripSeparators { line = emptyBrackets.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "") }
            line = collapsed(line)
            guard stripSeparators else { return line }
            let separators = CharacterSet(charactersIn: dashes + "|:").union(.whitespaces)
            return line.trimmingCharacters(in: separators)
        }
        let result = multiline
            ? text.components(separatedBy: .newlines).map(tidyLine).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            : tidyLine(text)
        return result.isEmpty ? nil : result
    }

    // MARK: Pubs

    private static let urls = regex("(?:https?://|www\\.)[^\\s)\\]]+")
    private static let domains = regex("(?<![\\w@.-])(?:[\\w-]+\\.)+(?:com|net|org|info|biz|ru|ws|cc|eu|io|fm)(?![\\w])(?:/[^\\s)\\]]*)?")
    private static let adPhrases = regex("(?<![\\p{L}\\p{N}])(?:free\\s+download|free\\s+dl|free\\s+dl\\s+link|out\\s+now|buy\\s+on\\s+beatport|buy\\s+on\\s+bandcamp)(?![\\p{L}\\p{N}])!*")

    /// Le texte sans adresses ni pubs. Si tout y passe pour un titre, `nil` côté appelant : voir `CleanupField.set`.
    static func removingAds(from text: String, multiline: Bool) -> String? {
        var result = text
        for regex in [urls, domains, adPhrases] {
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: " ")
        }
        return tidy(result, multiline: multiline)
    }

    // MARK: Chercher / remplacer

    /// Le texte après remplacement, ou `nil` si l'expression est invalide.
    static func replace(_ find: String, with replacement: String, in text: String, isRegex: Bool, caseSensitive: Bool) -> String? {
        if isRegex {
            guard let regex = try? NSRegularExpression(pattern: find, options: caseSensitive ? [] : [.caseInsensitive]) else { return nil }
            return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return text.replacingOccurrences(of: find, with: replacement, options: caseSensitive ? [] : [.caseInsensitive])
    }

    // MARK: Casse

    private static let lowercaseWords: Set<String> = ["a", "an", "and", "or", "of", "the", "vs", "de", "du", "des", "et", "feat", "ft", "featuring"]
    private static let uppercaseWords: Set<String> = ["dj", "mc", "vip", "uk", "usa", "nyc", "tv"]

    /// « Titre Comme Ça ». Gardés tels quels : les sigles déjà en majuscules (« UK », « NYC ») et les mots à majuscule
    /// au milieu (« DeadMau5 »). Toujours en majuscules : DJ, MC, VIP… En minuscules sauf en tête de texte ou de
    /// parenthèse : and, or, of, the, vs, de, du, des, et, feat, ft. Un texte entièrement en majuscules est converti
    /// en entier (seuls DJ, MC… y restent en majuscules).
    static func titleCased(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        let allCaps = !letters.isEmpty && letters.allSatisfy(\.isUppercase)
        var result = ""
        var word = ""
        var atStart = true
        func flush() {
            guard !word.isEmpty else { return }
            result += cased(word, atStart: atStart, allCaps: allCaps)
            word = ""
            atStart = false
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                word.append(character)
            } else {
                flush()
                result.append(character)
                // Une parenthèse, un tiret ou deux points rouvrent un début de texte.
                if "([-–—:".contains(character) { atStart = true }
            }
        }
        flush()
        return result
    }

    private static func cased(_ word: String, atStart: Bool, allCaps: Bool) -> String {
        let lower = word.lowercased()
        if uppercaseWords.contains(lower) { return word.uppercased() }
        let letters = word.filter(\.isLetter)
        if !allCaps {
            // Sigle (« UK », « 3D ») ou majuscule au milieu (« iPhone », « DeadMau5 ») : gardé.
            if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return word }
            if letters.dropFirst().contains(where: \.isUppercase) { return word }
        }
        if !atStart, lowercaseWords.contains(lower) { return lower }
        guard let first = lower.first else { return word }
        return first.uppercased() + lower.dropFirst()
    }
}
