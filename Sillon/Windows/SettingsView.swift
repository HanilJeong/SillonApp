import AppKit
import SillonCore
import SwiftUI

/// La fenêtre Réglages : la langue de l'app, son thème et l'accès des IA.
struct SettingsView: View {
    @State private var language = AppLanguage.current
    /// La langue choisie diffère de celle avec laquelle l'app s'est lancée : il faut relancer.
    @State private var needsRelaunch = false
    @State private var theme = AppTheme.stored
    /// Un autre thème vient d'être choisi : demander s'il faut relancer tout de suite.
    @State private var asksThemeRelaunch = false
    @AppStorage(AIAccess.allowedKey) private var aiAllowed = false
    /// Ce qui vient d'être copié, pour le dire sur le bouton.
    @State private var copied: String?
    /// Pour trouver les dossiers de musique des disques branchés (Soulseek).
    let library: LibraryModel?
    @AppStorage(SoulseekSettings.enabledKey) private var soulseekEnabled = false
    @AppStorage(SoulseekSettings.folderKey) private var soulseekFolder = ""
    @AppStorage(SoulseekSettings.autoAddKey) private var soulseekAutoAdd = false
    @State private var soulseekRunning = SoulseekQt.isRunning

    init(library: LibraryModel? = nil) {
        self.library = library
    }

