import SwiftUI

/// Les icônes de la colonne de gauche dans les thèmes maison : des traits fins dessinés par Sillon,
/// pour ne plus reprendre celles d'Apple Music. Dessinées sur une grille de 16 × 16, comme leurs maquettes.
enum SidebarGlyph {
    case recent, artists, albums, genres, labels, allTracks, quality, duplicates, missingCover, release, playlist, folder, smart

    /// Les traits pleins.
    fileprivate var path: Path {
        var p = Path()
        switch self {
        case .recent:
            p.addEllipse(in: circle(7, 9, 5.5))
            p.addEllipse(in: circle(7, 9, 1.3))
            line(&p, (13.5, 1.5), (13.5, 5.5))
            line(&p, (11.5, 3.5), (15.5, 3.5))
        case .artists:
            p.addEllipse(in: circle(8, 5, 2.75))
            p.move(to: pt(2.5, 14.5))
            p.addCurve(to: pt(8, 9.25), control1: pt(2.5, 11.5), control2: pt(5, 9.25))
            p.addCurve(to: pt(13.5, 14.5), control1: pt(11, 9.25), control2: pt(13.5, 11.5))
        case .albums:
            p.addRoundedRect(in: CGRect(x: 1.5, y: 3, width: 9, height: 10), cornerSize: CGSize(width: 1, height: 1))
            // Le disque qui dépasse de sa pochette.
            let reach = asin(4.4 / 4.6)
            p.move(to: pt(10.5, 3.6))
            p.addArc(center: pt(10.5 - 4.6 * cos(reach), 8), radius: 4.6,
                     startAngle: .radians(-reach), endAngle: .radians(reach), clockwise: false)
            p.addEllipse(in: circle(11, 8, 1))
        case .genres:
            p.move(to: pt(1.75, 2.25))
            p.addLines([pt(1.75, 2.25), pt(7.25, 2.25), pt(14.25, 9.25), pt(9.25, 14.25), pt(2.25, 7.25)])
            p.closeSubpath()
            p.addEllipse(in: circle(5, 5.5, 1))
        case .labels:
            // Un disque et son macaron : là où le label est imprimé.
            p.addEllipse(in: circle(8, 8, 6.25))
            p.addEllipse(in: circle(8, 8, 2.5))
        case .allTracks:
            line(&p, (2, 7), (2, 9))
            line(&p, (4.75, 4.5), (4.75, 11.5))
            line(&p, (7.5, 2), (7.5, 14))
            line(&p, (10.25, 5), (10.25, 11))
            line(&p, (13, 3.5), (13, 12.5))
        case .quality:
            p.addEllipse(in: circle(6.75, 6.75, 5))
            line(&p, (10.5, 10.5), (14.5, 14.5))
            p.move(to: pt(4, 7))
            p.addLines([pt(4, 7), pt(5.3, 5.2), pt(6.7, 8.5), pt(8, 5.8), pt(9, 7)])
        case .duplicates:
            p.addEllipse(in: circle(5.75, 8, 4.25))
            p.addEllipse(in: circle(10.25, 8, 4.25))
        case .missingCover:
            p.addEllipse(in: circle(8, 8, 1.5))
        case .release:
            // Une fiche : une page au coin plié, avec ses lignes de texte.
            p.addLines([pt(3, 1.75), pt(10, 1.75), pt(13, 4.75), pt(13, 14.25), pt(3, 14.25)])
            p.closeSubpath()
            p.move(to: pt(10, 1.75))
            p.addLines([pt(10, 1.75), pt(10, 4.75), pt(13, 4.75)])
            line(&p, (5.5, 8), (10.5, 8))
            line(&p, (5.5, 11), (10.5, 11))
        case .playlist:
            line(&p, (1.75, 3.5), (10.75, 3.5))
            line(&p, (1.75, 7.5), (10.75, 7.5))
            line(&p, (1.75, 11.5), (6.75, 11.5))
            p.addEllipse(in: circle(11.75, 12, 1.75))
            p.move(to: pt(13.5, 12))
            p.addLines([pt(13.5, 12), pt(13.5, 5.5), pt(15, 6.25)])
        case .folder:
            p.addLines([pt(1.5, 4), pt(5.75, 4), pt(7.25, 5.5), pt(14.5, 5.5), pt(14.5, 13.5), pt(1.5, 13.5)])
            p.closeSubpath()
        case .smart:
            line(&p, (1.75, 3.5), (9.75, 3.5))
            line(&p, (1.75, 7.5), (7.75, 7.5))
            line(&p, (1.75, 11.5), (6.75, 11.5))
            line(&p, (12.5, 7), (12.5, 13))
            line(&p, (9.5, 10), (15.5, 10))
        }
        return p
    }

