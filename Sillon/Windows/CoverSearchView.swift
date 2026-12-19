import SwiftUI
import UniformTypeIdentifiers
import WebKit
import SillonCore

/// Des morceaux dont on cherche la pochette : la fenêtre « Pochette » est ouverte.
struct CoverSearchRequest: Identifiable {
    let id = UUID()
    let rows: [Int64]
    /// Tous les morceaux de leur album, quand on n'en a choisi qu'une partie.
    let albumRows: [Int64]?
    let artist: String
    let album: String
}

extension LibraryModel {
    /// Ouvre la recherche de pochette pour ces morceaux, avec l'artiste et l'album du premier.
    func searchCover(for rows: [Int64]) {
        if let request = coverSearchRequest(for: rows) { coverSearch = request }
    }

    /// La recherche de pochette de ces morceaux, préremplie avec l'artiste et l'album du premier.
    func coverSearchRequest(for rows: [Int64]) -> CoverSearchRequest? {
        guard let first = rows.first, let stored = try? catalog.tracks(rows: [first])[first] else { return nil }
        let track = stored.track
        var albumRows: [Int64]?
        if let album = track.album, !album.isEmpty {
            let artist = track.isCompilation ? "" : ([track.albumArtist, track.artist].compactMap { $0 }.first { !$0.isEmpty } ?? "")
            let found = (try? catalog.trackRows(matching: TrackQuery(scope: .album(title: album, artist: artist)))) ?? []
            if found.count > rows.count, Set(rows).isSubset(of: found) { albumRows = found }
        }
        return CoverSearchRequest(rows: rows, albumRows: albumRows,
                                  artist: track.albumArtist ?? track.artist ?? "", album: track.album ?? track.title)
    }

    /// Écrit la pochette dans les fichiers de ces morceaux (l'original de chacun est d'abord gardé dans l'archive).
    func applyCover(_ image: Data, to rows: [Int64]) {
        guard let jpeg = CoverWriter.prepare(image) else {
            notice = Notice(title: String(localized: "Image illisible"), message: String(localized: "Ce fichier n'est pas une image que Sillon sait lire."))
            return
        }
        let tracks = ((try? catalog.tracks(rows: rows)) ?? [:]).values.map(\.self)
        let locations = availableLocations
        // Les infos modifiées juste avant s'écrivent d'abord : jamais deux écritures à la fois dans un fichier.
        let pendingTags = tagTask
        run(String(localized: "Pochette…"), { [catalog] _ in
            await pendingTags?.value
            let report = CoverWriter.apply(jpeg, to: tracks, locations: locations, catalog: catalog)
            try? catalog.recordCover(tracks: report.writtenTracks)
            var problems: [String] = []
            if !report.unreachable.isEmpty {
                problems.append(String(localized: "\(report.unreachable.count) morceaux sont sur un disque débranché : rebrancher le disque, puis recommencer."))
            }
            if !report.failed.isEmpty {
                problems.append(String(localized: "Fichiers non modifiés : \(report.failed.prefix(5).joined(separator: ", "))."))
            }
            return problems.isEmpty ? nil
                : Notice(title: String(localized: "Pochette appliquée à \(report.written) morceaux"), message: problems.joined(separator: "\n"))
        }, failureTitle: { String(localized: "Pochette non appliquée") }, completion: { [self] in
            artwork.forget(tracks.map(\.track.id))
            artworkVersion += 1
            player.refreshCover()
            coversChanged(rows: rows)
        })
    }
}

