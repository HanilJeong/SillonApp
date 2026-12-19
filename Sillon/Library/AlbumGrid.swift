import SwiftUI
import SillonCore

/// La grille des albums, du plus récemment ajouté au plus ancien.
/// Un clic ouvre l'album ; ⌘-clic et ⇧-clic en choisissent plusieurs, et le menu contextuel agit sur tous.
struct AlbumGrid: View {
    let model: LibraryModel
    /// Le dernier album cliqué : le point de départ d'un ⇧-clic.
    @State private var anchor: AlbumSummary.ID?
    @FocusState private var isFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: Theme.albumCoverSize, maximum: Theme.albumCoverSize * 1.4),
                                    spacing: Theme.albumSpacing, alignment: .top)]

    var body: some View {
        GeometryReader { geometry in
        ScrollView {
            // « Lazy » : seuls les albums à l'écran sont construits, et leur pochette chargée.
            LazyVGrid(columns: columns, spacing: Theme.albumSpacing) {
                ForEach(model.albums) { album in
                    AlbumCell(album: album, model: model, isSelected: model.selectedAlbums.contains(album.id))
                        .onTapGesture { click(album) }
                        .accessibilityAddTraits(.isButton)
                        .draggable(dragPayload(for: album))
                        .contextMenu { AlbumMenu(albums: concerned(by: album), model: model) }
                }
            }
            .padding(Theme.albumSpacing)
            // Un clic dans le vide (entre les albums ou sous le dernier), ou Échap, vide la sélection.
            .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { model.selectedAlbums = [] }
        }
        }
        .background(Theme.contentBackground)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onExitCommand { model.selectedAlbums = [] }
        .onCommand(#selector(NSResponder.selectAll(_:))) { model.selectedAlbums = Set(model.albums.map(\.id)) }
    }

    private func click(_ album: AlbumSummary) {
        isFocused = true
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        if modifiers.contains(.command) {
            if model.selectedAlbums.remove(album.id) == nil { model.selectedAlbums.insert(album.id) }
            anchor = album.id
        } else if modifiers.contains(.shift) {
            let ids = model.albums.map(\.id)
            if let start = anchor.flatMap(ids.firstIndex(of:)), let end = ids.firstIndex(of: album.id) {
                model.selectedAlbums.formUnion(ids[min(start, end)...max(start, end)])
            } else {
                model.selectedAlbums.insert(album.id)
                anchor = album.id
            }
        } else {
            model.selectedAlbums = []
            anchor = album.id
            model.openedAlbum = album
        }
    }

    /// Les albums que touche une action sur `album` : toute la sélection s'il en fait partie, sinon lui seul.
    private func concerned(by album: AlbumSummary) -> [AlbumSummary] {
        model.selectedAlbums.contains(album.id) ? model.albums.filter { model.selectedAlbums.contains($0.id) } : [album]
    }

    /// Glissé sur une playlist de la colonne de gauche, un album apporte tous ses morceaux (la sélection entière si elle le contient).
    private func dragPayload(for album: AlbumSummary) -> String {
        let rows = concerned(by: album).flatMap { model.rows(of: $0) }
        return DragPayload.tracks + rows.map(String.init).joined(separator: ",")
    }
}

/// Le clic droit sur un album (ou sur la sélection) : le lire, le mettre dans une playlist, voir ses infos.
private struct AlbumMenu: View {
    let albums: [AlbumSummary]
    let model: LibraryModel

    var body: some View {
        let rows = albums.flatMap { model.rows(of: $0) }
        Button("Lire") { model.player.play(rows, at: 0) }
        Button("Lire ensuite") { model.player.playNext(rows) }
        Button("Lire en dernier") { model.player.addToQueue(rows) }
        Divider()
        Menu("Ajouter à la playlist") { PlaylistChoices(nodes: model.playlistTree, rows: rows, model: model) }
        Divider()
        Button("Lire les informations") { model.showInfo(of: rows) }
        if albums.count == 1 {
            Button("Renommer l'album") { model.renamingAlbum = albums[0].id }
        }
        Button("Afficher dans le Finder") { model.revealInFinder(rows) }
        Button("Convertir…") { model.requestConversion(of: rows) }
        Button("Relire les infos du fichier") { model.rereadFiles(of: rows) }
        Button("Chercher la pochette…") { model.searchCover(for: rows) }
        if albums.count > 1 {
            Button("Chercher les fiches de ces \(albums.count) albums…") { model.searchReleases(of: albums) }
        } else {
            Button("Chercher la fiche du disque…") { model.searchReleases(of: albums) }
        }
        if model.selection == .releases {
            Button("Pas de fiche") { model.setAsideReleases(of: albums) }
        }
    }
}

