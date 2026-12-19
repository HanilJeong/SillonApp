import Foundation

/// La porte d'entrée de la musique : tout fichier ajouté à la bibliothèque passe par ici,
/// qu'il soit glissé dans la fenêtre ou déposé dans le dossier « À importer ».
///
/// Le fichier est copié dans `Sillon/Musique/` : la bibliothèque garde sa propre copie
/// de tout, et l'original peut disparaître sans rien casser.
public enum MusicImporter {

    public struct Report: Sendable, Equatable {
        /// Nouveaux morceaux.
        public var added = 0
        /// Titres des morceaux déjà présents qui ont reçu un meilleur fichier.
        public var upgraded: [String] = []
        /// Titres des morceaux déjà présents dont le fichier avait disparu, et qui en retrouvent un.
        public var restored: [String] = []
        /// Fichiers laissés de côté : la bibliothèque a déjà ce morceau, en aussi bien ou en mieux.
        public var alreadyThere = 0
        /// Fichiers qui ne sont pas du son lisible.
        public var unreadable: [URL] = []
        /// Fichiers dont la bibliothèque n'a plus besoin : ajoutés, ou déjà présents.
        public var handled: [URL] = []
        /// Fichiers laissés tels quels : le morceau semble déjà là, mais son fichier est sur un disque
        /// non branché, donc impossible de dire lequel est le meilleur.
        public var uncertain: [URL] = []
        /// Le morceau qui a reçu chaque fichier, seulement quand c'est certain : un nouveau morceau, ou un seul morceau
        /// qui prend ce meilleur fichier. Pas pour une feuille cue ni un fichier de plusieurs musiques de jeux (plusieurs
        /// morceaux), ni pour un fichier laissé de côté. Sert à rattacher les cues d'un autre logiciel sans deviner.
        public var rows: [URL: Int64] = [:]
        /// Fichiers laissés tels quels : meilleurs que celui d'un morceau qui porte des cues rekordbox. Le remplacer
        /// décalerait peut-être les cues : cela passe par « Remplacer le fichier… », qui prévient.
        public var withCues: [URL] = []
    }

