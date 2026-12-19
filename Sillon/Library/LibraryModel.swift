import AppKit
import Foundation
import Observation
import SillonCore

/// Ce qui est sélectionné dans la colonne de gauche.
enum SidebarItem: Hashable {
    case recentAlbums
    case artists
    case albums
    case genres
    case labels
    case allTracks
    case quality
    case duplicates
    case missingCovers
    /// Les albums ajoutés dont la fiche de disque reste à chercher.
    case releases
    case playlist(Playlist.ID)
    /// Une liste sans ligne dans la colonne : les morceaux qui remplissent des règles (« tous les morceaux de 1999 »).
    case rules(SmartRules, title: String)
}

/// Ce qu'on fait glisser dans la fenêtre, écrit en texte : des morceaux (leur numéro de
/// ligne dans le catalogue) ou une playlist (son identifiant).
enum DragPayload {
    static let tracks = "sillon-tracks:"
    static let playlist = "sillon-playlist:"
}

/// Une playlist ou un dossier dans l'arbre de la colonne de gauche.
struct PlaylistNode: Identifiable, Hashable {
    let summary: PlaylistSummary
    /// `nil` pour une playlist, une liste (même vide) pour un dossier.
    var children: [PlaylistNode]?
    var id: Playlist.ID { summary.id }
}

/// L'état de la fenêtre : il fait le lien entre le catalogue et les écrans.
@Observable
final class LibraryModel {
    let catalog: Catalog
    /// Le catalogue qui voyage sur le disque de la bibliothèque (voir `LibraryModel+Relay`).
    let relay: CatalogRelay
    var relayOffer: RelayOffer?
    /// Le Mac qui a la main sur la bibliothèque, quand ce n'est pas celui-ci : tout est alors en lecture seule.
    var libraryHolder: CatalogRelay.Holder?
    var isReadOnly: Bool { libraryHolder != nil }
    @ObservationIgnored private var relayTicks = 0
    @ObservationIgnored var relayDeclined: Set<UUID> = []
    @ObservationIgnored private var relayTimer: Timer?
    let artwork: ArtworkStore
    let player: PlayerModel
    let mix: MixModel
    /// Le fichier au format iTunes que rekordbox lit pour afficher la bibliothèque de Sillon.
    let bridgeFile: URL
    /// Le dossier du Mac où déposer de la musique pour qu'elle entre toute seule dans la bibliothèque.
    let inboxFolder: URL

    private(set) var playlistTree: [PlaylistNode] = []
    private(set) var trackCount = 0
    /// Morceaux qui ne sont reliés à aucun fichier.
    private(set) var unlinkedCount = 0
    /// Morceaux à qui le contrôle qualité a trouvé un défaut.
    var qualityIssueCount = 0
    /// Albums dont au moins un morceau n'a pas de pochette, et morceaux pas encore regardés.
    var coverlessAlbumCount = 0
    /// Albums dont la pochette n'est que sur certains morceaux : on peut la poser sur les autres.
    var partialCoverAlbumCount = 0
    /// Morceaux rangés dans la vue Doublons (tous ceux d'un groupe, la version gardée comprise).
    var duplicateCount = 0
    var coverCheckBacklog = 0
    /// Albums dont la fiche de disque reste à chercher.
    var releasesToLookUpCount = 0
    private(set) var summaries: [Playlist.ID: PlaylistSummary] = [:]
    /// Les règles d'une playlist intelligente en cours de création ou de modification.
    var smartEditor: SmartEditor?
    /// La playlist dont on est en train de taper le nom dans la colonne de gauche.
    var renamingPlaylist: Playlist.ID?
    /// L'album dont le nom est en cours de modification dans la grille.
    var renamingAlbum: AlbumSummary.ID?
    /// Les albums choisis dans la grille (⌘-clic, ⇧-clic) ; vidée quand on change de section.
    var selectedAlbums: Set<AlbumSummary.ID> = []
    /// Le gestionnaire d'annulation de la fenêtre (menu Édition → Annuler).
    @ObservationIgnored var undoManager: UndoManager?

