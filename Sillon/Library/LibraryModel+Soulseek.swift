import AppKit
import Foundation
import SillonCore

/// Les réglages de l'option Soulseek (désactivée tant qu'on ne l'a pas allumée dans Réglages).
enum SoulseekSettings {
    static let enabledKey = "soulseekEnabled"
    /// Le dossier où SoulseekQt range ses téléchargements terminés.
    static let folderKey = "soulseekFolder"
    /// Vrai : les nouveaux fichiers sont ajoutés tout seuls ; faux : Sillon demande d'abord.
    static let autoAddKey = "soulseekAutoAdd"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var autoAdd: Bool { UserDefaults.standard.bool(forKey: autoAddKey) }
    static var folder: URL? {
        UserDefaults.standard.string(forKey: folderKey).flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
    }
}

extension LibraryModel {
    // MARK: - Dossier de téléchargements de Soulseek

    /// Où l'on retient les fichiers déjà traités : à côté du catalogue (donc ailleurs que dans le vrai dossier en test).
    nonisolated private static var soulseekHandledFile: URL {
        catalogFolder.appending(path: "Soulseek déjà vus.json")
    }

    /// À appeler une fois au lancement : surveille le dossier choisi, et suit les changements de réglages.
    func startSoulseekWatch() {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSoulseekWatch() }
        }
        updateSoulseekWatch()
    }

    /// Relance la surveillance si le réglage ou le dossier ont changé.
    private func updateSoulseekWatch() {
        let folder = SoulseekSettings.isEnabled ? SoulseekSettings.folder : nil
        guard folder != soulseekWatchedFolder else {
            // Passage de « Demander » à « Automatique » : ce qui attendait part tout de suite.
            if folder != nil, SoulseekSettings.autoAdd, !soulseekPending.isEmpty { scanSoulseek(after: .seconds(1)) }
            return
        }
        soulseekWatchedFolder = folder
        soulseekWatcher = nil
        soulseekTask?.cancel()
        soulseekPending = []
        guard let folder else { return }
        soulseekHandled = HandledFiles(contentsOf: Self.soulseekHandledFile)
        soulseekWatcher = TreeWatcher(folder: folder) { [weak self] in self?.scanSoulseek() }
        scanSoulseek(after: .seconds(1))
    }

    /// Cherche les nouveaux fichiers un instant plus tard, le temps que les téléchargements en cours se terminent.
    func scanSoulseek(after delay: Duration = .seconds(3)) {
        soulseekTask?.cancel()
        guard let folder = soulseekWatchedFolder else { return }
        soulseekTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let files = MusicImporter.audioFiles(in: [folder])
            // Un fichier encore en train d'arriver : on repasse.
            // (Le gros fichier d'une feuille cue compte aussi, bien qu'il ne soit pas dans la liste.)
            let stillArriving = (files + MusicImporter.audioFiles(in: [folder], cueSheets: false)).contains { file in
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return modified.timeIntervalSinceNow > -3
            }
            guard !stillArriving else { return scanSoulseek() }
            let fresh = soulseekHandled.newFiles(in: files)
            if SoulseekSettings.autoAdd, !fresh.isEmpty {
                // Sans disque branché ou pendant une autre opération, les fichiers attendent.
                guard activity == nil, newMusicDestination() != nil else { return scanSoulseek(after: .seconds(10)) }
                soulseekPending = []
                addSoulseekFiles(fresh)
            } else {
                soulseekPending = fresh
            }
        }
    }

    /// Copie ces fichiers dans la bibliothèque, comme s'ils venaient du Finder : les originaux ne bougent jamais
    /// (ils restent partagés). Ils ne sont retenus comme traités qu'une fois l'ajout vraiment fait : si l'app quitte
    /// avant, ou si l'ajout s'arrête en route, ceux qui restent seront proposés à nouveau.
    func addSoulseekFiles(_ files: [FileStamp]) {
        guard !files.isEmpty, locationForNewMusic() != nil else { return }
        // Ils quittent la liste d'attente tout de suite, pour ne pas être lancés deux fois.
        let queued = Set(files)
        soulseekPending.removeAll { queued.contains($0) }
        addFiles(files.map(\.url)) { [weak self] done in
            let paths = Set(done.map(\.path))
            self?.rememberSoulseek(files.filter { paths.contains($0.path) })
        }
    }

    /// Ces fichiers ne seront plus proposés (ajoutés, refusés ou illisibles).
    func rememberSoulseek(_ files: [FileStamp]) {
        soulseekHandled.remember(files)
        try? soulseekHandled.save(to: Self.soulseekHandledFile)
        let done = Set(files)
        soulseekPending.removeAll { done.contains($0) }
    }
}
