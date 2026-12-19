import SwiftUI
import UniformTypeIdentifiers
import SillonCore

/// La fenêtre d'infos : modifier un morceau, ou plusieurs d'un coup.
///
/// Avec plusieurs morceaux, un champ dont les valeurs diffèrent reste vide ; seuls les
/// champs qu'on touche sont appliqués, à tous les morceaux.
struct InfoSheet: View {
    let model: LibraryModel
    let rows: [Int64]

    @State private var tracks: [Track] = []
    @State private var texts: [Field: String] = [:]
    @State private var edited: Set<Field> = []
    /// `nil` : les morceaux n'ont pas tous la même valeur, et on n'y touche pas.
    @State private var rating: Int?
    @State private var isCompilation: Bool?
    @State private var isLoved: Bool?
    /// Les propriétés du fichier, en clair (un seul morceau) : nom et valeur.
    @State private var fileLines: [(String, String)] = []
    /// Ce qui est arrivé au morceau (un seul morceau), du plus récent au plus ancien.
    @State private var history: [TrackEvent] = []
    /// L'historique reste replié tant qu'on ne le demande pas : la fenêtre tient sur un petit écran.
    @State private var showsHistory = false
    /// La pochette actuelle (un seul morceau).
    @State private var cover: NSImage?
    /// La pochette choisie, écrite en cliquant OK, et les morceaux qui la reçoivent (parfois tout l'album).
    @State private var newCover: NewCover?
    @State private var coverSearch: CoverSearchRequest?
    @State private var isCoverTargeted = false
    @State private var isUnreadableImage = false
    /// Les champs à soi : un morceau seul montre les siens ; plusieurs, l'ensemble de leurs noms.
    @State private var customEntries: [CustomEntry] = []
    /// Les noms de champs à soi déjà connus dans la bibliothèque, proposés à l'ajout.
    @State private var knownCustomNames: [String] = []
    /// Les noms retirés : ils partent de tous les morceaux en cliquant OK.
    @State private var removedCustomNames: Set<String> = []
    @State private var showsLyrics = false
    @State private var showsCustom = false
    @Environment(\.dismiss) private var dismiss

    /// Une ligne de « Champs à soi ». Un nom déjà présent sur un morceau ne se change pas ; un nom ajouté se tape ou se choisit.
    /// La hauteur de tout le contenu de la fiche, mesurée ; la partie qui défile prend au plus `availableHeight`.
    @State private var contentHeight: CGFloat = 400

    /// La place que laisse la fenêtre principale (une feuille ne la dépasse pas), boutons du bas compris.
    private static var availableHeight: CGFloat {
        let window = NSApp.mainWindow ?? NSApp.windows.first { $0.identifier?.rawValue == "main" }
        let height = window?.contentLayoutRect.height ?? NSScreen.main?.visibleFrame.height ?? 800
        return max(300, height - 110)
    }

    private struct CustomEntry: Identifiable {
        let id = UUID()
        var name: String
        var value: String
        /// Les morceaux n'ont pas tous la même valeur : on n'y touche pas tant que le champ reste intact.
        var isMixed = false
        var isNew = false
        var isTouched = false
        /// Le nom du champ à l'ouverture de la fiche (nil pour un champ ajouté) : le changer renomme le champ.
        var originalName: String? = nil
    }

    private struct NewCover {
        var data: Data
        var image: NSImage
        var rows: [Int64]
    }

    enum Field: CaseIterable {
        case title, artist, albumArtist, album, genre, year, trackNumber, trackCount, discNumber, discCount
        case composer, grouping, comments
        /// Les infos du disque : le label, son numéro de catalogue, le pays.
        case recordLabel, catalogNumber, country
        /// Les versions : remixeur, artistes invités (« feat. »), nom du mix. Les paroles ont leur propre zone.
        case remixer, featuring, mixName, lyrics
        /// Le début et la fin de lecture (un seul morceau) : propres à Sillon, jamais écrits dans le fichier.
        case startTime, stopTime