    var selection: SidebarItem? = .recentAlbums {
        didSet {
            guard selection != oldValue else { return }
            openedAlbum = nil
            selectedAlbums = []
            browsedName = nil
            groups = []
            resetSortAndRefresh()
        }
    }
    /// Plusieurs playlists choisies d'un coup (⌘-clic, ⇧-clic) : `selection` reste celle qui est affichée.
    var extraSelection: Set<SidebarItem> = []
    /// Ce qui est choisi dans la colonne de gauche, une ou plusieurs lignes.
    var sidebarSelection: Set<SidebarItem> {
        get {
            guard let selection else { return [] }
            return extraSelection.count > 1 && extraSelection.contains(selection) ? extraSelection : [selection]
        }
        set {
            let old = sidebarSelection
            guard newValue.count > 1 else {
                extraSelection = []
                selection = newValue.first
                return
            }
            // Seules des playlists se choisissent à plusieurs : un ⌘-clic sur une autre ligne la choisit seule.
            guard newValue.allSatisfy({ if case .playlist = $0 { true } else { false } }) else {
                extraSelection = []
                selection = newValue.subtracting(old).first ?? selection
                return
            }
            extraSelection = newValue
            // La ligne qu'on vient d'ajouter est celle qu'on affiche.
            if let added = newValue.subtracting(old).first {
                selection = added
            } else if let current = selection, !newValue.contains(current) {
                selection = newValue.first
            }
        }
    }
    /// Les playlists choisies dans la colonne de gauche.
    var selectedPlaylistIDs: [Playlist.ID] {
        sidebarSelection.compactMap { if case .playlist(let id) = $0 { id } else { nil } }
    }

    /// L'artiste ou le genre choisi dans « Artistes » ou « Genres » ; `nil` = tous.
    var browsedName: String? {
        didSet { if browsedName != oldValue { resetSortAndRefresh() } }
    }
    /// Les artistes ou les genres à parcourir, selon ce qui est sélectionné à gauche.
    private(set) var groups: [TrackGroup] = []
    /// Le nombre de morceaux de la ligne « Tous… » au-dessus des groupes, filtres compris (nil : toute la bibliothèque).
    private(set) var groupsTotal: Int?
    /// L'album ouvert depuis la grille, s'il y en a un.
    var openedAlbum: AlbumSummary? {
        didSet { if openedAlbum != oldValue { resetSortAndRefresh() } }
    }
    var search = "" {
        didSet { if search != oldValue { refreshAfterTyping() } }
    }
    /// Les filtres du dépliant, en plus de la recherche ; ils restent posés quand on change de vue.
    var filter = TrackFilter() {
        didSet { if filter != oldValue { refreshAfterTyping() } }
    }
    /// Le dépliant des filtres est ouvert.
    var isFilterShown = false
    /// Les colonnes du dépliant des filtres.
    var filterFields = FilterField.saved {
        didSet { FilterField.save(filterFields) }
    }
    private(set) var sortKey: TrackQuery.SortKey?
    private(set) var ascending = true

    /// Les albums de la grille, du plus récemment ajouté au plus ancien.
    private(set) var albums: [AlbumSummary] = []
    /// Les morceaux affichés : leurs numéros de ligne dans le catalogue, dans l'ordre.
    private(set) var rows: [Int64] = []
    /// Change à chaque nouvelle liste, pour que le tableau sache qu'il doit se redessiner.
    private(set) var rowsVersion = 0
    /// Change quand on affiche une autre liste, et non la même liste après une modification :
    /// le tableau ne revient en haut que dans le premier cas.
    private(set) var listVersion = 0
    /// Change quand le contenu du catalogue change (import, fichiers reliés).
    var contentVersion = 0

    /// Les emplacements joignables en ce moment (disques branchés), avec leur dossier `Sillon`.
    var availableLocations: [MusicLocation.ID: URL] = [:]
    /// Les noms des disques de la bibliothèque qui ne sont pas branchés.
    var unpluggedLocations: [String] = []

