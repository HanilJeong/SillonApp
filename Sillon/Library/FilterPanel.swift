import SwiftUI
import SillonCore

/// Les filtres posés sur ce qui est affiché (morceaux, albums, artistes…), en plus de la recherche : années, genres, labels, BPM…
struct TrackFilter: Equatable {
    var yearFrom: Int?
    var yearTo: Int?
    var genres: Set<String> = []
    var labels: Set<String> = []
    var countries: Set<String> = []
    var formats: Set<String> = []
    var sampleRates: Set<String> = []
    var artist = ""
    var album = ""
    var remixer = ""
    var featuring = ""
    var mixName = ""
    var bpmFrom: Double?
    var bpmTo: Double?
    /// `MusicalKey.index`.
    var key: Int?
    var compatibleKeys = false
    var minRating = 0
    /// Seulement les morceaux aimés (♥).
    var lovedOnly = false
    var minBitRate: Double?
    var addedInLastDays: Double?

    var isActive: Bool { self != TrackFilter() }

    /// Efface la part de ce champ.
    mutating func clear(_ field: FilterField) {
        let none = TrackFilter()
        switch field {
        case .year: yearFrom = none.yearFrom; yearTo = none.yearTo
        case .genre: genres = []
        case .label: labels = []
        case .country: countries = []
        case .format: formats = []
        case .sampleRate: sampleRates = []
        case .artist: artist = ""
        case .album: album = ""
        case .remixer: remixer = ""
        case .featuring: featuring = ""
        case .mixName: mixName = ""
        case .bpm: bpmFrom = nil; bpmTo = nil
        case .key: key = nil; compatibleKeys = false
        case .rating: minRating = 0
        case .loved: lovedOnly = false
        case .bitRate: minBitRate = nil
        case .addedIn: addedInLastDays = nil
        }
    }

    /// Un groupe de règles par filtre posé : un morceau doit les remplir tous ;
    /// dans un groupe, plusieurs valeurs cochées valent « l'une ou l'autre ».
    var rules: [SmartRules] {
        var rules: [SmartRules] = []
        func add(_ conditions: [SmartCondition]) {
            if !conditions.isEmpty { rules.append(SmartRules(match: .any, conditions: conditions)) }
        }
        func values(_ field: SmartCondition.Field, _ chosen: Set<String>) {
            add(chosen.sorted().map { value in
                field.kind == .number ? SmartCondition(field, .is, number: Double(value) ?? 0) : SmartCondition(field, .is, text: value)
            })
        }
        if yearFrom != nil || yearTo != nil {
            add([SmartCondition(.year, .between, number: Double(yearFrom ?? 0), number2: Double(yearTo ?? 9999))])
        }
        values(.genre, genres)
        values(.label, labels)
        values(.country, countries)
        values(.format, formats)
        values(.sampleRate, sampleRates)
        let artist = artist.trimmingCharacters(in: .whitespaces), album = album.trimmingCharacters(in: .whitespaces)
        if !artist.isEmpty { add([SmartCondition(.artist, .contains, text: artist)]) }
        if !album.isEmpty { add([SmartCondition(.album, .contains, text: album)]) }
        for (field, text) in [(SmartCondition.Field.remixer, remixer), (.featuring, featuring), (.mixName, mixName)] {
            let text = text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { add([SmartCondition(field, .contains, text: text)]) }
        }
        if bpmFrom != nil || bpmTo != nil {
            add([SmartCondition(.bpm, .between, number: bpmFrom ?? 0, number2: bpmTo ?? 999)])
        }
        if let key { add([SmartCondition(.key, compatibleKeys ? .compatibleWith : .is, number: Double(key))]) }
        if minRating > 0 { add([SmartCondition(.rating, .greaterThan, number: Double(minRating) - 0.5)]) }
        if lovedOnly { add([SmartCondition(.loved, .is)]) }
        if let minBitRate { add([SmartCondition(.bitRate, .greaterThan, number: minBitRate - 0.5)]) }
        if let addedInLastDays { add([SmartCondition(.dateAdded, .inLast, number: addedInLastDays)]) }
        return rules
    }

