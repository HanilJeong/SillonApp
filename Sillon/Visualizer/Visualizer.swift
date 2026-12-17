import MetalKit
import SwiftUI
import SillonCore

/// Un visualiseur : redessiné au rythme de l'écran pendant la lecture, immobile en pause.
///
/// C'est une vue AppKit à part, dessinée par la carte graphique (Metal). Dans SwiftUI, chaque image faisait
/// recalculer la mise en page de toute la fenêtre ; dessinés au processeur, les visuels coûtaient jusqu'à un tiers d'un cœur.
struct VisualizerView: NSViewRepresentable {
    let player: PlayerModel
    var style: VisualizerStyle
    /// Images par seconde : 30 suffisent au petit visualiseur.
    var frameRate: Float = 60

    func makeNSView(context: Context) -> VisualizerCanvas {
        VisualizerCanvas(player: player, frameRate: frameRate)
    }

    func updateNSView(_ view: VisualizerCanvas, context: Context) {
        view.style = style
        view.isRunning = player.isPlaying || player.isMixPlaying
    }
}

final class VisualizerCanvas: MTKView {
    private let player: PlayerModel
    private let frameRate: Float
    private let state = VisualizerState()
    private var displayLink: CADisplayLink?
    /// En grand, on dessine en 1080p au plus, puis l'image est agrandie : la différence ne se voit pas sur un visuel qui bouge.
    private static let maxPixels: CGFloat = 1920 * 1080

    var style: VisualizerStyle = .plasma {
        didSet { if style != oldValue { needsDisplay = true } }
    }
    var isRunning = false {
        didSet { displayLink?.isPaused = !isRunning }
    }

    init(player: PlayerModel, frameRate: Float) {
        self.player = player
        self.frameRate = frameRate
        super.init(frame: .zero, device: VisualizerRenderer.shared?.device)
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        framebufferOnly = true
        autoResizeDrawable = false
        // L'horloge, c'est notre propre lien avec l'écran : la vue ne dessine que quand on le lui demande.
        isPaused = true
        enableSetNeedsDisplay = true
        layer?.isOpaque = true
    }

    required init(coder: NSCoder) { fatalError() }

    /// Les clics passent au travers : SwiftUI s'en occupe (agrandir, menu).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        let scale = min(window?.backingScaleFactor ?? 2, (Self.maxPixels / (bounds.width * bounds.height)).squareRoot())
        drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, displayLink == nil {
            updateDrawableSize()
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: frameRate, preferred: frameRate)
            link.isPaused = !isRunning
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if window == nil, let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        state.advance(to: link.timestamp, with: player.spectrum())
        draw()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let renderer = VisualizerRenderer.shared, drawableSize.width >= 1,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = renderer.queue.makeCommandBuffer() else { return }
        state.render(style, renderer: renderer, commands: commands, screen: pass, size: drawableSize, points: bounds.size)
        commands.present(drawable)
        commands.commit()
    }
}

/// Le petit visualiseur, en bas de la colonne de gauche. Au survol : une croix pour le masquer,
/// un bouton pour passer en plein écran. Un clic dessus ne fait rien.
struct MiniVisualizer: View {
    let player: PlayerModel
    @State private var isHovered = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VisualizerView(player: player, style: player.visualizerStyle, frameRate: 30)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) {
                if player.current == nil && !player.isMixPlaying {
                    Text("Lancer un morceau").font(.caption2).foregroundStyle(.secondary).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    HStack(spacing: 4) {
                        button("Plein écran", systemImage: "arrow.up.left.and.arrow.down.right") {
                            player.opensVisualizerFullScreen = true
                            openWindow(id: VisualizerWindow.id)
                        }
                        button("Masquer le mini visualiseur", systemImage: "xmark") {
                            player.showsMiniVisualizer = false
                        }
                    }
                    .padding(5)
                    .transition(.opacity)
                }
            }
            .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering } }
            .contextMenu { VisualizerStylePicker(player: player) }
    }

    private func button(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 18, height: 18)
                .background(.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Le choix du style, pour les menus.
struct VisualizerStylePicker: View {
    @Bindable var player: PlayerModel

    var body: some View {
        Picker("Style du visualiseur", selection: $player.visualizerStyle) {
            ForEach(VisualizerStyle.allCases) { Text($0.name).tag($0) }
        }
    }
}

/// Le menu Présentation : ouvre ou ferme la fenêtre du visualiseur (⌘T).
struct VisualizerWindowButton: View {
    let player: PlayerModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Button(player.isVisualizerWindowOpen ? "Fermer le visualiseur" : "Visualiseur") {
            if player.isVisualizerWindowOpen {
                dismissWindow(id: VisualizerWindow.id)
            } else {
                openWindow(id: VisualizerWindow.id)
            }
        }
        .keyboardShortcut("t")
    }
}

/// La fenêtre du visualiseur : rien que l'image. Les commandes apparaissent quand la souris bouge.
/// Échap sort du plein écran, puis ferme la fenêtre ; ← → changent de style ; double-clic : plein écran.
struct VisualizerWindow: View {
    static let id = "visualizer"
    @Bindable var player: PlayerModel
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    @FocusState private var isFocused: Bool
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VisualizerView(player: player, style: player.visualizerStyle)
            .background(.black)
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                if showsControls { controls.transition(.opacity) }
            }
            .onContinuousHover { _ in revealControls() }
            .onTapGesture(count: 2) { toggleFullScreen() }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onKeyPress(.escape) {
                if let window, window.styleMask.contains(.fullScreen) {
                    toggleFullScreen()
                } else {
                    dismissWindow(id: Self.id)
                }
                return .handled
            }
            .onKeyPress(.leftArrow) { player.visualizerStyle = player.visualizerStyle.next(-1); return .handled }
            .onKeyPress(.rightArrow) { player.visualizerStyle = player.visualizerStyle.next(1); return .handled }
            .onKeyPress(.space) { player.togglePlayPause(); return .handled }
            .frame(minWidth: 320, minHeight: 180)
            .onAppear {
                player.isVisualizerWindowOpen = true
                isFocused = true
                revealControls()
                // Ouverte par le bouton plein écran du mini visualiseur : la fenêtre passe tout de suite en plein écran.
                if player.opensVisualizerFullScreen {
                    player.opensVisualizerFullScreen = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { toggleFullScreen() }
                }
            }
            .onDisappear { player.isVisualizerWindowOpen = false }
    }

    private var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Self.id) == true }
    }

    /// macOS range une deuxième fenêtre parmi les fenêtres d'appoint, qui n'ont pas droit au plein écran :
    /// on le lui rend juste avant de le demander (SwiftUI remet son réglage à chaque mise à jour).
    private func toggleFullScreen() {
        guard let window else { return }
        window.collectionBehavior.remove(.fullScreenAuxiliary)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toggleFullScreen(nil)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Style", selection: $player.visualizerStyle) {
                ForEach(VisualizerStyle.allCases) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            if let track = player.current {
                Text(LibraryModel.displayName(of: track)).lineLimit(1).foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            Button("Plein écran", systemImage: "arrow.up.left.and.arrow.down.right") { toggleFullScreen() }
                .labelStyle(.iconOnly)
                .help("Plein écran (double-clic sur l'image)")
        }
        .padding(10)
        .background(Theme.isCustom ? AnyShapeStyle(Color.black.opacity(0.75)) : AnyShapeStyle(.ultraThinMaterial.opacity(0.8)))
    }

    /// Les commandes s'effacent après quelques secondes sans bouger la souris.
    private func revealControls() {
        withAnimation { showsControls = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation { showsControls = false }
        }
    }
}
