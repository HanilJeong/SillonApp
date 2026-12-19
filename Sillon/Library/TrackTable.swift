import AppKit
import SwiftUI
import SillonCore

/// Le tableau des morceaux.
///
/// Il utilise le tableau natif du Mac (AppKit), qui reste fluide avec des
/// dizaines de milliers de lignes, et ne demande au catalogue que les morceaux
/// réellement à l'écran.
struct TrackTable: NSViewRepresentable {
    let catalog: Catalog
    /// Numéros de ligne des morceaux à afficher, dans l'ordre.
    let rows: [Int64]
    let rowsVersion: Int
    let listVersion: Int
    let contentVersion: Int
    /// Affiche la colonne « # » (la position dans la playlist).
    let showsIndex: Bool
    let sortKey: TrackQuery.SortKey?
    let ascending: Bool
    let onSort: (TrackQuery.SortKey?, Bool) -> Void
    /// Les emplacements joignables : les morceaux des autres sont grisés.
    let availableLocations: Set<MusicLocation.ID>
    let model: LibraryModel
    /// Le morceau en cours de lecture, mis en avant dans le tableau.
    let playingRow: Int64?
    /// Sa place dans la liste affichée, quand c'est elle qui joue dans le même ordre : un morceau présent deux fois
    /// n'est alors mis en avant qu'à la place qui joue. Sinon nil, et toutes ses places le sont.
    let playingIndex: Int?
    /// La liste affichée est une playlist qu'on peut réordonner et dont on peut retirer des morceaux.
    let canEdit: Bool