    /// Les mêmes filtres en une seule liste de conditions, pour en faire une playlist intelligente ;
    /// `nil` quand un filtre a plusieurs valeurs cochées (une playlist ne sait pas dire « House ou Techno, et 1999 »).
    var asPlaylistRules: SmartRules? {
        let rules = rules
        guard !rules.isEmpty, rules.allSatisfy({ $0.conditions.count == 1 }) else { return nil }
        return SmartRules(conditions: rules.flatMap(\.conditions))
    }
}

/// Un champ de filtre que le dépliant peut montrer en colonne.
enum FilterField: String, CaseIterable, Identifiable {
    case year, genre, label, country, format, sampleRate, artist, album, remixer, featuring, mixName, bpm, key, rating, loved, bitRate, addedIn

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .year: "Année"
        case .genre: "Genre"
        case .label: "Label"
        case .country: "Pays"
        case .format: "Format"
        case .sampleRate: "Échantillonnage"
        case .artist: "Artiste"
        case .album: "Album"
        case .remixer: "Remixeur"
        case .featuring: "Invité"
        case .mixName: "Version"
        case .bpm: "BPM"
        case .key: "Tonalité"
        case .rating: "Note minimale"
        case .loved: "Aimés ♥"
        case .bitRate: "Débit minimal"
        case .addedIn: "Ajouté depuis"
        }
    }

    /// Le champ de catalogue dont la vue propose les valeurs à cocher.
    var listed: SmartCondition.Field? {
        switch self {
        case .genre: .genre
        case .label: .label
        case .country: .country
        case .format: .format
        case .sampleRate: .sampleRate
        default: nil
        }
    }

    static let standard: [FilterField] = [.year, .genre, .label]
    private static let defaultsKey = "filterFields"

    /// Les champs choisis et leur ordre, gardés d'un lancement à l'autre.
    static var saved: [FilterField] {
        guard let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) else { return standard }
        return raw.compactMap(FilterField.init(rawValue:))
    }

    static func save(_ fields: [FilterField]) {
        UserDefaults.standard.set(fields.map(\.rawValue), forKey: defaultsKey)
    }
}

/// Le bouton entonnoir de la barre du haut : il déplie ou replie les filtres, et reste allumé tant qu'il y en a un.
struct FilterButton: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Button("Filtrer", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
            model.isFilterShown.toggle()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(model.filter.isActive ? Theme.accent : Color(nsColor: Theme.secondaryText))
        .help("Filtrer ce qui est affiché : année, genre, label…")
    }
}

/// Le dépliant des filtres, sous la barre du haut : la vue en cours comme filtre de base, puis une colonne par champ choisi.
struct FilterPanel: View {
    @Bindable var model: LibraryModel
    /// Les valeurs présentes dans la vue, à cocher.
    @State private var choices: [SmartCondition.Field: [String]] = [:]

