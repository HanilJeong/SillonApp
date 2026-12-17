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
    /// Les propriétés du fichier, en clair (un seul morceau) : nom et valeur.
    @State private var fileLines: [(String, String)] = []
    /// La pochette actuelle (un seul morceau).
    @State private var cover: NSImage?
    /// La pochette choisie, écrite en cliquant OK, et les morceaux qui la reçoivent (parfois tout l'album).
    @State private var newCover: NewCover?
    @State private var coverSearch: CoverSearchRequest?
    @State private var isCoverTargeted = false
    @State private var isUnreadableImage = false
    @Environment(\.dismiss) private var dismiss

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
            case .year: track.year = number
            case .trackNumber: track.trackNumber = number
            case .trackCount: track.trackCount = number
            case .discNumber: track.discNumber = number
            case .discCount: track.discCount = number
            case .composer: track.composer = value
            case .grouping: track.grouping = value
            case .comments: track.comments = value
            case .recordLabel: track.label = value
            case .catalogNumber: track.catalogNumber = value
            case .country: track.country = value
            }
        }
    }

    var body: some View {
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
                line(.album)
                line(.genre)
                GridRow {
                    label(.year)
                    HStack(spacing: 8) {
                        field(.year).frame(width: 70)
                        Text(Field.trackNumber.label).foregroundStyle(.secondary).padding(.leading, 8)
                        field(.trackNumber).frame(width: 46)
                        Text(Field.trackCount.label).foregroundStyle(.secondary)
                        field(.trackCount).frame(width: 46)
                        Text(Field.discNumber.label).foregroundStyle(.secondary).padding(.leading, 8)
                        field(.discNumber).frame(width: 46)
                        Text(Field.discCount.label).foregroundStyle(.secondary)
                        field(.discCount).frame(width: 46)
                    }
                }
                line(.composer)
                line(.grouping)
                line(.recordLabel)
                line(.catalogNumber)
                line(.country)
                line(.comments)
                GridRow {
                    Text("Note").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    HStack(spacing: 20) {
                        Picker("Note", selection: $rating) {
                            if tracks.count > 1 { Text("Plusieurs valeurs").tag(Int?.none) }
                            Text("Aucune").tag(Int?.some(0))
                            ForEach(1...5, id: \.self) { stars in
                                Text(String(repeating: "★", count: stars)).tag(Int?.some(stars))
                            }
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

            HStack {
                Text("Les informations sont aussi écrites dans le fichier audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") { apply() }
                    .keyboardShortcut(.defaultAction).prominentButton()
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 620)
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
        return TextField(isMixed ? String(localized: "Plusieurs valeurs") : "", text: Binding(
            get: { texts[field] ?? "" },
            set: { newValue in
                guard newValue != texts[field] ?? "" else { return }
                texts[field] = newValue
                edited.insert(field)
            }))
            .textFieldStyle(.roundedBorder)
    }

    private func load() {
        let stored = (try? model.catalog.tracks(rows: rows)) ?? [:]
        tracks = rows.compactMap { stored[$0]?.track }
        for field in Field.allCases {
            let values = Set(tracks.map(field.text))
            texts[field] = values.count == 1 ? values.first : ""
        }
        let ratings = Set(tracks.map(\.rating)), compilations = Set(tracks.map(\.isCompilation))
        rating = ratings.count == 1 ? ratings.first : nil
        isCompilation = compilations.count == 1 ? compilations.first : nil
        if rows.count == 1, let one = stored[rows[0]] {
            fileLines = Self.fileLines(of: one, model: model)
            let url = model.url(for: one.file)
            Task { cover = await model.artwork.image(for: one.track.id, file: url) }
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
        let rating = rating, isCompilation = isCompilation
        model.edit(rows) { track in
            for (field, text) in changes { field.set(text, on: &track) }
            if let rating { track.rating = rating }
            if let isCompilation { track.isCompilation = isCompilation }
        }
        if let newCover { model.applyCover(newCover.data, to: newCover.rows) }
        dismiss()
    }
}