    /// Les morceaux dont la fenêtre d'infos est ouverte.
    var infoRequest: InfoRequest?
    /// Donne les morceaux sélectionnés dans le tableau (pour le menu « Lire les informations »).
    @ObservationIgnored var selectedTrackRows: () -> [Int64] = { [] }
    /// Sélectionne un morceau dans le tableau et le montre ; faux s'il n'y est pas.
    @ObservationIgnored var revealRow: (Int64) -> Bool = { _ in false }
    /// Un morceau à montrer dès que le tableau aura chargé la liste qu'on vient d'ouvrir.
    @ObservationIgnored var pendingReveal: Int64?

    struct InfoRequest: Identifiable {
        let id = UUID()
        let rows: [Int64]
    }

    var isShowingImporter = false
    /// La fenêtre « Venir d'un autre logiciel » est ouverte.
    var isShowingSourceImport = false
    var isShowingDeviceSync = false
    /// La synchronisation de baladeur en cours ou la dernière terminée, montrée dans la fenêtre « Baladeur ».
    var deviceSyncJob: DeviceSyncJob?
    /// Des fichiers à convertir : la fenêtre « Convertir » est ouverte.
    var conversionRequest: ConversionRequest?
    /// Une playlist dont la fenêtre « Bilan de santé » est ouverte.
    var healthRequest: SetHealthRequest?
    /// Sélectionne ces morceaux dans le tableau affiché ; faux s'il n'y a pas de tableau prêt.
    @ObservationIgnored var selectRows: ([Int64]) -> Bool = { _ in false }
    /// Des morceaux à sélectionner dès que le tableau aura chargé la liste qu'on vient d'ouvrir.
    @ObservationIgnored var pendingSelection: [Int64] = []
    /// Le choix de la façon de relier les fichiers d'une ancienne bibliothèque (copier, déplacer, laisser en place).
    var linkRequest: LinkRequest?
    /// Un morceau dont la fenêtre « Spectrogramme » est ouverte.
    var spectrogramRequest: SpectrogramRequest?
    /// Des morceaux dont la fenêtre « Pochette » est ouverte.
    var coverSearch: CoverSearchRequest?
    /// Des morceaux dont la fenêtre « Fiche du disque » est ouverte.
    var releaseRequest: ReleaseRequest?
    /// Des fiches cherchées à la suite, s'il y en a.
    var releaseBatch: ReleaseBatch?
    /// Les recherches de sorties lancées, par demande : celle de l'album suivant part d'avance.
    @ObservationIgnored var releaseSearches: [ReleaseRequest.ID: Task<[ReleaseCandidate], Never>] = [:]
    @ObservationIgnored var preparedRelease: (album: AlbumSummary.ID, request: ReleaseRequest)?
    /// Des fichiers qui remplaceraient ceux de morceaux : la fenêtre « Remplacer » est ouverte.
    var replacementRequest: ReplacementRequest?
    /// Change quand des pochettes ont été remplacées : les vues qui en montrent les rechargent.
    var artworkVersion = 0
    /// Texte de l'opération longue en cours (import, clonage…), `nil` sinon.
    var activity: String?
    /// L'opération longue en cours, quand elle peut s'arrêter proprement entre deux fichiers (ajout, copie d'une bibliothèque).
    var stoppableWork: Task<Notice?, any Error>?
    @ObservationIgnored var lastTagFailures: [String] = []
    /// La file des opérations longues : chacune attend la fin de la précédente.
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    /// Message à montrer à la fin d'une opération ou en cas d'erreur.
    var notice: Notice?

    struct Notice: Sendable {
        var title: String
        var message: String
    }