    /// Les traits en pointillés : le cadre vide d'une pochette manquante.
    fileprivate var dashedPath: Path? {
        guard self == .missingCover else { return nil }
        return Path(roundedRect: CGRect(x: 2, y: 2, width: 12, height: 12), cornerSize: CGSize(width: 1, height: 1))
    }
}

private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect { CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r) }
private func line(_ p: inout Path, _ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
    p.move(to: pt(a.0, a.1))
    p.addLine(to: pt(b.0, b.1))
}

/// Une icône de la colonne de gauche. Sa couleur est donnée ici, pas par macOS : la liste ne la
/// teinte plus en bleu. Sur la ligne choisie, elle prend la couleur du texte, pour rester lisible.
struct SidebarIcon: View {
    let glyph: SidebarGlyph
    @Environment(\.isSidebarRowSelected) private var isSelected

    var body: some View {
        let color = isSelected ? Color(nsColor: Theme.primaryText) : (Theme.sidebarIcon ?? .secondary)
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let style = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            context.stroke(glyph.path, with: .color(color), style: style)
            if let dashed = glyph.dashedPath {
                context.stroke(dashed, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [2.2, 2]))
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - La sélection

extension EnvironmentValues {
    /// Vrai sur la ligne choisie de la colonne de gauche (thèmes maison).
    @Entry var isSidebarRowSelected = false
}

extension View {
    /// Thèmes maison : dit à l'icône de la ligne si elle est choisie, pour qu'elle s'éclaircisse, et dessine
    /// la sélection nous-mêmes, d'un aplat de la couleur du thème (celle de macOS est translucide).
    @ViewBuilder func sidebarRow(selected: Bool) -> some View {
        if Theme.isCustom {
            environment(\.isSidebarRowSelected, selected)
                .listRowBackground(RoundedRectangle(cornerRadius: Theme.buttonRadius)
                    .fill(selected ? Color(nsColor: Theme.selection) : .clear)
                    .padding(.horizontal, 6))
                // Mode texte : le texte passe en noir sur la sélection cyan.
                .foregroundStyle(selected ? Theme.selectionText.map { Color(nsColor: $0) } ?? Color(nsColor: Theme.primaryText) : Color(nsColor: Theme.primaryText))
        } else {
            self
        }
    }
}

/// La ligne choisie de la colonne de gauche en gris au lieu du bleu de macOS. macOS dessine en gris la
/// sélection « non accentuée » (celle d'une fenêtre en arrière-plan) : on garde les lignes dans cet état.
/// La liste de SwiftUI repose sur un `NSOutlineView`, que l'on retrouve en remontant depuis cette vue ;
/// AppKit remet l'accent quand la liste prend le clavier ou que la sélection change, d'où les observateurs.
struct SidebarHighlightRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Finder)?.calm() }

    private final class Finder: NSView {
        private weak var outline: NSOutlineView?
        /// Gardés tant que la colonne existe : elle vit aussi longtemps que la fenêtre.
        private var observers: [NSObjectProtocol] = []
        private var responderWatch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard outline == nil, let window else { return }
            var ancestor = superview
            while let view = ancestor, outline == nil {
                outline = Self.outline(in: view)
                ancestor = view.superview
            }
            guard let outline else { return }
            let center = NotificationCenter.default
            let names: [(Notification.Name, AnyObject)] = [
                (NSOutlineView.selectionDidChangeNotification, outline),
                (NSOutlineView.itemDidExpandNotification, outline),
                (NSView.frameDidChangeNotification, outline),
                (NSWindow.didBecomeKeyNotification, window),
            ]
            observers = names.map { name, object in
                center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.calmSoon() }
                }
            }
            responderWatch = window.observe(\.firstResponder) { [weak self] _, _ in
                DispatchQueue.main.async { self?.calmSoon() }
            }
            calm()
        }

        /// Après AppKit, qui remet l'accent dans la même boucle.
        private func calmSoon() {
            calm()
            DispatchQueue.main.async { [weak self] in self?.calm() }
        }

        func calm() {
            // La sélection est dessinée par `sidebarRow` : macOS ne dessine plus la sienne.
            outline?.selectionHighlightStyle = .none
            outline?.enumerateAvailableRowViews { row, _ in
                if row.isEmphasized { row.isEmphasized = false }
            }
        }

        private static func outline(in view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            for child in view.subviews {
                if let found = outline(in: child) { return found }
            }
            return nil
        }
    }
}
