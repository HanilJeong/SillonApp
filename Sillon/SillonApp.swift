import SwiftUI

/// Point d'entrée : macOS démarre ici. `Sillon --mcp` est la passerelle des IA, qui n'ouvre
/// aucune fenêtre ; sans cet argument, c'est l'app.
@main
enum Launch {
    static func main() {
        if CommandLine.arguments.contains("--mcp") { MCPBridge.run() }
        SillonApp.main()
    }
}

struct SillonApp: App {
    /// Le catalogue s'ouvre au lancement ; s'il est illisible, on l'affiche au lieu de planter.
    @State private var model = Result { try LibraryModel() }

    /// Un thème maison met toute l'app en sombre, quel que soit le réglage de macOS.
    init() {
        Theme.registerFonts()
        NSApplication.shared.appearance = Theme.appearance
    }

    /// Vrai tant que la bibliothèque n'a aucun morceau : les commandes qui en demandent un sont grisées.
    private var isLibraryEmpty: Bool { ((try? model.get())?.trackCount ?? 0) == 0 }

    var body: some Scene {
        Window("Sillon", id: "main") {
            Group {
                switch model {
                case .success(let model):
                    ContentView(model: model)
                        .task { await UpdateCheck.checkAtLaunch(model: model) }
                case .failure(let error):
                    ContentUnavailableView {
                        Label("Bibliothèque illisible", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error.localizedDescription)
                    } actions: {
                        Button("Afficher le dossier de la bibliothèque") {
                            NSWorkspace.shared.activateFileViewerSelecting([LibraryModel.catalogFolder])
                        }
                    }
                    .frame(minWidth: 900, minHeight: 550)
                }
            }
            .tint(Theme.controlTint)
            .fontDesign(Theme.fontDesign)
            .themedButtons()
        }
        // Le visualiseur, dans sa propre fenêtre : on la place où on veut, ou on la passe en plein écran.
        Window("Visualiseur", id: VisualizerWindow.id) {
            Group {
                if let player = (try? model.get())?.player { VisualizerWindow(player: player) }
            }
            .notRestorable()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 640, height: 360)
        .commandsRemoved()
        // Le mini lecteur : une petite fenêtre flottante, la pochette ou le visualiseur avec les commandes au survol.
        Window("Mini lecteur", id: MiniPlayerWindow.id) {
            Group {
                if let player = (try? model.get())?.player { MiniPlayerWindow(player: player) }
            }
            .notRestorable()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 220, height: 220)
        .commandsRemoved()
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nouvelle playlist") {
                    (try? model.get())?.newPlaylist(isFolder: false)
                }
                .keyboardShortcut("n")
                Button("Nouveau dossier de playlists") {
                    (try? model.get())?.newPlaylist(isFolder: true)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Nouvelle playlist intelligente…") {
                    (try? model.get())?.newSmartPlaylist()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                Divider()
                Button("Ajouter à la bibliothèque…") {
                    (try? model.get())?.chooseFilesToAdd()
                }
                .keyboardShortcut("o")
                Button("Importer une bibliothèque iTunes / Musique…") {
                    (try? model.get())?.isShowingImporter = true
                }
                Button("Venir d'un autre logiciel…") {
                    (try? model.get())?.isShowingSourceImport = true
                }
                Button("Sauvegarder la bibliothèque…") {
                    (try? model.get())?.backupSheet = .save
                }
                Button("Restaurer…") {
                    (try? model.get())?.backupSheet = .restore
                }
                .disabled((try? model.get())?.isReadOnly ?? true)
                Divider()
                Button("Retrouver les fichiers de la bibliothèque…") {
                    (try? model.get())?.chooseLibraryCopy()
                }
                .disabled(isLibraryEmpty)
                Button("Retrouver les fichiers manquants dans un dossier…") {
                    (try? model.get())?.chooseFolderOfMissingFiles()
                }
                .disabled(isLibraryEmpty)
                Divider()
                if let model = try? model.get() { DeviceSyncMenuButton(model: model) }
                if let model = try? model.get() { DiscBurnMenuButton(model: model) }
                if let model = try? model.get() { FileChangesMenuButton(model: model) }
                Button("Écrire les infos DJ dans les fichiers…") {
                    (try? model.get())?.writeDJInfoToFiles()
                }
                .disabled(isLibraryEmpty || ((try? model.get())?.isReadOnly ?? true))
                Button("Convertir des fichiers…") {
                    (try? model.get())?.chooseFilesToConvert()
                }
                Button("Remplacer des fichiers par lot…") {
                    (try? model.get())?.chooseReplacementFiles()
                }
                .disabled(isLibraryEmpty)
                Divider()
                Button("Afficher le dossier « À importer »") {
                    (try? model.get())?.revealInboxFolder()
                }
                Button("Mettre à jour le fichier XML pour rekordbox / Traktor") {
                    (try? model.get())?.writeBridgeNow()
                }
                Button("Afficher le fichier XML pour rekordbox / Traktor") {
                    (try? model.get())?.revealBridgeFile()
                }
            }
            // Pas de livre d'aide (« Aide Sillon » n'ouvrait qu'une alerte vide, manche 5, tour 1039) : le menu Aide mène
            // à la page de Sillon sur hanil.garden, où sont les questions fréquentes, et garde la recherche dans les menus.
            CommandGroup(replacing: .help) {
                Link("Aide et questions fréquentes de Sillon", destination: URL(string: "https://hanil.garden/sillon")!)
            }
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
                UpdateMenuButton(model: try? model.get())
                LicensesMenuButton()
            }
            CommandGroup(before: .toolbar) {
                if let player = (try? model.get())?.player {
                    VisualizerWindowButton(player: player)
                    MiniPlayerWindowButton(player: player)
                    Toggle("Mini visualiseur", isOn: Binding(get: { player.showsMiniVisualizer },
                                                             set: { player.showsMiniVisualizer = $0 }))
                    VisualizerStylePicker(player: player)
                    Divider()
                }
                if let mix = (try? model.get())?.mix {
                    Button(mix.isShown ? "Masquer la table de mixage" : "Afficher la table de mixage") { mix.isShown.toggle() }
                        .keyboardShortcut("m", modifiers: [.command, .shift])
                }
                if let player = (try? model.get())?.player {
                    Button(player.isEqualizerShown ? "Masquer l'égaliseur" : "Afficher l'égaliseur") { player.isEqualizerShown.toggle() }
                        .keyboardShortcut("e", modifiers: [.command, .option])
                    GraphicEqualizerWindowButton()
                    Divider()
                }
            }
            // Édition → Analyse : où en est l'analyse de toute la bibliothèque, et la piloter.
            CommandGroup(after: .pasteboard) {
                if let model = try? model.get() {
                    Divider()
                    Menu("Analyse") {
                        let done = max(0, model.analysisTotal - model.analysisBacklog)
                        Button("\(done) morceaux analysés sur \(model.analysisTotal)") {}
                            .disabled(true)
                        Button("État de l'analyse…") { model.isShowingAnalysis = true }
                        Divider()
                        if model.isAnalysisPaused {
                            Button("Reprendre l'analyse") { model.resumeAnalysis() }
                        } else {
                            Button("Mettre l'analyse en pause") { model.pauseAnalysis() }
                                .disabled(model.analysisBacklog == 0)
                        }
                        Button("Analyser les morceaux restants") { model.resumeAnalysis() }
                            .disabled(model.analysisBacklog == 0)
                        Button("Tout réanalyser…") { model.reanalyzeLibrary() }
                            .disabled(isLibraryEmpty)
                    }
                }
            }
            CommandMenu("Morceau") {
                // Sans aucun morceau, ces commandes ne peuvent rien faire.
                Group {
                    Button("Lire les informations") {
                        (try? model.get())?.showInfoFromMenu()
                    }
                    .keyboardShortcut("i")
                    Button("Spectrogramme") {
                        if let model = try? model.get(), let row = model.selectedTrackRows().first { model.showSpectrogram(of: row) }
                    }
                    // Analyse ou réanalyse la sélection ; un BPM ou une grille corrigés à la main sont gardés.
                    Button("Analyser le son") {
                        if let model = try? model.get() { model.analyze(model.selectedTrackRows()) }
                    }
                    Divider()
                    Menu("Corriger le BPM") {
                        ForEach(BPMCorrection.allCases, id: \.self) { correction in
                            if correction == .confirm { Divider() }
                            Button(correction.title) {
                                if let model = try? model.get() { model.multiplyBPM(of: model.selectedTrackRows(), by: correction.factor) }
                            }
                        }
                    }
                    Divider()
                    Button("Convertir…") {
                        if let model = try? model.get() { model.requestConversion(of: model.selectedTrackRows()) }
                    }
                    Button("Chercher la pochette…") {
                        if let model = try? model.get() { model.searchCover(for: model.selectedTrackRows()) }
                    }
                    Button("Nettoyer les tags…") {
                        if let model = try? model.get() { model.requestCleanup(of: model.selectedTrackRows()) }
                    }
                    Button("Aller au morceau en cours") { (try? model.get())?.goToCurrentTrack() }
                        .keyboardShortcut("l")
                    Button("Charger sur la platine A") {
                        if let model = try? model.get(), let row = model.selectedTrackRows().first { model.mix.load(row, on: .a) }
                    }
                    Button("Charger sur la platine B") {
                        if let model = try? model.get(), let row = model.selectedTrackRows().first { model.mix.load(row, on: .b) }
                    }
                    Divider()
                    Button("Remplacer le fichier…") {
                        if let model = try? model.get(), let row = model.selectedTrackRows().first { model.chooseReplacementFile(for: row) }
                    }
                    Divider()
                    Button("Fusionner tous les doublons…") {
                        (try? model.get())?.mergeAllDuplicates()
                    }
                }
                .disabled(isLibraryEmpty)
            }
            CommandMenu("Commandes") {
                let player = (try? model.get())?.player
                Button("Lecture / Pause") { (try? model.get())?.playOrPause() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Suivant") { player?.next() }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Précédent") { player?.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                if let player {
                    Toggle("Arrêter après ce morceau", isOn: Binding(get: { player.stopAfter.isArmed },
                                                                    set: { _ in player.toggleStopAfterCurrent() }))
                        .disabled(player.current == nil)
                }
                Divider()
                if let player {
                    Toggle("Lecture aléatoire", isOn: Binding(get: { player.isShuffled }, set: { player.isShuffled = $0 }))
                    Button(player.repeatMode == .off ? "Tout répéter" : player.repeatMode == .all ? "Répéter le morceau" : "Ne plus répéter") { player.cycleRepeatMode() }
                }
            }
        }
        // Les composants tiers et leurs licences.
        Window("À propos de Sillon", id: AboutView.id) {
            Group {
                AboutView().tint(Theme.controlTint).fontDesign(Theme.fontDesign)
            }
            .notRestorable()
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        Window("Licences", id: LicensesView.id) {
            Group {
                LicensesView().tint(Theme.controlTint).fontDesign(Theme.fontDesign)
            }
            .notRestorable()
        }
        .windowResizability(.contentMinSize)
        .commandsRemoved()
        // La synchronisation d'un baladeur se suit ici, pendant que l'app reste utilisable.
        Window("Appareil", id: DeviceSyncWindow.id) {
            Group {
                if let model = try? model.get() { DeviceSyncWindow(model: model).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes() }
            }
            .notRestorable()
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        // La gravure d'un CD : sa fenêtre à part (un disque vierge n'est pas un appareil).
        Window("Graver un CD", id: DiscBurnWindow.id) {
            Group {
                if let model = try? model.get() { DiscBurnWindow(model: model).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes() }
            }
            .notRestorable()
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        // L'égaliseur graphique à dix bandes du lecteur, dans sa propre fenêtre, comme dans iTunes.
        Window("Égaliseur graphique", id: GraphicEqualizerWindow.id) {
            Group {
                if let player = (try? model.get())?.player {
                    GraphicEqualizerWindow(player: player).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes()
                }
            }
            .notRestorable()
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
        // Les fichiers modifiés dans un autre logiciel : à régler quand on veut, pendant que l'app reste utilisable.
        Window("Fichiers modifiés ailleurs", id: FileChangesWindow.id) {
            Group {
                if let model = try? model.get() { FileChangesWindow(model: model).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes() }
            }
            .notRestorable()
        }
        .windowResizability(.contentMinSize)
        .commandsRemoved()
        // Le nettoyage des tags : aperçu avant / après, puis une seule modification annulable.
        Window("Nettoyer les tags", id: TagCleanupWindow.id) {
            Group {
                if let model = try? model.get() { TagCleanupWindow(model: model).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes() }
            }
            .notRestorable()
        }
        .windowResizability(.contentMinSize)
        .commandsRemoved()
        // Réglages… (⌘,) : la langue, le thème et l'accès des IA.
        Settings {
            SettingsView(library: try? model.get()).tint(Theme.controlTint).fontDesign(Theme.fontDesign).themedButtons().themedCheckboxes()
        }
    }
}