    private var refreshTask: Task<Void, Never>?
    /// Les comptes lents (playlists intelligentes, qualité, doublons, pochettes) : un résultat dépassé n'est pas affiché.
    @ObservationIgnored private var countersTask: Task<Void, Never>?
    @ObservationIgnored private var duplicatesTask: Task<Void, Never>?
    @ObservationIgnored var coverCountGeneration = 0
    /// La frappe dans la recherche attend un instant avant de relancer la liste.
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Les playlists dans l'ordre de la colonne de gauche, pour refaire l'arbre quand un compte arrive.
    private var orderedSummaries: [PlaylistSummary] = []
    var bridgeTask: Task<Void, Never>?
    var inboxTask: Task<Void, Never>?
    var tagTask: Task<Void, Never>?
    /// Les fichiers modifiés ailleurs dont les différences attendent une décision (voir `LibraryModel+FileChanges`).
    var fileChanges: [FileChanges.Change] = []
    /// La passe qui compare les empreintes de toute la bibliothèque, en tâche de fond.
    @ObservationIgnored var fileScanTask: Task<Void, Never>?
    /// Monte à chaque demande d'ouverture de la fenêtre des fichiers modifiés ailleurs : la fenêtre principale l'ouvre.
    var fileChangesWindowRequests = 0
    /// Les morceaux que la fenêtre « Nettoyer les tags » traite, fixés à l'ouverture ; `cleanupWindowRequests` monte à chaque demande.
    var cleanupRows: [Int64] = []
    var cleanupWindowRequests = 0
    var analysisTask: Task<Void, Never>?
    var coverTask: Task<Void, Never>?
    /// Morceaux dont le fichier n'a pas été trouvé en cherchant leur pochette : laissés de côté jusqu'au prochain lancement.
    var coverSkipped: Set<Int64> = []
    /// Morceaux dont le fichier n'a pas été trouvé pendant l'analyse : on ne les réessaie pas avant le prochain lancement.
    var analysisSkipped: Set<Int64> = []
    /// Morceaux à analyser avant le reste de la file, demandés par « Analyser le son » : le prochain est le dernier.
    var analysisPriority: [Int64] = []
    /// Le nombre de morceaux qui attendent leur analyse.
    var analysisBacklog = 0
    /// Le nombre de morceaux que l'analyse doit couvrir (ceux qui ont un fichier).
    var analysisTotal = 0
    /// Les morceaux en cours d'analyse, avec leur nom à afficher.
    var analysisInProgress: [Int64: String] = [:]
    /// Pour estimer le temps restant : le début de cette série d'analyses et le nombre de morceaux faits depuis.
    var analysisStarted: ContinuousClock.Instant?
    var analysisDoneSinceStart = 0
    /// Les octets lus par l'analyse depuis ce début, pour afficher le débit.
    var analysisBytesSinceStart: Int64 = 0
    /// La fenêtre « État de l'analyse » (menu Édition → Analyse).
    var isShowingAnalysis = false
    /// L'analyse est en pause (menu Édition → Analyse) : retenu d'un lancement à l'autre.
    var isAnalysisPaused = UserDefaults.standard.bool(forKey: "analysisPaused") {
        didSet { UserDefaults.standard.set(isAnalysisPaused, forKey: "analysisPaused") }
    }
    /// Vrai tant que l'analyse tourne ; faux s'il reste des morceaux dont le disque est débranché.
    var isAnalyzing: Bool { analysisTask != nil }
    /// Le nombre de morceaux dont le fichier est resté introuvable pendant cette séance.
    var analysisMissingCount: Int { analysisSkipped.count }

    /// Le temps restant estimé, une fois assez de morceaux analysés pour en juger.
    var analysisTimeRemaining: Duration? {
        guard let analysisStarted, analysisDoneSinceStart >= 6, analysisBacklog > 0 else { return nil }
        return (ContinuousClock.now - analysisStarted) / analysisDoneSinceStart * analysisBacklog
    }
    private var inboxWatcher: InboxWatcher?
    /// Fichiers du dossier « À importer » qui ne sont pas du son lisible : on ne les réessaie pas à chaque passage.
    var inboxIgnored: Set<URL> = []
    /// Soulseek : le dossier surveillé, sa surveillance, les nouveaux fichiers en attente et ceux déjà traités.
    @ObservationIgnored var soulseekWatchedFolder: URL?
    @ObservationIgnored var soulseekWatcher: TreeWatcher?
    @ObservationIgnored var soulseekTask: Task<Void, Never>?
    @ObservationIgnored var soulseekHandled = HandledFiles()
    var soulseekPending: [FileStamp] = []
    /// La fenêtre « À importer » des fichiers de Soulseek.
    var isShowingPendingImports = false
    /// La fenêtre de sauvegarde ou de restauration ouverte (voir `LibraryModel+Backup`).
    var backupSheet: BackupSheet?
    private var volumeObservers: [NSObjectProtocol] = []
    private var quitObserver: NSObjectProtocol?
    /// La prise où les IA se branchent (voir `MCPHandler`).
    @ObservationIgnored private var aiServer: AIServer?

