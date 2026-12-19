import SwiftUI
import UniformTypeIdentifiers
import SillonCore

/// La fenêtre principale : playlists à gauche, albums ou morceaux à droite.
struct ContentView: View {
    @Bindable var model: LibraryModel
    /// Un fichier choisi pour l'import, en attente de confirmation.
    @State private var pendingImport: URL?
    /// Les morceaux qui portent des cues rekordbox, au moment de demander confirmation : ils seront mis de côté.
    @State private var pendingImportCueTracks = 0
    /// Le visualiseur a mis la fenêtre en plein écran.
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    /// La largeur de la colonne de gauche dans un thème maison, gardée d'un lancement à l'autre.
    @AppStorage("sidebarWidth") private var sidebarWidth = 260.0

    var body: some View {
        layout
        // Le minimum de la fenêtre. La table de mixage ne tient pas dans la plus petite : ouverte, elle relève ce minimum
        // et agrandit la fenêtre (sans dépasser l'écran). Un seul cadre : un second, autour, déciderait seul du minimum.
        .frame(minWidth: mixerMinimum?.width ?? 900, minHeight: mixerMinimum?.height ?? 550)
        .onChange(of: mixerMinimum) { _, size in if let size { Self.grow(toFit: size) } }
        .navigationTitle(model.selectionTitle)
        // De la musique glissée depuis le Finder, n'importe où dans la fenêtre.
        .dropDestination(for: URL.self) { urls, _ in
            // Des morceaux de Sillon lui-même, glissés avec leurs fichiers : rien à importer.
            guard !OwnDrag.isActive else { return false }
            model.addFiles(urls)
            return true
        }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        // « Relire les infos du fichier » a trouvé des différences : leur fenêtre s'ouvre.
        .onChange(of: model.fileChangesWindowRequests) { openWindow(id: FileChangesWindow.id) }
        .onChange(of: model.cleanupWindowRequests) { openWindow(id: TagCleanupWindow.id) }
        // La fenêtre fermée (croix rouge, ⌘W) pendant qu'un morceau joue : le mini lecteur prend le relais.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard let window = note.object as? NSWindow, window.identifier?.rawValue.hasPrefix("main") == true,
                  model.player.isPlaying, !model.player.isMiniPlayerOpen else { return }
            model.player.miniPlayerReplacesMain = true
            openWindow(id: MiniPlayerWindow.id)
        }
        .overlay {
            if let activity = model.activity {
                VStack(spacing: 12) {
                    ProgressView(activity)
                        .monospacedDigit()
                    if let work = model.stoppableWork {
                        Button("Arrêter") { work.cancel() }
                            .help("Arrête après le fichier en cours : ce qui est déjà fait est gardé.")
                    }
                }
                    .padding(24)
                    .background(Theme.overlayBackground, in: RoundedRectangle(cornerRadius: Theme.isCustom ? Theme.buttonRadius : 12))
                    .themed { $0.overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Color(nsColor: Theme.line), lineWidth: 1)) }
            }
        }
        .fileImporter(isPresented: $model.isShowingImporter, allowedContentTypes: [.xml]) { result in
            guard case .success(let url) = result else { return }
            // Des playlists sans morceaux seraient effacées aussi : la confirmation se demande dès qu'il y a quelque chose.
            if model.trackCount == 0, model.playlistTree.isEmpty {
                model.importITunesLibrary(at: url)
            } else {
                pendingImportCueTracks = (try? model.catalog.cueTrackCount()) ?? 0
                pendingImport = url
            }
        }
        .confirmationDialog("Remplacer la bibliothèque actuelle ?",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            presenting: pendingImport) { url in
            Button("Remplacer", role: .destructive) { model.importITunesLibrary(at: url) }
        } message: { _ in
            if pendingImportCueTracks > 0 {
                Text("La bibliothèque de Sillon sera remplacée par le contenu de cet export. Aucun fichier de musique n'est touché. \(pendingImportCueTracks) morceaux ont des cues rekordbox : leurs cues seront gardés à part, pas rattachés aux nouveaux morceaux. Une copie de la bibliothèque actuelle est gardée dans les sauvegardes.")
            } else {
                Text("La bibliothèque de Sillon sera remplacée par le contenu de cet export. Aucun fichier de musique n'est touché.")
            }
        }
        .sheet(item: $model.infoRequest) { request in
            InfoSheet(model: model, rows: request.rows).themedSheet()
        }
        .sheet(isPresented: $model.isShowingAnalysis) {
            AnalysisProgress(model: model) { model.isShowingAnalysis = false }.themedSheet()
        }
        .sheet(isPresented: $model.isShowingSourceImport) {
            SourceImportSheet(model: model).themedSheet()
        }
        .sheet(isPresented: $model.isShowingDeviceSync) {
            DeviceSyncSheet(model: model).themedSheet()
        }
        .sheet(item: $model.linkRequest) { request in
            LinkLibrarySheet(request: request, model: model).themedSheet()
        }
        .sheet(item: $model.conversionRequest) { request in
            ConverterSheet(request: request, model: model).themedSheet()
        }
        .sheet(item: $model.healthRequest) { request in
            SetHealthSheet(request: request, model: model).themedSheet()
        }
        .sheet(item: $model.coverSearch) { request in
            CoverSearchSheet(request: request, model: model).themedSheet()
        }
        .sheet(item: $model.replacementRequest) { request in
            FileReplacementSheet(request: request, model: model).themedSheet()
        }
        .sheet(item: $model.spectrogramRequest) { request in
            SpectrogramSheet(request: request) { model.spectrogramRequest = nil }.themedSheet()
        }
        .sheet(isPresented: $model.isShowingPendingImports) {
            PendingImportsSheet(model: model).themedSheet()
        }
        .sheet(item: $model.smartEditor) { editor in
            SmartRulesSheet(editor: editor, save: model.saveSmartPlaylist, cancel: { model.smartEditor = nil }).themedSheet()
        }
        .modifier(BackupSheets(model: model))
        .alert(relayTitle,
               isPresented: Binding(get: { model.relayOffer != nil }, set: { if !$0 { model.relayOffer = nil } }),
               presenting: model.relayOffer) { offer in
            if offer.diverged {
                Button("Garder celle du disque") { model.adoptRelay(offer) }
                Button("Garder celle de ce Mac") { model.keepLocalLibrary(offer) }
                Button("Plus tard", role: .cancel) { model.declineRelay(offer) }
            } else {
                Button("Reprendre la bibliothèque") { model.adoptRelay(offer) }
                Button("Pas maintenant", role: .cancel) { model.declineRelay(offer) }
            }
        } message: { offer in
            let found = Text("Le disque « \(offer.diskName) » porte la bibliothèque déposée par « \(offer.deposit.deviceName) » le \(offer.deposit.date.formatted(date: .long, time: .shortened)) : \(offer.deposit.trackCount) morceaux, \(offer.deposit.playlistCount) playlists et dossiers.")
            if offer.diverged {
                found + Text("\n\nCelle de ce Mac a aussi changé depuis. Laquelle garder ? L'autre est mise de côté dans les sauvegardes. Aucun fichier de musique n'est touché.")
            } else {
                found + Text("\n\nElle remplacera celle de ce Mac, dont une copie est gardée dans les sauvegardes. Aucun fichier de musique n'est touché.")
            }
        }
        .alert(model.notice?.title ?? "",
               isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
               presenting: model.notice) { _ in
        } message: { notice in
            Text(notice.message)
        }
    }

    private var relayTitle: LocalizedStringKey {
        model.relayOffer?.diverged == true ? "Deux versions de la bibliothèque" : "Reprendre la bibliothèque de ce disque ?"
    }

    /// La colonne de gauche et le contenu. Un thème maison dessine tout lui-même, sur des fonds pleins :
    /// sa barre du haut (`TopBar`) et une séparation simple. Classique garde la fenêtre de macOS telle quelle.
    @ViewBuilder private var layout: some View {
        if Theme.isCustom {
            VStack(spacing: 0) {
                TopBar(model: model)
                HStack(spacing: 0) {
                    SidebarView(model: model)
                        .frame(width: sidebarWidth)
                    SidebarEdge(width: $sidebarWidth)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(WindowChromeRemover())
            .hiddenWindowTitle()
            .ignoresSafeArea(.container, edges: .top)
        } else {
            NavigationSplitView {
                SidebarView(model: model)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 260)
            } detail: {
                detail
            }
            .searchable(text: $model.search, prompt: "Rechercher")
            .toolbar { ToolbarItem { FilterButton(model: model) }; ToolbarItem { MiniPlayerButton(player: model.player) } }
        }
    }

    /// Les albums ou les morceaux, avec le lecteur en bas ; l'accueil tant que la bibliothèque est vide.
    @ViewBuilder private var detail: some View {
        if model.trackCount == 0 {
            welcome
        } else {
            VStack(spacing: 0) {
                if model.isFilterShown { FilterPanel(model: model) }
                if let holder = model.libraryHolder { readOnlyBanner(holder) }
                if !model.unpluggedLocations.isEmpty { unpluggedBanner }
                if model.unlinkedCount > 0 { unlinkedBanner }
                if model.selection == .missingCovers, model.isShowingAlbumGrid, model.partialCoverAlbumCount > 0 { partialCoversBanner }
                if case .rules = model.selection { rulesBanner }
                if model.selection == .releases, model.isShowingAlbumGrid, model.albums.count > 1, model.releaseRequest == nil { releasesBanner }
                ZStack {
                    // La grille reste en place, cachée, pendant qu'un album est ouvert : en revenant,
                    // on la retrouve là où on l'avait laissée.
                    if model.isBrowsingAlbums {
                        AlbumGrid(model: model)
                            .opacity(model.isShowingAlbumGrid ? 1 : 0)
                            .allowsHitTesting(model.isShowingAlbumGrid)
                            .accessibilityHidden(!model.isShowingAlbumGrid)
                    }
                    if model.selection == .missingCovers, model.isShowingAlbumGrid, model.albums.isEmpty, model.search.isEmpty {
                        missingCoversDone
                    }
                    if model.selection == .releases, model.isShowingAlbumGrid, model.albums.isEmpty, model.search.isEmpty {
                        releasesDone
                    }
                    if !model.isShowingAlbumGrid {
                        VStack(spacing: 0) {
                            if let album = model.openedAlbum {
                                AlbumHeader(model: model, album: album)
                            } else if model.isShowingPlaylist {
                                AlbumHeader(model: model)
                            }
                            HStack(spacing: 0) {
                                if let grouping = model.grouping {
                                    BrowseColumn(model: model, grouping: grouping)
                                    Divider()
                                }
                                TrackTable(model: model)
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // Un seul grand panneau à la fois : la table de mixage passe devant la fiche du disque.
                    if model.mix.isShown {
                        MiniMixPanel(mix: model.mix)
                    } else if let request = model.releaseRequest {
                        ReleasePanel(request: request, model: model).id(request.id)
                    }
                    if model.player.isEqualizerShown { EqualizerPanel(player: model.player) }
                    PlayerBar(player: model.player, mix: model.mix)
                    StatusBar(model: model)
                }
            }
        }
    }

    /// La place qu'il faut à la table de mixage (et au dépliant EQ s'il est ouvert), sans dépasser l'écran ;
    /// `nil` quand elle est fermée : le minimum habituel de la fenêtre vaut alors.
    private var mixerMinimum: CGSize? {
        guard model.mix.isShown else { return nil }
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        return CGSize(width: min(1400, screen.width), height: min(model.player.isEqualizerShown ? 919 : 799, screen.height - 40))
    }

    /// Le minimum empêche de réduire la fenêtre, mais ne l'agrandit pas : une fenêtre trop petite est agrandie vers le bas
    /// et la droite (barre de titre comprise), sans sortir de l'écran.
    private static func grow(toFit size: CGSize) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
              !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        let visible = window.screen?.visibleFrame ?? frame
        let titleBar = window.contentView?.safeAreaInsets.top ?? 0
        let wanted = CGSize(width: min(max(frame.width, size.width), visible.width),
                            height: min(max(frame.height, size.height + titleBar), visible.height))
        guard wanted != frame.size else { return }
        frame.origin.y -= wanted.height - frame.height
        frame.size = wanted
        frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        window.setFrame(frame, display: true, animate: true)
    }

    /// Rappelle que des morceaux n'ont pas de fichier, et propose de les relier.
    /// L'accueil d'une bibliothèque vide : venir d'iTunes / Musique pas à pas, en sachant ce que ça implique.
    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label("Bienvenue dans Sillon", systemImage: "music.note.list")
                    .font(.title2.weight(.semibold))
                Text("Venant d'iTunes ou de Musique ? La bibliothèque arrive en trois étapes, playlists comprises.")
                    .foregroundStyle(.secondary)
                welcomeStep(1, title: "Importer l'export de la bibliothèque",
                            text: "Dans Musique (ou iTunes) : Fichier → Bibliothèque → Exporter la bibliothèque… Sillon y lit les morceaux, les playlists (contenu, ordre, dossiers), les notes et les compteurs d'écoute. Rien n'est modifié dans Musique. Tout ce que l'export contient arrive, podcasts et vidéos compris ; les morceaux gardés dans le nuage arrivent sans fichier.")
                welcomeStep(2, title: "Retrouver les fichiers des morceaux",
                            text: "Il suffit d'indiquer le dossier « iTunes Media », puis de choisir : copier la musique dans Sillon (conseillé : iTunes reste intact ; idéalement sur un disque externe, qui garde de la place sur le Mac), la déplacer (pas de doublon, mais iTunes la perd), ou la laisser où elle est (Sillon et iTunes partagent les mêmes fichiers). Sillon calcule d'abord la place nécessaire, et ne commence pas s'il en manque.")
                welcomeStep(3, title: "Et l'ancienne bibliothèque ?",
                            text: "Après une copie, la musique existe en double (sur un même disque APFS, la copie n'occupe pas de place supplémentaire). Une fois chaque copie vérifiée, Sillon propose de mettre l'ancien dossier à la corbeille. Il est aussi possible de le garder : rien n'est supprimé sans confirmation.")
                // Sur deux lignes : côte à côte, les trois boutons ne tiennent pas et le premier était coupé (« iT… »).
                VStack(alignment: .leading, spacing: 10) {
                    Button("Importer une bibliothèque iTunes / Musique…") { model.isShowingImporter = true }
                        .prominentButton()
                        .buttonStyle(.borderedProminent)
                    HStack(spacing: 12) {
                        Button("Venir d'un autre logiciel…") { model.isShowingSourceImport = true }
                        Button("Ajouter de la musique…") { model.chooseFilesToAdd() }
                    }
                }
                .padding(.top, 4)
                Text("Venant de rekordbox, Traktor, Serato, Engine DJ, Swinsian ou d'un autre logiciel ? « Venir d'un autre logiciel… » trouve sa bibliothèque sur ce Mac et reprend la collection, les playlists, les notes et les écoutes.")
                    .foregroundStyle(.secondary)
                Text("Sans iTunes : « Ajouter de la musique… » prend des morceaux, des albums ou des dossiers ; il est aussi possible de les glisser dans cette fenêtre. Sillon en fait une copie dans un dossier « Sillon », à choisir la première fois ; les originaux ne bougent pas.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private func welcomeStep(_ number: Int, title: LocalizedStringKey, text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .frame(width: 24, height: 24)
                .background(Circle().fill(.quaternary))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var unlinkedBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.questionmark")
                .foregroundStyle(.secondary)
            Text("^[\(model.unlinkedCount) morceau](inflect: true) sans fichier")
            Spacer()
            Button("Retrouver les fichiers de la bibliothèque…") { model.chooseLibraryCopy() }
            Button("Retrouver dans un dossier…") { model.chooseFolderOfMissingFiles() }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Explique pourquoi des morceaux sont grisés : leur disque n'est pas branché.
    /// « Sans pochette » vide : tout est en ordre, ou le passage en arrière-plan n'a pas fini.
    private var missingCoversDone: some View {
        ContentUnavailableView {
            Label(model.coverCheckBacklog > 0 ? "Recherche des morceaux sans pochette" : "Toutes les pochettes sont là",
                  systemImage: model.coverCheckBacklog > 0 ? "hourglass" : "checkmark.circle")
        } description: {
            if model.coverCheckBacklog > 0 {
                Text("Sillon regarde les fichiers un à un : encore \(model.coverCheckBacklog) morceaux. Les albums apparaissent ici au fur et à mesure.")
            } else {
                Text("Chaque album a sa pochette.")
            }
        }
        .background(Theme.contentBackground)
    }

    /// « Fiches à chercher » vide : aucun album n'attend sa fiche de disque.
    private var releasesDone: some View {
        ContentUnavailableView {
            Label("Aucune fiche à chercher", systemImage: "checkmark.circle")
        } description: {
            Text("Les albums ajoutés à la bibliothèque apparaissent ici tant que leur fiche de disque n'a pas été cherchée.")
        }
        .background(Theme.contentBackground)
    }

    /// « Fiches à chercher » : on propose de les passer toutes en revue, l'une après l'autre.
    private var releasesBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(.secondary)
            Text("\(model.albums.count) albums attendent leur fiche.")
            Spacer()
            Button("Chercher les fiches à la suite…") { model.searchReleases(of: model.albums) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Une liste de morceaux sans ligne dans la colonne de gauche (« tous les morceaux de 1999 ») : on propose de la garder.
    private var rulesBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .foregroundStyle(.secondary)
            Text(model.rows.count == 1 ? "1 morceau" : "\(model.rows.count) morceaux")
            Spacer()
            Button("Garder en playlist intelligente") { model.keepShownRulesAsPlaylist() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Des albums n'ont la pochette que sur certains morceaux : on propose de la poser sur les autres.
    private var partialCoversBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle")
                .foregroundStyle(.secondary)
            Text(model.partialCoverAlbumCount == 1 ? "1 album n'a la pochette que sur certains morceaux."
                 : "\(model.partialCoverAlbumCount) albums n'ont la pochette que sur certains morceaux.")
            Spacer()
            Button("Ajouter les pochettes manquantes…") { model.completePartialCovers() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func readOnlyBanner(_ holder: CatalogRelay.Holder) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock")
                .foregroundStyle(.secondary)
            if holder.isUnknown {
                Text("Sillon ne peut pas écrire sur le disque de la bibliothèque (disque protégé, plein, ou verrou abîmé) : lecture seule sur ce Mac.")
                Spacer()
                Button("Réessayer") { model.takeOverLibrary() }
            } else {
                Text("Bibliothèque utilisée par « \(holder.deviceName) » depuis le \(holder.date.formatted(date: .abbreviated, time: .shortened)) : lecture seule sur ce Mac.")
                Spacer()
                Button("Prendre la main") { model.takeOverLibrary() }
                    .help("Modifier la bibliothèque sur ce Mac : l'autre Mac passera en lecture seule.")
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var unpluggedBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.xmark")
                .foregroundStyle(.secondary)
            Text("Disque « \(model.unpluggedLocations.joined(separator: " », « ")) » non branché : ses morceaux sont grisés.")
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