    private static let keys = (0..<24).compactMap(MusicalKey.init(index:))
        .sorted { ($0.camelotNumber, $0.isMinor ? 0 : 1) < ($1.camelotNumber, $1.isMinor ? 0 : 1) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            scopeTag
                            addMenu
                        }
                        .padding(.trailing, 14)
                        ForEach(model.filterFields) { field in
                            Divider()
                            column(field).padding(.horizontal, 12).id(field)
                        }
                        Divider()
                    }
                }
                // Le filtre qu'on vient d'ajouter s'ajoute au bout : il vient à l'écran au lieu de rester à moitié caché.
                .onChange(of: model.filterFields) { old, new in
                    guard new.count > old.count, let added = new.last else { return }
                    withAnimation { scroller.scrollTo(added, anchor: .trailing) }
                }
            }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 10) {
                    Text(count).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Button {
                        model.isFilterShown = false
                    } label: {
                        Label("Fermer les filtres", systemImage: "xmark")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
                .frame(height: 16)
                Button("Tout effacer") { model.filter = TrackFilter() }
                    .disabled(!model.filter.isActive)
                Button("Garder en playlist intelligente") { model.keepFilterAsPlaylist() }
                    .disabled(model.filter.asPlaylistRules == nil)
                    .help("Enregistre ces filtres comme playlist intelligente, sur toute la bibliothèque : la vue et la recherche ne sont pas gardées. Possible avec une seule valeur cochée par filtre.")
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .padding(.leading, 12)
        }
        .controlSize(.small)
        .padding(12)
        .frame(height: 170)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
        // Les valeurs proposées suivent la vue, la recherche et les infos modifiées (⌘I).
        .task(id: "\(String(describing: model.selection))|\(model.browsedName ?? "")|\(model.openedAlbum?.id.description ?? "")|\(model.search)|\(model.contentVersion)") {
            for field in FilterField.allCases.compactMap(\.listed) { choices[field] = await model.filterChoices(for: field) }
        }
    }

    /// La vue en cours, filtre de base qu'on ne retire pas.
    private var scopeTag: some View {
        Text(scopeTitle)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .frame(maxWidth: 160)
            .fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(Color(nsColor: Theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Color(nsColor: Theme.line), lineWidth: 1))
            .help("La vue en cours : elle fait partie des filtres et ne se retire pas.")
    }

    private var scopeTitle: String {
        if let album = model.openedAlbum { return String(localized: "Album : \(LibraryModel.title(of: album))") }
        if let name = model.browsedName, let grouping = model.grouping {
            let shown = LibraryModel.name(of: name, in: grouping)
            switch grouping {
            case .artist: return String(localized: "Artiste : \(shown)")
            case .genre: return String(localized: "Genre : \(shown)")
            case .label: return String(localized: "Label : \(shown)")
            }
        }
        return model.sectionTitle
    }

    private var count: String {
        if model.isShowingAlbumGrid {
            return model.albums.count == 1 ? String(localized: "1 album") : String(localized: "\(model.albums.count) albums")
        }
        return model.rows.count == 1 ? String(localized: "1 morceau") : String(localized: "\(model.rows.count) morceaux")
    }

    private var addMenu: some View {
        Menu("+ Filtre") {
            ForEach(FilterField.allCases.filter { !model.filterFields.contains($0) }) { field in
                Button(field.title) { model.filterFields.append(field) }
            }
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .disabled(model.filterFields.count == FilterField.allCases.count)
    }

    /// Une colonne : le titre (avec le nombre de valeurs cochées et la croix qui retire la colonne), puis le réglage.
    /// Toutes les colonnes ont les mêmes lignes aux mêmes hauteurs, qu'il y ait ou non quelque chose de coché.
    private func column(_ field: FilterField) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(field.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                if let chosen = chosen(field), !chosen.wrappedValue.isEmpty {
                    Button {
                        chosen.wrappedValue = []
                    } label: {
                        Text("\(chosen.wrappedValue.count) ×").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Décocher")
                }
                Spacer(minLength: 8)
                Button("Retirer ce filtre", systemImage: "xmark") {
                    model.filter.clear(field)
                    model.filterFields.removeAll { $0 == field }
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.caption).foregroundStyle(.tertiary)
            }
            .frame(height: 16)
            editor(field)
            Spacer(minLength: 0)
        }
        .frame(width: field.listed == nil ? 150 : 180)
    }

    /// Les valeurs cochées d'un champ à liste.
    private func chosen(_ field: FilterField) -> Binding<Set<String>>? {
        switch field {
        case .genre: $model.filter.genres
        case .label: $model.filter.labels
        case .country: $model.filter.countries
        case .format: $model.filter.formats
        case .sampleRate: $model.filter.sampleRates
        default: nil
        }
    }

    @ViewBuilder private func editor(_ field: FilterField) -> some View {
        switch field {
        case .year:
            range($model.filter.yearFrom, $model.filter.yearTo, format: IntegerFormatStyle<Int>.number.grouping(.never))
        case .bpm:
            range($model.filter.bpmFrom, $model.filter.bpmTo, format: FloatingPointFormatStyle<Double>.number)
        case .genre:
            ChoiceList(values: choices[.genre] ?? [], chosen: $model.filter.genres)
        case .label:
            ChoiceList(values: choices[.label] ?? [], chosen: $model.filter.labels)
        case .country:
            ChoiceList(values: choices[.country] ?? [], chosen: $model.filter.countries)
        case .format:
            ChoiceList(values: choices[.format] ?? [], chosen: $model.filter.formats)
        case .sampleRate:
            ChoiceList(values: choices[.sampleRate] ?? [], chosen: $model.filter.sampleRates) { Self.sampleRate($0) }
        case .artist:
            TextField("contient…", text: $model.filter.artist)
        case .album:
            TextField("contient…", text: $model.filter.album)
        case .remixer:
            TextField("contient…", text: $model.filter.remixer)
        case .featuring:
            TextField("contient…", text: $model.filter.featuring)
        case .mixName:
            TextField("contient…", text: $model.filter.mixName)
        case .key:
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $model.filter.key) {
                    Text("Toutes").tag(Int?.none)
                    ForEach(Self.keys, id: \.index) { key in
                        Text("\(key.camelot) · \(key.classic)").tag(Int?.some(key.index))
                    }
                }
                .labelsHidden().fixedSize()
                Toggle("et compatibles", isOn: $model.filter.compatibleKeys).disabled(model.filter.key == nil).themedCheckboxes()
            }
        case .rating:
            Picker("", selection: $model.filter.minRating) {
                Text("Toutes").tag(0)
                ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0) + ($0 < 5 ? " +" : "")).tag($0) }
            }
            .labelsHidden().fixedSize()
        case .loved:
            Toggle("seulement les aimés ♥", isOn: $model.filter.lovedOnly).themedCheckboxes()
        case .bitRate:
            HStack {
                TextField("", value: $model.filter.minBitRate, format: .number).frame(width: 60)
                Text("kbps").foregroundStyle(.secondary)
            }
        case .addedIn:
            HStack {
                TextField("", value: $model.filter.addedInLastDays, format: .number).frame(width: 60)
                Text("jours").foregroundStyle(.secondary)
            }
        }
    }

    private func range<Format: ParseableFormatStyle>(_ from: Binding<Format.FormatInput?>, _ to: Binding<Format.FormatInput?>,
                                                     format: Format) -> some View where Format.FormatOutput == String {
        HStack {
            Text("de").fixedSize()
            TextField("", value: from, format: format).frame(width: 48)
            Text("à").fixedSize()
            TextField("", value: to, format: format).frame(width: 48)
        }
    }

    /// « 44100 » → « 44,1 kHz ».
    private static func sampleRate(_ value: String) -> String {
        guard let hertz = Double(value) else { return value }
        return (hertz / 1000).formatted(.number.precision(.fractionLength(0...1))) + " kHz"
    }
}

