import AppKit
import SillonCore
import UniformTypeIdentifiers

/// Les logiciels et fichiers d'où l'on peut reprendre une bibliothèque : collection, playlists, notes, écoutes.
nonisolated enum PlaylistSource: CaseIterable, Sendable {
    case rekordbox, traktor, serato, engine, swinsian, m3u, folder

    /// Le dossier de la colonne de gauche qui recevra les playlists.
    var folderName: String {
        switch self {
        case .rekordbox: String(localized: "Import rekordbox")
        case .traktor: String(localized: "Import Traktor")
        case .serato: String(localized: "Import Serato")
        case .engine: String(localized: "Import Engine DJ")
        case .swinsian: String(localized: "Import Swinsian")
        case .m3u: String(localized: "Import M3U")
        case .folder: String(localized: "Import dossier")
        }
    }

    /// Le nom du logiciel, dans la fenêtre « Venir d'un autre logiciel ».
    var name: String {
        switch self {
        case .rekordbox: "rekordbox"
        case .traktor: "Traktor"
        case .serato: "Serato"
        case .engine: "Engine DJ"
        case .swinsian: "Swinsian"
        case .m3u: String(localized: "Playlists M3U")
        case .folder: String(localized: "Dossier de musique")
        }
    }

    /// Ce qu'il faut choisir, en une phrase.
    var hint: String {
        switch self {
        case .rekordbox: String(localized: "Dans rekordbox : Fichier → Exporter la collection au format xml, puis choisir ce fichier.")
        case .traktor: String(localized: "Le fichier collection.nml, dans Documents/Native Instruments/Traktor…")
        case .serato: String(localized: "Le dossier _Serato_, dans Musique ou à la racine d'un disque.")
        case .engine: String(localized: "Le dossier « Engine Library », dans Musique ou à la racine d'un disque.")
        case .swinsian: String(localized: "Le fichier Library.sqlite, dans Bibliothèque/Application Support/Swinsian.")
        case .m3u: String(localized: "Une ou plusieurs playlists .m3u / .m3u8, ou le dossier qui les contient.")
        case .folder: String(localized: "Chaque sous-dossier devient une playlist.")
        }
    }

    init?(_ software: SourceDetector.Software) {
        switch software {
        case .traktor: self = .traktor
        case .serato: self = .serato
        case .engine: self = .engine
        case .swinsian: self = .swinsian
        default: return nil
        }
    }

    fileprivate var panelMessage: String {
        switch self {
        case .rekordbox: String(localized: "Choisir l'export de rekordbox (Fichier → Exporter la collection au format xml).")
        case .traktor: String(localized: "Choisir collection.nml, dans Documents/Native Instruments/Traktor…")
        case .serato: String(localized: "Choisir le dossier _Serato_ (dans Musique, ou à la racine d'un disque).")
        case .engine: String(localized: "Choisir le dossier « Engine Library » (dans Musique, ou à la racine d'un disque).")
        case .swinsian: String(localized: "Choisir Library.sqlite, dans Bibliothèque/Application Support/Swinsian.")
        case .m3u: String(localized: "Choisir une playlist .m3u ou .m3u8.")
        case .folder: String(localized: "Choisir un dossier : chacun de ses sous-dossiers deviendra une playlist.")
        }
    }

    func read(_ urls: [URL]) throws -> SourceImport.Result {
        guard let url = urls.first else { throw CocoaError(.fileNoSuchFile) }
        return switch self {
        case .rekordbox: try RekordboxImporter.importLibrary(at: url)
        case .traktor: try TraktorImporter.importLibrary(at: url)
        case .serato: try SeratoImporter.importLibrary(at: url)
        case .engine: try EngineImporter.importLibrary(at: url)
        case .swinsian: try SwinsianImporter.importLibrary(at: url)
        case .m3u: try M3UImporter.importPlaylists(at: urls)
        case .folder: try FolderImporter.importFolder(at: url)
        }
    }

    /// Demande le fichier ou le dossier de cette source ; `nil` si la personne renonce.
    @MainActor func choose() -> [URL]? {
        let panel = NSOpenPanel()
        panel.message = panelMessage
        configure(panel)
        return panel.runModal() == .OK && !panel.urls.isEmpty ? panel.urls : nil
    }

    @MainActor fileprivate func configure(_ panel: NSOpenPanel) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .rekordbox:
            panel.allowedContentTypes = [.xml]
        case .traktor:
            panel.allowedContentTypes = [UTType(filenameExtension: "nml") ?? .xml]
            panel.directoryURL = home.appending(path: "Documents/Native Instruments")
        case .serato, .engine:
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.directoryURL = home.appending(path: "Music")
        case .swinsian:
            panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
            panel.directoryURL = SwinsianImporter.defaultLibrary.deletingLastPathComponent()
        case .m3u:
            panel.allowedContentTypes = ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
        case .folder:
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
        }
    }
}

