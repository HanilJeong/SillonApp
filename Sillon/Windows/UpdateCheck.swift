import AppKit
import SillonCore
import SwiftUI

/// La recherche de mises à jour : Sillon lit la dernière version publiée sur GitHub et, s'il y en a une plus récente,
/// propose de l'installer et de relancer (image signée, voir `UpdateInstaller`), ou d'ouvrir sa page.
/// Rien ne s'installe sans un clic.
enum UpdateCheck {
    /// Le dépôt public de Sillon.
    nonisolated static let repository = UpdateRelease.repository
    static let enabledKey = "checksForUpdates"
    /// Réglage « Installer les mises à jour sans demander », décoché par défaut.
    static let installsAutomaticallyKey = "installsUpdatesAutomatically"
    private static let lastCheckKey = "lastUpdateCheck"

    static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    static var currentBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }

    /// La dernière version publiée ; `nil` s'il n'y en a aucune. Lance une erreur si GitHub ne répond pas comme prévu.
    nonisolated static func latest() async throws -> UpdateRelease? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sillon", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        // 404 : aucune version n'est encore publiée. Toute autre réponse que « 200 » est une panne, pas un « à jour ».
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try UpdateRelease.parse(data)
    }

    /// Au lancement : une fois par jour au plus, en silence s'il n'y a rien de neuf ou pas de connexion.
    static func checkAtLaunch(model: LibraryModel?) async {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: enabledKey) as? Bool ?? true, LibraryModel.testFolder == nil,
              Date().timeIntervalSince1970 - defaults.double(forKey: lastCheckKey) > 86_400 else { return }
        guard let release = try? await latest() else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        guard AppVersion.isNewer(release.version, than: currentVersion) else { return }
        // Installée sans demander si la personne l'a choisi, et seulement quand rien ne joue ni ne travaille :
        // une mise à jour ne coupe jamais un set. Sinon, la question habituelle.
        if defaults.bool(forKey: installsAutomaticallyKey), !isPlaying(model), !isBusy(model),
           case .success(let installer) = installer(for: release) {
            install(installer, release: release, model: model)
        } else {
            propose(release, model: model)
        }
    }

    /// Menu Sillon → Rechercher une mise à jour… : la réponse s'affiche dans tous les cas.
    static func checkNow(model: LibraryModel?) async {
        let release: UpdateRelease?
        do { release = try await latest() } catch {
            return show(String(localized: "Vérification impossible"),
                        String(localized: "Sillon n'a pas pu joindre GitHub. Vérifier la connexion internet, puis réessayer."))
        }
        if let release, AppVersion.isNewer(release.version, than: currentVersion) {
            propose(release, model: model)
        } else {
            show(String(localized: "Sillon est à jour"), String(localized: "La version \(currentVersion) est la plus récente."))
        }
    }

    /// De quoi installer depuis l'app : `nil` sans vraie clé ni image signée (on propose la page, comme la 1.1) ;
    /// l'erreur quand l'app ne peut pas être remplacée là où elle est.
    private static func installer(for release: UpdateRelease) -> Result<UpdateInstaller, UpdateError>? {
        let key = UpdateSignature.embeddedKey
        guard let package = UpdateInstaller.installablePackage(of: release, key: key), let key else { return nil }
        let replacement = AppReplacement(currentApp: Bundle.main.bundleURL, currentVersion: currentVersion, currentBuild: currentBuild,
                                         archiveFolder: AppReplacement.defaultArchiveFolder)
        do { try replacement.checkReplaceable() } catch {
            return (error as? UpdateError).map { .failure($0) }
        }
        return .success(UpdateInstaller(package: package, key: key, replacement: replacement,
                                        workFolder: FileManager.default.temporaryDirectory))
    }

    private static func propose(_ release: UpdateRelease, model: LibraryModel?) {
        let alert = NSAlert()
        let version = release.version.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        alert.messageText = String(localized: "Sillon \(version) est disponible")
        var text = String(localized: "La version installée est la \(currentVersion). La page de téléchargement dit ce qui a changé ; la bibliothèque et les réglages sont gardés.")
        let installer = installer(for: release)
        switch installer {
        case .success:
            text += "\n\n" + String(localized: "« Installer et relancer » remplace Sillon par la nouvelle version, puis le rouvre. macOS peut ensuite redemander certaines autorisations (accès au disque, trousseau pour Discogs).")
            if isPlaying(model) { text += " " + String(localized: "La musique s'arrêtera.") }
            alert.addButton(withTitle: String(localized: "Installer et relancer"))
        case .failure(let error):
            text += "\n\n" + (error.errorDescription ?? "")
        case nil:
            break
        }
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "Ouvrir la page de téléchargement"))
        alert.addButton(withTitle: String(localized: "Plus tard")).keyEquivalent = "\u{1b}"
        let answer = alert.runModal()
        if case .success(let installer) = installer {
            if answer == .alertFirstButtonReturn { install(installer, release: release, model: model) }
            if answer == .alertSecondButtonReturn { NSWorkspace.shared.open(release.page) }
        } else if answer == .alertFirstButtonReturn {
            NSWorkspace.shared.open(release.page)
        }
    }

    // MARK: Installer

    private static func isPlaying(_ model: LibraryModel?) -> Bool {
        guard let model else { return false }
        return model.player.isPlaying || model.player.isMixPlaying
    }

    /// Une opération longue en cours (ajout, import, conversion, synchronisation d'un appareil, gravure) : on ne quitte
    /// pas Sillon en plein milieu.
    private static func isBusy(_ model: LibraryModel?) -> Bool {
        if DiscBurnRequest.shared.isBusy { return true }
        guard let model else { return false }
        return model.activity != nil || model.stoppableWork != nil || model.deviceSyncJob?.isRunning == true
    }

    private static func install(_ installer: UpdateInstaller, release: UpdateRelease, model: LibraryModel?) {
        guard !isBusy(model) else { return showBusy() }
        let progress = UpdateProgress()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = String(localized: "Mise à jour de Sillon")
        panel.contentView = NSHostingView(rootView: UpdateProgressView(progress: progress)
            .tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons())
        panel.isReleasedWhenClosed = false
        panel.center()
        panel.makeKeyAndOrderFront(nil)

        let work = Task.detached {
            try await installer.prepare { step in Task { @MainActor in progress.show(step) } }
        }
        progress.cancel = { [weak progress] in
            progress?.isCancelled = true
            work.cancel()
        }
        Task {
            do {
                let prepared = try await work.value
                // Annulé au dernier moment, ou une opération longue lancée pendant le téléchargement : on renonce.
                if progress.isCancelled {
                    installer.discard(prepared)
                    return panel.close()
                }
                if isBusy(model) {
                    installer.discard(prepared)
                    panel.close()
                    return showBusy()
                }
                // À partir d'ici, plus d'annulation : l'échange est immédiat, puis Sillon se ferme normalement.
                progress.show(.installing)
                try installer.install(prepared)
                relaunch(installer.replacement.currentApp, panel: panel)
            } catch is CancellationError {
                panel.close()
            } catch {
                panel.close()
                showFailure(error, page: release.page)
            }
        }
    }

    /// Ouvre la nouvelle version une fois celle-ci fermée, puis quitte par le chemin normal : le catalogue se ferme
    /// proprement et le fichier pour rekordbox est écrit, comme à chaque fois qu'on quitte.
    private static func relaunch(_ app: URL, panel: NSPanel) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        // Le chemin et le numéro du processus arrivent en arguments ($0, $1), jamais insérés dans le texte du script.
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                             app.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try process.run()
        } catch {
            panel.close()
            return show(String(localized: "La nouvelle version est installée"),
                        String(localized: "Sillon n'a pas pu se relancer tout seul : le quitter, puis le rouvrir."))
        }
        NSApp.terminate(nil)
    }

    private static func showBusy() {
        show(String(localized: "Mise à jour reportée"),
             String(localized: "Une opération longue est en cours (ajout de morceaux, conversion, synchronisation d'un appareil ou gravure d'un CD). Réessayer une fois qu'elle est terminée : menu Sillon → Rechercher une mise à jour…"))
    }

    private static func showFailure(_ error: any Error, page: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "La mise à jour n'a pas été installée")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "Ouvrir la page de téléchargement"))
        alert.addButton(withTitle: String(localized: "OK")).keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
    }

    private static func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// Où en est l'installation, pour la petite fenêtre de progression.
@Observable
final class UpdateProgress {
    var step = UpdateInstaller.Step.downloading(0)
    var isCancelled = false
    @ObservationIgnored var cancel: () -> Void = {}

    var canCancel: Bool { step != .installing && !isCancelled }

    func show(_ newStep: UpdateInstaller.Step) {
        // Une étape de téléchargement en retard ne revient pas en arrière une fois l'installation commencée.
        if step != .installing { step = newStep }
    }
}

struct UpdateProgressView: View {
    let progress: UpdateProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch progress.step {
            case .downloading(let fraction):
                Text("Téléchargement…")
                ProgressView(value: fraction)
            case .verifying:
                Text("Vérification de la signature et de l'app…")
                ProgressView().progressViewStyle(.linear)
            case .installing:
                Text("Installation, puis Sillon se relance…")
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Spacer()
                Button("Annuler") { progress.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(!progress.canCancel)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// L'entrée « Rechercher une mise à jour… » du menu de l'app.
struct UpdateMenuButton: View {
    let model: LibraryModel?

    var body: some View {
        Button("Rechercher une mise à jour…") { Task { await UpdateCheck.checkNow(model: model) } }
    }
}
