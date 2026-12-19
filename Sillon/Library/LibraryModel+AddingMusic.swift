import AppKit
import Foundation
import SillonCore
import UniformTypeIdentifiers

extension LibraryModel {
    // MARK: - Ajout de musique

    /// Ajoute à la bibliothèque les fichiers ou dossiers glissés dans la fenêtre. Les originaux ne bougent pas.
    /// `processed` reçoit, une fois l'ajout fait, les fichiers dont le sort est réglé (ajoutés, déjà là, illisibles,
    /// laissés à leur place) : pas ceux qu'un arrêt ou une panne a laissés en chemin.
    func addFiles(_ sources: [URL], processed: (@MainActor @Sendable ([URL]) -> Void)? = nil) {
        guard let (location, folder) = locationForNewMusic() else { return }
        importFiles(sources, into: folder, location: location, fromInbox: false, processed: processed)
    }

    /// Menu Fichier → Importer des fichiers : morceaux, albums ou dossiers choisis dans le Finder.
    func chooseFilesToAdd() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        // macOS ne range pas tous les formats lus (APE, WavPack, DSF…) parmi les sons : ils sont nommés par leur extension.
        // Une feuille cue se choisit aussi : Sillon découpe le gros fichier qu'elle décrit.
        panel.allowedContentTypes = [.audio, .folder] + (TagReader.supportedExtensions + ["cue"]).compactMap { UTType(filenameExtension: $0) }
        panel.message = String(localized: "Choisir des morceaux, des albums ou des dossiers à ajouter à la bibliothèque.")
        panel.prompt = String(localized: "Importer")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        addFiles(panel.urls)
    }

    func revealInboxFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([inboxFolder])
    }

    /// Le dossier « À importer » a changé (ou un disque vient d'être branché) : on y passe un
    /// instant plus tard, le temps que la copie en cours se termine.
    func scanInbox(after delay: Duration = .seconds(3)) {
        inboxTask?.cancel()
        inboxTask = Task { [inboxFolder] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !isReadOnly else { return }
            let files = MusicImporter.audioFiles(in: [inboxFolder]).filter { !inboxIgnored.contains($0) }
            // Sans disque de bibliothèque branché, les fichiers attendent là.
            guard !files.isEmpty, let (location, folder) = newMusicDestination() else { return }
            // Une autre opération est en cours, ou un fichier est encore en train d'arriver : on repasse.
            // (Le gros fichier d'une feuille cue compte aussi, bien qu'il ne soit pas dans la liste.)
            let stillArriving = (files + MusicImporter.audioFiles(in: [inboxFolder], cueSheets: false)).contains { file in
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return modified.timeIntervalSinceNow > -3
            }
            guard activity == nil, !stillArriving else { return scanInbox() }
            importFiles(files, into: folder, location: location, fromInbox: true)
        }
    }

    // MARK: - Emplacements

    /// L'original choisi dans Réglages → Bibliothèque : le dossier où Sillon range la musique ajoutée, et celui
    /// qui passe devant quand la même bibliothèque est aussi ailleurs (une copie sur un NAS, par exemple).
    nonisolated static var originalFolder: URL? {
        get { UserDefaults.standard.string(forKey: "originalFolder").flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) } }
        set { UserDefaults.standard.set(newValue?.path(percentEncoded: false) ?? "", forKey: "originalFolder") }
    }

    /// Les dossiers ajoutés à la main (hors de la racine d'un disque), où Sillon regarde aussi.
    nonisolated static var extraFolders: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: "libraryFolders") ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) } }
        set { UserDefaults.standard.set(newValue.map { $0.path(percentEncoded: false) }, forKey: "libraryFolders") }
    }

    /// Les emplacements joignables, dans un ordre stable : l'original d'abord, puis par nom de dossier.
    private var reachableLocations: [(MusicLocation, URL)] {
        let original = Self.originalFolder?.standardizedFileURL.path
        // Un emplacement sans `Musique/` (un dossier de musique laissé où il est) ne reçoit la musique ajoutée qu'à défaut d'un autre.
        func rank(_ folder: URL) -> (Int, Int, String) {
            (folder.standardizedFileURL.path != original ? 1 : 0,
             FileManager.default.fileExists(atPath: folder.appending(path: LocationFolder.music).path) ? 0 : 1, folder.path)
        }
        return availableLocations.values
            .sorted { rank($0) < rank($1) }
            .compactMap { folder in LocationFolder.identity(of: folder).map { ($0, folder) } }
            .filter { availableLocations[$0.0.id] == $0.1 }
    }

    /// Où ranger la musique ajoutée, sans rien demander : l'original s'il est choisi (et seulement lui), sinon le premier joignable.
    func newMusicDestination() -> (MusicLocation, URL)? {
        // En lecture seule (un autre Mac a la main), rien ne s'ajoute : la musique attend.
        guard !isReadOnly, let first = reachableLocations.first else { return nil }
        if let original = Self.originalFolder, isKnown(original),
           first.1.standardizedFileURL.path != original.standardizedFileURL.path { return nil }
        return first
    }

    /// Vrai si `folder` est le dossier d'un emplacement de ce catalogue (un catalogue de test ne suit pas le réglage d'un autre).
    private func isKnown(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        return ((try? catalog.knownLocations()) ?? [:]).values.contains { $0.standardizedFileURL.path == path }
            || Self.extraFolders.contains { $0.standardizedFileURL.path == path }
    }

    /// Le disque où ranger la musique ajoutée. S'il n'y en a encore aucun, on demande où le créer.
    func locationForNewMusic() -> (MusicLocation, URL)? {
        guard !refusesEdits() else { return nil }
        if let destination = newMusicDestination() { return destination }
        if let original = Self.originalFolder, isKnown(original) {
            notice = Notice(title: String(localized: "Original non branché"),
                            message: String(localized: "La musique ajoutée va dans l'original de la bibliothèque (« \(original.path(percentEncoded: false)) »). Le brancher, ou choisir un autre original dans Réglages → Bibliothèque."))
            return nil
        }
        guard unpluggedLocations.isEmpty else {
            notice = Notice(title: String(localized: "Disque non branché"),
                            message: String(localized: "Brancher le disque « \(unpluggedLocations.joined(separator: " », « ")) » pour ajouter de la musique."))
            return nil
        }
        return chooseNewLocation()
    }

    /// Demande où créer un dossier « Sillon » (un disque, un dossier, un partage de NAS monté) et en fait un emplacement.
    @discardableResult
    func chooseNewLocation() -> (MusicLocation, URL)? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choisir le disque ou le dossier où Sillon rangera sa copie de la musique. Il y créera un dossier « Sillon ».")
        panel.prompt = String(localized: "Choisir")
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        // Le dossier « Sillon » lui-même peut être désigné (une bibliothèque déjà là, ou sa copie).
        let folder = chosen.lastPathComponent == LocationFolder.folderName && LocationFolder.identity(of: chosen) != nil
            ? chosen : chosen.appending(path: LocationFolder.folderName)
        let diskName = (try? chosen.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? chosen.lastPathComponent
        let knownIDs = Set(((try? catalog.knownLocations()) ?? [:]).keys.map(\.id))
        guard let location = try? LocationFolder.prepare(folder, name: diskName) else {
            notice = Notice(title: String(localized: "Dossier inutilisable"),
                            message: String(localized: "Sillon n'a pas pu créer son dossier à cet endroit. Choisir un dossier ou un disque où l'écriture est possible."))
            return nil
        }
        if knownIDs.contains(location.id) {
            // La même bibliothèque, à un autre endroit : une copie. On s'en souvient, sans changer l'original.
            Self.extraFolders = Self.extraFolders.filter { $0.standardizedFileURL.path != folder.standardizedFileURL.path } + [folder]
        } else if (try? catalog.saveLocation(location, folder: folder)) == nil {
            notice = Notice(title: String(localized: "Dossier inutilisable"),
                            message: String(localized: "Sillon n'a pas pu créer son dossier à cet endroit. Choisir un dossier ou un disque où l'écriture est possible."))
            return nil
        }
        refreshLocations()
        syncRelay()
        return (location, folder)
    }

    private func importFiles(_ sources: [URL], into folder: URL, location: MusicLocation, fromInbox: Bool,
                             processed: (@MainActor @Sendable ([URL]) -> Void)? = nil) {
        run(String(localized: "Ajout de la musique…"), canStop: true) { [catalog, inboxFolder] progress in
            let files = MusicImporter.audioFiles(in: sources)
            guard !files.isEmpty else {
                return Notice(title: String(localized: "Aucun fichier audio"),
                              message: String(localized: "Sillon ajoute les MP3, M4A, AIFF, WAV, FLAC, Ogg, Opus, WMA et autres formats audio, ainsi que les feuilles cue."))
            }
            let report = try await MusicImporter.add(files, into: folder, location: location, catalog: catalog, progress: progress)
            if let processed { await processed(report.handled + report.unreadable + report.uncertain + report.withCues) }
            if fromInbox {
                // Ces fichiers sont maintenant dans la bibliothèque (ou y étaient déjà) : le dossier se vide,
                // par la corbeille pour ne jamais rien perdre.
                for file in report.handled { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
                Self.trashEmptyFolders(in: inboxFolder)
                await MainActor.run { self.inboxIgnored.formUnion(report.unreadable + report.uncertain + report.withCues) }
            }
            return Self.notice(for: report)
        } failureTitle: {
            String(localized: "Ajout impossible")
        }
    }

    nonisolated private static func trashEmptyFolders(in folder: URL) {
        let fileManager = FileManager.default
        let folders = (fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])?.compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        // Les plus profonds d'abord : un dossier qui ne contenait que des dossiers vides part aussi.
        for subfolder in folders.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            let contents = (try? fileManager.contentsOfDirectory(at: subfolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [subfolder]
            if contents.isEmpty { try? fileManager.trashItem(at: subfolder, resultingItemURL: nil) }
        }
    }

    nonisolated private static func notice(for report: MusicImporter.Report) -> Notice {
        var lines: [String] = []
        if report.added > 0 {
            lines.append(report.added == 1 ? String(localized: "1 morceau ajouté.") : String(localized: "\(report.added) morceaux ajoutés."))
        }
        if !report.upgraded.isEmpty {
            let titles = report.upgraded.prefix(5).joined(separator: ", ") + (report.upgraded.count > 5 ? "…" : "")
            lines.append(report.upgraded.count == 1
                ? String(localized: "1 morceau déjà présent a reçu un meilleur fichier : \(titles). L'ancien fichier est dans l'archive.")
                : String(localized: "\(report.upgraded.count) morceaux déjà présents ont reçu un meilleur fichier : \(titles). Les anciens fichiers sont dans l'archive."))
        }
        if !report.restored.isEmpty {
            let titles = report.restored.prefix(5).joined(separator: ", ") + (report.restored.count > 5 ? "…" : "")
            lines.append(report.restored.count == 1
                ? String(localized: "1 morceau dont le fichier avait disparu a retrouvé un fichier : \(titles).")
                : String(localized: "\(report.restored.count) morceaux dont le fichier avait disparu ont retrouvé un fichier : \(titles)."))
        }
        if report.alreadyThere > 0 {
            lines.append(report.alreadyThere == 1 ? String(localized: "1 fichier ignoré : ce morceau est déjà dans la bibliothèque.")
                                                  : String(localized: "\(report.alreadyThere) fichiers ignorés : ces morceaux sont déjà dans la bibliothèque."))
        }
        if !report.uncertain.isEmpty {
            lines.append(report.uncertain.count == 1
                ? String(localized: "1 fichier laissé à sa place : ce morceau semble déjà dans la bibliothèque, sur un disque non branché.")
                : String(localized: "\(report.uncertain.count) fichiers laissés à leur place : ces morceaux semblent déjà dans la bibliothèque, sur un disque non branché."))
        }
        if !report.withCues.isEmpty {
            lines.append(report.withCues.count == 1
                ? String(localized: "1 fichier laissé à sa place : il est meilleur que celui d'un morceau qui a des cues rekordbox. Pour le remplacer, passer par « Remplacer le fichier… », qui prévient du décalage possible des cues.")
                : String(localized: "\(report.withCues.count) fichiers laissés à leur place : ils sont meilleurs que ceux de morceaux qui ont des cues rekordbox. Pour les remplacer, passer par « Remplacer des fichiers par lot… », qui prévient du décalage possible des cues."))
        }
        if !report.unreadable.isEmpty {
            lines.append(report.unreadable.count == 1 ? String(localized: "1 fichier illisible : \(report.unreadable[0].lastPathComponent).")
                                                      : String(localized: "\(report.unreadable.count) fichiers illisibles."))
        }
        let nothingNew = report.added == 0 && report.upgraded.isEmpty
        return Notice(title: nothingNew ? String(localized: "Rien de nouveau") : String(localized: "Ajout terminé"),
                      message: lines.joined(separator: "\n"))
    }
}