        var label: String {
            switch self {
            case .title: String(localized: "Titre")
            case .artist: String(localized: "Artiste")
            case .albumArtist: String(localized: "Artiste de l'album")
            case .album: String(localized: "Album")
            case .genre: String(localized: "Genre")
            case .year: String(localized: "Année")
            case .trackNumber: String(localized: "N° de piste")
            case .trackCount, .discCount: String(localized: "sur")
            case .discNumber: String(localized: "N° de disque")
            case .composer: String(localized: "Compositeur")
            case .grouping: String(localized: "Regroupement")
            case .comments: String(localized: "Commentaire")
            case .recordLabel: String(localized: "Label")
            case .catalogNumber: String(localized: "N° de catalogue")
            case .country: String(localized: "Pays")
            case .remixer: String(localized: "Remixeur")
            case .featuring: String(localized: "Invités")
            case .mixName: String(localized: "Version")
            case .lyrics: String(localized: "Paroles")
            case .startTime: String(localized: "Début")
            case .stopTime: String(localized: "Fin")
            }
        }

        func text(of track: Track) -> String {
            switch self {
            case .title: track.title
            case .artist: track.artist ?? ""
            case .albumArtist: track.albumArtist ?? ""
            case .album: track.album ?? ""
            case .genre: track.genre ?? ""
            case .year: track.year.map(String.init) ?? ""
            case .trackNumber: track.trackNumber.map(String.init) ?? ""
            case .trackCount: track.trackCount.map(String.init) ?? ""
            case .discNumber: track.discNumber.map(String.init) ?? ""
            case .discCount: track.discCount.map(String.init) ?? ""
            case .composer: track.composer ?? ""
            case .grouping: track.grouping ?? ""
            case .comments: track.comments ?? ""
            case .recordLabel: track.label ?? ""
            case .catalogNumber: track.catalogNumber ?? ""
            case .country: track.country ?? ""
            case .remixer: track.remixer ?? ""
            case .featuring: track.featuring ?? ""
            case .mixName: track.mixName ?? ""
            case .lyrics: track.lyrics ?? ""
            case .startTime: track.startTime.map(TrackTimeText.text) ?? ""
            case .stopTime: track.stopTime.map(TrackTimeText.text) ?? ""
            }
        }

