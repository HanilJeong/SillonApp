import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    // MARK: - Import

    /// Remplace le catalogue par le contenu d'un export XML d'iTunes / Musique.
    func importITunesLibrary(at url: URL) {
        run(String(localized: "Import de la bibliothèque…")) { [catalog] _ in
            let result = try ITunesImporter.importLibrary(at: url)
            // Une copie du catalogue juste avant : tout va être remplacé.
            try catalog.replaceContents(with: result.library, backups: Self.catalogFolder.appending(path: LocationFolder.backups))
            let tracks = result.library.tracks.count, playlists = result.library.playlists.filter { $0.kind != .folder }.count
            let counts = (tracks == 1 ? String(localized: "1 morceau") : String(localized: "\(tracks) morceaux")) + ", "
                + (playlists == 1 ? String(localized: "1 playlist.") : String(localized: "\(playlists) playlists."))
            // Morceaux du nuage, podcasts en ligne… : rien à retrouver sur le disque pour eux.
            let remote = result.library.tracks.filter { $0.sourceLocation?.isFileURL != true }.count
            let remoteLine = remote == 0 ? "" : "\n" + (remote == 1
                ? String(localized: "1 élément n'a pas de fichier sur ce Mac (un morceau gardé dans le nuage, par exemple) : il restera grisé.")
                : String(localized: "\(remote) éléments n'ont pas de fichier sur ce Mac (des morceaux gardés dans le nuage, par exemple) : ils resteront grisés."))
            return Notice(title: String(localized: "Bibliothèque importée"),
                          message: counts + remoteLine + "\n\n"
                            + String(localized: "Étape suivante : retrouver les fichiers des morceaux. Cliquer sur « Retrouver les fichiers de la bibliothèque… » en haut de la liste, puis indiquer le dossier « iTunes Media »."))
        } failureTitle: {
            String(localized: "Import impossible")
        } completion: { [self] in
            // Les morceaux ont changé de numéro : ce qui jouait n'existe plus, et plus rien n'est annulable.
            player.stop()
            undoManager?.removeAllActions()
            artwork.removeAll()
            selection = .recentAlbums
        }
    }

    // MARK: - Fichiers

    /// Demande où se trouve l'ancienne bibliothèque, puis comment la relier (fenêtre `LinkLibrarySheet`).
    func chooseLibraryCopy() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choisir le dossier de musique de l'ancienne bibliothèque (par exemple « iTunes Media »).")
        panel.prompt = String(localized: "Choisir")
        guard panel.runModal() == .OK, let mediaFolder = panel.url else { return }
        linkRequest = LinkRequest(mediaFolder: mediaFolder)
    }

    /// Relie les morceaux aux fichiers de l'ancienne bibliothèque, de la façon choisie.
    /// - Parameter locationFolder: le dossier « Sillon » qui reçoit les fichiers (ignoré en `.inPlace`).
    func linkLibrary(_ mediaFolder: URL, mode: FileAdoption.Mode, into locationFolder: URL, clones: Bool) {
        let label = switch mode {
        case .copy: clones ? String(localized: "Copie des fichiers…") : String(localized: "Copie des fichiers…")
        case .move: String(localized: "Déplacement des fichiers…")
        case .inPlace: String(localized: "Recherche des fichiers…")
        }
        run(label, canStop: mode == .copy) { [catalog] progress in
            let folder = mode == .inPlace ? try FileAdoption.libraryFolder(for: mediaFolder, catalog: catalog) : locationFolder
            let diskName = (try? folder.resourceValues(forKeys: [.volumeNameKey]).volumeName)
                ?? folder.deletingLastPathComponent().lastPathComponent
            let location = try LocationFolder.prepare(folder, name: diskName)
            try catalog.saveLocation(location, folder: folder)
            let report = try FileAdoption.adoptLibraryCopy(at: mediaFolder, into: folder, location: location,
                                                           catalog: catalog, mode: mode, progress: progress)
            var result = Self.notice(for: report)
            // Une copie arrêtée en route n'est pas complète : on ne propose rien pour l'ancien dossier.
            if mode == .copy, !Task.isCancelled,
               let line = await Self.offerToTrashOldLibrary(mediaFolder, locationFolder: folder, clones: clones, catalog: catalog) {
                result.message += "\n\n" + line
            }
            return result
        } failureTitle: {
            String(localized: "Aucun fichier reconnu")
        }
    }

    /// Vérifie que chaque fichier de l'ancienne bibliothèque a sa copie, puis propose (sans l'imposer)
    /// de mettre l'ancien dossier à la corbeille. Rend une ligne pour le compte rendu.
    nonisolated private static func offerToTrashOldLibrary(_ mediaFolder: URL, locationFolder: URL, clones: Bool,
                                                           catalog: Catalog) async -> String? {
        guard let check = try? FileAdoption.checkCopies(of: mediaFolder, into: locationFolder, catalog: catalog),
              check.checked > 0 else { return nil }
        let folder = check.folder
        let name = folder.lastPathComponent
        guard check.isComplete else {
            return check.uncopied.count == 1
                ? String(localized: "1 fichier de « \(name) » n'a pas de copie dans Sillon (il n'est pas dans la bibliothèque) : l'ancien dossier est gardé tel quel.")
                : String(localized: "\(check.uncopied.count) fichiers de « \(name) » n'ont pas de copie dans Sillon (ils ne sont pas dans la bibliothèque) : l'ancien dossier est gardé tel quel.")
        }
        // Jamais un disque entier, ni un dossier qui contient celui de Sillon.
        let volume = (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume?.resolvingSymlinksInPath().path
        let sillonPath = locationFolder.resolvingSymlinksInPath().path
        guard folder.path != volume, !sillonPath.hasPrefix(folder.path + "/") else { return nil }

        let wantsTrash = await MainActor.run { () -> Bool in
            let alert = NSAlert()
            alert.messageText = String(localized: "Mettre l'ancienne bibliothèque à la corbeille ?")
            let space = clones
                ? String(localized: "Sur ce disque, les deux dossiers se partagent la même place : vider la corbeille ne libérera presque rien.")
                : String(localized: "Une fois la corbeille vidée, cela libérera \(ByteCountFormatter.string(fromByteCount: check.bytes, countStyle: .file)).")
            let verified = check.checked == 1
                ? String(localized: "Le fichier de « \(name) » a sa copie dans le dossier Sillon, vérifiée (présente, même taille).")
                : String(localized: "Les \(check.checked) fichiers de « \(name) » ont leur copie dans le dossier Sillon, vérifiée un par un (présente, même taille).")
            alert.informativeText = String(localized: """
                \(verified) \(space)

                Avant : si rekordbox ou Traktor lisaient la bibliothèque iTunes, leur indiquer le fichier XML de Sillon (Fichier → Afficher le fichier XML pour rekordbox / Traktor). Dans Musique, ces morceaux apparaîtront introuvables.

                Tant que la corbeille n'est pas vidée, tout se récupère.
                """)
            alert.addButton(withTitle: String(localized: "Garder l'ancien dossier"))
            alert.addButton(withTitle: String(localized: "Mettre à la corbeille"))
            return alert.runModal() == .alertSecondButtonReturn
        }
        guard wantsTrash else { return String(localized: "L'ancien dossier « \(name) » est gardé.") }
        do {
            try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            return String(localized: "L'ancien dossier « \(name) » est dans la corbeille.")
        } catch {
            return String(localized: "L'ancien dossier « \(name) » n'a pas pu aller à la corbeille : \(error.localizedDescription)")
        }
    }

    /// Demande un dossier où chercher les fichiers des morceaux encore sans fichier.
    func chooseFolderOfMissingFiles() {
        guard let (locationID, locationFolder) = availableLocations.first,
              let location = LocationFolder.identity(of: locationFolder), location.id == locationID
        else {
            notice = Notice(title: String(localized: "Aucun disque de bibliothèque branché"),
                            message: String(localized: "Brancher le disque qui contient le dossier « Sillon », ou commencer par retrouver les fichiers de la bibliothèque."))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choisir un dossier (ou un disque) où retrouver les fichiers manquants. Rien n'y sera modifié.")
        panel.prompt = String(localized: "Chercher")
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        run(String(localized: "Recherche des fichiers manquants…")) { [catalog] progress in
            let report = try FileAdoption.adoptMissingFiles(from: folder, into: locationFolder, location: location,
                                                            catalog: catalog, progress: progress)
            return Self.notice(for: report)
        } failureTitle: {
            String(localized: "Recherche impossible")
        }
    }

    nonisolated private static func notice(for report: FileAdoption.Report) -> Notice {
        var lines = [report.linked == 1 ? String(localized: "1 morceau dont le fichier a été retrouvé.")
                                        : String(localized: "\(report.linked) morceaux dont le fichier a été retrouvé.")]
        if report.foundRenamed > 0 {
            lines.append(String(localized: "Dont \(report.foundRenamed) retrouvé(s) sous un autre numéro de piste."))
        }
        if report.stillMissing > 0 {
            lines.append(report.stillMissing == 1 ? String(localized: "1 morceau reste sans fichier.")
                                                  : String(localized: "\(report.stillMissing) morceaux restent sans fichier."))
        }
        return Notice(title: String(localized: "Fichiers retrouvés"), message: lines.joined(separator: "\n"))
    }

    // MARK: - Pont vers les logiciels DJ

    /// Les playlists ou les fichiers ont changé : on réécrit le fichier pour rekordbox un
    /// instant plus tard, une seule fois pour toute une rafale de modifications.
    func updateBridge() {
        bridgeTask?.cancel()
        bridgeTask = Task { [catalog, bridgeFile] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            // Écrire toute la bibliothèque prend environ une seconde : hors du fil principal.
            await Task.detached(priority: .utility) { try? ITunesExporter.write(catalog, to: bridgeFile) }.value
            if !Task.isCancelled { bridgeTask = nil }
        }
    }

    /// Fichier → « Mettre à jour le fichier XML… » : réécrit le fichier tout de suite, pour l'ouvrir dans
    /// rekordbox sans se demander si la dernière modification y est déjà.
    func writeBridgeNow() {
        bridgeTask?.cancel()
        bridgeTask = nil
        activity = String(localized: "Mise à jour du fichier XML…")
        Task { [catalog, bridgeFile] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ITunesExporter.write(catalog, to: bridgeFile) }
            }.value
            activity = nil
            switch result {
            case .success:
                notice = Notice(title: String(localized: "Fichier XML à jour"),
                                message: String(localized: "Dans rekordbox, actualiser « rekordbox xml » dans la colonne de gauche ; dans Traktor, clic droit sur « iTunes » → « Refresh »."))
            case .failure(let error):
                notice = Notice(title: String(localized: "Mise à jour du fichier XML impossible"), message: error.localizedDescription)
            }
        }
    }

    /// Montre dans le Finder le fichier bibliothèque (XML au format iTunes) que lisent rekordbox, Traktor, Serato…
    func revealBridgeFile() {
        if !FileManager.default.fileExists(atPath: bridgeFile.path) {
            try? ITunesExporter.write(catalog, to: bridgeFile)
        }
        NSWorkspace.shared.activateFileViewerSelecting([bridgeFile])
    }

    // MARK: - Disques

    /// Fait le point sur les emplacements joignables (au lancement, puis à chaque disque branché ou débranché).
    func refreshLocations() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let known = (try? catalog.knownLocations()) ?? [:]
        let knownIDs = Set(known.keys.map(\.id))
        let found = LocationFolder.available(volumes: volumes, knownFolders: Array(known.values) + Self.extraFolders,
                                             preferred: Self.originalFolder)
            .filter { knownIDs.contains($0.key) }
        let unplugged = known.keys.filter { found[$0.id] == nil }.map(\.name).sorted()
        guard found != availableLocations || unplugged != unpluggedLocations else { return }
        availableLocations = found
        unpluggedLocations = unplugged
        updateHolder()
        contentVersion += 1
        // L'analyse reprend avec les disques branchés en ce moment.
        analysisTask?.cancel()
        analysisTask = nil
        analyzeLibrary()
        coverTask?.cancel()
        coverTask = nil
        checkCovers()
        // De la musique attendait peut-être ce disque dans le dossier « À importer »,
        // et des infos modifiées pendant son absence attendent d'être écrites dans ses fichiers.
        scanInbox()
        // Les fichiers sont comparés AVANT que les écritures en attente ne partent : un fichier changé ailleurs ne reçoit
        // pas une ancienne valeur sans que la différence soit montrée.
        compareThenWritePendingTags()

        // On retient où chaque disque a été vu, et on y dépose la sauvegarde du jour.
        let catalog = catalog
        // En lecture seule (un autre Mac a la main), rien n'est écrit sur son disque, pas même la sauvegarde.
        let canWrite = !isReadOnly
        Task.detached(priority: .utility) {
            for (_, folder) in found {
                if let location = LocationFolder.identity(of: folder) {
                    try? catalog.saveLocation(location, folder: folder)
                }
                if canWrite { try? catalog.backUp(into: folder.appending(path: LocationFolder.backups)) }
            }
        }
    }
}
