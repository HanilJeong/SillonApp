import SwiftUI
import SillonCore

/// L'en-tête au-dessus des morceaux d'un album ouvert ou d'une playlist : de quoi la lire (dans l'ordre
/// ou au hasard), combien de morceaux elle contient et combien de temps elle dure.
/// Un album a en plus sa pochette et un bouton de retour à la grille.
struct AlbumHeader: View {
    let model: LibraryModel
    /// L'album ouvert, `nil` pour une playlist.
    var album: AlbumSummary?
    @State private var duration: TimeInterval = 0

    /// Les morceaux à lire : ceux de l'album dans l'ordre du disque, ou la playlist affichée.
    private var rows: [Int64] { album.map { model.rows(of: $0) } ?? model.rows }

    var body: some View {
        HStack(spacing: 14) {
            if let album {
                Button {
                    model.openedAlbum = nil
                } label: {
                    Label(model.sectionTitle, systemImage: "chevron.left")
                }
                CoverView(album: album, model: model)
                    .frame(width: 56, height: 56)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(album.map(LibraryModel.title(of:)) ?? model.sectionTitle)
                    .font(.headline)
                if let album {
                    Text(LibraryModel.artist(of: album))
                        .foregroundStyle(.secondary)
                }
                Text("^[\(model.rows.count) morceau](inflect: true) · \(Self.durationText(duration))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.player.play(rows, at: 0)
            } label: {
                Label("Lire", systemImage: "play.fill")
            }
            .prominentButton()
            .buttonStyle(.borderedProminent)
            Button {
                model.player.playShuffled(rows)
            } label: {
                Label("Aléatoire", systemImage: "shuffle")
            }
            .themedButtons()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .themed { $0.background(Color(nsColor: Theme.header)) }
        .overlay(alignment: .bottom) { Divider() }
        .task(id: model.rowsVersion) {
            duration = (try? model.catalog.totalDuration(ofRows: rows)) ?? 0
        }
    }

    /// « 48 min » ou « 1 h 12 min ».
    private static func durationText(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: seconds) ?? ""
    }
}