    /// `-catalogue <dossier>` au lancement ouvre un autre catalogue : utile
    /// pour travailler sur une bibliothèque de test sans toucher à la vraie.
    nonisolated static var testFolder: URL? {
        UserDefaults.standard.string(forKey: "catalogue").map { URL(filePath: $0) }
    }

    nonisolated static var catalogFolder: URL {
        testFolder ?? URL.applicationSupportDirectory.appending(path: "Sillon")
    }

    init() throws {
        // Un catalogue de test garde aussi ses pochettes à part.
        let testFolder = Self.testFolder
        let folder = Self.catalogFolder
        catalog = try Catalog(directory: folder)
        relay = CatalogRelay(catalog: catalog, directory: folder, deviceName: Host.current().localizedName ?? "Mac",
                             appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        artwork = ArtworkStore(folder: testFolder?.appending(path: "Pochettes")
            ?? URL.cachesDirectory.appending(path: "Sillon/Pochettes"))
        player = PlayerModel(catalog: catalog, artwork: artwork)
        mix = MixModel(catalog: catalog, artwork: artwork, player: player)
        let sharedFolder = testFolder ?? URL.musicDirectory.appending(path: "Sillon")
        bridgeFile = sharedFolder.appending(path: "Bibliothèque Sillon.xml")
        inboxFolder = sharedFolder.appending(path: "À importer", directoryHint: .isDirectory)
        player.library = self
        mix.library = self
        player.onStartPlaying = { [weak mix] in mix?.pauseAll() }
        try reload()
        refreshLocations()
        // Réécrit à chaque lancement : le fichier suit toujours le catalogue, même après une fermeture brutale.
        updateBridge()
        try? FileManager.default.createDirectory(at: inboxFolder, withIntermediateDirectories: true)
        inboxWatcher = InboxWatcher(folder: inboxFolder) { [weak self] in self?.scanInbox() }
        scanInbox()
        startSoulseekWatch()
        // Une modification faite juste avant de quitter part quand même dans le fichier.
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.aiServer?.stop()
                self?.leaveLocations(under: nil)
                guard let self, self.bridgeTask != nil else { return }
                try? ITunesExporter.write(self.catalog, to: self.bridgeFile)
            }
        }

        // Les IA (Claude, ChatGPT…) passent par là ; sans prise, Sillon marche pareil, sans elles.
        aiServer = try? AIServer(path: AIAccess.socketPath) { [weak self] line in
            self.flatMap { MCPHandler(model: $0).reply(to: line) }
        }

