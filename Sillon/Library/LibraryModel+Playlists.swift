import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    // MARK: - Playlists

    /// La playlist affichée peut être modifiée (réordonner, retirer) : elle est montrée
    /// en entier et dans son ordre à elle.
    var canEditShownPlaylist: Bool {
        isShowingPlaylist && !isShowingSmartPlaylist && openedAlbum == nil && search.isEmpty && sortKey == nil && ascending
    }

    /// Une playlist ordinaire affichée, même cherchée ou triée : on peut en retirer des morceaux (pas les réordonner).
    var canRemoveFromShownPlaylist: Bool {
        isShowingPlaylist && !isShowingSmartPlaylist && openedAlbum == nil
    }

    /// La playlist affichée est intelligente : son contenu se calcule, il ne se modifie pas à la main.
    var isShowingSmartPlaylist: Bool {
        if case .playlist(let id) = selection { summaries[id]?.isSmart == true } else { false }
    }

    /// Crée une playlist ou un dossier, et laisse aussitôt taper son nom.
    func newPlaylist(isFolder: Bool, in parent: Playlist.ID? = nil) {
        guard !refusesEdits() else { return }
        let name = isFolder ? String(localized: "Nouveau dossier de playlists") : String(localized: "Nouvelle playlist")
        guard let created = try? catalog.createPlaylist(named: name, in: parent, isFolder: isFolder) else { return }
        registerUndo(name, created.undo)
        playlistsChanged()
        if !isFolder { selection = .playlist(created.id) }
        renamingPlaylist = created.id
    }

    func renamePlaylist(_ id: Playlist.ID, to name: String) {
        renamingPlaylist = nil
        guard !refusesEdits() else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != summaries[id]?.name, let undo = try? catalog.renamePlaylist(id, to: name) else { return }
        registerUndo(String(localized: "Renommer"), undo)
        playlistsChanged()
    }

    /// Range une playlist ou un dossier dans le dossier `parent` (`nil` : hors de tout dossier).
    func movePlaylist(_ id: Playlist.ID, into parent: Playlist.ID?) {
        guard !refusesEdits() else { return }
        guard let summary = summaries[id], summary.parentID != parent,
              let undo = try? catalog.movePlaylist(id, into: parent) else { return }
        registerUndo(String(localized: "Déplacer"), undo)
        playlistsChanged()
    }

    func deletePlaylist(_ id: Playlist.ID) {
        guard !refusesEdits() else { return }
        guard let summary = summaries[id] else { return }
        let alert = NSAlert()
        alert.messageText = summary.isFolder
            ? String(localized: "Supprimer le dossier « \(summary.name) » et tout ce qu'il contient ?")
            : String(localized: "Supprimer la playlist « \(summary.name) » ?")
        alert.informativeText = String(localized: "Les morceaux restent dans la bibliothèque. Annulation possible avec ⌘Z.")
        alert.addButton(withTitle: String(localized: "Supprimer"))
        alert.addButton(withTitle: String(localized: "Annuler"))
        guard alert.runModal() == .alertFirstButtonReturn, let undo = try? catalog.deletePlaylist(id) else { return }
        registerUndo(String(localized: "Supprimer"), undo)
        playlistsChanged()
    }

    /// Range plusieurs playlists dans le dossier `parent` (`nil` : hors de tout dossier), en une seule annulation.
    func movePlaylists(_ ids: [Playlist.ID], into parent: Playlist.ID?) {
        guard !refusesEdits() else { return }
        var first: PlaylistsSnapshot?
        for id in ids where summaries[id]?.parentID != parent {
            guard let undo = try? catalog.movePlaylist(id, into: parent) else { continue }
            if first == nil { first = undo }
        }
        guard let first else { return }
        registerUndo(String(localized: "Déplacer"), first)
        playlistsChanged()
    }

    /// Range plusieurs playlists dans un nouveau dossier, créé là où elles sont, et laisse taper son nom.
    func groupPlaylists(_ ids: [Playlist.ID]) {
        guard !refusesEdits() else { return }
        guard !ids.isEmpty else { return }
        let parents = Set(ids.map { summaries[$0]?.parentID })
        let parent = parents.count == 1 ? parents.first! : nil
        guard let created = try? catalog.createPlaylist(named: String(localized: "Nouveau dossier de playlists"), in: parent, isFolder: true) else { return }
        for id in ids { _ = try? catalog.movePlaylist(id, into: created.id) }
        // La photo d'avant la création suffit à tout annuler.
        registerUndo(String(localized: "Déplacer vers un dossier"), created.undo)
        playlistsChanged()
        renamingPlaylist = created.id
    }

    /// Supprime plusieurs playlists, après confirmation ; une seule annulation les fait toutes revenir.
    func deletePlaylists(_ ids: [Playlist.ID]) {
        guard !refusesEdits() else { return }
        guard ids.count > 1 else {
            if let id = ids.first { deletePlaylist(id) }
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Supprimer ces \(ids.count) playlists ?")
        alert.informativeText = String(localized: "Les morceaux restent dans la bibliothèque. Annulation possible avec ⌘Z.")
        alert.addButton(withTitle: String(localized: "Supprimer"))
        alert.addButton(withTitle: String(localized: "Annuler"))
        guard alert.runModal() == .alertFirstButtonReturn, let undo = try? catalog.deletePlaylists(ids) else { return }
        registerUndo(String(localized: "Supprimer"), undo)
        extraSelection = []
        playlistsChanged()
    }

    /// Les dossiers où ranger des playlists, avec leur chemin (« Soirées ▸ 2026 »), dans l'ordre de la colonne.
    var folderChoices: [(id: Playlist.ID, title: String)] {
        func walk(_ nodes: [PlaylistNode], path: String) -> [(id: Playlist.ID, title: String)] {
            nodes.flatMap { node -> [(id: Playlist.ID, title: String)] in
                guard node.summary.isFolder else { return [] }
                let title = path.isEmpty ? node.summary.name : "\(path) ▸ \(node.summary.name)"
                return [(node.id, title)] + walk(node.children ?? [], path: title)
            }
        }
        return walk(playlistTree, path: "")
    }

    func add(_ trackRows: [Int64], toPlaylist id: Playlist.ID) {
        guard let current = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))) else { return }
        setEntries(current + trackRows, of: id, actionName: String(localized: "Ajouter à la playlist"))
    }

    /// Retire de la playlist affichée les lignes `indexes` (les morceaux restent dans la bibliothèque).
    func removeFromShownPlaylist(at indexes: IndexSet) {
        guard let (id, current) = shownPlaylistEntries else { return }
        let kept = current.enumerated().filter { !indexes.contains($0.offset) }.map(\.element)
        setEntries(kept, of: id, actionName: String(localized: "Retirer de la playlist"))
    }

    /// Retire de la playlist affichée, cherchée ou triée, les lignes affichées `indexes`. La k-ième ligne d'un morceau
    /// présent plusieurs fois est sa k-ième place dans la playlist : la recherche garde l'ordre, et le tri départage
    /// ses places (mêmes valeurs) par l'ordre de la playlist (`Catalog.trackRows`).
    func removeFromShownPlaylist(shownIndexes indexes: IndexSet) {
        guard canRemoveFromShownPlaylist, case .playlist(let id) = selection,
              let current = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))) else { return }
        struct Place: Hashable { let row: Int64; let occurrence: Int }
        var seen: [Int64: Int] = [:], chosen = Set<Place>()
        // L'ordre de la playlist à l'envers : on compte les places depuis le bas.
        let shown = sortKey == nil && !ascending ? Array(rows.enumerated().reversed()) : Array(rows.enumerated())
        for (index, row) in shown {
            let occurrence = seen[row, default: 0]
            seen[row] = occurrence + 1
            if indexes.contains(index) { chosen.insert(Place(row: row, occurrence: occurrence)) }
        }
        seen = [:]
        let kept = current.filter { row in
            let occurrence = seen[row, default: 0]
            seen[row] = occurrence + 1
            return !chosen.contains(Place(row: row, occurrence: occurrence))
        }
        setEntries(kept, of: id, actionName: String(localized: "Retirer de la playlist"))
    }

    /// Déplace les lignes `indexes` de la playlist affichée juste avant la ligne `destination`.
    func moveInShownPlaylist(from indexes: IndexSet, to destination: Int) {
        guard let (id, current) = shownPlaylistEntries else { return }
        var reordered = current.enumerated().filter { !indexes.contains($0.offset) }.map(\.element)
        reordered.insert(contentsOf: indexes.map { current[$0] }, at: destination - indexes.count(in: 0..<destination))
        setEntries(reordered, of: id, actionName: String(localized: "Réordonner"))
    }

    /// Ce qu'on vient de lâcher sur la colonne de gauche : des morceaux sur une playlist,
    /// ou une playlist sur un dossier (`target` à `nil` : hors de tout dossier).
    func drop(_ items: [String], onto target: Playlist.ID?) -> Bool {
        // Un album glissé apporte plusieurs numéros de ligne, séparés par des virgules.
        var trackRows = items.filter { $0.hasPrefix(DragPayload.tracks) }
            .flatMap { $0.dropFirst(DragPayload.tracks.count).split(separator: ",").compactMap { Int64($0) } }
        // Plusieurs lignes du tableau arrivent dans le désordre : ce sont celles du glisser en cours, on reprend leur ordre.
        if trackRows.count > 1, trackRows.sorted() == OwnDrag.rows.sorted() { trackRows = OwnDrag.rows }
        let playlists = items.compactMap { $0.hasPrefix(DragPayload.playlist) ? UUID(uuidString: String($0.dropFirst(DragPayload.playlist.count))) : nil }
        let targetIsFolder = target.flatMap { summaries[$0]?.isFolder }
        if let target, targetIsFolder == false, summaries[target]?.isSmart == false, !trackRows.isEmpty {
            add(trackRows, toPlaylist: target)
            return true
        }
        if targetIsFolder != false, !playlists.isEmpty {
            for id in playlists { movePlaylist(id, into: target) }
            return true
        }
        return false
    }

    /// La playlist affichée et son contenu, si le tableau montre bien ce contenu tel quel.
    private var shownPlaylistEntries: (Playlist.ID, [Int64])? {
        guard canEditShownPlaylist, case .playlist(let id) = selection,
              let current = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))), current == rows else { return nil }
        return (id, current)
    }

    func setEntries(_ trackRows: [Int64], of id: Playlist.ID, actionName: String) {
        guard !refusesEdits() else { return }
        guard let old = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))), old != trackRows,
              (try? catalog.setEntries(trackRows, of: id)) != nil else { return }
        // Ce qui a quitté la playlist quitte aussi « À suivre », si la lecture vient d'elle.
        var lost = old
        for row in trackRows { if let place = lost.firstIndex(of: row) { lost.remove(at: place) } }
        player.playlistLost(lost, from: id)
        // Annuler, c'est remettre l'ancien contenu ; ce qui prépare du même coup « Rétablir ».
        undoManager?.registerUndo(withTarget: self) { $0.setEntries(old, of: id, actionName: actionName) }
        undoManager?.setActionName(actionName)
        playlistsChanged()
    }

    func registerUndo(_ actionName: String, _ snapshot: PlaylistsSnapshot) {
        undoManager?.registerUndo(withTarget: self) { model in
            guard let redo = try? model.catalog.restorePlaylists(snapshot) else { return }
            model.registerUndo(actionName, redo)
            model.playlistsChanged()
        }
        undoManager?.setActionName(actionName)
    }

    func playlistsChanged() {
        // Les playlists ne changent ni les morceaux ni leurs fichiers : doublons, pochettes et analyse restent comme ils sont.
        try? reload(full: false)
        updateBridge()
        // La playlist affichée vient de disparaître.
        if case .playlist(let id) = selection, summaries[id] == nil { selection = .recentAlbums }
        extraSelection = extraSelection.filter { if case .playlist(let id) = $0 { summaries[id] != nil } else { true } }
    }
}
