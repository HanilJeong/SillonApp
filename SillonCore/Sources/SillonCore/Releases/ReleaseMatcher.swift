import Foundation

/// Rapproche ce que l'on a (des fichiers, un nom d'album) de ce que les sources décrivent.
/// Des fonctions pures : rien n'est lu ni écrit ici.
public enum ReleaseMatcher {
    /// Ce que l'on sait d'un morceau de la bibliothèque pour le reconnaître dans une fiche.
    public struct File: Hashable, Sendable {
        public var row: Int64
        public var title: String
        public var trackNumber: Int?
        public var discNumber: Int?
        public var duration: TimeInterval?

        public init(row: Int64, title: String, trackNumber: Int? = nil, discNumber: Int? = nil, duration: TimeInterval? = nil) {
            self.row = row
            self.title = title
            self.trackNumber = trackNumber
            self.discNumber = discNumber
            self.duration = duration
        }
    }

    /// En dessous de cette ressemblance, un fichier et une piste ne sont pas associés d'office.
    static let threshold = 0.5

    /// Pour chaque piste de la fiche, le fichier qui lui ressemble le plus (`nil` : aucun). Un fichier ne sert qu'une fois.
    public static func assign(_ files: [File], to tracks: [ReleaseTrack]) -> [Int64?] {
        var pairs: [(score: Double, track: Int, file: Int)] = []
        for (trackIndex, track) in tracks.enumerated() {
            for (fileIndex, file) in files.enumerated() {
                let score = score(file, track)
                if score >= threshold { pairs.append((score, trackIndex, fileIndex)) }
            }
        }
        var result = [Int64?](repeating: nil, count: tracks.count)
        var usedFiles: Set<Int> = []
        // Les paires les plus sûres d'abord ; à égalité, dans l'ordre du disque.
        for pair in pairs.sorted(by: { ($0.score, -$0.track, -$0.file) > ($1.score, -$1.track, -$1.file) }) {
            guard result[pair.track] == nil, !usedFiles.contains(pair.file) else { continue }
            result[pair.track] = files[pair.file].row
            usedFiles.insert(pair.file)
        }
        return result
    }

    /// De 0 à 1 : à quel point ce fichier est cette piste. Le titre compte le plus, puis la durée, puis le numéro.
    static func score(_ file: File, _ track: ReleaseTrack) -> Double {
        let title = titleSimilarity(file.title, track.title)
        var duration = 0.5
        if let a = file.duration, let b = track.duration {
            switch abs(a - b) {
            case ...2: duration = 1
            case ...5: duration = 0.7
            case ...15: duration = 0.3
            default: duration = 0
            }
        }
        var number = 0.5
        if let fileNumber = file.trackNumber {
            number = fileNumber == track.number && (file.discNumber ?? 1) == track.disc ? 1 : 0
        }
        return title * 0.55 + duration * 0.25 + number * 0.2
    }

    /// Range les sorties trouvées, la plus probable en tête. À égalité, l'ordre d'arrivée est gardé.
    public static func rank(_ candidates: [ReleaseCandidate], artist: String?, album: String, year: Int?, trackCount: Int) -> [ReleaseCandidate] {
        func score(_ candidate: ReleaseCandidate) -> Double {
            var score = similarity(album, candidate.title) * 0.5
            if let artist, !artist.isEmpty { score += similarity(artist, candidate.artist) * 0.2 }
            // Discogs ne donne pas le nombre de pistes à la recherche : ni avantage ni pénalité.
            if let count = candidate.trackCount { score += count == trackCount ? 0.2 : 0 } else { score += 0.1 }
            if let year, candidate.year == year { score += 0.1 }
            return score
        }
        return candidates.enumerated().map { ($0.offset, score($0.element), $0.element) }
            .sorted { ($0.1, -$0.0) > ($1.1, -$1.0) }.map(\.2)
    }

    // MARK: Ressemblance des textes

    /// Le titre d'un fichier mal tagué porte souvent son numéro ou son artiste (« 03 - Artiste - Titre ») :
    /// on compare aussi ce qui suit le dernier tiret.
    public static func titleSimilarity(_ fileTitle: String, _ trackTitle: String) -> Double {
        var best = similarity(fileTitle, trackTitle)
        if let dash = fileTitle.range(of: " - ", options: .backwards) {
            best = max(best, similarity(String(fileTitle[dash.upperBound...]), trackTitle))
        }
        return best
    }

    /// De 0 (rien de commun) à 1 (même texte), sans tenir compte de la casse, des accents ni de la ponctuation.
    static func similarity(_ a: String, _ b: String) -> Double {
        let a = Array(normalized(a)), b = Array(normalized(b))
        guard !a.isEmpty, !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1 : 0 }
        if a == b { return 1 }
        // Distance d'édition : le nombre de lettres à changer pour passer de l'un à l'autre.
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    /// En minuscules, sans accents, sans numéro de piste en tête, sans « (Original Mix) », lettres et chiffres seulement.
    static func normalized(_ text: String) -> String {
        var text = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        text = text.replacingOccurrences(of: #"^\s*\d{1,3}\s*[-._)]\s*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[(\[]\s*original( mix| version)?\s*[)\]]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&", with: " and ")
        return text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}
