import Foundation
import GRDB

/// Où vont les cues d'une entrée d'un autre logiciel : un morceau sûr, ou la mise de côté.
enum CueTarget: Equatable {
    case track(Int64)
    case setAside(CueStashReason)
}

/// Compare des emplacements écrits par différents logiciels : encodage en pourcentage et `file://localhost/` déjà
/// retirés (`SourceImport.fileURL`), accents composés ou non, et casse comme le disque la traite.
struct PathMatcher {
    /// Des chemins et les morceaux qu'ils désignent, tels quels et sans casse.
    struct Index {
        private var exact: [String: Set<Int64>] = [:]
        private var folded: [String: Set<Int64>] = [:]

        mutating func insert(_ path: String, row: Int64) {
            exact[PathMatcher.exactKey(path), default: []].insert(row)
            folded[PathMatcher.foldedKey(path), default: []].insert(row)
        }

        func rows(at path: String, ignoringCase: Bool) -> Set<Int64> {
            ignoringCase ? folded[PathMatcher.foldedKey(path)] ?? [] : exact[PathMatcher.exactKey(path)] ?? []
        }
    }

    private var caseCache: [String: Bool] = [:]

    static func exactKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping
    }

    static func foldedKey(_ path: String) -> String {
        exactKey(path).folding(options: [.caseInsensitive], locale: nil)
    }

    /// Vrai si le disque de ce chemin ne distingue pas les majuscules (le cas par défaut sur Mac). Il est lu sur le
    /// plus proche dossier existant ; sans aucun dossier lisible, la casse compte (au pire, des cues mis de côté).
    mutating func ignoresCase(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent()
        var visited: [String] = []
        var result = false
        while true {
            let path = folder.path
            if let known = caseCache[path] {
                result = known
                break
            }
            visited.append(path)
            if FileManager.default.fileExists(atPath: path) {
                let sensitive = try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
                result = sensitive.map { !$0 } ?? false
                break
            }
            if path == "/" || path.isEmpty { break }
            folder = folder.deletingLastPathComponent()
        }
        for path in visited { caseCache[path] = result }
        return result
    }

    /// Deux noms de fichier identiques, accents composés ou non (et sans casse si `ignoringCase`).
    static func sameName(_ first: String, _ second: String, ignoringCase: Bool) -> Bool {
        ignoringCase ? foldedKey(first) == foldedKey(second) : exactKey(first) == exactKey(second)
    }
}

extension Catalog {

    /// Le morceau de chaque entrée, seulement quand c'est certain. Une entrée va à un morceau si une de ces règles
    /// le désigne, et un seul :
    /// 1. son emplacement est le fichier actuel du morceau ;
    /// 2. son emplacement est l'ancien emplacement du morceau (`sourceLocation`, iTunes), son fichier actuel porte
    ///    toujours le même nom et n'a jamais été remplacé ;
    /// 3. son fichier vient d'entrer par cet import et `addedRows` (ce que `MusicImporter` a dit) nomme son morceau ;
    /// 4. (réimport) le même emplacement de la même source a déjà été rattaché à ce morceau par un import précédent,
    ///    et son fichier n'a pas été remplacé depuis.
    ///
    /// Une entrée douteuse (`isDoubtful`) n'est jamais rattachée.
    ///
    /// Plusieurs morceaux désignés, ou plusieurs entrées pour un même morceau : rien n'est deviné, tout est mis de côté.
    func cueTargets(for entries: [SourceCueEntry], addedRows: [Track.ID: Int64]) throws -> [CueTarget] {
        guard !entries.isEmpty else { return [] }
        var matcher = PathMatcher()
        var current = PathMatcher.Index(), old = PathMatcher.Index()
        var previous: [String: PathMatcher.Index] = [:]
        var fileNames: [Int64: String] = [:]
        var replaced = Set<Int64>()

        let prefixes = Dictionary(try knownLocations().map { location, folder in
            (location.id.uuidString, folder.resolvingSymlinksInPath().path)
        }, uniquingKeysWith: { first, _ in first })
        try db.read { db in
            for row in try Row.fetchAll(db, sql: """
                SELECT trackFile.trackRowID, location.id, trackFile.path
                FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                """) {
                let trackRow: Int64 = row[0], locationID: String = row[1], path: String = row[2]
                fileNames[trackRow] = (path as NSString).lastPathComponent
                guard let prefix = prefixes[locationID] else { continue }
                current.insert((prefix.hasSuffix("/") ? prefix : prefix + "/") + path, row: trackRow)
            }
            for row in try Row.fetchAll(db, sql: "SELECT rowID, sourceLocation FROM track WHERE sourceLocation IS NOT NULL") {
                guard let url = SourceImport.fileURL(fromURLString: row[1]) else { continue }
                old.insert(url.standardizedFileURL.path, row: row[0])
            }
            replaced = Set(try Int64.fetchAll(db, sql: "SELECT DISTINCT trackRowID FROM trackEvent WHERE kind = ?",
                                              arguments: [TrackEvent.Kind.replaced.rawValue]))
            for row in try Row.fetchAll(db, sql: "SELECT trackRowID, source, location FROM sourceAnalysis WHERE location IS NOT NULL") {
                guard let url = SourceImport.fileURL(fromURLString: row[2]) else { continue }
                previous[row[1], default: PathMatcher.Index()].insert(url.standardizedFileURL.path, row: row[0])
            }
        }

        var targets: [CueTarget] = entries.map { entry in
            if entry.isDoubtful { return .setAside(.doubtfulEntry) }
            guard let location = entry.location, let url = SourceImport.fileURL(fromURLString: location) else {
                return .setAside(.unreadableLocation)
            }
            let ignoresCase = matcher.ignoresCase(url)
            let path = url.standardizedFileURL.path
            // 1. Le fichier actuel d'un morceau.
            var found = current.rows(at: url.standardizedFileURL.resolvingSymlinksInPath().path, ignoringCase: ignoresCase)
            // 2. L'ancien emplacement iTunes, le fichier n'ayant pas changé depuis.
            for row in old.rows(at: path, ignoringCase: ignoresCase) where !replaced.contains(row) {
                if let name = fileNames[row], PathMatcher.sameName(name, url.lastPathComponent, ignoringCase: ignoresCase) {
                    found.insert(row)
                }
            }
            // 3. Le fichier vient d'entrer, et la porte d'entrée sait quel morceau l'a reçu.
            if let id = entry.trackID, let row = addedRows[id] { found.insert(row) }
            // 4. Déjà rattaché depuis ce même emplacement, sauf si le fichier du morceau a été remplacé depuis : ce n'est
            //    plus le fichier des anciens cues, rien n'est deviné.
            for row in previous[entry.source]?.rows(at: path, ignoringCase: ignoresCase) ?? [] where !replaced.contains(row) {
                found.insert(row)
            }

            switch found.count {
            case 0: return .setAside(.noCertainTrack)
            case 1: return .track(found.first!)
            default: return .setAside(.severalTracks)
            }
        }

        // Deux entrées pour un même morceau : impossible de savoir laquelle est la bonne.
        var claims: [Int64: Int] = [:]
        for case .track(let row) in targets { claims[row, default: 0] += 1 }
        for index in targets.indices {
            if case .track(let row) = targets[index], claims[row, default: 0] > 1 { targets[index] = .setAside(.sharedTrack) }
        }
        return targets
    }
}
