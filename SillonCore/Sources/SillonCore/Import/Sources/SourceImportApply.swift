import Foundation
import GRDB

extension SourceImport {
    /// Ce qu'a donné l'ajout d'un import à la bibliothèque.
    public struct ApplyReport: Sendable {
        /// Le dossier de la colonne de gauche qui contient les playlists importées.
        public var folderID: Playlist.ID
        /// De quoi annuler la création des playlists (les morceaux ajoutés restent).
        public var undo: PlaylistsSnapshot
        public var playlists = 0
        /// Morceaux de la source, playlists ou non.
        public var tracks = 0
        /// Morceaux retrouvés dans la bibliothèque.
        public var matched = 0
        /// Ce que la porte d'entrée de la musique a fait des fichiers absents de la bibliothèque.
        public var music = MusicImporter.Report()
        /// Morceaux dont le fichier manque et qu'aucun morceau de la bibliothèque ne remplace.
        public var notFound: [String] = []
        /// L'import a été arrêté pendant la copie : les morceaux déjà ajoutés restent, les playlists ne sont
        /// pas créées. Le relancer reprend où il s'est arrêté.
        public var wasStopped = false
        /// Morceaux qui ont reçu des cues ou une grille de la source (rekordbox).
        public var cueTracks = 0
        /// Entrées de la source avec cues ou grille mises de côté (`cueStash`) : pas de morceau certain.
        public var cuesSetAside = 0
        /// Morceaux ajoutés par cet import dont le fichier est resté où il est, relié sans copie (`mode` `.inPlace`).
        public var linkedInPlace = 0
        /// Fichiers laissés de côté en mode `.inPlace` : aucun dossier ne peut les recevoir (directement dans le dossier
        /// de départ ou à la racine d'un disque), ou fichier découpé (feuille cue, musiques de jeux) sans emplacement où le copier.
        public var notPlaced: [URL] = []
        /// Fichiers découpés (feuille cue, plusieurs musiques de jeux) : ils ne se relient pas tels quels, ils sont copiés comme avant.
        public var splitCopied = 0
    }

    public enum ApplyError: Error, LocalizedError {
        /// Une copie demandée, et aucun emplacement où copier.
        case noDestination

        public var errorDescription: String? { localized("Aucun emplacement où copier la musique.") }
    }

    /// Ajoute à la bibliothèque la collection et les playlists d'un import ; les playlists arrivent dans un
    /// nouveau dossier `name`, à l'identique (contenu, ordre, sous-dossiers).
    ///
    /// Chaque morceau est d'abord cherché dans la bibliothèque (son fichier, ou le même titre, artiste
    /// et durée) ; les fichiers qui n'y sont pas passent par la porte d'entrée habituelle et sont copiés
    /// dans `Sillon/Musique/`. Un morceau introuvable est noté et laissé de côté.
    ///
    /// Note, écoutes, dernière écoute et commentaire de la source ne remplissent que ce qui est vide dans
    /// la bibliothèque (`software` : le nom du logiciel d'origine, noté au registre ; `name` à défaut) ; la date d'ajout de la source ne vaut que pour les morceaux ajoutés par cet import.
    ///
    /// Les cues et grilles de la source (`result.cueEntries`) ont leur propre passage : rattachés seulement quand le
    /// morceau est certain (`Catalog.cueTargets`), mis de côté sinon, en une transaction, après une copie du catalogue
    /// dans `backups`.
    ///
    /// `mode` : `.copy` (comme ci-dessus) ou `.inPlace` : les fichiers restent où ils sont, chacun est relié à l'emplacement
    /// de son dossier (voir `InPlaceImport.place`), sans rien copier ni créer de `Musique/`. Seuls les fichiers découpés
    /// (feuille cue, plusieurs musiques de jeux) sont copiés dans `locationFolder`, s'il y en a un. `.move` se comporte
    /// comme `.copy` : l'import ne déplace jamais rien. `locationFolder` et `location` ne sont indispensables qu'en copie.
    public static func apply(
        _ result: Result, named name: String, software: String? = nil, into locationFolder: URL?, location: MusicLocation?, catalog: Catalog,
        mode: FileAdoption.Mode = .copy, roots: InPlaceRoots = InPlaceRoots(),
        backups: URL? = nil, progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> ApplyReport {
        let inPlace = mode == .inPlace
        let known = try catalog.knownLocations()
        var rows: [Track.ID: Int64] = [:]
        var toAdd: [(track: Track, file: URL)] = []

        // 1. Ce que la bibliothèque a déjà : le fichier lui-même, ou le même morceau.
        for track in result.library.tracks {
            if let file = track.sourceLocation, let row = try catalog.trackRow(at: file, in: known) {
                rows[track.id] = row
            } else if let file = track.sourceLocation, FileManager.default.fileExists(atPath: file.path) {
                toAdd.append((track, file))
            } else if let row = try catalog.duplicates(of: track).keys.min() {
                rows[track.id] = row
            }
        }
        var report = ApplyReport(folderID: UUID(), undo: PlaylistsSnapshot(playlists: [], entries: []))
        report.tracks = result.library.tracks.count
        report.matched = rows.count
        // La date posée sur les morceaux ajoutés ici : elle les distingue de ceux que la bibliothèque avait déjà.
        let importDate = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down))