/// Le jeton personnel Discogs, rangé dans le trousseau du Mac.
enum DiscogsToken {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.sillon.discogs",
                                                 kSecAttrAccount: "jeton"]

    static var value: String? {
        var result: AnyObject?
        var search = query
        search[kSecReturnData] = true
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return }
        var item = query
        item[kSecValueData] = Data(token.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// La fenêtre « Pochette » : les propositions des sources en ligne, ou une image prise dans Google Images.
/// Rien n'est écrit tant qu'on n'a pas cliqué sur « Utiliser cette pochette ».
struct CoverSearchSheet: View {
    let request: CoverSearchRequest
    let model: LibraryModel
    /// Ouverte depuis la fenêtre d'infos : l'image choisie lui revient, avec les morceaux visés, au lieu d'être écrite tout de suite.
    var onChoose: ((Data, [Int64]) -> Void)?

    private enum Tab: Hashable { case proposals, google }

    /// L'image choisie : téléchargée (ou glissée) avant d'être proposée à l'écriture.
    private struct Choice {
        var id: URL?
        var label: String
        var data: Data?
        var failed = false
    }

    @Environment(\.dismiss) private var dismiss
    @State private var artist = ""
    @State private var album = ""
    @State private var tab = Tab.proposals
    @State private var candidates: [CoverCandidate] = []
    @State private var pending: Set<CoverCandidate.Source> = []
    /// Les propositions dont la vignette ne se charge pas (MusicBrainz connaît l'album mais n'a pas d'image).
    @State private var broken: Set<URL> = []
    @State private var choice: Choice?
    @State private var searchID = 0
    @State private var wholeAlbum = true

    /// Les morceaux qui recevront la pochette.
    private var targetRows: [Int64] {
        wholeAlbum ? request.albumRows ?? request.rows : request.rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pochette").font(.title3)
                if let albumRows = request.albumRows {
                    Toggle("Appliquer à tout l'album (\(albumRows.count) morceaux)", isOn: $wholeAlbum)
                } else {
                    Text(request.rows.count == 1 ? "Pour 1 morceau" : "Pour \(request.rows.count) morceaux")
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("Artiste", text: $artist)
                TextField("Album", text: $album)
                Button("Chercher") { searchID += 1 }
                    .disabled(album.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .onSubmit { searchID += 1 }
            Picker("", selection: $tab) {
                Text("Propositions").tag(Tab.proposals)
                Text("Google Images").tag(Tab.google)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case .proposals: proposals
                case .google: google
                }
            }
            .frame(height: 400)

            footer
        }
        .padding(20)
        .frame(width: 820)
        .onAppear {
            artist = request.artist
            album = request.album
        }
        .task(id: searchID) { await search() }
    }

    // MARK: Propositions

    private var proposals: some View {
        let shown = candidates.filter { !broken.contains($0.thumbnail) }
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(shown) { candidate in
                    Button { choose(candidate) } label: { cell(candidate) }
                        .buttonStyle(.plain)
                }
            }
            .padding(2)
            if shown.isEmpty || !pending.isEmpty {
                HStack(spacing: 8) {
                    if !pending.isEmpty { ProgressView().controlSize(.small) }
                    Text(status(shownCount: shown.count)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
            }
        }
    }

    private func status(shownCount: Int) -> String {
        if !pending.isEmpty {
            return String(localized: "Recherche sur \(pending.map(\.rawValue).sorted().joined(separator: ", "))…")
        }
        return shownCount == 0 ? String(localized: "Aucune pochette trouvée. Essayer un autre nom, ou l'onglet Google Images.") : ""
    }

    private func cell(_ candidate: CoverCandidate) -> some View {
        let isChosen = choice?.id == candidate.image
        return VStack(alignment: .leading, spacing: 3) {
            AsyncImage(url: candidate.thumbnail) { phase in
                switch phase {
                case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                case .failure: Color.clear.onAppear { broken.insert(candidate.thumbnail) }
                default: ProgressView().controlSize(.small)
                }
            }
            .frame(width: 140, height: 140)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(isChosen ? Theme.accent : .clear, lineWidth: 3)
            }
            Text(candidate.title).font(.caption).lineLimit(2)
            Text([candidate.source.rawValue, candidate.detail].compactMap(\.self).joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 140, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func search() async {
        let artist = artist, album = album, token = DiscogsToken.value
        candidates = []
        broken = []
        let sources = CoverCandidate.Source.allCases.filter { $0 != .discogs || token != nil }
        pending = Set(sources)
        await withTaskGroup(of: (CoverCandidate.Source, [CoverCandidate]).self) { group in
            for source in sources {
                group.addTask { (source, await CoverSearch.search(source, artist: artist, album: album, discogsToken: token)) }
            }
            for await (source, found) in group {
                pending.remove(source)
                // Toujours dans l'ordre des sources : Discogs, iTunes, Deezer, MusicBrainz.
                candidates = (candidates + found).sorted {
                    CoverCandidate.Source.allCases.firstIndex(of: $0.source)! < CoverCandidate.Source.allCases.firstIndex(of: $1.source)!
                }
            }
        }
    }

    private func choose(_ candidate: CoverCandidate) {
        choice = Choice(id: candidate.image, label: candidate.source.rawValue)
        Task {
            let data = try? await CoverSearch.download(candidate.image)
            guard choice?.id == candidate.image else { return }
            if let data, CoverWriter.pixelSize(of: data) != nil { choice?.data = data } else { choice?.failed = true }
        }
    }

    // MARK: Google Images

    private var google: some View {
        let query = [artist, album, "cover"].filter { !$0.isEmpty }.joined(separator: " ")
        return VStack(spacing: 8) {
            WebView(url: URL(string: "https://www.google.com/search?tbm=isch&q=" +
                             (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))!)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Image(systemName: "square.and.arrow.down")
                Text("Glisser une image ici (ou clic droit → « Copier l'image », puis Coller)")
                Spacer()
                Button("Coller") { paste() }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.tertiary))
            .onDrop(of: [.image, .fileURL, .url], isTargeted: nil) { providers in
                receive(providers)
            }
        }
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        choice = Choice(label: String(localized: "Image glissée"))
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                Task { @MainActor in accept(data) }
            }
        } else {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in await accept(url: url) }
            }
        }
        return true
    }

    private func paste() {
        let board = NSPasteboard.general
        choice = Choice(label: String(localized: "Image collée"))
        if let image = board.readObjects(forClasses: [NSImage.self])?.first as? NSImage {
            accept(image.tiffRepresentation)
        } else {
            let url = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
            Task { await accept(url: url) }
        }
    }

    private func accept(url: URL?) async {
        guard let url else { return accept(nil) }
        accept(url.isFileURL ? try? Data(contentsOf: url) : try? await CoverSearch.download(url))
    }

    private func accept(_ data: Data?) {
        if let data, CoverWriter.pixelSize(of: data) != nil { choice?.data = data } else { choice?.failed = true }
    }

    // MARK: Bas de la fenêtre

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            if let choice {
                Group {
                    if let data = choice.data, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.secondary.opacity(0.15).overlay { if !choice.failed { ProgressView().controlSize(.small) } }
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.label).font(.callout)
                    Text(choiceDetail(choice)).font(.caption).foregroundStyle(choice.failed ? .red : .secondary)
                }
            }
            Spacer()
            DiscogsKeyButton { searchID += 1 }
            Button("Annuler") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Utiliser cette pochette") {
                if let data = choice?.data {
                    if let onChoose { onChoose(data, targetRows) } else { model.applyCover(data, to: targetRows) }
                }
                dismiss()
            }
            .keyboardShortcut(.defaultAction).prominentButton()
            .disabled(choice?.data == nil)
        }
    }

    private func choiceDetail(_ choice: Choice) -> String {
        if choice.failed { return String(localized: "Image impossible à récupérer") }
        guard let data = choice.data, let size = CoverWriter.pixelSize(of: data) else { return String(localized: "Téléchargement…") }
        let written = min(max(size.width, size.height), CoverWriter.maxPixelSize)
        // Les nombres sans séparateur : « 1200 », pas « 1 200 ».
        return String(localized: "\(String(size.width)) × \(String(size.height)) px, écrite en \(String(written)) px au plus")
    }
}

