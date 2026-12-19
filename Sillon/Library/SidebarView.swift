import SwiftUI
import SillonCore

/// La colonne de gauche : la bibliothèque entière, puis les playlists et leurs dossiers.
struct SidebarView: View {
    @Bindable var model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            list
            // Le mini visualiseur a sa propre section sous la liste : il ne passe plus par-dessus les playlists.
            if model.player.showsMiniVisualizer && !model.player.isVisualizerWindowOpen && !model.player.isMiniPlayerOpen {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Visualiseur")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    MiniVisualizer(player: model.player)
                }
                .padding(10)
            }
        }
        .themed { $0.background(Color(nsColor: Theme.panel)) }
    }

    private var list: some View {
        // ⌘-clic ou ⇧-clic : plusieurs playlists à la fois, pour les ranger ou les supprimer d'un coup.
        List(selection: $model.sidebarSelection) {
            Section {
                SidebarLabel("Ajouts récents", symbol: "square.grid.2x2", glyph: .recent)
                    .tag(SidebarItem.recentAlbums)
                    .sidebarRow(selected: model.sidebarSelection.contains(.recentAlbums))
                SidebarLabel("Artistes", symbol: "music.microphone", glyph: .artists)
                    .tag(SidebarItem.artists)
                    .sidebarRow(selected: model.sidebarSelection.contains(.artists))
                SidebarLabel("Albums", symbol: "square.stack", glyph: .albums)
                    .tag(SidebarItem.albums)
                    .sidebarRow(selected: model.sidebarSelection.contains(.albums))
                SidebarLabel("Genres", symbol: "guitars", glyph: .genres)
                    .tag(SidebarItem.genres)
                    .sidebarRow(selected: model.sidebarSelection.contains(.genres))
                SidebarLabel("Labels", symbol: "opticaldisc", glyph: .labels)
                    .tag(SidebarItem.labels)
                    .sidebarRow(selected: model.sidebarSelection.contains(.labels))
                SidebarLabel("Tous les morceaux", symbol: "music.note", glyph: .allTracks)
                    .badge(model.trackCount)
                    .tag(SidebarItem.allTracks)
                    .sidebarRow(selected: model.sidebarSelection.contains(.allTracks))
            } header: {
                SectionTitle("Bibliothèque")
            }
            // Ce qui demande de l'attention, à part de la musique elle-même (comme sur les maquettes).
            Section {
                SidebarLabel("Qualité audio", symbol: "checkmark.seal", glyph: .quality)
                    .badge(model.qualityIssueCount)
                    .tag(SidebarItem.quality)
                    .sidebarRow(selected: model.sidebarSelection.contains(.quality))
                SidebarLabel("Doublons", symbol: "square.on.square", glyph: .duplicates)
                    .badge(model.duplicateCount)
                    .tag(SidebarItem.duplicates)
                    .sidebarRow(selected: model.sidebarSelection.contains(.duplicates))
                SidebarLabel("Sans pochette", symbol: "photo.badge.exclamationmark", glyph: .missingCover)
                    .badge(model.coverlessAlbumCount)
                    .tag(SidebarItem.missingCovers)
                    .sidebarRow(selected: model.sidebarSelection.contains(.missingCovers))
                SidebarLabel("Fiches à chercher", symbol: "doc.text.magnifyingglass", glyph: .release)
                    .badge(model.releasesToLookUpCount)
                    .tag(SidebarItem.releases)
                    .sidebarRow(selected: model.sidebarSelection.contains(.releases))
                // Les fichiers de Soulseek qui attendent : un bouton, pas une vue, donc rien à ajouter à la sélection.
                if !model.soulseekPending.isEmpty {
                    Button { model.isShowingPendingImports = true } label: {
                        Label("À importer", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(.plain)
                    .badge(model.soulseekPending.count)
                }
                // Des fichiers modifiés dans un autre logiciel : discret, et seulement tant qu'il reste des différences.
                if !model.fileChanges.isEmpty {
                    Button { openWindow(id: FileChangesWindow.id) } label: {
                        Label("Modifiés ailleurs", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.plain)
                    .badge(model.fileChanges.count)
                }
            } header: {
                SectionTitle("À vérifier")
            }
            Section {
                OutlineGroup(model.playlistTree, children: \.children) { node in
                    if node.summary.isFolder {
                        PlaylistRow(node: node, model: model)
                    } else {
                        PlaylistRow(node: node, model: model)
                            .tag(SidebarItem.playlist(node.id))
                            .sidebarRow(selected: model.sidebarSelection.contains(.playlist(node.id)))
                    }
                }
            } header: {
                // Lâcher une playlist sur ce titre la sort de son dossier.
                SectionTitle("Playlists")
                    .dropDestination(for: String.self) { items, _ in model.drop(items, onto: nil) }
            }
        }
        // Dit explicitement : un thème maison n'a plus la colonne de macOS autour de la liste pour le déduire.
        .listStyle(.sidebar)
        // La sélection dans la couleur du thème : le bleu de macOS jurait avec l'ambre.
        .themed { $0.scrollContentBackground(.hidden).background(SidebarHighlightRemover()) }
        .contextMenu { newButtons }
        .onDeleteCommand {
            model.deletePlaylists(model.selectedPlaylistIDs)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Menu {
                    newButtons
                } label: {
                    Label("Ajouter une playlist ou un dossier", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            // Un fond : dans une fenêtre basse, les lignes qui défilent passent dessous sans se voir au travers du « + ».
            .themed { $0.background(Color(nsColor: Theme.panel)) }
            .background(.bar)
        }
    }

    @ViewBuilder private var newButtons: some View {
        Button("Nouvelle playlist") { model.newPlaylist(isFolder: false) }
        Button("Nouvelle playlist intelligente…") { model.newSmartPlaylist() }
        Button("Nouveau dossier de playlists") { model.newPlaylist(isFolder: true) }
    }
}

/// Une entrée fixe de la colonne de gauche : l'icône dessinée par Sillon dans un thème maison,
/// celle de macOS en Classique.
private struct SidebarLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let glyph: SidebarGlyph

    init(_ title: LocalizedStringKey, symbol: String, glyph: SidebarGlyph) {
        self.title = title
        self.symbol = symbol
        self.glyph = glyph
    }

    var body: some View {
        if Theme.isCustom {
            Label { Text(title) } icon: { SidebarIcon(glyph: glyph) }
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

/// Une playlist ou un dossier : son nom (modifiable sur place), son menu, et le glisser-déposer.
private struct PlaylistRow: View {
    let node: PlaylistNode
    @Bindable var model: LibraryModel
    @State private var name = ""
    @FocusState private var isNameFocused: Bool
    /// Depuis quand cette playlist est choisie : un clic sur son nom, un peu plus tard, la renomme (comme dans le Finder).
    @State private var selectedSince: Date?
    /// Le renommage par clic lent, en attente le temps d'un double-clic.
    @State private var slowClick: Task<Void, Never>?
    private var dropTarget = PlaylistDropTarget.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Label {
            if model.renamingPlaylist == node.id {
                TextField("Nom", text: $name)
                    .focused($isNameFocused)
                    .onSubmit { model.renamePlaylist(node.id, to: name) }
                    .onExitCommand { model.renamingPlaylist = nil }
                    // Cliquer ailleurs valide le nom, comme dans le Finder.
                    .onChange(of: isNameFocused) { _, isFocused in
                        if !isFocused && model.renamingPlaylist == node.id { model.renamePlaylist(node.id, to: name) }
                    }
                    .onAppear {
                        name = node.summary.name
                        isNameFocused = true
                    }
            } else {
                Text(node.summary.name)
                    // Un double-clic sur le nom le renomme aussi : c'est le geste qu'on essaie d'abord.
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        slowClick?.cancel()
                        model.renamingPlaylist = node.id
                    })
                    .simultaneousGesture(TapGesture().onEnded {
                        guard let selectedSince, Date.now.timeIntervalSince(selectedSince) > 0.6 else { return }
                        // Le clic lent attend de savoir si c'est le début d'un double-clic (comme dans le Finder) :
                        // sinon le champ s'ouvre entre les deux clics, et le second le referme aussitôt.
                        slowClick?.cancel()
                        slowClick = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                            guard !Task.isCancelled else { return }
                            model.renamingPlaylist = node.id
                        }
                    })
            }
        } icon: {
            if Theme.isCustom {
                SidebarIcon(glyph: node.summary.isFolder ? .folder : node.summary.isSmart ? .smart : .playlist)
            } else {
                Image(systemName: node.summary.isFolder ? "folder" : node.summary.isSmart ? "gearshape" : "music.note.list")
            }
        }
        .badge(node.summary.isFolder ? 0 : node.summary.trackCount)
        .contextMenu {
            // Clic droit dans une sélection de plusieurs playlists : le menu vaut pour toutes.
            let group = model.selectedPlaylistIDs
            if group.count > 1, group.contains(node.id) {
                groupMenu(group)
            } else {
                singleMenu
            }
        }
        .onChange(of: model.selection == .playlist(node.id), initial: true) { _, isSelected in
            selectedSince = isSelected ? .now : nil
        }
        // Toute la largeur de la ligne reçoit le glisser, pas seulement le nom : le cadre ne s'éteint pas en passant à côté.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .draggable(DragPayload.playlist + node.id.uuidString)
        // Des morceaux lâchés sur une playlist s'y ajoutent ; une playlist lâchée sur un dossier s'y range.
        .dropDestination(for: String.self) { items, _ in
            dropTarget.clear()
            return model.drop(items, onto: node.id)
        } isTargeted: { targeted in
            if targeted { dropTarget.enter(node.summary) } else { dropTarget.leave(node.id) }
        }
        .overlay {
            if dropTarget.id == node.id {
                Rectangle()
                    .fill(Theme.accent.opacity(0.25))
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .padding(.horizontal, -4)
                    .padding(.vertical, -2)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func groupMenu(_ ids: [Playlist.ID]) -> some View {
        Button("Déplacer vers un nouveau dossier") { model.groupPlaylists(ids) }
        let folders = model.folderChoices
        if !folders.isEmpty {
            Menu("Déplacer vers le dossier") {
                ForEach(folders, id: \.id) { folder in
                    Button(folder.title) { model.movePlaylists(ids, into: folder.id) }
                }
            }
        }
        if ids.contains(where: { model.summaries[$0]?.parentID != nil }) {
            Button("Retirer du dossier") { model.movePlaylists(ids, into: nil) }
        }
        Divider()
        Button("Supprimer les \(ids.count) playlists…", role: .destructive) { model.deletePlaylists(ids) }
    }

    @ViewBuilder private var singleMenu: some View {
            Button("Renommer") { model.renamingPlaylist = node.id }
            if node.summary.isSmart {
                Button("Modifier les règles…") { model.editSmartPlaylist(node.id) }
            }
            let folders = model.folderChoices.filter { $0.id != node.id }
            if !folders.isEmpty {
                Menu("Déplacer vers le dossier") {
                    ForEach(folders, id: \.id) { folder in
                        Button(folder.title) { model.movePlaylists([node.id], into: folder.id) }
                    }
                }
            }
            if node.summary.parentID != nil {
                Button("Retirer du dossier") { model.movePlaylist(node.id, into: nil) }
            }
            if node.summary.isFolder {
                Divider()
                Button("Nouvelle playlist dans ce dossier") { model.newPlaylist(isFolder: false, in: node.id) }
                Button("Nouvelle playlist intelligente dans ce dossier…") { model.newSmartPlaylist(in: node.id) }
                Button("Nouveau dossier de playlists dans ce dossier") { model.newPlaylist(isFolder: true, in: node.id) }
            }
            if !node.summary.isFolder {
                Button("Dupliquer") { model.duplicatePlaylist(node.id) }
                Button("Exporter…") { model.exportPlaylist(node.id) }
                Button("Graver un CD…") {
                    DiscBurnRequest.shared.ask(.playlist(node.id))
                    openWindow(id: DiscBurnWindow.id)
                }
                Button("Bilan de santé…") { model.healthRequest = SetHealthRequest(playlist: node.id, name: node.summary.name) }
            }
            Divider()
            Button("Supprimer…", role: .destructive) { model.deletePlaylist(node.id) }
    }
}

/// La ligne de la colonne de gauche allumée pendant un glisser : là où les morceaux ou la playlist tomberont.
/// Une seule à la fois, et seulement si elle accepte ce qui est glissé : des morceaux sur une playlist (pas intelligente),
/// une playlist sur un dossier. Elle s'éteint en sortant de la ligne, au lâcher, et dès que le bouton de la souris est
/// relâché où que ce soit (un glisser annulé, lâché ailleurs ou hors de la fenêtre ne la laisse jamais allumée).
@MainActor @Observable
final class PlaylistDropTarget {
    static let shared = PlaylistDropTarget()
    private(set) var id: Playlist.ID?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var pendingLeave: Task<Void, Never>?

    func enter(_ summary: PlaylistSummary) {
        pendingLeave?.cancel()
        pendingLeave = nil
        let next = Self.accepts(summary) ? summary.id : nil
        if next != id { id = next }
        guard id != nil, watch == nil else { return }
        watch = Task { [weak self] in
            // Pendant le glisser, le bouton reste enfoncé ; relâché, le glisser est fini quoi qu'il arrive.
            while !Task.isCancelled, NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(150))
            }
            self?.clear()
        }
    }

    /// La sortie attend un instant : macOS signale parfois une sortie suivie aussitôt d'une entrée sur la même ligne
    /// quand le pointeur bouge, et le cadre clignoterait. Une vraie sortie l'éteint 0,12 s plus tard.
    func leave(_ playlist: Playlist.ID) {
        guard id == playlist else { return }
        pendingLeave?.cancel()
        pendingLeave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.id == playlist else { return }
            self.clear()
        }
    }

    func clear() {
        pendingLeave?.cancel()
        pendingLeave = nil
        id = nil
        watch?.cancel()
        watch = nil
    }

    /// Ce que porte le glisser en cours, lu dans le presse-papiers du glisser.
    private static func accepts(_ target: PlaylistSummary) -> Bool {
        let items = NSPasteboard(name: .drag).pasteboardItems?.compactMap { $0.string(forType: .string) } ?? []
        if items.contains(where: { $0.hasPrefix(DragPayload.tracks) }) { return !target.isFolder && !target.isSmart }
        let playlists = items.filter { $0.hasPrefix(DragPayload.playlist) }
        if !playlists.isEmpty { return target.isFolder && !playlists.contains(DragPayload.playlist + target.id.uuidString) }
        return false
    }
}