extension LibraryModel {
    /// Reprend la bibliothèque d'un autre logiciel, déjà lue : la collection, et les playlists à l'identique
    /// dans un nouveau dossier de la colonne de gauche.
    ///
    /// `mode` : `.copy`, la musique est copiée dans le dossier Sillon ; `.inPlace`, elle reste où elle est (un seul dossier).
    func importLibrary(_ result: SourceImport.Result, from source: PlaylistSource, mode: FileAdoption.Mode = .copy) {
        if mode == .inPlace {
            importLibraryInPlace(result, from: source)
            return
        }
        guard let (location, folder) = locationForNewMusic() else { return }

        run(String(localized: "Import de la bibliothèque…"), canStop: true) { [catalog] progress in
            let report = try await SourceImport.apply(result, named: source.folderName, software: source.name, into: folder, location: location,
                                                      catalog: catalog, backups: Self.catalogFolder.appending(path: LocationFolder.backups),
                                                      progress: progress)
            if report.wasStopped {
                return Notice(title: String(localized: "Import arrêté"),
                              message: String(localized: "\(report.music.added) morceaux ont été ajoutés ; les playlists ne sont pas encore créées. Relancer l'import reprend où il s'est arrêté."))
            }
            await MainActor.run { self.registerUndo(String(localized: "Importer des playlists"), report.undo) }
            return Self.notice(for: report, result: result, folderName: source.folderName)
        } failureTitle: {
            String(localized: "Import impossible")
        }
    }

    /// Comme `importLibrary`, sans rien copier : les fichiers restent où ils sont, chaque dossier devient un emplacement.
    private func importLibraryInPlace(_ result: SourceImport.Result, from source: PlaylistSource) {
        guard !refusesEdits() else { return }
        // Un emplacement n'est demandé nulle part : un existant ne sert qu'aux fichiers découpés (cue, musiques de jeux).
        let destination = newMusicDestination()
        let backups = Self.catalogFolder.appending(path: LocationFolder.backups)

        run(String(localized: "Import de la bibliothèque…"), canStop: true) { [catalog] progress in
            let report = try await SourceImport.apply(result, named: source.folderName, software: source.name, into: destination?.1,
                                                      location: destination?.0, catalog: catalog, mode: .inPlace, backups: backups,
                                                      progress: progress)
            if report.wasStopped {
                return Notice(title: String(localized: "Import arrêté"),
                              message: String(localized: "\(report.music.added) morceaux ont été ajoutés ; les playlists ne sont pas encore créées. Relancer l'import reprend où il s'est arrêté."))
            }
            await MainActor.run { self.registerUndo(String(localized: "Importer des playlists"), report.undo) }
            return Self.notice(for: report, result: result, folderName: source.folderName)
        } failureTitle: {
            String(localized: "Import impossible")
        }
    }

    nonisolated private static func notice(for report: SourceImport.ApplyReport, result: SourceImport.Result,
                                           folderName: String) -> Notice {
        var lines = [
            String(localized: "\(report.tracks) morceaux dans la source, \(report.playlists) playlists rangées dans le dossier « \(folderName) »."),
            String(localized: "\(report.matched) morceaux étaient déjà dans la bibliothèque."),
        ]
        if report.linkedInPlace > 0 {
            lines.append(String(localized: "\(report.linkedInPlace) morceaux ajoutés sans copie : leurs fichiers restent où ils sont."))
        }
        if report.music.added > report.linkedInPlace {
            lines.append(String(localized: "\(report.music.added - report.linkedInPlace) morceaux ajoutés (copiés dans Sillon/Musique)."))
        }
        if report.music.alreadyThere > 0 {
            lines.append(String(localized: "\(report.music.alreadyThere) fichiers correspondaient à des morceaux déjà présents."))
        }
        if !report.notPlaced.isEmpty {
            let shown = report.notPlaced.prefix(10).map(\.lastPathComponent).joined(separator: "\n• ")
            lines.append(String(localized: "\(report.notPlaced.count) fichiers n'ont pas été ajoutés : aucun dossier ne peut les recevoir sans copie (directement dans le dossier de départ ou à la racine d'un disque, dossier en lecture seule, ou fichier à découper). Les ajouter avec « Copier dans Sillon », ou les ranger dans un dossier :\n• \(shown)"))
        }
        if report.cueTracks > 0 || report.cuesSetAside > 0 {
            var line = String(localized: "\(report.cueTracks) morceaux avec cues repris, \(report.cuesSetAside) mis de côté.")
            if report.cuesSetAside > 0 {
                line += " " + String(localized: "Les cues mis de côté sont gardés à part dans la bibliothèque : aucun morceau ne leur correspondait avec certitude.")
            }
            lines.append(line)
        }
        if !report.notFound.isEmpty {
            let shown = report.notFound.prefix(10).joined(separator: "\n• ")
            let more = report.notFound.count > 10 ? "\n…" : ""
            lines.append(String(localized: "\(report.notFound.count) morceaux introuvables (fichier absent, et rien de pareil dans la bibliothèque) :\n• \(shown)\(more)"))
        }
        if !result.skipped.isEmpty {
            lines.append(String(localized: "Non repris :") + "\n• " + result.skipped.joined(separator: "\n• "))
        }
        return Notice(title: String(localized: "Bibliothèque importée"), message: lines.joined(separator: "\n\n"))
    }
}