/// Le bouton qui enregistre (ou retire) la clé d'accès personnelle Discogs ; `onSave` : une clé vient d'être enregistrée.
struct DiscogsKeyButton: View {
    var onSave: () -> Void = {}

    @State private var hasDiscogs = DiscogsToken.value != nil
    @State private var isEditingToken = false
    @State private var token = ""
    /// La clé telle qu'elle est enregistrée : « Enregistrer » ne s'active que si le champ en diffère.
    @State private var savedToken = ""

    private var canSave: Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != savedToken
    }

    var body: some View {
        Button(hasDiscogs ? "Discogs ✓" : "Ajouter Discogs…") {
            // La clé enregistrée reste dans le champ, masquée.
            savedToken = DiscogsToken.value ?? ""
            token = savedToken
            isEditingToken = true
        }
            .help(hasDiscogs ? "La clé d'accès Discogs est enregistrée" : "Chercher aussi sur Discogs, avec la clé d'accès personnelle")
            .popover(isPresented: $isEditingToken, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Clé d'accès personnelle Discogs").font(.headline)
                    Text("Clé à créer sur discogs.com, dans Settings → Developers (« Generate new token »), puis à coller ici. Elle reste dans le trousseau de ce Mac.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Link("Ouvrir la page Discogs", destination: URL(string: "https://www.discogs.com/settings/developers")!)
                    SecureField("Clé d'accès", text: $token)
                    HStack {
                        if hasDiscogs {
                            Button("Retirer la clé") {
                                DiscogsToken.save(nil)
                                hasDiscogs = false
                                token = ""
                                savedToken = ""
                                isEditingToken = false
                            }
                        }
                        Spacer()
                        Button("Enregistrer") {
                            DiscogsToken.save(token)
                            hasDiscogs = DiscogsToken.value != nil
                            isEditingToken = false
                            onSave()
                        }
                        .disabled(!canSave)
                    }
                }
                .padding(16)
                .frame(width: 360)
                .themedSheet()
            }
    }
}

/// Une page web (Google Images) dans la fenêtre. On en glisse ou copie une image.
private struct WebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        // Présentée comme Safari : sinon Google sert une page simplifiée, sans l'aperçu en grand des images.
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if view.url == nil || context.coordinator.loaded != url {
            context.coordinator.loaded = url
            view.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var loaded: URL?
    }
}
