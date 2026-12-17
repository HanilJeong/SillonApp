import SwiftUI
import SillonCore

/// Le panneau « Fiche du disque », en bas de la fenêtre comme la table de mixage : les sorties trouvées en ligne,
/// la fiche choisie comparée à ce que la bibliothèque sait déjà, et ce qui sera écrit.
/// L'album reste visible au-dessus. Rien n'est modifié tant qu'on n'a pas cliqué sur « Appliquer ».
struct ReleasePanel: View {
    let request: ReleaseRequest
    let model: LibraryModel

    /// Où en est la lecture de la fiche choisie.
    private enum Loading: Equatable {
        case idle, inProgress
        case failed(String)
    }

    @State private var artist = ""
    @State private var album = ""
    @State private var link = ""
    @State private var searchID = 0
    @State private var candidates: [ReleaseCandidate] = []
    @State private var isSearching = false
    @State private var chosen: ReleaseCandidate.ID?
    @State private var loading = Loading.idle
    @State private var loadID = 0
    @State private var release: Release?
    /// Les morceaux de la bibliothèque, dans l'ordre du disque.
    @State private var files: [StoredTrack] = []
    @State private var fileRows: [Int64] = []
    /// Pour chaque piste de la fiche, le morceau mis en face (`nil` : aucun).
    @State private var assignment: [Int64?] = []
    @State private var genres: Set<String> = []
    @State private var choices = ReleaseChoices(genres: [])

    static let height: CGFloat = 372

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            HStack(alignment: .top, spacing: 12) {
                candidateList.frame(width: 250)
                Divider()
                sheet.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            footer
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(height: Self.height)
        .background(Theme.bar)
        .overlay(alignment: .top) { Divider() }
        .onAppear {
            artist = request.artist
            album = request.album
            let stored = (try? model.catalog.tracks(rows: request.rows)) ?? [:]
            fileRows = request.rows.filter { stored[$0] != nil }
            files = fileRows.compactMap { stored[$0] }
        }
        .task(id: searchID) { await search() }
    }

    // MARK: Haut du panneau