        // 2. Le reste entre par la porte habituelle, puis se retrouve par ses tags.
        if !toAdd.isEmpty {
            var linked: [URL: FileReference] = [:]
            var files = toAdd.map(\.file)
            if inPlace {
                // Les fichiers entiers restent où ils sont ; ceux qu'il faut découper sont copiés, s'il y a où.
                let split = files.filter(MusicImporter.isSplit)
                let placement = try InPlaceImport.place(files.filter { !MusicImporter.isSplit($0) }, catalog: catalog, roots: roots)
                linked = placement.linked
                report.notPlaced = placement.unplaced
                if locationFolder == nil || location == nil {
                    report.notPlaced += split
                } else {
                    report.splitCopied = split.count
                }
                let skipped = Set(report.notPlaced)
                files = files.filter { linked[$0] != nil || (MusicImporter.isSplit($0) && !skipped.contains($0)) }
            }
            guard inPlace || (locationFolder != nil && location != nil) else { throw ApplyError.noDestination }
            // En `.inPlace` sans emplacement (rien à copier), un dossier fictif ne sert qu'aux fichiers découpés : il n'y en a alors aucun.
            let copyFolder = locationFolder ?? FileManager.default.temporaryDirectory
            let copyLocation = location ?? MusicLocation(name: "")
            report.music = try await MusicImporter.add(files, into: copyFolder, location: copyLocation,
                                                       catalog: catalog, date: importDate, linked: linked, progress: progress)
            report.linkedInPlace = linked.keys.count { report.music.rows[$0] != nil }
            for (track, file) in toAdd {
                // Arrêt demandé : inutile de relire les tags de toute la liste.
                if Task.isCancelled { break }
                // La porte d'entrée sait quel morceau a reçu le fichier : les playlists suivent les cues. Les tags ne servent
                // que pour un fichier dont la destination exacte est inconnue.
                if let row = report.music.rows[file] { rows[track.id] = row; continue }
                guard let tagged = try? await TagReader.read(file) else { continue }
                if let row = try catalog.duplicates(of: tagged).keys.min() { rows[track.id] = row }
            }
        }
        // Le morceau qu'a reçu chaque fichier ajouté, d'après la porte d'entrée elle-même (pas d'après les tags).
        var addedRows: [Track.ID: Int64] = [:]
        for (track, file) in toAdd {
            if let row = report.music.rows[file] { addedRows[track.id] = row }
        }
        if Task.isCancelled {
            report.wasStopped = true
            // Les cues des fichiers déjà copiés sont rattachés maintenant : à la reprise, ces fichiers seront « déjà là »
            // et plus rien ne dirait quel morceau les a reçus. Les autres attendent la reprise, rien n'est mis de côté.
            try storeCues(result.cueEntries, addedRows: addedRows, catalog: catalog, backups: backups, settingAside: false, into: &report)
            return report
        }
        let notPlaced = Set(report.notPlaced.map { $0.resolvingSymlinksInPath().path })
        for track in result.library.tracks where rows[track.id] == nil {
            // Un fichier laissé de côté est compté à part (`notPlaced`), pas parmi les fichiers introuvables.
            if let file = track.sourceLocation, notPlaced.contains(file.resolvingSymlinksInPath().path) { continue }
            report.notFound.append([track.artist, track.title].compactMap { $0 }.joined(separator: " – "))
        }