        // Un disque branché, débranché ou renommé : on refait le point.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshLocations()
                    self?.syncRelay()
                }
            })
        }

        // Un disque qu'on éjecte : le catalogue y est déposé et la main rendue, pour le Mac suivant.
        volumeObservers.append(center.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated {
                if let volume { self?.leaveLocations(under: volume) }
            }
        })

        // Le catalogue voyage avec le disque : un point au lancement, puis toutes les heures ;
        // toutes les cinq minutes, on regarde seulement qui a la main.
        syncRelay()
        relayTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.relayTicks += 1
                if self.relayTicks % 12 == 0 { self.syncRelay() } else { self.updateHolder() }
            }
        }
    }

    var selectionTitle: String {
        if let openedAlbum { return Self.title(of: openedAlbum) }
        if let browsedName, let grouping { return Self.name(of: browsedName, in: grouping) }
        return sectionTitle
    }

    /// Le nom de ce qui est sélectionné dans la colonne de gauche.
    var sectionTitle: String {
        switch selection {
        case .playlist(let id): return summaries[id]?.name ?? "Sillon"
        case .allTracks: return String(localized: "Tous les morceaux")
        case .quality: return String(localized: "Qualité audio")
        case .duplicates: return String(localized: "Doublons")
        case .missingCovers: return String(localized: "Sans pochette")
        case .releases: return String(localized: "Fiches à chercher")
        case .rules(_, let title): return title
        case .artists: return String(localized: "Artistes")
        case .albums: return String(localized: "Albums")
        case .genres: return String(localized: "Genres")
        case .labels: return String(localized: "Labels")
        case .recentAlbums, nil: return String(localized: "Ajouts récents")
        }
    }

    /// Le regroupement à parcourir, quand « Artistes » ou « Genres » est sélectionné.
    var grouping: TrackGrouping? {
        switch selection {
        case .artists: .artist
        case .genres: .genre
        case .labels: .label
        default: nil
        }
    }

    static func name(of group: String, in grouping: TrackGrouping) -> String {
        if !group.isEmpty { return group }
        switch grouping {
        case .artist: return String(localized: "Artiste inconnu")
        case .genre: return String(localized: "Sans genre")
        case .label: return String(localized: "Sans label")
        }
    }

    static func title(of album: AlbumSummary) -> String {
        album.title.isEmpty ? String(localized: "Sans album") : album.title
    }

    static func artist(of album: AlbumSummary) -> String {
        if album.isCompilation { return String(localized: "Compilation") }
        return album.artist.isEmpty ? String(localized: "Artiste inconnu") : album.artist
    }

    var isShowingAlbumGrid: Bool {
        isBrowsingAlbums && openedAlbum == nil
    }

    /// Ouvre l'album du morceau `row` : dans la grille déjà affichée (Ajouts récents, Albums), sinon dans Albums.
    func showAlbum(containing row: Int64) {
        guard let album = try? catalog.album(containing: row) else { return }
        if selection != .recentAlbums && selection != .albums { selection = .albums }
        extraSelection = []
        search = ""
        openedAlbum = album
    }

    /// « Ajouts récents » ou « Albums » est choisi, qu'un album soit ouvert ou non.
    var isBrowsingAlbums: Bool {
        selection == .recentAlbums || selection == .albums || selection == .missingCovers || selection == .releases
    }

    var isShowingPlaylist: Bool {
        if case .playlist = selection { true } else { false }
    }

    func setSort(key: TrackQuery.SortKey?, ascending: Bool) {
        guard key != sortKey || ascending != self.ascending else { return }
        sortKey = key
        self.ascending = ascending
        refresh()
    }

    /// Un compteur de lecture vient de changer : les tableaux doivent relire leurs lignes.
    func countersChanged() {
        contentVersion += 1
    }

    /// Le fichier d'un morceau sur le disque, s'il est joignable en ce moment.
    func url(for file: FileReference?) -> URL? {
        guard let file, let folder = availableLocations[file.locationID] else { return nil }
        return folder.appending(path: file.path)
    }

    /// Lance une opération longue hors du fil principal, en affichant sa progression.
    func run(
        _ label: String,
        canStop: Bool = false,
        whileReadOnly: Bool = false,
        _ work: @escaping @Sendable (_ progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Notice?,
        failureTitle: @escaping () -> String,
        completion: @escaping () -> Void = {}
    ) {
        guard whileReadOnly || !refusesEdits() else { return }
        // Une seule opération longue à la fois : la suivante attend la fin de celle en cours, rien n'est refusé.
        let previous = operationTask
        if activity == nil { activity = label }
        operationTask = Task {
            await previous?.value
            activity = label
            defer {
                activity = nil
                stoppableWork = nil
            }
            do {
                let job = Task.detached {
                    try await work { done, total in
                        // Inutile de redessiner pour chaque fichier : un point tous les centièmes suffit.
                        guard done % max(1, min(250, total / 100)) == 0 else { return }
                        Task { @MainActor in
                            if self.activity != nil { self.activity = "\(label) \(done) / \(total)" }
                        }
                    }
                }
                if canStop { stoppableWork = job }
                let result = try await job.value
                try reload()
                updateBridge()
                completion()
                notice = result
            } catch is ITunesImporter.ImportError {
                notice = Notice(title: failureTitle(), message: String(localized: "Ce fichier n'est pas un export de bibliothèque iTunes lisible."))
            } catch is FileAdoption.AdoptionError {
                notice = Notice(title: failureTitle(), message: String(localized: "Ce dossier ne contient aucun fichier de la bibliothèque. Choisir le dossier qui contient la musique, par exemple « iTunes Media »."))
            } catch {
                notice = Notice(title: failureTitle(), message: error.localizedDescription)
            }
        }
    }

    // MARK: - Lecture du catalogue

    /// Relit tout le catalogue. Avec `full: false`, pour une modification qui ne change ni les morceaux
    /// (titre, artiste, album, durée), ni leurs fichiers : ce qui est cher à compter et ne peut pas avoir bougé
    /// (doublons, pochettes, analyse) n'est pas refait.
    func reload(full: Bool = true) throws {
        var list = try catalog.playlistSummaries(countingSmart: false)
        // Une playlist intelligente garde son dernier nombre le temps qu'il soit recompté en arrière-plan.
        for index in list.indices where list[index].isSmart { list[index].trackCount = summaries[list[index].id]?.trackCount ?? 0 }
        show(list)
        trackCount = try catalog.trackCount()
        unlinkedCount = try catalog.trackWithoutFileCount()
        refreshCounters()
        if full { countDuplicates() }
        refreshLocations()
        contentVersion += 1
        refresh(sameList: true)
        guard full else { return }
        analyzeLibrary()
        checkCovers()
    }

    private func show(_ list: [PlaylistSummary]) {
        orderedSummaries = list
        summaries = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        playlistTree = Self.tree(from: list, parent: nil)
    }

    /// Compte en arrière-plan ce qui demande de parcourir le catalogue : les playlists intelligentes et les
    /// défauts de qualité. Les anciens nombres restent affichés en attendant.
    private func refreshCounters() {
        countersTask?.cancel()
        countersTask = Task { [catalog] in
            let (smart, quality, releases) = await Task.detached(priority: .utility) {
                (try? catalog.smartPlaylistCounts(), try? catalog.qualityIssueCount(), try? catalog.albumsToLookUpCount())
            }.value
            guard !Task.isCancelled else { return }
            if let quality { qualityIssueCount = quality }
            if let releases { releasesToLookUpCount = releases }
            guard let smart else { return }
            var list = orderedSummaries
            var changed = false
            for index in list.indices where list[index].isSmart {
                if let count = smart[list[index].id], count != list[index].trackCount {
                    list[index].trackCount = count
                    changed = true
                }
            }
            if changed { show(list) }
        }
    }

    /// Compte les doublons en arrière-plan : il faut comparer toute la bibliothèque.
    func countDuplicates() {
        duplicatesTask?.cancel()
        duplicatesTask = Task { [catalog] in
            let count = await Task.detached(priority: .utility) { (try? catalog.duplicateGroups().reduce(0) { $0 + $1.count }) ?? 0 }.value
            guard !Task.isCancelled else { return }
            duplicateCount = count
        }
    }

    private static func tree(from summaries: [PlaylistSummary], parent: Playlist.ID?) -> [PlaylistNode] {
        summaries.filter { $0.parentID == parent }.map { summary in
            PlaylistNode(summary: summary,
                         children: summary.isFolder ? tree(from: summaries, parent: summary.id) : nil)
        }
    }

    private func resetSortAndRefresh() {
        // Chaque playlist ou album s'ouvre dans son ordre à lui.
        sortKey = nil
        ascending = true
        refresh(newView: true)
    }

    /// Une lettre de plus dans la recherche : on attend 150 ms sans frappe avant de relancer la liste.
    private func refreshAfterTyping() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    /// Lance `work` hors du fil principal ; si la tâche qui attend est annulée (une liste plus récente a été
    /// demandée), le travail qui n'a pas encore commencé ne part pas. Une lecture déjà commencée va à son terme :
    /// son résultat est simplement ignoré.
    private nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> T? {
        let task = Task.detached { () -> T? in
            guard !Task.isCancelled else { return nil }
            return try? work()
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// `newView` : on vient d'ouvrir une autre vue ; la liste de la précédente ne doit pas rester affichée sous son titre.
    func refresh(sameList: Bool = false, newView: Bool = false) {
        if !sameList { listVersion += 1 }
        // Un changement de liste a déjà pris la recherche en compte : la frappe en attente n'a plus rien à relancer.
        searchTask?.cancel()
        refreshTask?.cancel()
        let catalog = catalog
        let search = search
        let filters = filter.rules

        if isShowingAlbumGrid {
            let withoutCover = selection == .missingCovers
            let toLookUp = selection == .releases
            // Les albums sans pochette se parcourent par artiste, pour les traiter dans l'ordre.
            let byArtist = selection == .albums || withoutCover
            refreshTask = Task {
                let result = await Self.background {
                    try catalog.albums(search: search, byArtist: byArtist, withoutCover: withoutCover, toLookUp: toLookUp, filters: filters)
                }
                guard !Task.isCancelled, let result else { return }
                albums = result
            }
            return
        }

        let grouping = grouping
        let finalQuery = shownQuery
        // Un album ouvert ou une playlist n'ont que quelques morceaux : lus tout de suite, sinon la liste
        // d'avant reste affichée le temps d'une image, en attendant la lecture en arrière-plan.
        var isPlainPlaylist: Bool { if case .playlist = selection { !isShowingSmartPlaylist } else { false } }
        if grouping == nil, openedAlbum != nil || isPlainPlaylist, let found = try? catalog.trackRows(matching: finalQuery) {
            rows = found
            rowsVersion += 1
            groups = []
            return
        }
        // Une grande vue se lit en arrière-plan : d'ici là, rien plutôt que la liste de la vue d'avant.
        if newView {
            rows = []
            rowsVersion += 1
            groups = []
            groupsTotal = nil
        }
        refreshTask = Task {
            // Trier toute la bibliothèque prend ~0,15 s : hors du fil principal.
            let result = await Self.background {
                var filtered = TrackQuery(scope: .allTracks)
                filtered.filters = filters
                return (try catalog.trackRows(matching: finalQuery), try grouping.map { try catalog.groups(by: $0, filters: filters) } ?? [],
                        grouping == nil || filters.isEmpty ? nil : try catalog.trackRows(matching: filtered).count)
            }
            guard !Task.isCancelled, let result else { return }
            rows = result.0
            rowsVersion += 1
            groups = result.1
            groupsTotal = result.2
            // L'artiste ou le genre choisi n'existe plus (renommé, par exemple) : retour à tous.
            // Un filtre peut vider un groupe sans qu'il ait disparu : on le garde alors.
            if !filter.isActive, let browsedName, !groups.contains(where: { $0.name == browsedName }) { self.browsedName = nil }
        }
    }

    /// Ce que la liste de morceaux affiche : la vue, la recherche, les filtres, le tri.
    private var shownQuery: TrackQuery {
        let grouping = grouping
        var query = TrackQuery(scope: {

            if let openedAlbum { return .album(title: openedAlbum.title, artist: openedAlbum.artist) }
            if case .playlist(let id) = selection { return .playlist(id) }
            if selection == .quality { return .qualityIssues }
            if selection == .duplicates { return .duplicates }
            if case .rules(let rules, _) = selection { return .rules(rules) }
            if let browsedName, grouping == .artist { return .artist(browsedName) }
            if let browsedName, grouping == .genre { return .genre(browsedName) }
            if let browsedName, grouping == .label { return .label(browsedName) }
            return .allTracks
        }())
        query.search = search
        query.sortKey = sortKey
        query.ascending = ascending
        query.filters = filter.rules
        return query
    }

    /// Les valeurs de ce champ dans la vue affichée, à cocher dans les filtres.
    func filterChoices(for field: SmartCondition.Field) async -> [String] {
        let catalog = catalog, query = shownQuery
        return await Self.background { try catalog.values(of: field, in: query) } ?? []
    }

    /// Fait des filtres posés une playlist intelligente, sur toute la bibliothèque.
    func keepFilterAsPlaylist() {
        guard let rules = filter.asPlaylistRules else { return }
        saveSmartPlaylist(SmartEditor(playlistID: nil, parent: nil, name: String(localized: "Filtre : \(selectionTitle)"), rules: rules))
    }
}
