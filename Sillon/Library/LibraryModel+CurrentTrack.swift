import Foundation

extension LibraryModel {
    /// ⌘L : sélectionne le morceau en cours de lecture dans la liste affichée et défile jusqu'à lui.
    /// S'il n'y est pas, on passe d'abord à « Tous les morceaux ».
    func goToCurrentTrack() {
        guard let row = player.currentRow else { return }
        if !isShowingAlbumGrid, rows.contains(row), revealRow(row) { return }
        let alreadyThere = selection == .allTracks && search.isEmpty && openedAlbum == nil
        guard !alreadyThere else { return }
        pendingReveal = row
        extraSelection = []
        search = ""
        selection = .allTracks
        openedAlbum = nil
    }
}