/// Les playlists, rangées dans leurs dossiers ; les playlists intelligentes n'y sont pas (leur contenu se calcule).
private struct PlaylistChoices: View {
    let nodes: [PlaylistNode]
    let rows: [Int64]
    let model: LibraryModel

    var body: some View {
        ForEach(nodes.filter { !$0.summary.isSmart }) { node in
            if let children = node.children {
                Menu(node.summary.name) { PlaylistChoices(nodes: children, rows: rows, model: model) }
            } else {
                Button(node.summary.name) { model.add(rows, toPlaylist: node.id) }
            }
        }
    }
}

private struct AlbumCell: View {
    let album: AlbumSummary
    let model: LibraryModel
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(album: album, model: model)
                // Au survol, un bouton pour lancer l'album sans l'ouvrir ; pause si c'est lui qui joue.
                .overlay(alignment: .bottomTrailing) {
                    if isHovered { playButton }
                }
            VStack(alignment: .leading, spacing: 1) {
                if model.renamingAlbum == album.id {
                    AlbumNameField(album: album, model: model)
                } else {
                    Text(LibraryModel.title(of: album))
                        .lineLimit(1)
                }
                Text(LibraryModel.artist(of: album))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.callout)
        }
        .padding(4)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: Theme.coverCornerRadius + 2)
                    .fill(Color(nsColor: Theme.selection).opacity(0.35))
                    .strokeBorder(Theme.accent, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var playButton: some View {
        let rows = model.rows(of: album)
        // L'album du morceau en cours : le bouton le met en pause ou le reprend, sans le relancer du début.
        let isCurrent = model.player.currentRow.map(rows.contains) ?? false
        let isPlaying = isCurrent && model.player.isPlaying
        let label: LocalizedStringKey = isPlaying ? "Mettre en pause" : "Lire l'album"
        return Button {
            if isCurrent { model.player.togglePlayPause() } else { model.player.play(rows, at: 0) }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.65)))
                .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(8)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// La pochette d'un album, ou un carré neutre tant qu'elle n'est pas chargée (ou s'il n'y en a pas).
struct CoverView: View {
    let album: AlbumSummary
    let model: LibraryModel
    @State private var cover: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.coverCornerRadius)
            .fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let cover {
                    Image(nsImage: cover)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note")
                        .font(.largeTitle)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.coverCornerRadius))
            // Relancé si l'album change ou si son disque vient d'être branché.
            .task(id: CoverRequest(album: album.id, file: model.url(for: album.coverFile), version: model.artworkVersion)) {
                cover = await model.artwork.image(for: album.coverTrackID, file: model.url(for: album.coverFile))
            }
    }

    private struct CoverRequest: Hashable {
        var album: String
        var file: URL?
        /// Change quand une pochette a été remplacée.
        var version: Int
    }
}

/// Le nom d'un album, modifié sur place : il change dans tous ses morceaux (et leurs fichiers). ⌘Z l'annule.
private struct AlbumNameField: View {
    let album: AlbumSummary
    let model: LibraryModel
    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Album", text: $name)
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .onSubmit(commit)
            .onExitCommand { model.renamingAlbum = nil }
            // Cliquer ailleurs valide le nom, comme dans le Finder.
            .onChange(of: isFocused) { _, focused in
                if !focused && model.renamingAlbum == album.id { commit() }
            }
            .onAppear {
                name = album.title
                isFocused = true
            }
    }

    private func commit() {
        model.renamingAlbum = nil
        let newName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newName != album.title else { return }
        model.edit(model.rows(of: album)) { $0.album = newName.isEmpty ? nil : newName }
    }
}