        /// Un champ vidé efface l'info, sauf le titre : un morceau en a toujours un.
        func set(_ text: String, on track: inout Track) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = text.isEmpty ? nil : text
            let number = Int(text).flatMap { $0 > 0 ? $0 : nil }
            switch self {
            case .title: if let value { track.title = value }
            case .artist: track.artist = value
            case .albumArtist: track.albumArtist = value
            case .album: track.album = value
            case .genre: track.genre = value
            // Vide : l'info est effacée. Ce qui n'est pas un nombre (« 20ab26 ») ou une année à plus de quatre chiffres
            // est une faute de frappe : elle ne change rien.
            case .year: if value == nil || number.map({ $0 <= 9999 }) == true { track.year = number }
            case .trackNumber: if value == nil || number != nil { track.trackNumber = number }
            case .trackCount: if value == nil || number != nil { track.trackCount = number }
            case .discNumber: if value == nil || number != nil { track.discNumber = number }
            case .discCount: if value == nil || number != nil { track.discCount = number }
            case .composer: track.composer = value
            case .grouping: track.grouping = value
            case .comments: track.comments = value
            case .recordLabel: track.label = value
            case .catalogNumber: track.catalogNumber = value
            case .country: track.country = value
            case .remixer: track.remixer = value
            case .featuring: track.featuring = value
            case .mixName: track.mixName = value
            case .lyrics: track.lyrics = value
            // Vide : le début ou la fin du fichier. Un temps illisible ne change rien.
            case .startTime: if value == nil { track.startTime = nil } else if let time = TrackTimeText.time(text) { track.startTime = time }
            case .stopTime: if value == nil { track.stopTime = nil } else if let time = TrackTimeText.time(text) { track.stopTime = time }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
        // Paroles et champs à soi dépliés, la fiche peut dépasser la fenêtre : elle défile, les boutons restent en bas.
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                coverBox
                VStack(alignment: .leading, spacing: 8) {
                    Text(tracks.count > 1 ? String(localized: "\(tracks.count) morceaux") : tracks.first?.title ?? "")
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Button("Choisir une image…") { chooseImage() }
                        Button("Chercher en ligne…") { coverSearch = model.coverSearchRequest(for: rows) }
                        Button("Coller") { pasteImage() }
                    }
                    Text(coverNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                // Le titre ne se change pas pour plusieurs morceaux à la fois.
                if tracks.count == 1 { line(.title) }
                line(.artist)
                line(.albumArtist)
                line(.remixer)
                line(.featuring)
                line(.mixName)
                line(.album)
                line(.genre)
                GridRow {
                    label(.year)
                    // Les libellés ne se coupent jamais : champs comptés au plus juste, et dans la police large du Mode texte ils rapetissent un peu.
                    HStack(spacing: 6) {
                        field(.year).frame(width: 50)
                        Text(Field.trackNumber.label).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, 6)
                        field(.trackNumber).frame(width: 38)
                        Text(Field.trackCount.label).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        field(.trackCount).frame(width: 38)
                        Text(Field.discNumber.label).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).padding(.leading, 6)
                        field(.discNumber).frame(width: 38)
                        Text(Field.discCount.label).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        field(.discCount).frame(width: 38)
                    }
                }
                line(.composer)
                line(.grouping)
                line(.recordLabel)
                line(.catalogNumber)
                line(.country)
                line(.comments)
                if tracks.count == 1 { playRangeLine }
                GridRow {
                    Text("Note").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    HStack(spacing: 12) {
                        Picker("Note", selection: $rating) {
                            if tracks.count > 1 { Text("Plusieurs valeurs").tag(Int?.none) }
                            Text("Aucune").tag(Int?.some(0))
                            ForEach(1...5, id: \.self) { stars in
                                Text(String(repeating: "★", count: stars)).tag(Int?.some(stars))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Picker("Aimé", selection: $isLoved) {
                            if tracks.count > 1 { Text("Plusieurs valeurs").tag(Bool?.none) }
                            Text("♥ Aimé").tag(Bool?.some(true))
                            Text("♡ Pas aimé").tag(Bool?.some(false))
                        }
                        .labelsHidden()
                        .fixedSize()
                        Picker("Compilation", selection: $isCompilation) {
                            if tracks.count > 1 { Text("Plusieurs valeurs").tag(Bool?.none) }
                            Text("Fait partie d'une compilation").tag(Bool?.some(true))
                            Text("Pas une compilation").tag(Bool?.some(false))
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            lyricsPart
            customPart

            if !fileLines.isEmpty {
                Divider()
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(fileLines, id: \.0) { name, value in
                        GridRow {
                            Text(name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            Text(value).textSelection(.enabled)
                        }
                    }
                }
                .font(.callout)
            }

            if !history.isEmpty { historyPart }
        }
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 10)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .frame(height: min(contentHeight, Self.availableHeight))

            HStack {
                Text("Les informations sont aussi écrites dans le fichier audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") { apply() }
                    .keyboardShortcut(.defaultAction).prominentButton()
                    // Deux champs à soi du même nom : l'un effacerait l'autre.
                    .disabled(!duplicateCustomNames.isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 4)
        }
        // Les caractères du Mode texte sont plus larges : la fenêtre aussi.
        .frame(width: Theme.isTextMode ? 700 : 620)
        .onAppear(perform: load)
        .sheet(item: $coverSearch) { request in
            CoverSearchSheet(request: request, model: model) { data, rows in
                if let image = NSImage(data: data) { newCover = NewCover(data: data, image: image, rows: rows) }
            }
            .themedSheet()
        }
        .alert("Image illisible", isPresented: $isUnreadableImage) {} message: {
            Text("Ce fichier n'est pas une image que Sillon sait lire.")
        }
    }

    // MARK: Paroles

    private var lyricsPart: some View {
        let isMixed = Set(tracks.map(Field.lyrics.text)).count > 1 && !edited.contains(.lyrics)
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            DisclosureGroup(isExpanded: $showsLyrics) {
                TextEditor(text: Binding(
                    get: { texts[.lyrics] ?? "" },
                    set: { newValue in
                        guard newValue != texts[.lyrics] ?? "" else { return }
                        texts[.lyrics] = newValue
                        edited.insert(.lyrics)
                    }))
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 110)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
                    .overlay(alignment: .topLeading) {
                        if isMixed {
                            Text("Plusieurs valeurs").foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 4)
                                .allowsHitTesting(false)
                        }
                    }
            } label: {
                Text("Paroles").font(.callout.weight(.semibold))
            }
        }
    }