    @AppStorage(UpdateCheck.enabledKey) private var checksForUpdates = true
    @AppStorage(UpdateCheck.installsAutomaticallyKey) private var installsUpdatesAutomatically = false
    @AppStorage("originalFolder") private var originalFolder = ""
    /// La hauteur de l'écran utilisable, moins la barre de titre et une marge.
    private static var maxHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) - 60 }

    var body: some View {
        Form {
            Section {
                Picker("Langue", selection: $language) {
                    ForEach(AppLanguage.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .onChange(of: language) { _, choice in
                    choice.apply()
                    needsRelaunch = true
                }
                if needsRelaunch {
                    HStack {
                        Text("Sillon changera de langue au prochain lancement.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Relancer maintenant") { AppLanguage.relaunch() }
                    }
                } else {
                    Text("« Comme le système » suit la langue choisie dans Réglages Système.")
                        .foregroundStyle(.secondary)
                }
            }
            if let library { librarySection(library) }
            Section("Mises à jour") {
                Toggle("Rechercher les mises à jour au lancement", isOn: $checksForUpdates)
                Toggle("Installer les mises à jour sans demander", isOn: $installsUpdatesAutomatically)
                    .disabled(!checksForUpdates)
                Text("Une fois par jour, Sillon demande à GitHub le numéro de sa dernière version. Rien d'autre n'est envoyé.")
                    .foregroundStyle(.secondary)
                if installsUpdatesAutomatically && checksForUpdates {
                    Text("Une nouvelle version s'installe au lancement, puis Sillon se relance. Jamais pendant la lecture ni pendant une opération longue : Sillon demande alors, comme d'habitude.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Sillon demande avant d'installer une nouvelle version.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Apparence") {
                Picker("Thème", selection: $theme) {
                    ForEach(AppTheme.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .onChange(of: theme) { _, choice in
                    UserDefaults.standard.set(choice.rawValue, forKey: AppTheme.key)
                    asksThemeRelaunch = choice != AppTheme.current
                }
                if theme != AppTheme.current {
                    HStack {
                        Text("Le nouveau thème s'appliquera au prochain lancement.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Relancer maintenant") { AppLanguage.relaunch() }
                    }
                }
            }
            Section("IA") {
                Toggle("Autoriser les assistants IA à accéder à Sillon", isOn: $aiAllowed)
                Text("Une IA (Claude, ChatGPT…) peut alors chercher dans la bibliothèque, faire des playlists, corriger des informations et préparer des conversions. Tout s'annule avec ⌘Z, et une conversion attend toujours une confirmation.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if aiAllowed {
                    LabeledContent("Claude Code") {
                        copyButton("Copier la commande", AISetup.claudeCodeCommand)
                    }
                    LabeledContent("Claude Desktop et autres") {
                        copyButton("Copier la configuration", AISetup.configuration)
                    }
                }
            }
            soulseekSection
        }
        .formStyle(.grouped)
        .themed { $0.scrollContentBackground(.hidden).background(Color(nsColor: Theme.panel)) }
        .frame(width: 460)
        // La fenêtre prend la hauteur de son contenu, sans dépasser l'écran : avec Soulseek activé, la
        // liste devient plus haute que certains écrans, et le formulaire défile alors dans la fenêtre.
        .frame(maxHeight: Self.maxHeight)
        .fixedSize()
        .alert("Relancer Sillon pour appliquer le thème ?", isPresented: $asksThemeRelaunch) {
            Button("Relancer") { AppLanguage.relaunch() }
            Button("Plus tard", role: .cancel) {}
        } message: {
            Text("La musique en cours s'arrêtera. Avec « Plus tard », le thème s'appliquera au prochain lancement.")
        }
    }

    /// Les emplacements de la bibliothèque (disques, dossiers, partages de NAS montés) et le choix de l'original.
    @ViewBuilder private func librarySection(_ library: LibraryModel) -> some View {
        // `availableLocations` change à chaque disque branché ou débranché : la liste suit.
        let reachable = Set(library.availableLocations.values.map { $0.standardizedFileURL.path })
        let folders = Array(Set(((try? library.catalog.knownLocations()) ?? [:]).values.map { $0.standardizedFileURL.path }
            + LibraryModel.extraFolders.map { $0.standardizedFileURL.path })).sorted()
        Section("Bibliothèque") {
            ForEach(folders, id: \.self) { path in
                let isMounted = FileManager.default.fileExists(atPath: path)
                let status: LocalizedStringKey = reachable.contains(path) ? "utilisé" : isMounted ? "branché" : "non branché"
                LabeledContent(path) {
                    Text(status)
                        .foregroundStyle(.secondary)
                }
            }
            if folders.count > 1 {
                Picker("Original", selection: $originalFolder) {
                    Text("Le premier disque branché").tag("")
                    ForEach(folders, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: originalFolder) { library.refreshLocations() }
            }
            Text("L'original est l'endroit où Sillon range la musique ajoutée. Quand la même bibliothèque existe à deux endroits (un disque et sa copie sur un NAS, par exemple), c'est lui qui est lu en premier.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Ajouter un emplacement…") { library.chooseNewLocation() }
        }
    }

    @ViewBuilder private var soulseekSection: some View {
        Section("Soulseek") {
            Toggle("Utiliser Soulseek avec Sillon", isOn: $soulseekEnabled)
            if soulseekEnabled {
                Text("Ne partager que la musique dont on détient les droits de diffusion. Chacun est responsable de ce qu'il partage.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Partage").font(.headline)
                LabeledContent("SoulseekQt") {
                    Text(soulseekRunning ? "Ouvert" : "Fermé").foregroundStyle(.secondary)
                }
                ForEach((library?.availableLocations.values.sorted { $0.path < $1.path }) ?? [], id: \.self) { disk in
                    let music = disk.appending(path: LocationFolder.music)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(music.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                        HStack {
                            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([music]) }
                            copyButton("Copier le chemin", music.path)
                        }
                    }
                }
                Text("1. Ouvrir SoulseekQt.\n2. Dans les options de partage de SoulseekQt, ajouter ce dossier.\n3. Tout ce qui est ajouté ensuite à Sillon est partagé automatiquement : SoulseekQt relit ses dossiers partagés à son lancement ou avec sa commande de réanalyse.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Téléchargements").font(.headline)
                LabeledContent("Dossier") {
                    HStack {
                        Text(soulseekFolder.isEmpty ? String(localized: "Aucun") : URL(filePath: soulseekFolder).lastPathComponent)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choisir…") { chooseSoulseekFolder() }
                        if !soulseekFolder.isEmpty {
                            Button("Retirer") { soulseekFolder = "" }
                        }
                    }
                }
                Picker("Nouveaux fichiers", selection: $soulseekAutoAdd) {
                    Text("Demander avant d'ajouter").tag(false)
                    Text("Ajouter automatiquement à la bibliothèque").tag(true)
                }
                Text("Les fichiers du dossier de Soulseek ne sont jamais déplacés ni supprimés : Sillon en ajoute une copie à la bibliothèque.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            soulseekRunning = SoulseekQt.isRunning
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            soulseekRunning = SoulseekQt.isRunning
        }
    }

    private func chooseSoulseekFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choisir le dossier où SoulseekQt range les téléchargements terminés.")
        panel.prompt = String(localized: "Choisir")
        if panel.runModal() == .OK, let url = panel.url { soulseekFolder = url.path }
    }

    private func copyButton(_ title: LocalizedStringKey, _ text: String) -> some View {
        Button(copied == text ? "Copié" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = text
        }
    }
}

/// SoulseekQt est-il ouvert ? On le reconnaît à son identifiant (lu dans l'app installée), sinon à son nom.
enum SoulseekQt {
    static var isRunning: Bool {
        let identifier = Bundle(path: "/Applications/SoulseekQt.app")?.bundleIdentifier
        return NSWorkspace.shared.runningApplications.contains {
            ($0.bundleIdentifier != nil && $0.bundleIdentifier == identifier) || $0.localizedName == "SoulseekQt"
        }
    }
}

/// Ce qu'il faut donner à une IA pour qu'elle trouve Sillon : lancer `Sillon --mcp`.
enum AISetup {
    static var command: String { Bundle.main.executablePath ?? "/Applications/Sillon.app/Contents/MacOS/Sillon" }

    /// À coller dans le Terminal.
    static var claudeCodeCommand: String {
        // Une apostrophe dans le chemin de l'app ne doit pas casser la commande.
        "claude mcp add --scope user sillon -- '\(command.replacingOccurrences(of: "'", with: "'\\''"))' --mcp"
    }

    /// À coller dans le fichier de configuration d'une app d'IA (claude_desktop_config.json, Cursor, LM Studio…).
    static var configuration: String {
        let entry: [String: Any] = ["mcpServers": ["sillon": ["command": command, "args": ["--mcp"]]]]
        let data = try? JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// La langue de l'app : celle du système, ou une langue imposée à Sillon seul (comme le fait
/// Réglages Système → Général → Langue et région → Apps, qui écrit le même réglage).
enum AppLanguage: String, CaseIterable {
    case system, french = "fr", english = "en"

    /// Le nom de chaque choix, écrit dans sa propre langue (sauf « Comme le système »).
    var title: String {
        switch self {
        case .system: String(localized: "Comme le système")
        case .french: "Français"
        case .english: "English"
        }
    }

    private static let key = "AppleLanguages"

    /// Ce qui est réglé pour Sillon seul (et non la liste du système, qu'on lit aussi par `UserDefaults`).
    static var current: AppLanguage {
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? [String]
        guard let first = own?.first else { return .system }
        return first.hasPrefix("en") ? .english : first.hasPrefix("fr") ? .french : .system
    }

    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else {
            UserDefaults.standard.set([rawValue], forKey: Self.key)
        }
    }

    /// Relance Sillon : une nouvelle copie s'ouvre un instant après que celle-ci s'est fermée.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