/// Des valeurs à cocher, dans une petite liste qui défile, sous un champ pour s'y retrouver.
/// Le titre de la colonne, le nombre de valeurs cochées et le bouton pour les décocher sont affichés par `FilterPanel`.
private struct ChoiceList: View {
    let values: [String]
    @Binding var chosen: Set<String>
    var name: (String) -> String = { $0 }
    @State private var typed = ""

    private var shown: [String] {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        // Une valeur cochée reste visible, même si la vue ne la contient plus.
        let all = values + chosen.subtracting(values).sorted()
        return typed.isEmpty ? all : all.filter { name($0).localizedStandardContains(typed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Toujours là, dans chaque liste : rien ne bouge quand une liste grandit.
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Chercher", text: $typed).textFieldStyle(.plain)
            }
            .font(.caption)
            .padding(.horizontal, 6)
            .frame(height: 22)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown, id: \.self) { value in
                        Toggle(name(value), isOn: Binding(
                            get: { chosen.contains(value) },
                            set: { if $0 { chosen.insert(value) } else { chosen.remove(value) } }))
                            .lineLimit(1).themedCheckboxes()
                    }
                    if shown.isEmpty {
                        Text("Aucune valeur dans cette liste").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
        .controlSize(.small)
        .frame(height: 124)
        .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(Color(nsColor: Theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Color(nsColor: Theme.line), lineWidth: 1))
    }
}
