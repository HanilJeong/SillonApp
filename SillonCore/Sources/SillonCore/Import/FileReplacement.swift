import Foundation
import GRDB

/// Donne à un morceau un autre fichier : une version sans perte d'un MP3, un fichier réparé…
///
/// Le morceau reste le même : ses playlists, ses notes, ses compteurs et son BPM ne bougent pas.
/// Le nouveau fichier reçoit les infos du catalogue et la pochette de l'ancien ; l'ancien part dans `Archive/`.
public enum FileReplacement {

    /// Ce que Sillon pense d'un nouveau fichier.
    public enum Verdict: Sendable, Equatable {
        /// Meilleur que le fichier actuel (ou le morceau n'en avait pas) : proposé d'office.
        case better
        /// Pas meilleur que le fichier actuel : possible, mais pas proposé d'office.
        case notBetter
        /// La durée ne colle pas (autre version, autre montage ?) : possible, pas proposé d'office.
        case durationDiffers(seconds: Int)
        /// Un autre fichier du lot vise le même morceau, en meilleur.
        case alsoInBatch
        /// Aucun morceau de la bibliothèque ne correspond.
        case noMatch
        /// Le fichier actuel est sur un disque débranché.
        case unreachable
        /// C'est déjà le fichier du morceau.
        case sameFile

        /// Le remplacement peut être fait.
        public var isPossible: Bool {
            switch self {
            case .better, .notBetter, .durationDiffers, .alsoInBatch: true
            case .noMatch, .unreachable, .sameFile: false
            }
        }
    }

    /// Un nouveau fichier et le morceau qu'il remplacerait.
    public struct Proposal: Identifiable, Sendable {
        public var id: URL { file }
        public let file: URL
        public let quality: AudioQuality
        /// La durée du nouveau fichier, en secondes.
        public let duration: Double?
        /// Les morceaux qui recevront ce fichier (le même enregistrement peut être sur un album et une compilation) ; vide si aucun.
        public let rows: [Int64]
        /// Le premier de ces morceaux, pour l'affichage.
        public let current: StoredTrack?
        /// La qualité du fichier actuel, s'il y en a un et qu'il est lisible.
        public let currentQuality: AudioQuality?
        public internal(set) var verdict: Verdict
    }

    public struct Scan: Sendable {
        public var proposals: [Proposal] = []
        /// Fichiers qui ne sont pas du son lisible.
        public var unreadable: [URL] = []
    }

    public enum ReplacementError: Error, LocalizedError {
        case noTrack

        public var errorDescription: String? { localized("Le morceau à remplacer n'est plus dans la bibliothèque.") }
    }

    // MARK: - Trouver les correspondances

