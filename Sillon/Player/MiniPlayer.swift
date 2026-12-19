import SwiftUI
import SillonCore

/// Le bouton à côté de l'entonnoir des filtres : ouvre ou ferme le mini lecteur, et reste allumé tant qu'il est ouvert.
/// Même dessin que `FilterButton`, dans les deux présentations (thèmes maison et Classique).
struct MiniPlayerButton: View {
    let player: PlayerModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Button("Mini lecteur", systemImage: player.isMiniPlayerOpen ? "play.rectangle.fill" : "play.rectangle") {
            if player.isMiniPlayerOpen {
                dismissWindow(id: MiniPlayerWindow.id)
            } else {
                openWindow(id: MiniPlayerWindow.id)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(player.isMiniPlayerOpen ? Theme.accent : Color(nsColor: Theme.secondaryText))
        .help("Mini lecteur")
    }
}

/// Le menu Présentation : ouvre ou ferme le mini lecteur.
struct MiniPlayerWindowButton: View {
    let player: PlayerModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Button(player.isMiniPlayerOpen ? "Fermer le mini lecteur" : "Mini lecteur") {
            if player.isMiniPlayerOpen {
                dismissWindow(id: MiniPlayerWindow.id)
            } else {
                openWindow(id: MiniPlayerWindow.id)
            }
        }
    }
}

