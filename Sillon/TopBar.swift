import AppKit
import SwiftUI

/// La barre du haut d'un thème maison : le titre de ce qui est affiché et la recherche, sur un fond plein.
/// Elle remplace la barre d'outils de macOS, dont le verre translucide ne va pas avec ces thèmes.
struct TopBar: View {
    @Bindable var model: LibraryModel
    @FocusState private var isSearching: Bool

    /// La place des trois boutons de la fenêtre (fermer, réduire, agrandir), à gauche.
    private static let windowButtonsWidth: CGFloat = 78
    static let height: CGFloat = 36

    var body: some View {
        HStack(spacing: 12) {
            Text(model.selectionTitle)
                .font(.headline)
                .lineLimit(1)
                .foregroundStyle(Color(nsColor: Theme.primaryText))
            Spacer(minLength: 12)
            FilterButton(model: model)
            MiniPlayerButton(player: model.player)
            searchField
        }
        .padding(.leading, Self.windowButtonsWidth)
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .background(Color(nsColor: Theme.chrome))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(nsColor: Theme.line)).frame(height: 1) }
        // ⌘F place le curseur dans la recherche, comme le faisait la barre d'outils.
        .background {
            Button("Rechercher") { isSearching = true }
                .keyboardShortcut("f")
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color(nsColor: Theme.secondaryText))
            TextField("Rechercher", text: $model.search)
                .textFieldStyle(.plain)
                .focused($isSearching)
                .onExitCommand {
                    model.search = ""
                    isSearching = false
                }
            if !model.search.isEmpty {
                Button("Effacer la recherche", systemImage: "xmark.circle.fill") { model.search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: Theme.secondaryText))
            }
        }
        .padding(.horizontal, 7)
        .frame(width: 220, height: 24)
        .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Color(nsColor: Theme.line), lineWidth: 1))
    }
}

/// Le bord droit de la colonne de gauche : un trait, qu'on tire pour changer la largeur de la colonne.
struct SidebarEdge: View {
    @Binding var width: Double
    /// La largeur au début du geste.
    @State private var startWidth: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: Theme.line))
            .frame(width: 1)
            // La prise est plus large que le trait, pour l'attraper sans viser.
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .columnResizeCursor()
                    .gesture(DragGesture(coordinateSpace: .global)
                        .onChanged { drag in
                            let start = startWidth ?? width
                            startWidth = start
                            width = min(420, max(200, start + drag.translation.width))
                        }
                        .onEnded { _ in startWidth = nil })
            }
            .accessibilityHidden(true)
    }
}

/// Retire la barre de titre de macOS de la fenêtre qui contient cette vue : le contenu monte jusqu'en haut,
/// et il ne reste du système que les trois boutons. La fenêtre se déplace toujours par sa bande du haut.
struct WindowChromeRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}