    /// Les fichiers audio parmi `sources` (des fichiers ou des dossiers, sous-dossiers compris).
    ///
    /// `cueSheets` : les feuilles cue en font partie, à la place des gros fichiers qu'elles découpent.
    public static func audioFiles(in sources: [URL], cueSheets: Bool = true) -> [URL] {
        var files: [URL] = []
        for source in sources {
            if (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                files += enumerator?.compactMap { $0 as? URL } ?? []
            } else {
                files.append(source)
            }
        }
        var cut = Set<URL>()
        if cueSheets {
            for cue in files where cue.pathExtension.lowercased() == "cue" {
                guard let sheet = CueSheet(contentsOf: cue) else { continue }
                cut.formUnion(sheet.audioFiles(besides: cue).values.map(\.standardizedFileURL))
            }
        }
        return files.filter {
            let fileExtension = $0.pathExtension.lowercased()
            if fileExtension == "cue" { return cueSheets }
            return TagReader.supportedExtensions.contains(fileExtension) && !cut.contains($0.standardizedFileURL)
        }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Les morceaux d'un fichier qui en contient plusieurs, écrits dans `scratch` : une feuille cue est découpée en
    /// un AIFF par morceau, un fichier de musiques de jeux est copié une fois par musique (« Jeu #03.nsf » joue la
    /// troisième). `originals` : les fichiers dont la bibliothèque n'aura plus besoin une fois les morceaux ajoutés.
    /// Tout autre fichier est rendu tel quel.
    static func pieces(of file: URL, scratch: URL) throws -> (pieces: [URL], originals: [URL]) {
        if file.pathExtension.lowercased() == "cue" {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let split = try CueSheet.split(file, into: scratch)
            return (split.pieces, [file] + split.sources)
        }
        let count = SoundFile.gameTrackCount(of: file)
        guard count > 1 else { return ([file], [file]) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let stem = file.deletingPathExtension().lastPathComponent
        let pieces = try (1...count).map { number in
            let piece = scratch.appending(path: String(format: "%@ #%02d.%@", stem, number, file.pathExtension))
            try FileManager.default.copyItem(at: file, to: piece)
            return piece
        }
        return (pieces, [file])
    }

    /// Vrai si le fichier donne plusieurs morceaux (une feuille cue, ou plusieurs musiques de jeux) : il est découpé,
    /// donc jamais relié tel quel à un morceau.
    public static func isSplit(_ file: URL) -> Bool {
        file.pathExtension.lowercased() == "cue" || SoundFile.gameTrackCount(of: file) > 1
    }

    /// Ajoute `files` à la bibliothèque rangée dans `locationFolder`.
    ///
    /// `linked` : des fichiers qui restent où ils sont. Un fichier de ce dictionnaire n'est pas copié, le morceau est relié à
    /// l'endroit indiqué (déjà un emplacement du catalogue). Si la bibliothèque a déjà ce morceau, rien n'est remplacé : un
    /// fichier relié n'en remplace jamais un autre, et n'est jamais compté parmi les fichiers « traités » (`handled`).
    ///
    /// Un morceau déjà présent (même titre, même artiste, même durée) n'est pas ajouté une
    /// seconde fois. Si le nouveau fichier est de meilleure qualité, il prend la place de
    /// l'ancien : le morceau reste le même, donc toutes ses playlists en profitent, et
    /// l'ancien fichier part dans `Archive/`.
    public static func add(
        _ files: [URL], into locationFolder: URL, location: MusicLocation, catalog: Catalog, date: Date = Date(),
        linked: [URL: FileReference] = [:], progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws -> Report {
        var report = Report()
        var usedPaths = try catalog.usedPaths(in: location.id)

        /// Copie `file` dans la bibliothèque, rangé d'après `track`, sans jamais écraser un autre fichier.
        func store(_ file: URL, for track: Track) throws -> FileReference {
            if let reference = linked[file] { return reference }
            let artist = track.albumArtist ?? (track.isCompilation ? "Compilations" : track.artist)
            let folder = [LocationFolder.music, FileAdoption.folderName(artist, fallback: "Artiste inconnu"),
                          FileAdoption.folderName(track.album, fallback: "Album inconnu")].joined(separator: "/")
            let path = freePath(folder + "/" + file.lastPathComponent, in: locationFolder, avoiding: usedPaths)
            try FileAdoption.clone(file, to: locationFolder.appending(path: path))
            usedPaths.insert(path)
            return FileReference(locationID: location.id, path: path)
        }

        for (index, original) in files.enumerated() {
            // Arrêt demandé : ce qui est déjà ajouté reste, le reste attend.
            if Task.isCancelled { break }
            progress(index, files.count)
            // Une feuille cue ou un fichier de plusieurs musiques de jeux donne plusieurs morceaux.
            let scratch = FileManager.default.temporaryDirectory.appending(path: "Sillon-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            var pieces: [URL], originals: [URL]
            var isUnreadable = false, isUncertain = false, isHeldForCues = false
            do {
                (pieces, originals) = try Self.pieces(of: original, scratch: scratch)
            } catch {
                // Une feuille cue inutilisable : ses gros fichiers ne sont pas perdus pour autant, ils sont ajoutés entiers.
                report.unreadable.append(original)
                pieces = original.pathExtension.lowercased() == "cue"
                    ? (CueSheet(contentsOf: original)?.audioFiles(besides: original).values.sorted { $0.path < $1.path } ?? []) : []
                originals = pieces
                guard !pieces.isEmpty else { continue }
            }

            // Un fichier entier, pas découpé : le morceau qui le reçoit est connu sans hésiter.
            let isWhole = pieces == [original]
            let reference = isWhole ? linked[original] : nil

            /// Ajoute un morceau, ou donne son fichier à un morceau déjà là s'il est meilleur.
            func addOne(_ file: URL) async throws {
                guard var track = try? await TagReader.read(file) else {
                    isUnreadable = true
                    return
                }

                let duplicates = try catalog.duplicates(of: track)
                if duplicates.isEmpty {
                    track.dateAdded = date
                    track.releaseState = .toLookUp
                    // Un fichier relié sur place : sa racine est ce qui reste quand on retire le chemin relatif.
                    var folders = [location.id: locationFolder]
                    if let reference {
                        folders[reference.locationID] = (0..<reference.path.split(separator: "/").count)
                            .reduce(original) { url, _ in url.deletingLastPathComponent() }
                    }
                    let row = try catalog.add(track, file: try store(file, for: track), stampingIn: folders)
                    if isWhole { report.rows[original] = row }
                    report.added += 1
                    return
                }

                // Un fichier laissé où il est ne remplace rien : il ne se copie pas dans la bibliothèque.
                if reference != nil {
                    report.alreadyThere += 1
                    return
                }

                // Déjà dans la bibliothèque : le nouveau fichier ne sert que s'il est meilleur.
                let quality = try? AudioQuality(file: file)
                var upgraded: [Int64] = []
                var isUnsure = false, isRestored = false
                for (row, duplicate) in duplicates.sorted(by: { $0.key < $1.key }) {
                    let old = duplicate.file.flatMap { $0.locationID == location.id ? $0 : nil }
                    if let old {
                        let oldFile = locationFolder.appending(path: old.path)
                        if !FileManager.default.fileExists(atPath: oldFile.path) {
                            // Son fichier a disparu du disque : celui qui arrive le remplace, le morceau redevient lisible.
                            isRestored = true
                        } else {
                            guard let quality else { continue }
                            guard let oldQuality = try? AudioQuality(file: oldFile) else {
                                // L'ancien fichier ne se lit pas : impossible de comparer, celui qui arrive est gardé.
                                isUnsure = true
                                continue
                            }
                            guard quality.isBetter(than: oldQuality) else { continue }
                        }
                    } else if duplicate.file != nil {
                        // Son fichier est sur un autre disque : impossible de comparer.
                        isUnsure = true
                        continue
                    }
                    upgraded.append(row)
                }
                if !upgraded.isEmpty, try catalog.cueTrackCount(rows: upgraded) > 0 {
                    // Un morceau qui porte des cues n'est jamais remplacé d'office : le nouveau fichier peut les décaler.
                    isHeldForCues = true
                } else if upgraded.isEmpty {
                    report.alreadyThere += 1
                    // Rien n'a pu être comparé : le fichier n'est pas « traité », il ne partira pas à la corbeille.
                    if isUnsure { isUncertain = true }
                } else {
                    try await FileReplacement.replace(rows: upgraded, with: file, convertForCDJ: false, into: locationFolder,
                                                      location: location, catalog: catalog,
                                                      locations: [location.id: locationFolder], usedPaths: &usedPaths)
                    if isWhole, upgraded.count == 1 { report.rows[original] = upgraded[0] }
                    if isRestored { report.restored.append(track.title) } else { report.upgraded.append(track.title) }
                }
            }

            for file in pieces {
                try await addOne(file)
            }
            if isUnreadable {
                if !report.unreadable.contains(original) { report.unreadable.append(original) }
            } else if isHeldForCues {
                report.withCues.append(original)
            } else if isUncertain {
                report.uncertain.append(original)
            } else if reference == nil {
                report.handled += originals
            }
        }
        progress(files.count, files.count)
        return report
    }

    // MARK: - Ranger les fichiers

    /// `path`, ou « nom 2.ext », « nom 3.ext »… si la place est déjà prise.
    static func freePath(_ path: String, in folder: URL, avoiding usedPaths: Set<String>) -> String {
        let base = (path as NSString).deletingPathExtension, ext = (path as NSString).pathExtension
        var candidate = path, number = 2
        while usedPaths.contains(candidate) || FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
            candidate = "\(base) \(number).\(ext)"
            number += 1
        }
        return candidate
    }

    /// Où `archive` rangera ce fichier (un nom libre dans `Archive/`), ou `nil` s'il n'est pas là.
    static func archivePath(for file: FileReference, in folder: URL) -> String? {
        guard FileManager.default.fileExists(atPath: folder.appending(path: file.path).path) else { return nil }
        let relative = file.path.hasPrefix(LocationFolder.music + "/") ? String(file.path.dropFirst(LocationFolder.music.count + 1)) : file.path
        return freePath(LocationFolder.archive + "/" + relative, in: folder, avoiding: [])
    }

    /// Déplace un fichier de `Musique/` vers `Archive/`, au même endroit : rien n'est jamais supprimé.
    static func archive(_ file: FileReference, in folder: URL) throws {
        let source = folder.appending(path: file.path)
        guard let path = archivePath(for: file, in: folder) else { return }
        let destination = folder.appending(path: path)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: destination)
    }
}