/// La fenêtre du mini lecteur : la pochette ou le visualiseur, et au survol les commandes du lecteur.
/// Elle appelle les mêmes fonctions de `PlayerModel` que la barre du lecteur : elle ne dépend pas de la fenêtre principale.
struct MiniPlayerWindow: View {
    static let id = "mini-player"
    @Bindable var player: PlayerModel
    @AppStorage("miniPlayerShowsCover") private var showsCover = false
    @AppStorage("miniPlayerFloats") private var floats = true
    @State private var isHovered = false
    /// La position choisie pendant qu'on fait glisser la barre.
    @State private var draggedPosition: Double?
    /// Vrai quand l'ouverture du mini lecteur a effacé la fenêtre principale.
    @State private var hidMainWindow = false
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        content
            .frame(minWidth: 160, maxWidth: 600, minHeight: 160, maxHeight: 600)
            .background(.black)
            .ignoresSafeArea()
            .overlay { if isHovered { controls.transition(.opacity) } }
            .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering } }
            .background(MiniPlayerWindowSetup(floats: floats, showsButtons: isHovered))
            .contextMenu {
                Picker("Affichage du mini lecteur", selection: $showsCover) {
                    Text("Visualiseur").tag(false)
                    Text("Pochette").tag(true)
                }
                .pickerStyle(.inline)
                if !showsCover { VisualizerStylePicker(player: player) }
                Divider()
                Toggle("Toujours au-dessus", isOn: $floats)
                Button("Fermer le mini lecteur") { dismissWindow(id: Self.id) }
            }
            .onAppear {
                player.isMiniPlayerOpen = true
                hideMainWindow()
            }
            // Une commande qui agit sur la fenêtre principale (fiche, table de mixage, nouvelle playlist…) la fait revenir.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didSendActionNotification)) { note in
                guard hidMainWindow, let item = note.userInfo?["MenuItem"] as? NSMenuItem, Self.needsMainWindow(item) else { return }
                hidMainWindow = false
                mainWindow?.makeKeyAndOrderFront(nil)
            }
            .onDisappear {
                player.isMiniPlayerOpen = false
                showMainWindow()
            }
    }

    /// Les commandes qui ne demandent pas la fenêtre principale : le menu de l'app, Commandes (la lecture), Fenêtre, Aide,
    /// et dans Présentation les fenêtres à part (visualiseur, mini lecteur, égaliseur graphique). Toutes les autres la demandent.
    private static func needsMainWindow(_ item: NSMenuItem) -> Bool {
        guard let mainMenu = NSApp.mainMenu else { return false }
        var menu = item.menu
        while let parent = menu?.supermenu, parent !== mainMenu { menu = parent }
        guard let top = mainMenu.items.first(where: { $0.submenu === menu }) else { return false }
        if top === mainMenu.items.first || top.submenu === NSApp.windowsMenu || top.submenu === NSApp.helpMenu
            || top.title == String(localized: "Commandes") { return false }
        let ownWindows = [String(localized: "Visualiseur"), String(localized: "Mini lecteur"), String(localized: "Mini visualiseur"),
                          String(localized: "Égaliseur graphique")]
        if ownWindows.contains(item.title) || item.menu?.title == String(localized: "Style du visualiseur") { return false }
        return true
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// Comme dans iTunes : la fenêtre principale s'efface tant que le mini lecteur est ouvert.
    /// Elle est retirée de l'écran sans être fermée : la sélection et le défilement sont gardés.
    /// En plein écran, réduite dans le Dock ou avec une feuille ouverte, elle reste où elle est.
    private func hideMainWindow() {
        guard let mainWindow, mainWindow.isVisible, !mainWindow.styleMask.contains(.fullScreen),
              mainWindow.attachedSheet == nil else { return }
        mainWindow.orderOut(nil)
        hidMainWindow = true
    }

    /// À la fermeture du mini lecteur, la fenêtre principale revient si c'est lui qui l'avait effacée, ou si elle avait
    /// été fermée pendant la lecture (le mini lecteur avait alors pris le relais).
    private func showMainWindow() {
        if player.miniPlayerReplacesMain {
            player.miniPlayerReplacesMain = false
            openWindow(id: "main")
            return
        }
        guard hidMainWindow else { return }
        hidMainWindow = false
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    @ViewBuilder private var content: some View {
        if showsCover {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    if let cover = player.cover {
                        Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.tertiary)
                    }
                }
                .clipped()
        } else {
            VisualizerView(player: player, style: player.visualizerStyle, frameRate: 30)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Text(titleLine)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            transport
            scrubber
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(10)
        .background(.black.opacity(0.55))
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
    }

    private var titleLine: String {
        guard let track = player.current else { return "" }
        return [track.title, track.artist].compactMap(\.self).joined(separator: " — ")
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { player.isShuffled.toggle() } label: {
                Label("Aléatoire", systemImage: "shuffle")
                    .foregroundStyle(player.isShuffled ? Theme.accent : Color.white.opacity(0.7))
            }
            .help(player.isShuffled ? "Désactiver la lecture aléatoire" : "Activer la lecture aléatoire")
            Button { player.previous() } label: { Label("Précédent", systemImage: "backward.fill") }
            Button { player.togglePlayPause() } label: {
                Label(player.isPlaying ? "Pause" : "Lecture", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 24)
            }
            Button { player.next() } label: { Label("Suivant", systemImage: "forward.fill") }
            Button { player.cycleRepeatMode() } label: {
                Label("Répéter", systemImage: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.7) : Theme.accent)
            }
            .help(PlayerBar.repeatHelp(player.repeatMode))
        }
        .disabled(player.current == nil)
    }

    private var scrubber: some View {
        // L'horloge ne tourne que pendant la lecture, comme celle de la barre du lecteur.
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying)) { _ in
            let _ = player.positionVersion
            let duration = player.duration
            let position = draggedPosition ?? player.position
            HStack(spacing: 6) {
                PlayerBar.timeLabel(PlayerBar.timeText(position), widest: PlayerBar.timeText(duration), alignment: .trailing)
                positionBar(progress: duration > 0 ? position / duration : 0, duration: duration)
                PlayerBar.timeLabel("-" + PlayerBar.timeText(duration - position), widest: "-" + PlayerBar.timeText(duration), alignment: .leading)
            }
            .monospacedDigit()
            .font(.caption2)
        }
        .disabled(player.current == nil)
    }

    /// Un clic ou un glissement place la lecture ; elle ne saute qu'au relâchement.
    private func positionBar(progress: Double, duration: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white.opacity(0.9)).frame(width: geo.size.width * min(max(progress, 0), 1))
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { draggedPosition = fraction($0.location.x, in: geo.size.width) * duration }
                .onEnded {
                    player.seek(to: fraction($0.location.x, in: geo.size.width) * duration)
                    draggedPosition = nil
                })
        }
        .frame(height: 14)
    }

    private func fraction(_ x: CGFloat, in width: CGFloat) -> Double {
        width > 0 ? Double(min(max(x / width, 0), 1)) : 0
    }
}

/// Règle ce que SwiftUI ne sait pas faire pour une fenêtre : le niveau (au-dessus des autres ou non),
/// le fond qui déplace la fenêtre, et la mémoire de la position et de la taille d'un lancement à l'autre.
private struct MiniPlayerWindowSetup: NSViewRepresentable {
    let floats: Bool
    /// Les boutons de la fenêtre (fermer, réduire, agrandir) ne se montrent qu'au survol, comme les commandes.
    let showsButtons: Bool

    func makeNSView(context: Context) -> NSView { SetupView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? SetupView else { return }
        view.floats = floats
        view.showsButtons = showsButtons
        view.apply()
    }

    private final class SetupView: NSView {
        var floats = true
        var showsButtons = false
        private var isRestored = false

        override func viewDidMoveToWindow() { apply() }

        func apply() {
            guard let window else { return }
            window.level = floats ? .floating : .normal
            window.isMovableByWindowBackground = true
            // Rester visible au-dessus d'une app en plein écran ; SwiftUI remet ce réglage à chaque mise à jour.
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = !showsButtons
            }
            if !isRestored {
                isRestored = true
                window.setFrameAutosaveName("SillonMiniPlayer")
            }
        }
    }
}
