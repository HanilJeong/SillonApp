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

    /// Les morceaux à lire : ceux de l'album affichés (une recherche peut en cacher) dans l'ordre du disque,
    /// ou la playlist affichée. Le compte, la durée et « Lire » parlent des mêmes (manche 5, tour 976).
    private var rows: [Int64] {
        guard let album else { return model.rows }
        let shown = Set(model.rows)
        return model.rows(of: album).filter(shown.contains)
    }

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
                if album == nil, case .playlist(let id)? = model.selection {
                    // Le nom d'une playlist se renomme d'un clic, ici comme dans la colonne de gauche.
                    Text(model.sectionTitle)
                        .font(.headline)
                        .onTapGesture { model.renamingPlaylist = id }
                        .help("Cliquer pour renommer")
                } else {
                    Text(album.map(LibraryModel.title(of:)) ?? model.sectionTitle)
                        .font(.headline)
                }
                if let album {
                    Text(LibraryModel.artist(of: album))
                        .foregroundStyle(.secondary)
                }
                Text("^[\(rows.count) morceau](inflect: true) · \(Self.durationText(duration))")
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
            .disabled(rows.isEmpty)
            Button {
                model.player.playShuffled(rows)
            } label: {
                Label("Aléatoire", systemImage: "shuffle")
            }
            .disabled(rows.isEmpty)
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

    /// « 48 min » ou « 1 h 12 min », arrondi comme le total de la barre du bas ; « 12 s » sous la minute, pas « 0 min ».
    private static func durationText(_ seconds: TimeInterval) -> String {
        let rounded = seconds.rounded()
        let units: Set<Duration.UnitsFormatStyle.Unit> = rounded > 0 && rounded < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(rounded).formatted(.units(allowed: units, width: .abbreviated))
    }
}
