import AppKit
import Foundation
import SillonCore

/// Les fenêtres de « Sauvegarder la bibliothèque… » et « Restaurer… » (voir `BackupSheets`).
enum BackupSheet: String, Identifiable {
    case save
    case restore
    /// Les écritures en attente d'un catalogue restauré, à confirmer ou abandonner.
    case heldWrites
    var id: String { rawValue }
}

/// Une sauvegarde proposée dans la fenêtre « Restaurer », avec l'endroit d'où elle vient.
struct RestoreChoice: Identifiable, Hashable {
    var candidate: LibraryBackup.Candidate
    /// « Ce Mac », le nom d'un disque, ou rien pour une sauvegarde choisie ailleurs.
    var place: String?
    var id: URL { candidate.id }
}

extension LibraryModel {
    // MARK: - Sauvegarder et restaurer

    private var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// Range dans `parent` un dossier daté avec la bibliothèque et les réglages. Permis en lecture seule : rien n'est modifié.
    func saveLibrary(into parent: URL) {
        // Les réglages de Sillon, sans ceux passés au lancement (`-catalogue`) ; la clé Discogs est dans le trousseau.
        let settings = Bundle.main.bundleIdentifier
            .flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
            .flatMap { try? LibraryBackup.settingsData(from: $0) }
        let version = appVersion
        run(String(localized: "Sauvegarde de la bibliothèque…"), whileReadOnly: true) { [catalog] _ in
            let folder = try LibraryBackup.save(catalog, settings: settings, into: parent, appVersion: version)
            return Notice(title: String(localized: "Bibliothèque sauvegardée"),
                          message: String(localized: "La sauvegarde est dans le dossier « \(folder.lastPathComponent) ». La musique et l'archive n'y sont pas : elles restent à copier à part."))
        } failureTitle: {
            String(localized: "Sauvegarde impossible")
        }
    }

    /// Les sauvegardes automatiques de ce Mac et des disques branchés, les plus récentes d'abord.
    func automaticRestoreChoices() -> [RestoreChoice] {
        var choices = LibraryBackup.automaticBackups(in: Self.catalogFolder.appending(path: LocationFolder.backups))
            .map { RestoreChoice(candidate: $0, place: String(localized: "Ce Mac")) }
        for folder in availableLocations.values {
            let name = LocationFolder.identity(of: folder)?.name ?? folder.lastPathComponent
            choices += LibraryBackup.automaticBackups(in: folder.appending(path: LocationFolder.backups))
                .map { RestoreChoice(candidate: $0, place: name) }
        }
        return choices.sorted { $0.candidate.date > $1.candidate.date }
    }

    /// Remplace la bibliothèque par la sauvegarde choisie ; une copie de l'actuelle est gardée dans les sauvegardes du Mac.
    ///
    /// Comme pour la reprise du catalogue qui voyage : lecteur arrêté, analyse, pochettes, dossier « À importer » et
    /// écritures dans les fichiers suspendus le temps du remplacement, annulation vidée ensuite.
    func restoreLibrary(_ candidate: LibraryBackup.Candidate, includingSettings: Bool) {
        guard !refusesEdits() else { return }
        var settings: [String: Any]?
        if includingSettings {
            do {
                settings = try LibraryBackup.settings(of: candidate)
            } catch {
                notice = Notice(title: String(localized: "Restauration impossible"), message: error.localizedDescription)
                return
            }
        }
        player.stop()
        mix.pauseAll()
        // Ce qui écrit dans le catalogue en arrière-plan s'arrête, et le remplacement attend que ce soit fini :
        // un résultat d'analyse ne doit pas arriver dans le catalogue restauré.
        let running = [analysisTask, coverTask, inboxTask, tagTask, fileScanTask].compactMap { $0 }
        fileScanTask?.cancel()
        fileScanTask = nil
        analysisTask?.cancel()
        analysisTask = nil
        coverTask?.cancel()
        coverTask = nil
        inboxTask?.cancel()
        let file = candidate.catalogFile, restoresSettings = settings != nil
        run(String(localized: "Restauration de la bibliothèque…")) { [catalog, relay] _ in
            for task in running { await task.value }
            let result: LibraryBackup.RestoreResult
            do {
                result = try LibraryBackup.restore(file, into: catalog, relay: relay)
            } catch {
                // Rien n'a changé : ce qui était suspendu reprend.
                await MainActor.run {
                    self.analyzeLibrary()
                    self.checkCovers()
                    self.scanInbox()
                }
                throw error
            }
            // Des écritures en attente : la fenêtre qui les montre tient lieu de message.
            guard result.pendingWrites == 0 else { return nil }
            let tracks = result.trackCount, playlists = result.playlistCount
            return Notice(title: String(localized: "Bibliothèque restaurée"),
                          message: (tracks == 1 ? String(localized: "1 morceau") : String(localized: "\(tracks) morceaux")) + ", "
                            + (playlists == 1 ? String(localized: "1 playlist ou dossier.") : String(localized: "\(playlists) playlists et dossiers."))
                            + (restoresSettings ? " " + String(localized: "Les réglages aussi ont été restaurés ; certains ne changent qu'au prochain lancement de Sillon.") : ""))
        } failureTitle: {
            String(localized: "Restauration impossible")
        } completion: { [self] in
            // Comme après une reprise : ce qui jouait n'existe peut-être plus, et plus rien n'est annulable.
            player.stop()
            undoManager?.removeAllActions()
            artwork.removeAll()
            // Les différences et les analyses prioritaires désignaient des lignes de l'ancien catalogue.
            fileChanges = []
            analysisPriority = []
            mix.unloadAll()
            selection = .recentAlbums
            for (key, value) in settings ?? [:] { UserDefaults.standard.set(value, forKey: key) }
            checkHeldWrites()
        }
    }

    /// Après une restauration, et à chaque lancement tant que rien n'est décidé : montre les écritures retenues.
    func checkHeldWrites() {
        guard catalog.arePendingWritesHeld else { return }
        if ((try? catalog.pendingWrites().count) ?? 0) == 0 {
            try? catalog.releasePendingWrites()
        } else {
            backupSheet = .heldWrites
        }
    }

    /// Les morceaux dont les écritures sont retenues, par artiste puis titre.
    func heldWriteTracks() -> [Track] {
        ((try? catalog.pendingWrites()) ?? [:]).values.map(\.stored.track).sorted {
            let artists = ($0.artist ?? "").localizedStandardCompare($1.artist ?? "")
            return artists == .orderedSame ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : artists == .orderedAscending
        }
    }

    /// « Écrire dans les fichiers » : les écritures retenues partent.
    func writeHeldWrites() {
        guard !refusesEdits() else { return }
        do {
            try catalog.releasePendingWrites()
        } catch {
            notice = Notice(title: String(localized: "Écritures non lancées"), message: error.localizedDescription)
            return
        }
        backupSheet = nil
        writePendingTags()
    }

    /// « Abandonner ces écritures » : les fichiers gardent leurs infos actuelles.
    func discardHeldWrites() {
        guard !refusesEdits() else { return }
        do {
            try catalog.discardPendingWrites()
        } catch {
            notice = Notice(title: String(localized: "Écritures non abandonnées"), message: error.localizedDescription)
            return
        }
        backupSheet = nil
    }
}