    // MARK: Champs à soi

    private var customPart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            DisclosureGroup(isExpanded: $showsCustom) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($customEntries) { $entry in
                        HStack(spacing: 8) {
                            if entry.isNew {
                                TextField("Nom du champ", text: $entry.name)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 150)
                                    .onChange(of: entry.name) { entry.isTouched = true }
                                let suggestions = knownCustomNames.filter { name in !customEntries.contains { $0.name == name } }
                                if !suggestions.isEmpty {
                                    Menu {
                                        ForEach(suggestions, id: \.self) { name in
                                            Button(name) { entry.name = name }
                                        }
                                    } label: { Image(systemName: "chevron.down") }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .help(String(localized: "Choisir un champ déjà utilisé"))
                                }
                            } else {
                                // Le nom se corrige ici : le champ est renommé sur tous les morceaux de la fiche.
                                TextField("Nom du champ", text: $entry.name)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 150)
                            }
                            TextField(entry.isMixed ? String(localized: "Plusieurs valeurs") : "", text: $entry.value)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: entry.value) { entry.isTouched = true }
                            if duplicateCustomNames.contains(Self.customKey(entry.name)) {
                                Text("Déjà utilisé").font(.caption).foregroundStyle(.red).fixedSize()
                            }
                            Button {
                                remove(entry)
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help(String(localized: "Retirer ce champ"))
                        }
                    }
                    Button("Ajouter un champ") {
                        customEntries.append(CustomEntry(name: "", value: "", isNew: true, isTouched: true))
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("Champs à soi").font(.callout.weight(.semibold))
            }
        }
    }

    /// Les noms (sans casse ni espaces autour) que portent plusieurs champs à soi de la fiche.
    private var duplicateCustomNames: Set<String> {
        var seen: Set<String> = [], twice: Set<String> = []
        for entry in customEntries {
            let key = Self.customKey(entry.name)
            guard !key.isEmpty else { continue }
            if !seen.insert(key).inserted { twice.insert(key) }
        }
        return twice
    }

    private static func customKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func remove(_ entry: CustomEntry) {
        // Le nom d'origine : celui d'un champ renommé ici n'est pas encore celui des morceaux.
        if !entry.isNew, let original = entry.originalName { removedCustomNames.insert(original) }
        customEntries.removeAll { $0.id == entry.id }
    }

    // MARK: Historique

    private var historyPart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            DisclosureGroup(isExpanded: $showsHistory) { historyList } label: {
                Text("Historique").font(.callout.weight(.semibold))
            }
        }
    }

    private var historyList: some View {
            ScrollView {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(history) { event in
                        GridRow {
                            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(event.summary).lineLimit(2).truncationMode(.middle)
                                if !event.origin.isEmpty {
                                    Text(event.origin).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.callout)
            }
            .frame(maxHeight: 110)
    }

    // MARK: Pochette

    private var coverBox: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(.quaternary)
            .overlay {
                if let image = newCover?.image ?? cover {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: tracks.count > 1 ? "square.stack" : "music.note")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isCoverTargeted ? Theme.accent : .clear, lineWidth: 2)
            }
            .frame(width: 96, height: 96)
            .onDrop(of: [.image, .fileURL], isTargeted: $isCoverTargeted) { providers in
                receive(providers)
            }
            .help(String(localized: "Glisser une image ici pour changer la pochette"))
    }

    private var coverNote: String {
        if let newCover {
            return newCover.rows.count == 1
                ? String(localized: "Nouvelle pochette : écrite dans le fichier en cliquant OK.")
                : String(localized: "Nouvelle pochette : écrite dans \(newCover.rows.count) morceaux en cliquant OK.")
        }
        return String(localized: "Glisser une image sur la pochette, ou en choisir une.")
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        accept(try? Data(contentsOf: url))
    }

    private func pasteImage() {
        let board = NSPasteboard.general
        if let image = board.readObjects(forClasses: [NSImage.self])?.first as? NSImage {
            accept(image.tiffRepresentation)
        } else if let url = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first, url.isFileURL {
            accept(try? Data(contentsOf: url))
        } else {
            NSSound.beep()
        }
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                Task { @MainActor in accept(data) }
            }
        } else {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                let data = url.flatMap { $0.isFileURL ? try? Data(contentsOf: $0) : nil }
                Task { @MainActor in accept(data) }
            }
        }
        return true
    }

    /// Garde l'image pour l'écrire en cliquant OK, si c'est bien une image lisible.
    private func accept(_ data: Data?) {
        guard let data, CoverWriter.pixelSize(of: data) != nil, let image = NSImage(data: data) else {
            isUnreadableImage = true
            return
        }
        newCover = NewCover(data: data, image: image, rows: rows)
    }

    /// Le début et la fin tapés (ou déjà là) ne donnent pas de passage jouable pour l'un des morceaux : le lecteur les ignorera.
    private var ignoresPlayRange: Bool {
        tracks.contains { track in
            var track = track
            for field in [Field.startTime, .stopTime] where edited.contains(field) { field.set(texts[field] ?? "", on: &track) }
            guard let duration = track.duration else { return false }
            // Une fin après celle du fichier ne gêne pas : on joue jusqu'au bout.
            let end = track.stopTime.flatMap { $0 < duration ? $0 : nil }
            guard track.startTime != nil || end != nil else { return false }
            return PlayRange.validated(start: track.startTime, end: end, duration: duration) == nil
        }
    }

    /// Le début et la fin de lecture, comme dans iTunes : le lecteur ne joue que ce passage.
    private var playRangeLine: some View {
        GridRow {
            label(.startTime)
            HStack(spacing: 8) {
                field(.startTime).frame(width: 90)
                Text(Field.stopTime.label).foregroundStyle(.secondary).padding(.leading, 8)
                field(.stopTime).frame(width: 90)
                Group {
                    if ignoresPlayRange {
                        Text("Ignorés à la lecture : le passage ferait moins d'une demi-seconde, ou commencerait après la fin.")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Pour la lecture dans Sillon seulement, pas écrit dans le fichier.")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            }
            .help(String(localized: "Minutes et secondes, par exemple 1:23 ou 1:23,5. Vide : le début ou la fin du fichier."))
        }
    }

    private func line(_ field: Field) -> some View {
        GridRow {
            label(field)
            self.field(field)
        }
    }

    private func label(_ field: Field) -> some View {
        Text(field.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private func field(_ field: Field) -> some View {
        let isMixed = Set(tracks.map(field.text)).count > 1 && !edited.contains(field)
        // Les champs étroits (année, numéros, début, fin) n'ont pas la place d'écrire « Plusieurs valeurs » : un tiret, et le texte au survol.
        let isNarrow = [.year, .trackNumber, .trackCount, .discNumber, .discCount, .startTime, .stopTime].contains(field)
        let prompt = isMixed ? (isNarrow ? "—" : String(localized: "Plusieurs valeurs")) : ""
        return TextField(prompt, text: Binding(
            get: { texts[field] ?? "" },
            set: { newValue in
                guard newValue != texts[field] ?? "" else { return }
                texts[field] = newValue
                edited.insert(field)
            }), axis: field == .comments ? .vertical : .horizontal)
            // Un commentaire peut tenir sur plusieurs lignes (⌥Entrée) : le champ grandit avec lui, jusqu'à quatre.
            .lineLimit(1...4)
            .fixedSize(horizontal: false, vertical: true)
            .textFieldStyle(.roundedBorder)
            .help(isMixed ? String(localized: "Plusieurs valeurs") : "")
    }

    private func load() {
        let stored = (try? model.catalog.tracks(rows: rows)) ?? [:]
        tracks = rows.compactMap { stored[$0]?.track }
        for field in Field.allCases {
            let values = Set(tracks.map(field.text))
            texts[field] = values.count == 1 ? values.first : ""
        }
        loadCustomFields()
        showsLyrics = tracks.contains { !($0.lyrics ?? "").isEmpty }
        showsCustom = !customEntries.isEmpty
        let ratings = Set(tracks.map(\.rating)), compilations = Set(tracks.map(\.isCompilation))
        rating = ratings.count == 1 ? ratings.first : nil
        isCompilation = compilations.count == 1 ? compilations.first : nil
        let loves = Set(tracks.map(\.isLoved))
        isLoved = loves.count == 1 ? loves.first : nil
        if rows.count == 1, let one = stored[rows[0]] {
            fileLines = Self.fileLines(of: one, model: model)
            history = (try? model.catalog.history(row: rows[0])) ?? []
            let url = model.url(for: one.file)
            Task { cover = await model.artwork.image(for: one.track.id, file: url) }
        }
    }

    private func loadCustomFields() {
        knownCustomNames = (try? model.catalog.customFieldNames()) ?? []
        let names = Set(tracks.flatMap { $0.customFields.keys }).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        customEntries = names.map { name in
            let values = Set(tracks.map { $0.customFields[name] })
            return CustomEntry(name: name, value: values.count == 1 ? values.first!! : "", isMixed: values.count > 1,
                               originalName: name)
        }
    }

    /// Format, débit, fréquence, bits, canaux, taille et emplacement du fichier.
    private static func fileLines(of stored: StoredTrack, model: LibraryModel) -> [(String, String)] {
        guard let file = stored.file else { return [(String(localized: "Fichier"), String(localized: "Aucun fichier retrouvé"))] }
        var lines: [(String, String)] = []
        if let properties = stored.properties {
            var format = [properties.format, properties.isLossless ? String(localized: "sans perte") : String(localized: "compressé")]
            if properties.isLossless { format.append(String(localized: "\(properties.bitDepth) bits")) }
            lines.append((String(localized: "Format"), format.joined(separator: " · ")))
            lines.append((String(localized: "Débit binaire"), FileText.bitRate(properties.bitRate)))
            lines.append((String(localized: "Fréquence d'échantillonnage"), FileText.sampleRate(properties.sampleRate)))
            lines.append((String(localized: "Canaux"), FileText.channels(properties.channels)))
        } else {
            // Avant l'analyse, on ne sait pas encore si un .m4a contient de l'AAC ou de l'ALAC : l'extension seule.
            lines.append((String(localized: "Format"), (file.path as NSString).pathExtension.uppercased()
                          + " · " + String(localized: "détails après l'analyse du son")))
        }
        let url = model.url(for: file)
        if let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            lines.append((String(localized: "Taille"), FileText.size(size)))
        }
        lines.append((String(localized: "Emplacement"), url?.path ?? String(localized: "\(file.path) (disque débranché)")))
        return lines
    }

    private func apply() {
        let changes = edited.map { ($0, texts[$0] ?? "") }
        let rating = rating, isCompilation = isCompilation, isLoved = isLoved
        let removed = removedCustomNames
        // Un nom vide ne fait rien ; une valeur vidée retire le champ.
        let custom = customEntries.filter { $0.isTouched }.compactMap { entry -> (String, String)? in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, entry.value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Un champ renommé emporte la valeur de chaque morceau (ou la nouvelle, si elle a été tapée).
        let renamed = customEntries.compactMap { entry -> (from: String, to: String, value: String?)? in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let original = entry.originalName, !name.isEmpty, name != original else { return nil }
            return (original, name, entry.isTouched ? entry.value.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        }
        let renamedNames = Set(renamed.map(\.to))
        model.edit(rows) { track in
            for (field, text) in changes { field.set(text, on: &track) }
            for name in removed { track.customFields[name] = nil }
            var moved: [String: String] = [:]
            for rename in renamed {
                let old = track.customFields.removeValue(forKey: rename.from)
                if let value = rename.value ?? old, !value.isEmpty { moved[rename.to] = value }
            }
            for (name, value) in moved { track.customFields[name] = value }
            for (name, value) in custom where !renamedNames.contains(name) { track.customFields[name] = value.isEmpty ? nil : value }
            if let rating { track.rating = rating }
            if let isCompilation { track.isCompilation = isCompilation }
            if let isLoved { track.isLoved = isLoved }
        }
        if let newCover { model.applyCover(newCover.data, to: newCover.rows) }
        dismiss()
    }
}