    private var header: some View {
        HStack(spacing: 8) {
            Text("Fiche du disque").font(.headline)
            if let batch = model.releaseBatch {
                Text("Album \(batch.position) sur \(batch.total)").foregroundStyle(.secondary)
            }
            TextField("Artiste", text: $artist).frame(width: 150)
            TextField("Album", text: $album).frame(width: 190)
            Button("Chercher") { searchID += 1 }
            TextField("Ou coller l'adresse de la fiche : Discogs, MusicBrainz, Bandcamp, khinsider", text: $link)
                .onSubmit { readLink() }
            Button("Lire la fiche") { readLink() }
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            Button { model.closeRelease() } label: { Label("Fermer la fiche du disque", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
        }
        .onSubmit { searchID += 1 }
    }

    // MARK: Sorties trouvées

    private var candidateList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(candidates) { candidate in
                    Button { choose(candidate) } label: { cell(candidate) }
                        .buttonStyle(.plain)
                }
                if candidates.isEmpty || isSearching {
                    HStack(spacing: 8) {
                        if isSearching { ProgressView().controlSize(.small) }
                        Text(searchStatus).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var searchStatus: String {
        if isSearching { return String(localized: "Recherche…") }
        return DiscogsToken.value == nil
            ? String(localized: "Aucune sortie trouvée sur MusicBrainz. Essayer un autre nom, ajouter Discogs, ou coller l'adresse de la fiche.")
            : String(localized: "Aucune sortie trouvée. Essayer un autre nom, ou coller l'adresse de la fiche.")
    }

    private func cell(_ candidate: ReleaseCandidate) -> some View {
        let trackCount = candidate.trackCount.map { $0 == 1 ? String(localized: "1 piste") : String(localized: "\($0) pistes") }
        let details = [candidate.year.map(String.init), candidate.country, candidate.format, trackCount].compactMap(\.self)
        let label = [candidate.label, candidate.catalogNumber].compactMap(\.self)
        return VStack(alignment: .leading, spacing: 1) {
            Text([candidate.artist, candidate.title].filter { !$0.isEmpty }.joined(separator: " — ")).lineLimit(2)
            Text(([candidate.source.rawValue] + details).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !label.isEmpty {
                Text(label.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chosen == candidate.id ? Theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
    }

    private func search() async {
        candidates = []
        var asked = request
        asked.artist = artist
        asked.album = album
        guard !album.trimmingCharacters(in: .whitespaces).isEmpty || request.trackTitle != nil else { return }
        isSearching = true
        // La première recherche a peut-être été lancée d'avance (fiches à la suite) ; une recherche retapée repart de zéro.
        let found = searchID == 0 ? await model.releaseCandidates(for: request) : await ReleasePanel.find(asked, count: fileRows.count)
        guard !Task.isCancelled else { return }
        isSearching = false
        candidates = found
        model.prepareNextRelease()
        // La sortie la plus probable est lue d'office, tant qu'on n'en a pas choisi une soi-même.
        if release == nil, loading == .idle, let first = candidates.first { choose(first) }
    }

    /// Les sorties qui peuvent être ce disque, la plus probable en tête : Discogs quand sa clé est là, et MusicBrainz.
    static func find(_ request: ReleaseRequest, count: Int) async -> [ReleaseCandidate] {
        let token = DiscogsToken.value
        let sources: [Release.Source] = token == nil ? [.musicBrainz] : [.discogs, .musicBrainz]
        var found: [Release.Source: [ReleaseCandidate]] = [:]
        await withTaskGroup(of: (Release.Source, [ReleaseCandidate]).self) { group in
            for source in sources {
                group.addTask {
                    (source, await ReleaseSearch.search(source, artist: request.artist, album: request.album, trackTitle: request.trackTitle,
                                                        trackArtist: request.trackArtist, discogsToken: token))
                }
            }
            for await (source, results) in group { found[source] = results }
        }
        return ReleaseMatcher.rank(sources.flatMap { found[$0] ?? [] }, artist: request.artist, album: request.album,
                                   year: request.year, trackCount: count)
    }

    // MARK: Lecture d'une fiche

    private func choose(_ candidate: ReleaseCandidate) {
        chosen = candidate.id
        load { await ReleaseSearch.release(candidate.source, id: candidate.releaseID, discogsToken: DiscogsToken.value) }
    }

    private func readLink() {
        let token = DiscogsToken.value
        guard let parsed = ReleaseLink(link) else {
            loading = .failed(String(localized: "Ce n'est pas l'adresse d'une fiche. Coller l'adresse de la page du disque, par exemple « https://www.discogs.com/release/… »."))
            return
        }
        chosen = nil
        switch parsed {
        case .discogsRelease, .discogsMaster:
            guard token != nil else {
                loading = .failed(String(localized: "Discogs demande une clé d'accès personnelle : bouton « Ajouter Discogs… » en bas du panneau."))
                return
            }
            if case .discogsRelease(let id) = parsed {
                load { await ReleaseSearch.release(.discogs, id: id, discogsToken: token) }
            } else if case .discogsMaster(let id) = parsed {
                load { await ReleaseSearch.discogsMainRelease(ofMaster: id, discogsToken: token) }
            }
        case .musicBrainz(let id): load { await ReleaseSearch.release(.musicBrainz, id: id, discogsToken: nil) }
        case .page(let url): load { await PageReader.release(at: url) }
        }
    }

    private func load(_ read: @escaping () async -> Release?) {
        loadID += 1
        let id = loadID
        loading = .inProgress
        Task {
            let found = await read()
            // Une autre fiche a été demandée entre-temps.
            guard id == loadID else { return }
            guard let found, !found.tracks.isEmpty else {
                loading = .failed(String(localized: "Fiche illisible : la source ne répond pas, ou la page ne décrit pas un disque."))
                return
            }
            show(found)
        }
    }

    private func show(_ found: Release) {
        release = found
        loading = .idle
        assignment = ReleaseMatcher.assign(files.enumerated().map { index, stored in
            ReleaseMatcher.File(row: fileRows[index], title: stored.track.title, trackNumber: stored.track.trackNumber,
                                discNumber: stored.track.discNumber, duration: stored.track.duration)
        }, to: found.tracks)
        genres = Set(found.genres)
        var fresh = ReleaseChoices(genres: [])
        fresh.trackInfo = choices.trackInfo
        // L'année de la fiche est celle de cette édition, parfois plus récente que l'œuvre : proposée seulement si l'année manque.
        fresh.year = found.year != nil && files.allSatisfy { $0.track.year == nil }
        choices = fresh
    }

    // MARK: Comparaison

    @ViewBuilder private var sheet: some View {
        switch loading {
        case .inProgress:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Lecture de la fiche…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        case .idle:
            if let release {
                comparison(release)
            } else {
                Text("Choisir une sortie à gauche, ou coller l'adresse de sa fiche.").foregroundStyle(.secondary)
            }
        }
    }

    /// À gauche les infos du disque (actuel → fiche), à droite les pistes en face des morceaux.
    private func comparison(_ release: Release) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text([release.artist, release.title].filter { !$0.isEmpty }.joined(separator: " — ")).font(.headline).lineLimit(2)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 6, verticalSpacing: 5) {
                    GridRow {
                        Text("")
                        Text("Actuel").gridColumnAlignment(.leading)
                        Text("")
                        Text("Fiche")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    infoRow("Artiste", current: current(\.artist), new: release.artist.isEmpty ? nil : release.artist, isOn: nil)
                    infoRow("Album", current: current(\.album), new: release.title, isOn: nil)
                    infoRow("Année", current: current { $0.year.map(String.init) }, new: release.year.map(String.init), isOn: $choices.year)
                    infoRow("Label", current: current(\.label), new: release.label, isOn: $choices.label)
                    infoRow("N° de catalogue", current: current(\.catalogNumber), new: release.catalogNumber, isOn: $choices.catalogNumber)
                    infoRow("Pays", current: current(\.country), new: release.country, isOn: $choices.country)
                }
                genreRow(release)
                Spacer(minLength: 0)
            }
            .frame(width: 310, alignment: .topLeading)
            Divider()
            tracks(release)
        }
    }

    /// Ce que les morceaux portent aujourd'hui dans ce champ : la valeur commune, ou toutes s'ils diffèrent.
    private func current(_ value: (Track) -> String?) -> String? {
        var seen: Set<String> = []
        let values = files.compactMap { value($0.track) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !values.isEmpty else { return nil }
        return values.count > 3 ? String(localized: "\(values.count) valeurs") : values.joined(separator: " ; ")
    }

    /// Une info du disque : ce qu'on a, ce que dit la fiche, et la case qui décide si elle sera écrite.
    /// Ce qui change est en couleur ; ce qui concorde reste discret.
    private func infoRow(_ title: LocalizedStringKey, current: String?, new: String?, isOn: Binding<Bool>?) -> some View {
        let same = current != nil && new != nil && ReleaseMatcher.titleSimilarity(current!, new!) >= 0.999
        return GridRow {
            if let isOn, new != nil {
                Toggle(title, isOn: isOn)
            } else {
                Text(title).foregroundStyle(.secondary).padding(.leading, isOn == nil ? 0 : 20)
            }
            Text(current ?? "—").foregroundStyle(current == nil ? .tertiary : .primary).lineLimit(1).frame(maxWidth: 110, alignment: .leading)
                .help(current ?? "")
            Text(new == nil ? "" : same ? "=" : "→").foregroundStyle(same ? Color.secondary : Theme.accent)
            Text(new ?? "—").foregroundStyle(new == nil ? AnyShapeStyle(.tertiary) : same ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
                .lineLimit(1).help(new ?? "")
        }
    }

    private func genreRow(_ release: Release) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Genre").foregroundStyle(.secondary)
                Text(current(\.genre) ?? String(localized: "Pas de genre pour l'instant")).lineLimit(1)
                if !release.genres.isEmpty { Text("→").foregroundStyle(Theme.accent) }
            }
            if !release.genres.isEmpty {
                // Les styles de la fiche : chacun se décoche avant d'appliquer.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(release.genres, id: \.self) { genre in
                            Toggle(genre, isOn: Binding(get: { genres.contains(genre) },
                                                        set: { if $0 { genres.insert(genre) } else { genres.remove(genre) } }))
                                .toggleStyle(.button)
                        }
                    }
                }
            }
        }
    }

    private func tracks(_ release: Release) -> some View {
        let unmatched = fileRows.indices.filter { !assignment.contains(fileRows[$0]) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Piste de la fiche").frame(maxWidth: .infinity, alignment: .leading)
                Text("Morceau de la bibliothèque").frame(width: 270, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(release.tracks.indices, id: \.self) { index in
                        trackRow(release.tracks[index], index: index)
                    }
                    if !unmatched.isEmpty {
                        Text("Sans piste dans la fiche : \(unmatched.map { files[$0].track.title }.joined(separator: ", ")). Ces morceaux reçoivent seulement les infos du disque.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 6)
                    }
                }
            }
        }
    }

    private func trackRow(_ track: ReleaseTrack, index: Int) -> some View {
        let row = assignment.indices.contains(index) ? assignment[index] : nil
        let file = row.flatMap { row in fileRows.firstIndex(of: row).map { files[$0].track } }
        // L'écart de durée dit vite si c'est la bonne édition ; un titre trop différent, si c'est le bon morceau.
        let gap = file?.duration.flatMap { mine in track.duration.map { abs(mine - $0) } }
        let otherTitle = file.map { ReleaseMatcher.titleSimilarity($0.title, track.title) < 0.6 } ?? false
        return HStack(spacing: 8) {
            Text(track.position).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
            Text(track.title).lineLimit(1).foregroundStyle(otherTitle ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
            if let duration = track.duration {
                Text(Self.time(duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let gap, gap > 5 {
                Text("± \(Self.time(gap))").monospacedDigit().font(.caption).foregroundStyle(Theme.accent)
                    .help("La durée du morceau et celle de la piste diffèrent : peut-être une autre version ou une autre édition")
            } else if gap != nil {
                Text("=").font(.caption).foregroundStyle(.secondary).help("Même durée, à quelques secondes près")
            }
            Picker("", selection: Binding(get: { row }, set: { assign($0, to: index) })) {
                Text("Aucun").tag(Int64?.none)
                ForEach(fileRows.indices, id: \.self) { fileIndex in
                    Text(Self.name(of: files[fileIndex])).tag(Int64?.some(fileRows[fileIndex]))
                }
            }
            .labelsHidden()
            .frame(width: 270)
        }
        .contentShape(Rectangle())
        // Un clic sur la piste montre son morceau dans la liste au-dessus.
        .onTapGesture { if let row { _ = model.revealRow(row) } }
    }

    /// Met un morceau en face d'une piste ; s'il était en face d'une autre, celle-ci le perd.
    private func assign(_ row: Int64?, to index: Int) {
        guard assignment.indices.contains(index) else { return }
        if let row, let other = assignment.firstIndex(of: row) { assignment[other] = nil }
        assignment[index] = row
    }

    private static func name(of stored: StoredTrack) -> String {
        let number = stored.track.trackNumber.map { "\($0). " } ?? ""
        let time = stored.track.duration.map { " (\(Self.time($0)))" } ?? ""
        return number + stored.track.title + time
    }

    private static func time(_ seconds: TimeInterval) -> String {
        // Une durée venue d'un site peut être n'importe quoi.
        let total = seconds.isFinite ? Int(max(0, min(seconds, 360_000)).rounded()) : 0
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    // MARK: Bas du panneau

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Reprendre aussi les titres, artistes, album et numéros de piste", isOn: $choices.trackInfo)
                .disabled(release == nil)
            Text("⌘Z annule.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            DiscogsKeyButton { searchID += 1 }
            if model.releaseBatch != nil {
                Button("Pas de fiche") {
                    model.setAsideRelease(rows: fileRows)
                    model.nextRelease()
                }
                .help("Retire cet album de « Fiches à chercher » et passe au suivant")
                Button("Passer") { model.nextRelease() }
                    .help("Laisse cet album tel quel et passe au suivant")
            }
            Button(model.releaseBatch == nil ? "Appliquer" : "Appliquer et suivant") { apply() }
                .keyboardShortcut(.defaultAction).prominentButton()
                .disabled(release == nil || loading != .idle)
        }
    }

    private func apply() {
        guard let release else { return }
        var final = choices
        // Dans l'ordre de la fiche.
        final.genres = release.genres.filter(genres.contains)
        var tracks: [Int64: ReleaseTrack] = [:]
        for (index, row) in assignment.enumerated() where release.tracks.indices.contains(index) {
            if let row { tracks[row] = release.tracks[index] }
        }
        model.applyRelease(release, to: fileRows, assignment: tracks, choices: final)
        model.nextRelease()
    }
}
