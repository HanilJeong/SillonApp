import AppKit
import SwiftUI

// Ce que macOS 15 sait faire et pas macOS 14 : sur un Mac plus ancien, Sillon fait sans, ou autrement.

extension View {
    /// La fenêtre qui montre cette vue ne se rouvre pas toute seule au lancement suivant. (Le modificateur
    /// de scène `restorationBehavior` n'existe qu'à partir de macOS 15, et une scène ne peut pas en dépendre.)
    func notRestorable() -> some View {
        background(NotRestorableWindow())
    }

    /// Fenêtre sans titre et barre d'outils transparente (macOS 15 et plus ; avant, la barre de titre reste).
    @ViewBuilder func hiddenWindowTitle() -> some View {
        if #available(macOS 15, *) {
            toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self
        }
    }

    /// Le curseur de redimensionnement d'une colonne, au survol.
    @ViewBuilder func columnResizeCursor() -> some View {
        if #available(macOS 15, *) {
            pointerStyle(.columnResize)
        } else {
            onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
        }
    }

    /// Le curseur en forme de main au survol, quand `active`.
    @ViewBuilder func linkCursor(_ active: Bool) -> some View {
        if #available(macOS 15, *) {
            pointerStyle(active ? .link : nil)
        } else {
            onHover { inside in
                guard active else { return }
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }
}

/// Retire sa fenêtre de la reprise de macOS, dès qu'elle l'accueille.
private struct NotRestorableWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isRestorable = false
        }
    }
}
