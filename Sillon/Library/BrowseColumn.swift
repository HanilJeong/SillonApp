import SwiftUI
import SillonCore

/// La liste des artistes, des genres ou des labels, à gauche des morceaux : en choisir un n'affiche que les siens.
struct BrowseColumn: View {
    @Bindable var model: LibraryModel
    let grouping: TrackGrouping

    /// Une ligne de la liste : « tous », ou un artiste (ou un genre).
    private enum Row: Hashable {
        case all
        case group(String)
    }

    var body: some View {
        List(selection: Binding<Row?>(
            get: { model.browsedName.map(Row.group) ?? .all },
            set: { if case .group(let name) = $0 { model.browsedName = name } else { model.browsedName = nil } }
        )) {
            Text(grouping == .artist ? "Tous les artistes" : grouping == .genre ? "Tous les genres" : "Tous les labels")
                .badge(model.groupsTotal ?? model.trackCount)
                .tag(Row.all)
            ForEach(model.groups) { group in
                Text(LibraryModel.name(of: group.name, in: grouping))
                    // Un nom très long tient sur une ligne, coupé au milieu ; il est en entier au survol.
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(LibraryModel.name(of: group.name, in: grouping))
                    .foregroundStyle(group.name.isEmpty ? .secondary : .primary)
                    .badge(group.trackCount)
                    .tag(Row.group(group.name))
            }
        }
        .themed { $0.scrollContentBackground(.hidden).background(Color(nsColor: Theme.panel)) }
        .frame(width: 240)
    }
}
