import Foundation
import SillonCore

extension LibraryModel {
    /// Sélectionne dans la playlist `id` les morceaux du bilan de santé : on y passe d'abord si elle n'est pas affichée.
    func selectHealthRows(_ rows: [Int64], in id: Playlist.ID) {
        guard !rows.isEmpty else { return }
        if selection == .playlist(id), search.isEmpty, openedAlbum == nil, selectRows(rows) { return }
        pendingSelection = rows
        extraSelection = []
        search = ""
        openedAlbum = nil
        selection = .playlist(id)
    }
}