    /// Cherche, pour chaque fichier, le morceau de la bibliothèque qu'il remplacerait :
    /// même titre et même artiste (sans tenir compte de la casse, des accents, de « Original Mix »
    /// ni des « feat. »), et la durée la plus proche.
    public static func scan(
        _ files: [URL], catalog: Catalog, locations: [MusicLocation.ID: URL],
        progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> Scan {
        let index = Dictionary(grouping: try catalog.matchingIndex()) { normalized($0.title) }
        var scan = Scan()
        for (number, file) in files.enumerated() {
            progress(number, files.count)
            guard let tags = try? await TagReader.read(file), let quality = try? AudioQuality(file: file) else {
                scan.unreadable.append(file)
                continue
            }
            let artist = normalized(tags.artist ?? "")
            let candidates = (index[normalized(tags.title)] ?? []).filter { artistsMatch(artist, normalized($0.artist)) }
            scan.proposals.append(try proposal(file: file, quality: quality, duration: tags.duration,
                                               candidates: candidates.map { ($0.row, $0.duration) }, forced: false,
                                               catalog: catalog, locations: locations))
        }
        progress(files.count, files.count)
        settleConflicts(&scan.proposals)
        return scan
    }

    /// Ce que donnerait `file` à la place du fichier d'un morceau choisi à la main.
    public static func proposal(for file: URL, row: Int64, catalog: Catalog, locations: [MusicLocation.ID: URL]) async throws -> Proposal? {
        guard let tags = try? await TagReader.read(file), let quality = try? AudioQuality(file: file) else { return nil }
        let duration = try catalog.tracks(rows: [row])[row]?.track.duration
        return try proposal(file: file, quality: quality, duration: tags.duration, candidates: [(row, duration)],
                            forced: true, catalog: catalog, locations: locations)
    }

    private static func proposal(
        file: URL, quality: AudioQuality, duration: Double?, candidates: [(row: Int64, duration: Double?)], forced: Bool,
        catalog: Catalog, locations: [MusicLocation.ID: URL]
    ) throws -> Proposal {
        func gap(_ other: Double?) -> Double {
            guard let duration, let other else { return 0 }
            return abs(duration - other)
        }
        let closest = candidates.min { gap($0.duration) < gap($1.duration) }
        guard let closest else {
            return Proposal(file: file, quality: quality, duration: duration, rows: [], current: nil, currentQuality: nil, verdict: .noMatch)
        }
        // Tous les morceaux de même durée reçoivent le fichier ; sinon, seulement le plus proche.
        let close = candidates.filter { gap($0.duration) <= 2 }.map(\.row)
        let rows = forced || close.isEmpty ? [closest.row] : close
        let stored = try catalog.tracks(rows: rows)
        let current = stored[rows[0]]
        let currentFile = current?.file.flatMap { reference in locations[reference.locationID].map { $0.appending(path: reference.path) } }
        let currentQuality = currentFile.flatMap { try? AudioQuality(file: $0) }

        let verdict: Verdict
        if rows.contains(where: { stored[$0]?.file.map { locations[$0.locationID] == nil } ?? false }) {
            verdict = .unreachable
        } else if rows.contains(where: { row in
            stored[row]?.file.flatMap { reference in locations[reference.locationID]?.appending(path: reference.path) }?
                .standardizedFileURL == file.standardizedFileURL
        }) {
            verdict = .sameFile
        } else if gap(closest.duration) > 2 {
            verdict = .durationDiffers(seconds: Int(gap(closest.duration).rounded()))
        } else if current?.file != nil, let currentQuality, !quality.isBetter(than: currentQuality) {
            verdict = .notBetter
        } else {
            verdict = .better
        }
        return Proposal(file: file, quality: quality, duration: duration, rows: rows, current: current,
                        currentQuality: currentQuality, verdict: verdict)
    }

    /// Deux fichiers du lot pour un même morceau : seul le meilleur reste proposé d'office.
    private static func settleConflicts(_ proposals: inout [Proposal]) {
        func rank(_ quality: AudioQuality) -> (Int, Int, Double, Int) {
            (quality.isLossless ? 1 : 0, quality.bitDepth, quality.sampleRate, quality.bitRate)
        }
        var claims: [Int64: [Int]] = [:]
        for (index, proposal) in proposals.enumerated() where proposal.verdict.isPossible {
            for row in proposal.rows { claims[row, default: []].append(index) }
        }
        for indices in claims.values where indices.count > 1 {
            let best = indices.max { first, second in
                let a = proposals[first], b = proposals[second]
                if (a.verdict == .better) != (b.verdict == .better) { return b.verdict == .better }
                return rank(a.quality) < rank(b.quality)
            }
            for index in indices where index != best { proposals[index].verdict = .alsoInBatch }
        }
    }

    /// Un titre ou un nom d'artiste réduit à l'essentiel pour comparer : sans casse ni accents,
    /// sans « (Original Mix) » ni « feat. … », sans ponctuation ni espaces.
    static func normalized(_ text: String) -> String {
        var text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        text = text.replacing(/\s*[\(\[]\s*original(\s+mix)?\s*[\)\]]/, with: "")
        text = text.replacing(/\s+-\s+original(\s+mix)?\s*$/, with: "")
        text = text.replacing(/\s*[\(\[]?\s*(feat\.?|ft\.?|featuring)\s.*$/, with: "")
        text = text.replacingOccurrences(of: "&", with: " and ")
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// Deux artistes normalisés désignent les mêmes : identiques, l'un contenant l'autre
    /// (« Artiste » et « Artiste et Autre »), ou l'un des deux inconnu.
    static func artistsMatch(_ first: String, _ second: String) -> Bool {
        if first.isEmpty || second.isEmpty || first == second { return true }
        return min(first.count, second.count) >= 3 && (first.contains(second) || second.contains(first))
    }

    // MARK: - Remplacer

    /// Range `file` dans la bibliothèque et en fait le fichier des morceaux `rows`. Rend sa place.
    ///
    /// - Le nouveau fichier reçoit les infos du catalogue et la pochette de l'ancien (s'il en avait une).
    /// - `convertForCDJ` : un FLAC, un ALAC, un WAV ou un fichier haute résolution devient un AIFF
    ///   que lisent toutes les CDJ, jusqu'à la CDJ-2000 d'origine. Le fichier d'origine ne bouge jamais.
    /// - L'ancien fichier part dans `Archive/` quand plus aucun morceau ne s'en sert et qu'il est dans
    ///   cet emplacement ; ailleurs (une clé, un autre disque), il reste où il est.
    @discardableResult
    public static func replace(
        rows: [Int64], with file: URL, convertForCDJ: Bool,
        into locationFolder: URL, location: MusicLocation, catalog: Catalog,
        locations: [MusicLocation.ID: URL], usedPaths: inout Set<String>
    ) async throws -> FileReference {
        let stored = try catalog.tracks(rows: rows)
        guard let first = rows.lazy.compactMap({ stored[$0] }).first else { throw ReplacementError.noTrack }
        let track = first.track

        var fileExtension = file.pathExtension.lowercased()
        var convert = false
        if convertForCDJ, let quality = try? AudioQuality(file: file), let codec = AudioCodec(file: file, quality: quality),
           case .convert = BatchConverter.decision(codec: codec, quality: quality, target: .cdj) {
            convert = true
            fileExtension = ConversionTarget.cdj.fileExtension
        }

        let artist = track.albumArtist ?? (track.isCompilation ? "Compilations" : track.artist)
        let folder = [LocationFolder.music, FileAdoption.folderName(artist, fallback: "Artiste inconnu"),
                      FileAdoption.folderName(track.album, fallback: "Album inconnu")].joined(separator: "/")
        // Le nouveau fichier prend le nom de l'ancien (« 01 Titre ») : la bibliothèque reste rangée pareil.
        let stem = first.file.map { (($0.path as NSString).lastPathComponent as NSString).deletingPathExtension }
            ?? file.deletingPathExtension().lastPathComponent
        let name = stem + "." + fileExtension
        let path = MusicImporter.freePath(folder + "/" + name, in: locationFolder, avoiding: usedPaths)
        let destination = locationFolder.appending(path: path)

        do {
            if convert {
                _ = try await BatchConverter.run(ConversionJob(source: file, track: track, destination: destination), target: .cdj)
            } else {
                try FileAdoption.clone(file, to: destination)
                try? TagWriter.write(track, to: destination)
            }
            // La pochette de l'ancien fichier ; à défaut, celle du nouveau, remise au format des CDJ si on convertit.
            let oldFile = first.file.flatMap { reference in locations[reference.locationID].map { $0.appending(path: reference.path) } }
            if let cover = oldFile.flatMap(ArtworkReader.cover(of:)) ?? (convertForCDJ ? ArtworkReader.cover(of: destination) : nil),
               let jpeg = CoverWriter.prepare(cover) {
                try? CoverWriter.write(jpeg, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        usedPaths.insert(path)

        let reference = FileReference(locationID: location.id, path: path)
        let oldFiles = Set(rows.compactMap { stored[$0]?.file })
        try catalog.setFiles(Dictionary(uniqueKeysWithValues: rows.map { ($0, reference) }))
        for old in oldFiles where old.locationID == location.id && old != reference {
            if try !catalog.isUsed(old) { try MusicImporter.archive(old, in: locationFolder) }
        }
        return reference
    }
}

extension Catalog {
    /// Titre, artiste et durée de chaque morceau, pour chercher des correspondances.
    func matchingIndex() throws -> [(row: Int64, title: String, artist: String, duration: Double?)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT rowID, title, COALESCE(artist, ''), duration FROM track").map {
                (row: $0[0], title: $0[1], artist: $0[2], duration: $0[3])
            }
        }
    }
}
