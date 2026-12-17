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
    }

    /// Ajoute à la bibliothèque la collection et les playlists d'un import ; les playlists arrivent dans un
    /// nouveau dossier `name`, à l'identique (contenu, ordre, sous-dossiers).
    ///
    /// Chaque morceau est d'abord cherché dans la bibliothèque (son fichier, ou le même titre, artiste
    /// et durée) ; les fichiers qui n'y sont pas passent par la porte d'entrée habituelle et sont copiés
    /// dans `Sillon/Musique/`. Un morceau introuvable est noté et laissé de côté.
    ///
    /// Note, écoutes, dernière écoute et commentaire de la source ne remplissent que ce qui est vide dans
    /// la bibliothèque ; la date d'ajout de la source ne vaut que pour les morceaux ajoutés par cet import.
    public static func apply(
        _ result: Result, named name: String, into locationFolder: URL, location: MusicLocation, catalog: Catalog,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> ApplyReport {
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
            report.music = try await MusicImporter.add(toAdd.map(\.file), into: locationFolder, location: location,
                                                       catalog: catalog, date: importDate, progress: progress)
            for (track, file) in toAdd {
                // Arrêt demandé : inutile de relire les tags de toute la liste.
                if Task.isCancelled { break }
                guard let tagged = try? await TagReader.read(file) else { continue }
                if let row = try catalog.duplicates(of: tagged).keys.min() { rows[track.id] = row }
            }
        }
        if Task.isCancelled {
            report.wasStopped = true
            return report
        }
        for track in result.library.tracks where rows[track.id] == nil {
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
        try catalog.edit(rows: Array(sources.keys)) { track in
            guard let source = sourceByID[track.id] else { return }
            if track.rating == 0 { track.rating = source.rating }
            if track.playCount == 0 { track.playCount = source.playCount }
            if track.lastPlayed == nil { track.lastPlayed = source.lastPlayed }
            if track.comments?.isEmpty != false { track.comments = source.comments }
            if track.dateAdded == importDate, let date = source.dateAdded { track.dateAdded = date }
        }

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