    init(model: LibraryModel) {
        self.model = model
        listVersion = model.listVersion
        canEdit = model.canEditShownPlaylist
        catalog = model.catalog
        rows = model.rows
        rowsVersion = model.rowsVersion
        contentVersion = model.contentVersion
        showsIndex = model.isShowingPlaylist
        sortKey = model.sortKey
        ascending = model.ascending
        onSort = { model.setSort(key: $0, ascending: $1) }
        availableLocations = Set(model.availableLocations.keys)
        playingRow = model.player.currentRow
        let queue = model.player.queue
        playingIndex = queue.items == model.rows ? queue.index : nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = TrackTableView()
        tableView.onDelete = { [coordinator = context.coordinator] in coordinator.removeSelectedRows() }
        tableView.onRemoveFromLibrary = { [coordinator = context.coordinator] in coordinator.removeSelectedFromLibrary() }
        tableView.onCopy = { [coordinator = context.coordinator] in coordinator.copySelectedRows() }
        // Glisser des lignes : vers une playlist de la colonne de gauche, ou ici même pour réordonner.
        tableView.registerForDraggedTypes([.string])
        // Les fichiers peuvent aussi être glissés vers le Finder ou une autre app (copie).
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.style = .fullWidth
        tableView.rowHeight = Theme.rowHeight
        // Thème maison : les lignes alternées et la sélection sont dessinées par ThemedRowView.
        tableView.usesAlternatingRowBackgroundColors = !Theme.isCustom
        if Theme.isCustom {
            tableView.backgroundColor = Theme.surface
            tableView.headerView = ThemedHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 24))
        }
        tableView.allowsMultipleSelection = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        for column in Column.allCases {
            tableView.addTableColumn(column.makeTableColumn())
        }
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        // Double-clic : lire le morceau. Clic droit : le menu de la file d'attente.
        tableView.target = context.coordinator
        tableView.doubleAction = #selector(Coordinator.playClickedRow)
        tableView.menu = NSMenu()
        tableView.menu?.delegate = context.coordinator
        // Clic droit sur l'en-tête : les colonnes à montrer ou à cacher (retenues par l'autosave).
        tableView.headerView?.menu = NSMenu()
        tableView.headerView?.menu?.delegate = context.coordinator
        // Largeur et ordre des colonnes sont retenus d'un lancement à l'autre.
        tableView.autosaveName = "TrackTable"
        tableView.autosaveTableColumns = true
        placeLabelColumnOnce(in: tableView)
        placeLovedColumnOnce(in: tableView)
        context.coordinator.tableView = tableView
        model.selectedTrackRows = { [weak coordinator = context.coordinator] in coordinator?.selectedRows ?? [] }
        model.revealRow = { [weak coordinator = context.coordinator] in coordinator?.reveal($0) ?? false }
        model.selectRows = { [weak coordinator = context.coordinator] in coordinator?.selectIfShown($0) ?? false }

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        if Theme.isCustom {
            scrollView.backgroundColor = Theme.surface
            scrollView.drawsBackground = true
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }

    // MARK: - Colonnes

    /// Une seule fois : la colonne Label (ajoutée après coup) se range juste après Année, même si l'ordre mémorisé
    /// l'avait mise ailleurs. L'ordre mémorisé est lu dès qu'on pose `autosaveName` : on déplace donc après.
    /// Le déplacement est réenregistré par l'autosave (notification de colonne déplacée).
    private func placeLabelColumnOnce(in tableView: NSTableView) {
        let flag = "labelColumnPlaced"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let from = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.label.rawValue))
        let year = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.year.rawValue))
        guard from >= 0, year >= 0 else { return }
        tableView.moveColumn(from, toColumn: from < year ? year : year + 1)
    }

    /// Une seule fois aussi : la colonne du cœur (ajoutée en 1.2) se range juste après la note.
    private func placeLovedColumnOnce(in tableView: NSTableView) {
        let flag = "lovedColumnPlaced"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        UserDefaults.standard.set(true, forKey: flag)
        let from = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.loved.rawValue))
        let rating = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.rating.rawValue))
        guard from >= 0, rating >= 0 else { return }
        tableView.moveColumn(from, toColumn: from < rating ? rating : rating + 1)
    }

    enum Column: String, CaseIterable {
        case index, title, duration, bpm, key, analysis, quality, format, bitRate, sampleRate, bitDepth, artist, album, genre, year, label, rating, loved, playCount, dateAdded
        // Cachées au départ : à montrer par le menu des colonnes (clic droit sur l'en-tête).
        case lastPlayed, composer, comments, grouping, catalogNumber, country, remixer, featuring, mixName

        /// Le tri « naturel » : l'ordre de la playlist.
        static let naturalSortKey = "natural"

        var title: String {
            switch self {
            case .index: "#"
            case .title: String(localized: "Titre")
            case .duration: String(localized: "Durée")
            case .bpm: String(localized: "BPM")
            case .key: String(localized: "Tonalité")
            case .analysis: String(localized: "Analyse")
            case .quality: String(localized: "Qualité")
            case .format: String(localized: "Format")
            case .bitRate: String(localized: "Débit binaire")
            case .sampleRate: String(localized: "Échantillonnage")
            case .bitDepth: String(localized: "Bits")
            case .artist: String(localized: "Artiste")
            case .album: String(localized: "Album")
            case .genre: String(localized: "Genre")
            case .label: String(localized: "Label")
            case .year: String(localized: "Année")
            case .rating: String(localized: "Note")
            case .loved: "♥"
            case .playCount: String(localized: "Écoutes")
            case .dateAdded: String(localized: "Date d'ajout")
            case .lastPlayed: String(localized: "Dernière écoute")
            case .composer: String(localized: "Compositeur")
            case .comments: String(localized: "Commentaire")
            case .grouping: String(localized: "Regroupement")
            case .catalogNumber: String(localized: "N° de catalogue")
            case .country: String(localized: "Pays")
            case .remixer: String(localized: "Remixeur")
            case .featuring: String(localized: "Invités")
            case .mixName: String(localized: "Version")
            }
        }

        var width: CGFloat {
            switch self {
            case .index: 44
            case .title: 280
            case .duration: 56
            case .bpm: 60
            case .key: 84
            case .analysis: 64
            case .quality: 110
            case .format: 56
            case .bitRate: 72
            case .sampleRate: 76
            case .bitDepth: 40
            case .artist: 190
            case .album: 210
            case .genre: 120
            case .label: 140
            case .year: 52
            case .rating: 84
            case .loved: 30
            case .playCount: 64
            case .dateAdded: 92
            case .lastPlayed: 110
            case .composer: 140
            case .comments: 200
            case .grouping: 120
            case .catalogNumber: 110
            case .country: 100
            case .remixer: 140
            case .featuring: 140
            case .mixName: 120
            }
        }

        /// Un clic sur la cellule d'une ligne déjà choisie la modifie sur place, comme dans le Finder.
        var isRenamable: Bool {
            switch self {
            case .title, .artist, .album, .genre: true
            default: false
            }
        }

        var isNumeric: Bool {
            switch self {
            case .index, .duration, .bpm, .year, .playCount, .bitRate, .sampleRate, .bitDepth: true
            default: false
            }
        }

        var isHiddenByDefault: Bool {
            switch self {
            case .lastPlayed, .composer, .comments, .grouping, .catalogNumber, .country, .remixer, .featuring, .mixName: true
            default: false
            }
        }

        var sortKey: TrackQuery.SortKey? {
            self == .index ? nil : TrackQuery.SortKey(rawValue: rawValue)
        }

        func makeTableColumn() -> NSTableColumn {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(rawValue))
            if Theme.isCustom {
                column.headerCell = ThemedHeaderCell(textCell: title)
            }
            column.title = title
            column.width = width
            // Les cinq étoiles et le titre de la colonne, en anglais aussi (une largeur retenue plus petite est agrandie).
            column.minWidth = self == .rating ? 84 : self == .loved ? 24 : 36
            if self == .loved { column.headerToolTip = String(localized: "Aimé : un clic sur le cœur d'un morceau le met ou l'enlève.") }
            // Le cœur est centré dans sa colonne étroite, son titre aussi.
            column.headerCell.alignment = isNumeric ? .right : self == .loved ? .center : .left
            column.isHidden = self.isHiddenByDefault
            if self == .analysis {
                // Une coche par morceau analysé : pas de tri sur cette colonne. Assez large pour son titre
                // (une largeur plus petite, retenue d'avant, est agrandie d'office).
                column.minWidth = 60
                column.headerCell.alignment = .center
                column.headerToolTip = String(localized: "Analyse du son : ✓ faite, ○ en attente")
            } else {
                column.sortDescriptorPrototype = NSSortDescriptor(key: sortKey?.rawValue ?? Self.naturalSortKey, ascending: true)
            }
            return column
        }
    }

    // MARK: - Le lien avec le tableau AppKit

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        private let catalog: Catalog
        private let model: LibraryModel
        private var player: PlayerModel { model.player }
        private var playingRow: Int64?
        private var playingIndex: Int?
        private var listVersion = -1
        private var canEdit = false
        /// Les lignes en train d'être glissées.
        private var draggedIndexes = IndexSet()
        weak var tableView: NSTableView?

        private var rows: [Int64] = []
        private var rowsVersion = -1
        /// La fiche de disque dont les morceaux sont sélectionnés.
        private var editedRelease: UUID?
        private var contentVersion = -1
        private var onSort: (TrackQuery.SortKey?, Bool) -> Void = { _, _ in }
        /// Vrai pendant que c'est nous qui réglons le tri du tableau, pour ne pas le renvoyer au modèle.
        private var isSettingSort = false
        /// Les morceaux sélectionnés au clic sur un en-tête : ils le restent une fois la liste retriée.
        private var selectionToSort: [Int64]?

        private var availableLocations: Set<MusicLocation.ID> = []

        /// Les morceaux déjà lus dans le catalogue, par numéro de ligne.
        private var cache: [Int64: StoredTrack] = [:]
        private static let pageSize = 200
        private static let cacheLimit = 4000

        init(model: LibraryModel) {
            catalog = model.catalog
            self.model = model
        }

        func update(from table: TrackTable) {
            guard let tableView else { return }
            onSort = table.onSort
            canEdit = table.canEdit

            let contentChanged = table.contentVersion != contentVersion
            if contentChanged {
                contentVersion = table.contentVersion
                availableLocations = table.availableLocations
                cache.removeAll()
            }
            if table.rowsVersion != rowsVersion {
                rowsVersion = table.rowsVersion
                let oldRows = rows, wasSelected = selectedRows
                rows = table.rows
                tableView.reloadData()
                tableView.deselectAll(nil)
                // Une autre liste s'ouvre en haut ; la même liste modifiée ne bouge pas.
                if table.listVersion != listVersion {
                    listVersion = table.listVersion
                    // Retriée : la sélection reste et vient à l'écran ; sinon, une autre liste s'ouvre en haut.
                    if let sorted = selectionToSort, oldRows.count == rows.count, let first = keepSelection(of: sorted, from: oldRows) {
                        tableView.scrollRowToVisible(first)
                    } else {
                        tableView.scrollRowToVisible(0)
                    }
                    selectionToSort = nil
                } else {
                    keepSelection(of: wasSelected, from: oldRows)
                }
                playingRow = table.playingRow
                playingIndex = table.playingIndex
                if let row = model.pendingReveal, reveal(row) { model.pendingReveal = nil }
                // Pas sur une liste vidée le temps de lire la nouvelle : la sélection attend ses lignes.
                if !model.pendingSelection.isEmpty, !rows.isEmpty {
                    select(model.pendingSelection)
                    model.pendingSelection = []
                }
                editedRelease = nil
            } else if contentChanged || table.playingRow != playingRow || table.playingIndex != playingIndex {
                playingRow = table.playingRow
                playingIndex = table.playingIndex
                // Mêmes lignes, mais leur contenu a pu changer (disque branché, fichiers reliés, lecture).
                tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<rows.count),
                                     columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
            }

            // La fiche de disque ouverte en bas : ses morceaux sont sélectionnés, pour voir ce qu'on édite.
            if let request = model.releaseRequest, request.id != editedRelease {
                editedRelease = request.id
                select(request.rows)
            }

            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.index.rawValue))?.isHidden = !table.showsIndex

            // L'en-tête du tableau doit montrer le tri décidé par le modèle.
            if currentSort(of: tableView) != Sort(key: table.sortKey, ascending: table.ascending) {
                isSettingSort = true
                if table.sortKey == nil && table.ascending {
                    tableView.sortDescriptors = []
                } else {
                    let key = table.sortKey?.rawValue ?? Column.naturalSortKey
                    tableView.sortDescriptors = [NSSortDescriptor(key: key, ascending: table.ascending)]
                }
                isSettingSort = false
            }
        }

        private struct Sort: Equatable {
            var key: TrackQuery.SortKey?
            var ascending: Bool
        }

        private func currentSort(of tableView: NSTableView) -> Sort {
            guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else {
                return Sort(key: nil, ascending: true)
            }
            return Sort(key: TrackQuery.SortKey(rawValue: key), ascending: descriptor.ascending)
        }

        /// Le morceau de la ligne `row`. S'il n'est pas encore en mémoire, on
        /// lit d'un coup le paquet de lignes qui l'entoure.
        private func track(at row: Int) -> StoredTrack? {
            let id = rows[row]
            if let track = cache[id] { return track }

            let start = row / Self.pageSize * Self.pageSize
            let page = Array(rows[start..<min(start + Self.pageSize, rows.count)])
            guard let tracks = try? catalog.tracks(rows: page) else { return nil }
            if cache.count > Self.cacheLimit { cache.removeAll() }
            cache.merge(tracks) { _, new in new }
            return cache[id]
        }

        // MARK: NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isSettingSort else { return }
            selectionToSort = selectedRows
            let sort = currentSort(of: tableView)
            onSort(sort.key, sort.ascending)
        }

        // MARK: NSTableViewDelegate

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            Theme.isCustom ? ThemedRowView() : nil
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            if Theme.isCustom {
                rowView.backgroundColor = row.isMultiple(of: 2) ? Theme.surface : Theme.alternateRow
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView
                ?? Self.makeCell(for: column, identifier: tableColumn.identifier)
            let stored = track(at: row)
            if column == .analysis {
                cell.imageView?.image = stored?.file == nil ? nil : stored!.isAnalyzed ? Self.analyzedImage : Self.waitingImage
                cell.imageView?.contentTintColor = stored?.isAnalyzed == true ? Theme.analyzedTint : Theme.waitingTint
                return cell
            }
            if column == .rating, let stars = cell as? RatingCellView {
                // Cinq étoiles, vides tant que le morceau n'a pas de note : un clic suffit pour noter.
                stars.rating = stored?.track.rating ?? 0
                stars.isHidden = stored == nil
                let id = rows[row]
                stars.onRate = { [model] rating in model.edit([id]) { $0.rating = rating } }
                return cell
            }
            if column == .loved, let heart = cell as? LovedCellView {
                // Un cœur vide tant que le morceau n'est pas aimé : un clic le remplit, un autre le vide.
                heart.isLoved = stored?.track.isLoved ?? false
                heart.isHidden = stored == nil
                let id = rows[row]
                heart.onToggle = { [model] in model.edit([id]) { $0.isLoved.toggle() } }
                return cell
            }
            cell.textField?.stringValue = text(for: column, row: row, stored: stored)
            if column.isRenamable {
                cell.textField?.isEditable = stored != nil
                cell.textField?.delegate = self
            }
            let isAvailable = stored?.file.map { availableLocations.contains($0.locationID) } ?? false
            let isPlaying = column == .title && rows[row] == playingRow && (playingIndex.map { $0 == row } ?? true)
            (cell as? ThemedCellView)?.normalColor = !isAvailable ? Theme.unavailableText
                : isPlaying ? Theme.playingText
                : column == .bpm && stored?.isBPMDoubtful == true ? .systemOrange : Self.color(for: column)
            if column == .quality, let label = cell.textField as? ClickableLabel {
                // Un clic sur le défaut l'explique, dans une bulle.
                let id = rows[row]
                label.onClick = label.stringValue.isEmpty ? nil : { [weak self] view in self?.showQuality(of: id, from: view) }
            }
            cell.toolTip = column == .bpm && stored?.isBPMDoubtful == true
                ? String(localized: "BPM à vérifier : l'analyse hésite avec un tempo voisin (×3/4, ×4/3, double ou moitié). Clic droit → Corriger le BPM.")
                : nil
            return cell
        }

        // MARK: Renommer

        /// Le champ modifié sur place dans lequel on a vraiment tapé.
        private weak var typedField: NSTextField?

        func controlTextDidChange(_ notification: Notification) {
            typedField = notification.object as? NSTextField
        }

        /// Fin de la modification sur place d'un titre, d'un artiste, d'un album ou d'un genre.
        /// Rien n'est enregistré si rien n'a été tapé : un champ resté ouvert garde l'ancienne valeur, et l'écrirait
        /// par-dessus celle que la fiche d'infos vient d'enregistrer (manche 5, tours 1096 et 1100).
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let tableView, let field = notification.object as? NSTextField else { return }
            guard typedField === field else { return }
            typedField = nil
            let index = tableView.row(for: field), columnIndex = tableView.column(for: field)
            guard index >= 0, index < rows.count, columnIndex >= 0,
                  let column = Column(rawValue: tableView.tableColumns[columnIndex].identifier.rawValue),
                  let stored = track(at: index) else { return }
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let old = text(for: column, row: index, stored: stored)
            guard value != old else { return }
            // Un titre ne peut pas être vide : on remet l'ancien.
            if column == .title && value.isEmpty {
                field.stringValue = old
                return
            }
            let newValue: String? = value.isEmpty ? nil : value
            model.edit([rows[index]]) { track in
                switch column {
                case .title: track.title = value
                case .artist: track.artist = newValue
                case .album: track.album = newValue
                case .genre: track.genre = newValue
                default: break
                }
            }
        }

        @objc private func renameClickedRow() {
            guard let tableView, tableView.clickedRow >= 0,
                  let column = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == Column.title.rawValue })
            else { return }
            let row = tableView.clickedRow
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.editColumn(column, row: row, with: nil, select: true)
        }

        // MARK: Lecture

        @objc func playClickedRow() {
            guard let tableView, tableView.clickedRow >= 0 else { return }
            player.play(rows, at: tableView.clickedRow)
            // Le premier clic, sur une ligne déjà sélectionnée, a pu ouvrir le titre ou l'artiste à la modification :
            // un double-clic veut jouer, pas renommer.
            if tableView.window?.firstResponder is NSText { tableView.window?.makeFirstResponder(tableView) }
        }

        /// Les lignes visées par le clic droit : la sélection si le clic est dedans, sinon la ligne cliquée.
        private var clickedIndexes: IndexSet {
            guard let tableView, tableView.clickedRow >= 0 else { return [] }
            let selection = tableView.selectedRowIndexes
            return selection.contains(tableView.clickedRow) ? selection : IndexSet(integer: tableView.clickedRow)
        }

        private var clickedRows: [Int64] {
            clickedIndexes.map { rows[$0] }
        }

        /// Une valeur sur laquelle le clic droit est tombé : le menu propose d'afficher tous les morceaux qui l'ont.
        private struct ValueFilter {
            let condition: SmartCondition
            let title: String
        }

        /// Les entrées « Tous les morceaux : … » de la cellule cliquée (toutes les colonnes d'info).
        private var valueFilters: [ValueFilter] {
            guard let tableView, tableView.clickedRow >= 0, tableView.clickedColumn >= 0,
                  let column = Column(rawValue: tableView.tableColumns[tableView.clickedColumn].identifier.rawValue),
                  let stored = track(at: tableView.clickedRow) else { return [] }
            let track = stored.track
            func text(_ field: SmartCondition.Field, _ name: String, _ value: String?) -> [ValueFilter] {
                guard let value, !value.isEmpty else { return [] }
                return [ValueFilter(condition: SmartCondition(field, .is, text: value), title: "\(name) \(value)")]
            }
            switch column {
            case .artist: return text(.artist, String(localized: "Artiste"), track.artist)
            case .album: return text(.album, String(localized: "Album"), track.album)
            case .genre: return Track.genres(in: track.genre).flatMap { text(.genre, String(localized: "Genre"), $0) }
            case .label: return text(.label, String(localized: "Label"), track.label)
            case .country: return text(.country, String(localized: "Pays"), track.country)
            case .year:
                guard let year = track.year else { return [] }
                return [ValueFilter(condition: SmartCondition(.year, .is, number: Double(year)), title: "\(String(localized: "Année")) \(year)")]
            case .composer: return text(.composer, column.title, track.composer)
            case .grouping: return text(.grouping, column.title, track.grouping)
            case .catalogNumber: return text(.catalogNumber, column.title, track.catalogNumber)
            case .remixer: return text(.remixer, column.title, track.remixer)
            case .featuring: return text(.featuring, column.title, track.featuring)
            case .mixName: return text(.mixName, column.title, track.mixName)
            // Les valeurs issues de l'analyse : pas d'entrée tant que le morceau n'est pas analysé.
            case .format: return text(.format, column.title, stored.properties?.format)
            case .bitRate:
                guard let properties = stored.properties else { return [] }
                // Le débit est en kbit/s, comme dans la règle.
                return [ValueFilter(condition: SmartCondition(.bitRate, .is, number: Double(properties.bitRate)),
                                    title: "\(column.title) \(FileText.bitRate(properties.bitRate))")]
            case .sampleRate:
                guard let properties = stored.properties else { return [] }
                // La fréquence est en Hz, comme dans la règle.
                return [ValueFilter(condition: SmartCondition(.sampleRate, .is, number: properties.sampleRate),
                                    title: "\(column.title) \(FileText.sampleRate(properties.sampleRate))")]
            case .bitDepth:
                // Comme la cellule : rien pour un format compressé.
                guard let properties = stored.properties, properties.isLossless else { return [] }
                return [ValueFilter(condition: SmartCondition(.bitDepth, .is, number: Double(properties.bitDepth)),
                                    title: "\(column.title) \(properties.bitDepth)")]
            case .bpm:
                guard let bpm = stored.bpm else { return [] }
                let rounded = Int(bpm.rounded())
                // « est » vaut à 0,5 près : 126 prend tous les tempos de 125,5 à 126,5.
                return [ValueFilter(condition: SmartCondition(.bpm, .is, number: Double(rounded)), title: "\(column.title) \(rounded)")]
            case .key:
                guard let key = stored.key else { return [] }
                return [ValueFilter(condition: SmartCondition(.key, .is, number: Double(key.index)),
                                    title: "\(column.title) \(key.camelot) · \(key.classic)")]
            case .loved:
                guard track.isLoved else { return [] }
                return [ValueFilter(condition: SmartCondition(.loved, .is), title: String(localized: "Aimés ♥"))]
            case .rating:
                guard track.rating > 0 else { return [] }
                return [ValueFilter(condition: SmartCondition(.rating, .is, number: Double(track.rating)),
                                    title: "\(column.title) \(String(repeating: "★", count: track.rating))")]
            default: return []
            }
        }

        @objc private func toggleStopAfterCurrent() {
            model.player.toggleStopAfterCurrent()
        }

        /// Le menu de l'en-tête : une ligne cochée par colonne affichée. Le titre reste toujours là, et le numéro
        /// suit la playlist (il n'a de sens que dans son ordre).
        private func columnsMenu(_ menu: NSMenu) {
            guard let tableView else { return }
            for tableColumn in tableView.tableColumns {
                guard let column = Column(rawValue: tableColumn.identifier.rawValue), column != .title, column != .index else { continue }
                let title = column == .loved ? String(localized: "♥ Aimé") : column.title
                let item = menu.addItem(withTitle: title, action: #selector(toggleColumn), keyEquivalent: "")
                item.target = self
                item.representedObject = column.rawValue
                item.state = tableColumn.isHidden ? .off : .on
            }
        }

        @objc private func toggleColumn(_ item: NSMenuItem) {
            guard let id = item.representedObject as? String,
                  let tableColumn = tableView?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) else { return }
            tableColumn.isHidden.toggle()
        }

        @objc private func showTracksOfValue(_ item: NSMenuItem) {
            guard let filter = item.representedObject as? ValueFilter else { return }
            model.showTracks(matching: filter.condition, title: filter.title)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if menu === tableView?.headerView?.menu {
                columnsMenu(menu)
                return
            }
            guard !clickedRows.isEmpty else { return }
            for (title, action) in [(String(localized: "Lire"), #selector(playClickedRow)),
                                    (String(localized: "Lire ensuite"), #selector(playClickedRowsNext)),
                                    (String(localized: "Lire en dernier"), #selector(addClickedRowsToQueue))] {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            // Sur le morceau en cours seulement, coché tant qu'il est armé.
            if clickedRows.count == 1, clickedRows.first == model.player.currentRow {
                let item = menu.addItem(withTitle: String(localized: "Arrêter après ce morceau"), action: #selector(toggleStopAfterCurrent), keyEquivalent: "")
                item.target = self
                item.state = model.player.stopAfter.isArmed ? .on : .off
            }
            menu.addItem(.separator())
            let filters = valueFilters
            for filter in filters {
                let item = menu.addItem(withTitle: String(localized: "Tous les morceaux : \(filter.title)"), action: #selector(showTracksOfValue), keyEquivalent: "")
                item.target = self
                item.representedObject = filter
            }
            if !filters.isEmpty { menu.addItem(.separator()) }
            menu.addItem(withTitle: String(localized: "Lire les informations"), action: #selector(showInfoOfClickedRows), keyEquivalent: "").target = self
            if clickedRows.count == 1 {
                menu.addItem(withTitle: String(localized: "Renommer"), action: #selector(renameClickedRow), keyEquivalent: "").target = self
            }
            // Tous déjà aimés : le menu propose de les retirer ; sinon, de tous les aimer.
            let allLoved = clickedIndexes.allSatisfy { track(at: $0)?.track.isLoved == true }
            menu.addItem(withTitle: allLoved ? String(localized: "Ne plus aimer") : String(localized: "Aimer ♥"),
                         action: allLoved ? #selector(unloveClickedRows) : #selector(loveClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Afficher dans le Finder"), action: #selector(revealClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Qualité audio"), action: #selector(showQualityOfClickedRow), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Spectrogramme"), action: #selector(showSpectrogramOfClickedRow), keyEquivalent: "").target = self
            // « Réanalyser » quand tout est déjà analysé (vérifié sur les 500 premiers, pour rester rapide).
            let isAnalyzed = clickedIndexes.prefix(500).allSatisfy { track(at: $0)?.isAnalyzed == true }
            menu.addItem(withTitle: isAnalyzed ? String(localized: "Réanalyser le son") : String(localized: "Analyser le son"),
                         action: #selector(analyzeClickedRows), keyEquivalent: "").target = self
            let bpmItem = menu.addItem(withTitle: String(localized: "Corriger le BPM"), action: nil, keyEquivalent: "")
            // Sans aucun BPM dans la sélection, il n'y a rien à corriger : les choix sont grisés.
            let hasBPM = clickedIndexes.prefix(500).contains { track(at: $0)?.bpm != nil }
            if !hasBPM { bpmItem.toolTip = String(localized: "Aucun BPM à corriger : analyser le son d'abord.") }
            let bpmMenu = NSMenu()
            for correction in BPMCorrection.allCases {
                if correction == .confirm { bpmMenu.addItem(.separator()) }
                let item = bpmMenu.addItem(withTitle: correction.title, action: hasBPM ? #selector(correctBPMOfClickedRows) : nil, keyEquivalent: "")
                item.target = self
                item.representedObject = correction.rawValue
            }
            bpmItem.submenu = bpmMenu
            menu.addItem(withTitle: String(localized: "Convertir…"), action: #selector(convertClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Relire les infos du fichier"), action: #selector(rereadFilesOfClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Chercher la pochette…"), action: #selector(searchCoverOfClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Chercher la fiche du disque…"), action: #selector(searchReleaseOfClickedRows), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Nettoyer les tags…"), action: #selector(cleanTagsOfClickedRows), keyEquivalent: "").target = self
            if clickedRows.count == 1 {
                menu.addItem(withTitle: String(localized: "Charger sur la platine A"), action: #selector(loadClickedRowOnDeckA), keyEquivalent: "").target = self
                menu.addItem(withTitle: String(localized: "Charger sur la platine B"), action: #selector(loadClickedRowOnDeckB), keyEquivalent: "").target = self
                menu.addItem(withTitle: String(localized: "Remplacer le fichier…"), action: #selector(replaceFileOfClickedRow), keyEquivalent: "").target = self
            }
            if model.selection == .duplicates, clickedRows.count == 1 {
                menu.addItem(withTitle: String(localized: "Garder cette version et fusionner les doublons…"),
                             action: #selector(mergeDuplicatesOfClickedRow), keyEquivalent: "").target = self
            }
            let addItem = menu.addItem(withTitle: String(localized: "Ajouter à la playlist"), action: nil, keyEquivalent: "")
            addItem.submenu = playlistMenu(model.playlistTree)
            if let tableView, tableView.clickedRow >= 0 {
                let containing = model.playlists(containing: rows[tableView.clickedRow])
                if !containing.isEmpty {
                    let item = menu.addItem(withTitle: String(localized: "Dans les playlists"), action: nil, keyEquivalent: "")
                    let submenu = NSMenu()
                    for summary in containing {
                        let entry = submenu.addItem(withTitle: summary.name, action: #selector(showPlaylist), keyEquivalent: "")
                        entry.target = self
                        entry.representedObject = summary.id
                    }
                    item.submenu = submenu
                }
            }
            if canEdit || model.canRemoveFromShownPlaylist {
                menu.addItem(withTitle: String(localized: "Retirer de la playlist"),
                             action: #selector(removeClickedRows), keyEquivalent: "").target = self
            }
            menu.addItem(.separator())
            let remove = menu.addItem(withTitle: String(localized: "Supprimer de la bibliothèque…"),
                                      action: #selector(removeClickedRowsFromLibrary), keyEquivalent: "\u{8}")
            remove.keyEquivalentModifierMask = .command
            remove.target = self
        }

        @objc private func showPlaylist(_ item: NSMenuItem) {
            guard let id = item.representedObject as? Playlist.ID else { return }
            model.selection = .playlist(id)
        }

        @objc private func removeClickedRowsFromLibrary() {
            model.removeFromLibrary(clickedRows)
        }

        /// ⌘⌫ : la sélection quitte la bibliothèque (après confirmation).
        func removeSelectedFromLibrary() {
            model.removeFromLibrary(selectedRows)
        }

        /// ⌘C : le texte « Artiste – Titre » de chaque morceau sélectionné, et leurs fichiers quand ils sont joignables.
        func copySelectedRows() {
            let tracks = ((try? catalog.tracks(rows: selectedRows)) ?? [:])
            let ordered = selectedRows.compactMap { tracks[$0] }
            guard !ordered.isEmpty else { return }
            // Le texte est porté par le premier élément, les fichiers par un élément chacun : un éditeur lit le texte,
            // le Finder colle les fichiers.
            var items = ordered.compactMap { model.url(for: $0.file) }.map(Self.fileItem)
            if items.isEmpty { items = [NSPasteboardItem()] }
            items[0].setString(ordered.map { PlaylistExport.label(of: $0.track) }.joined(separator: "\n"), forType: .string)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(items)
        }

        private static func fileItem(_ url: URL) -> NSPasteboardItem {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            return item
        }

        /// Le sous-menu des playlists, rangées dans leurs dossiers.
        private func playlistMenu(_ nodes: [PlaylistNode]) -> NSMenu {
            let menu = NSMenu()
            // Le contenu d'une playlist intelligente se calcule : on n'y ajoute rien à la main.
            for node in nodes where !node.summary.isSmart {
                let item = menu.addItem(withTitle: node.summary.name, action: nil, keyEquivalent: "")
                if let children = node.children {
                    item.submenu = playlistMenu(children)
                } else {
                    item.action = #selector(addClickedRowsToPlaylist)
                    item.target = self
                    item.representedObject = node.id
                }
            }
            return menu
        }

        @objc private func addClickedRowsToPlaylist(_ item: NSMenuItem) {
            guard let id = item.representedObject as? Playlist.ID else { return }
            model.add(clickedRows, toPlaylist: id)
        }

        @objc private func mergeDuplicatesOfClickedRow() {
            guard let row = clickedRows.first else { return }
            model.mergeDuplicates(keeping: row)
        }

        @objc private func removeClickedRows() {
            if canEdit { model.removeFromShownPlaylist(at: clickedIndexes) } else { model.removeFromShownPlaylist(shownIndexes: clickedIndexes) }
        }

        /// Touche Supprimer : retire la sélection de la playlist (les morceaux restent dans la bibliothèque).
        func removeSelectedRows() {
            guard let tableView else { return }
            if canEdit {
                model.removeFromShownPlaylist(at: tableView.selectedRowIndexes)
            } else if model.canRemoveFromShownPlaylist {
                // Une playlist cherchée ou triée : Supprimer en retire quand même la sélection, jamais de la bibliothèque.
                model.removeFromShownPlaylist(shownIndexes: tableView.selectedRowIndexes)
            } else if !model.isShowingPlaylist || model.isShowingSmartPlaylist {
                // Hors d'une playlist qu'on peut modifier, Supprimer retire de la bibliothèque.
                model.removeFromLibrary(selectedRows)
            }
        }

        // MARK: Glisser-déposer

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            let item = NSPasteboardItem()
            item.setString(DragPayload.tracks + String(rows[row]), forType: .string)
            // Le fichier, pour le Finder et les autres apps (le tableau, la colonne de gauche et le mixeur ne lisent que le texte).
            if let url = model.url(for: track(at: row)?.file) { item.setString(url.absoluteString, forType: .fileURL) }
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            draggedIndexes = rowIndexes
            OwnDrag.rows = rowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
            OwnDrag.isActive = true
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            OwnDrag.isActive = false
        }

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            // On ne réordonne qu'une playlist, et seulement avec ses propres lignes.
            guard canEdit, info.draggingSource as? NSTableView === tableView else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            model.moveInShownPlaylist(from: draggedIndexes, to: row)
            return true
        }

        @objc private func revealClickedRows() {
            model.revealInFinder(clickedRows)
        }

        @objc private func showInfoOfClickedRows() {
            model.showInfo(of: clickedRows)
        }

        @objc private func loveClickedRows() {
            model.edit(clickedRows) { $0.isLoved = true }
        }

        @objc private func unloveClickedRows() {
            model.edit(clickedRows) { $0.isLoved = false }
        }

        @objc private func convertClickedRows() {
            model.requestConversion(of: clickedRows)
        }

        /// La bulle qui explique le contrôle qualité d'un morceau, sous le texte de la colonne Qualité.
        private func showQuality(of row: Int64, from view: NSView) {
            guard let stored = try? catalog.tracks(rows: [row])[row] else { return }
            let report = try? catalog.qualityReport(row: row)
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = NSHostingController(rootView: QualityPopover(stored: stored, report: report)
                .fontDesign(Theme.fontDesign))
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        }

        @objc private func showQualityOfClickedRow() {
            guard let tableView, tableView.clickedRow >= 0 else { return }
            model.showQuality(of: rows[tableView.clickedRow])
        }

        @objc private func rereadFilesOfClickedRows() {
            model.rereadFiles(of: clickedRows)
        }

        @objc private func searchCoverOfClickedRows() {
            model.searchCover(for: clickedRows)
        }

        @objc private func cleanTagsOfClickedRows() {
            model.requestCleanup(of: clickedRows)
        }

        @objc private func searchReleaseOfClickedRows() {
            model.searchRelease(for: clickedRows)
        }

        @objc private func loadClickedRowOnDeckA() {
            if let row = clickedRows.first { model.mix.load(row, on: .a) }
        }

        @objc private func loadClickedRowOnDeckB() {
            if let row = clickedRows.first { model.mix.load(row, on: .b) }
        }

        @objc private func replaceFileOfClickedRow() {
            guard let row = clickedRows.first else { return }
            model.chooseReplacementFile(for: row)
        }

        @objc private func showSpectrogramOfClickedRow() {
            guard let tableView, tableView.clickedRow >= 0 else { return }
            model.showSpectrogram(of: rows[tableView.clickedRow])
        }

        @objc private func correctBPMOfClickedRows(_ item: NSMenuItem) {
            guard let raw = item.representedObject as? String, let correction = BPMCorrection(rawValue: raw) else { return }
            model.multiplyBPM(of: clickedRows, by: correction.factor)
        }

        /// Sélectionne le morceau `row` et fait défiler jusqu'à lui ; faux s'il n'est pas dans la liste.
        func reveal(_ row: Int64) -> Bool {
            // Le morceau en cours, dans la liste qui joue : sa place exacte, même s'il y est deux fois.
            let queue = player.queue
            let playing = row == player.currentRow && queue.items == rows ? queue.index : nil
            guard let tableView, let index = playing ?? rows.firstIndex(of: row) else { return false }
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
            tableView.window?.makeFirstResponder(tableView)
            return true
        }

        /// Sélectionne `chosen` (ceux qui sont dans la liste) et amène le premier à l'écran, sans prendre le clavier.
        private func select(_ chosen: [Int64]) {
            guard let tableView else { return }
            let wanted = Set(chosen)
            let indexes = IndexSet(rows.indices.filter { wanted.contains(rows[$0]) })
            guard let first = indexes.first else { return }
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            tableView.scrollRowToVisible(first)
        }

        /// La même liste, modifiée ou retriée (un titre changé dans ⌘I l'a déplacé) : les morceaux sélectionnés le restent,
        /// sans faire défiler. Pas un morceau dont une ligne vient de partir (retiré d'une playlist où il était deux fois) :
        /// son autre ligne ne doit pas se retrouver sélectionnée à sa place.
        /// Rend la place de la première ligne gardée.
        @discardableResult
        private func keepSelection(of selected: [Int64], from oldRows: [Int64]) -> Int? {
            guard let tableView, !selected.isEmpty else { return nil }
            func counts(_ list: [Int64]) -> [Int64: Int] { list.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
            let before = counts(oldRows), after = counts(rows)
            // Autant de lignes qu'il y en avait de sélectionnées pour ce morceau : une seule des deux places d'un doublon.
            var wanted = counts(selected).filter { before[$0.key] == after[$0.key] }
            let indexes = IndexSet(rows.indices.filter { index in
                guard let left = wanted[rows[index]], left > 0 else { return false }
                wanted[rows[index]] = left - 1
                return true
            })
            if !indexes.isEmpty { tableView.selectRowIndexes(indexes, byExtendingSelection: false) }
            return indexes.first
        }

        /// Sélectionne `chosen` dans la liste affichée ; faux s'il n'y a pas de liste.
        func selectIfShown(_ chosen: [Int64]) -> Bool {
            guard tableView != nil, !rows.isEmpty else { return false }
            select(chosen)
            return true
        }

        /// Les morceaux sélectionnés, lus au moment où on les demande.
        var selectedRows: [Int64] {
            tableView?.selectedRowIndexes.filter { $0 < rows.count }.map { rows[$0] } ?? []
        }

        @objc private func playClickedRowsNext() {
            player.playNext(clickedRows)
        }

        @objc private func addClickedRowsToQueue() {
            player.addToQueue(clickedRows)
        }

        @objc private func analyzeClickedRows() {
            model.analyze(clickedRows)
        }

        private static let analyzedImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: String(localized: "Analysé"))
        private static let waitingImage = NSImage(systemSymbolName: "circle", accessibilityDescription: String(localized: "En attente d'analyse"))

        private static func makeCell(for column: Column, identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            if column == .analysis {
                let image = NSImageView()
                image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
                image.translatesAutoresizingMaskIntoConstraints = false
                let cell = NSTableCellView()
                cell.identifier = identifier
                cell.imageView = image
                cell.addSubview(image)
                NSLayoutConstraint.activate([
                    image.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
                return cell
            }
            if column == .rating {
                let cell = RatingCellView()
                cell.identifier = identifier
                return cell
            }
            if column == .loved {
                let cell = LovedCellView()
                cell.identifier = identifier
                return cell
            }
            let label = column == .quality ? ClickableLabel(labelWithString: "") : NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.font = column.isNumeric ? Theme.numberFont : Theme.cellFont
            label.alignment = column.isNumeric ? .right : .left
            label.translatesAutoresizingMaskIntoConstraints = false

            let cell = ThemedCellView()
            cell.identifier = identifier
            cell.textField = label
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private static func color(for column: Column) -> NSColor {
            switch column {
            case .title: Theme.primaryText
            case .rating: Theme.ratingColor
            default: Theme.secondaryText
            }
        }

        private func text(for column: Column, row: Int, stored: StoredTrack?) -> String {
            if column == .index { return String(row + 1) }
            guard let stored else { return "" }
            let track = stored.track
            switch column {
            case .index: return ""
            case .title: return track.title
            case .duration: return track.duration.map(Self.durationText) ?? ""
            // « ? » : l'analyse hésite (le vrai tempo est peut-être aux 3/4, au double…) ; à vérifier à l'oreille.
            case .bpm: return stored.bpm.map { Self.bpmText($0) + (stored.isBPMDoubtful ? " ?" : "") } ?? ""
            // Camelot et notation classique côte à côte, en attendant de choisir (2026-12-10).
            case .key: return stored.key.map { "\($0.camelot) · \($0.classic)" } ?? ""
            case .analysis: return ""
            case .quality: return QualityText.columnText(stored.qualityIssues)
            case .format: return stored.properties?.format ?? ""
            case .bitRate: return stored.properties.map { FileText.bitRate($0.bitRate) } ?? ""
            case .sampleRate: return stored.properties.map { FileText.sampleRate($0.sampleRate) } ?? ""
            case .bitDepth: return stored.properties.flatMap { $0.isLossless ? String($0.bitDepth) : nil } ?? ""
            case .artist: return track.artist ?? ""
            case .album: return track.album ?? ""
            case .genre: return track.genre ?? ""
            case .label: return track.label ?? ""
            case .year: return track.year.map(String.init) ?? ""
            case .rating: return String(repeating: "★", count: track.rating)
            case .loved: return track.isLoved ? "♥" : ""
            case .playCount: return track.playCount > 0 ? String(track.playCount) : ""
            case .dateAdded: return track.dateAdded.map { Self.dateFormatter.string(from: $0) } ?? ""
            case .lastPlayed: return track.lastPlayed.map { Self.dateFormatter.string(from: $0) } ?? ""
            case .composer: return track.composer ?? ""
            case .comments: return track.comments ?? ""
            case .grouping: return track.grouping ?? ""
            case .catalogNumber: return track.catalogNumber ?? ""
            case .country: return track.country ?? ""
            case .remixer: return track.remixer ?? ""
            case .featuring: return track.featuring ?? ""
            case .mixName: return track.mixName ?? ""
            }
        }

        /// « 128 », ou « 123.45 » pour un tempo qui ne tombe pas juste.
        static func bpmText(_ bpm: Double) -> String {
            bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.2f", bpm)
                .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        }

        private static func durationText(_ duration: TimeInterval) -> String {
            let seconds = Int(duration.rounded())
            let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
            return hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, rest)
                : String(format: "%d:%02d", minutes, rest)
        }

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .none
            return formatter
        }()
    }
}

/// Le tableau AppKit, avec la touche Supprimer en plus.
final class TrackTableView: NSTableView {
    var onDelete: (() -> Void)?
    var onRemoveFromLibrary: (() -> Void)?
    var onCopy: (() -> Void)?

    /// ⌘C, ou Édition → Copier.
    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    /// Les étoiles et le texte de la colonne Qualité reçoivent leur clic, au lieu de la sélection de la ligne.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if event?.type == .leftMouseDown, responder is RatingCellView || responder is LovedCellView || (responder as? ClickableLabel)?.onClick != nil { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    /// Le moment de la dernière lettre tapée dans la liste (aller à un titre en tapant son début).
    private var typedAt: TimeInterval = -.infinity

    override func keyDown(with event: NSEvent) {
        if event.specialKey == .delete || event.specialKey == .deleteForward {
            // ⌘⌫ retire de la bibliothèque ; Supprimer seul retire de la playlist (ou de la bibliothèque hors playlist).
            if event.modifierFlags.contains(.command) { onRemoveFromLibrary?() } else { onDelete?() }
        } else {
            if event.specialKey == nil, event.modifierFlags.isDisjoint(with: [.command, .control]), event.characters?.isEmpty == false {
                typedAt = event.timestamp
            }
            super.keyDown(with: event)
        }
    }

    /// L'espace est Lecture / Pause dans une liste ; mais juste après une lettre, on tape un titre (« Morceau 7 ») :
    /// elle fait partie de ce qu'on cherche, et la lecture ne s'arrête pas.
    @MainActor static func isTypingTitle(_ event: NSEvent) -> Bool {
        guard let table = NSApp.keyWindow?.firstResponder as? TrackTableView else { return false }
        return event.timestamp - table.typedAt < 1
    }
}

// MARK: - Thèmes maison

/// Une cellule de texte : sur une sélection claire (le cyan du Mode texte), son texte passe à la couleur
/// prévue par le thème ; sinon il garde la sienne.
final class ThemedCellView: NSTableCellView {
    var normalColor: NSColor = .labelColor {
        didSet { applyColor() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColor() }
    }

    private func applyColor() {
        textField?.textColor = backgroundStyle == .emphasized ? Theme.selectionText ?? normalColor : normalColor
    }
}

/// Une ligne d'un thème maison : la sélection du thème, plus claire quand le tableau a la main.
final class ThemedRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? Theme.selection : Theme.inactiveSelection).setFill()
        bounds.fill()
    }
}

/// La barre des titres de colonnes d'un thème maison, soulignée d'un trait (double en Mode texte).
final class ThemedHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.tableHeader.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
        Theme.line.setFill()
        NSRect(x: dirtyRect.minX, y: bounds.maxY - 1, width: dirtyRect.width, height: 1).fill()
        if Theme.doubleRule {
            NSRect(x: dirtyRect.minX, y: bounds.maxY - 4, width: dirtyRect.width, height: 1).fill()
        }
    }
}

/// Le titre d'une colonne d'un thème maison, avec la flèche de tri sur la colonne triée.
final class ThemedHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.tableHeader.setFill()
        cellFrame.fill()
        Theme.line.setFill()
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 5, width: 1, height: cellFrame.height - 10).fill()

        // Le titre s'aligne sur le texte des cellules de sa colonne.
        let tableView = (controlView as? NSTableHeaderView)?.tableView
        let column = tableView?.tableColumns.firstIndex { $0.headerCell === self }
        var titleFrame = cellFrame.insetBy(dx: 4, dy: 0)
        // Sans ligne, la place d'une cellule est vide : le titre garde alors celle de l'en-tête.
        if let tableView, let column, tableView.numberOfRows > 0 {
            let header = tableView.headerView?.headerRect(ofColumn: column) ?? cellFrame
            let cell = tableView.frameOfCell(atColumn: column, row: 0)
            titleFrame.origin.x = cellFrame.minX + (cell.minX - header.minX)
            titleFrame.size.width = cellFrame.width - (cell.minX - header.minX) - (header.maxX - cell.maxX)
        }
        if let sort = sortDirection(in: tableView, column: column) {
            drawSortIndicator(withFrame: cellFrame, in: controlView, ascending: sort, priority: 0)
            // La flèche se dessine au bord droit : le titre s'arrête avant.
            titleFrame.size.width = min(titleFrame.maxX, cellFrame.maxX - 16) - titleFrame.minX
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue.uppercased(), attributes: [
            .font: Theme.headerFont, .kern: Theme.headerKerning, .foregroundColor: Theme.headerText, .paragraphStyle: paragraph,
        ])
        let height = title.size().height
        title.draw(in: NSRect(x: titleFrame.minX, y: cellFrame.midY - height / 2, width: titleFrame.width, height: height))
    }

    /// Le sens du tri si cette colonne est celle qui trie le tableau, sinon nil.
    private func sortDirection(in tableView: NSTableView?, column: Int?) -> Bool? {
        guard let tableView, let column, let sort = tableView.sortDescriptors.first,
              tableView.tableColumns[column].sortDescriptorPrototype?.key == sort.key else { return nil }
        return sort.ascending
    }
}

/// La note d'un morceau : cinq étoiles, pleines jusqu'à la note, vides au-delà. Un clic sur une étoile
/// donne la note ; un clic sur la dernière étoile pleine enlève la note.
final class RatingCellView: NSTableCellView {
    var rating = 0 {
        didSet { if rating != oldValue { needsDisplay = true } }
    }
    var onRate: ((Int) -> Void)?
    private static let slot: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = String(localized: "Clic : donner la note. Clic sur la dernière étoile pleine : l'enlever.")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let emphasized = backgroundStyle == .emphasized
        let full = emphasized ? Theme.selectionText ?? Theme.ratingColor : Theme.ratingColor
        let empty = emphasized ? Theme.selectionText ?? Theme.waitingTint : Theme.waitingTint
        for index in 0..<5 {
            let star = NSAttributedString(string: index < rating ? "★" : "☆", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: index < rating ? full : empty,
            ])
            let size = star.size()
            star.draw(at: NSPoint(x: CGFloat(index) * Self.slot + (Self.slot - size.width) / 2, y: (bounds.height - size.height) / 2))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        guard x >= 0, x < Self.slot * 5 else { return }
        let star = Int(x / Self.slot) + 1
        onRate?(star == rating ? 0 : star)
    }
}

/// Le cœur d'un morceau (« J'adore » d'iTunes et de Musique) : plein s'il est aimé, vide sinon ; un clic l'inverse.
final class LovedCellView: NSTableCellView {
    var isLoved = false {
        didSet { if isLoved != oldValue { needsDisplay = true } }
    }
    var onToggle: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = String(localized: "Clic : aimer le morceau, ou ne plus l'aimer.")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let emphasized = backgroundStyle == .emphasized
        let full = emphasized ? Theme.selectionText ?? Theme.ratingColor : Theme.ratingColor
        let empty = emphasized ? Theme.selectionText ?? Theme.waitingTint : Theme.waitingTint
        let heart = NSAttributedString(string: isLoved ? "♥" : "♡", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: isLoved ? full : empty,
        ])
        let size = heart.size()
        heart.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }
}

/// Un texte du tableau qui réagit au clic (la colonne Qualité), avec la main au survol.
final class ClickableLabel: NSTextField {
    var onClick: ((NSView) -> Void)? {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override func resetCursorRects() {
        if onClick != nil, !stringValue.isEmpty {
            let width = min(bounds.width, attributedStringValue.size().width + 4)
            addCursorRect(NSRect(x: 0, y: 0, width: width, height: bounds.height), cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let onClick { onClick(self) } else { super.mouseDown(with: event) }
    }
}