        // 3. Ce que la source savait de chaque morceau (le premier venu, si deux mènent au même).
        var sources: [Int64: Track] = [:]
        for track in result.library.tracks {
            guard let row = rows[track.id], sources[row] == nil else { continue }
            if track.rating > 0 || track.playCount > 0 || track.lastPlayed != nil || track.dateAdded != nil || track.comments != nil {
                sources[row] = track
            }
        }
        let sourceByID = Dictionary(try catalog.tracks(rows: Array(sources.keys)).map { ($0.value.track.id, sources[$0.key]!) },
                                    uniquingKeysWith: { first, _ in first })
        // L'autre logiciel a déjà ces infos : ses fichiers laissés où ils sont ne sont pas réécrits pour elles.
        try catalog.edit(rows: Array(sources.keys), kind: .sourceImport, detail: ["software": software ?? name], inPlaceFiles: false) { track in
            guard let source = sourceByID[track.id] else { return }
            if track.rating == 0 { track.rating = source.rating }
            if track.playCount == 0 { track.playCount = source.playCount }
            if track.lastPlayed == nil { track.lastPlayed = source.lastPlayed }
            if track.comments?.isEmpty != false { track.comments = source.comments }
            if track.dateAdded == importDate, let date = source.dateAdded { track.dateAdded = date }
        }

        // 3 bis. Les cues et grilles : à part, car un morceau qui n'a que des cues est ignoré par l'étape 3.
        try storeCues(result.cueEntries, addedRows: addedRows, catalog: catalog, backups: backups, settingAside: true, into: &report)

        // 4. Les playlists, dans un dossier à part.
        let folder = try catalog.createPlaylist(named: name, isFolder: true)
        report.folderID = folder.id
        report.undo = folder.undo
        var ids: [Playlist.ID: Playlist.ID] = [:]
        // Un parent peut venir après ses enfants : on crée dans l'ordre de l'arbre.
        func create(childrenOf parent: Playlist.ID?) throws {
            for playlist in result.library.playlists where playlist.parentID == parent {
                let created = try catalog.createPlaylist(named: playlist.name, in: ids[parent ?? folder.id] ?? folder.id,
                                                         isFolder: playlist.kind == .folder).id
                ids[playlist.id] = created
                if case .list(let trackIDs) = playlist.kind {
                    try catalog.setEntries(trackIDs.compactMap { rows[$0] }, of: created)
                    report.playlists += 1
                } else {
                    try create(childrenOf: playlist.id)
                }
            }
        }
        try create(childrenOf: nil)
        return report
    }

    /// Rattache les cues des entrées dont le morceau est certain ; `settingAside` : met les autres de côté.
    private static func storeCues(_ entries: [SourceCueEntry], addedRows: [Track.ID: Int64], catalog: Catalog, backups: URL?,
                                  settingAside: Bool, into report: inout ApplyReport) throws {
        let targets = try catalog.cueTargets(for: entries, addedRows: addedRows)
        var attached: [(row: Int64, entry: SourceCueEntry)] = []
        var setAside: [(entry: SourceCueEntry, reason: CueStashReason)] = []
        for (entry, target) in zip(entries, targets) {
            switch target {
            case .track(let row): attached.append((row, entry))
            case .setAside(let reason): if settingAside { setAside.append((entry, reason)) }
            }
        }
        try catalog.storeSourceCues(attaching: attached, settingAside: setAside, backups: backups)
        report.cueTracks = attached.count { $0.entry.marks.hasMarks }
        report.cuesSetAside = setAside.count { $0.entry.marks.hasMarks }
    }
}

extension Catalog {
    /// Le morceau relié à ce fichier, s'il se trouve dans un des emplacements de la bibliothèque.
    func trackRow(at file: URL, in locations: [MusicLocation: URL]) throws -> Int64? {
        let path = file.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
        for (location, folder) in locations {
            let prefix = folder.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
            let base = prefix.hasSuffix("/") ? prefix : prefix + "/"
            guard path.hasPrefix(base) else { continue }
            // Le catalogue garde les accents tels que le disque les a écrits : composés ou non.
            let relative = String(path.dropFirst(base.count))
            if let row = try db.read({ db in
                try Int64.fetchOne(db, sql: """
                    SELECT trackFile.trackRowID FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                    WHERE location.id = ? AND trackFile.path IN (?, ?)
                    """, arguments: [location.id.uuidString, relative, relative.decomposedStringWithCanonicalMapping])
            }) { return row }
        }
        return nil
    }
}
