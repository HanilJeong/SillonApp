import SwiftUI
import SillonCore

/// D'où viennent les morceaux du disque.
enum DiscBurnContent: Hashable {
    case selection
    case playlist(Playlist.ID)
}

/// Le disque en préparation dans la fenêtre « Graver un CD ». Tous les calculs viennent du moteur
/// (`DiscPlanner`, `DiscAudioPreparer`, `DiscMP3Preparer`) ; la couche DiscRecording est `DiscBurner`.
@Observable
final class DiscBurnSession {
    var content: DiscBurnContent = .selection
    var kind = DiscKind.audio
    var gapSeconds = 2
    var writesCDText = true
    var verifies = true
    var ejects = true
    /// La vitesse en « x » ; 0 pour la plus rapide.
    var speed = 0

    var sources: [DiscSource] = []
    var plan: DiscPlan?
    var discTitle = ""
    var message: String?
    /// Ce que le bilan de santé signale sur ces morceaux et que le plan du disque ne dit pas déjà (défauts de
    /// qualité, doublons), ou `nil`. Un fichier absent ou illisible est signalé par le plan, morceau par morceau.
    var healthNote: String?
    /// Les morceaux préparés, sur le total, pendant la préparation du son.
    var preparing: (done: Int, total: Int)?
    let burner = DiscBurner()

    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var workspace: DiscWorkspace?

    var isBusy: Bool { preparing != nil || burner.phase.isRunning }

    /// La capacité du disque inséré, dans l'unité du plan ; `nil` quand elle est inconnue.
    private var mediaCapacity: Int? {
        guard let burner = burner.selected, burner.isReady else { return nil }
        return burner.freeSectors
    }

    // MARK: Contenu

    func load(from library: LibraryModel) {
        let rows: [Int64]
        switch content {
        case .selection:
            rows = library.selectedTrackRows()
            discTitle = library.selectionTitle
        case .playlist(let id):
            rows = (try? library.catalog.trackRows(matching: TrackQuery(scope: .playlist(id)))) ?? []
            discTitle = library.summaries[id]?.name ?? ""
        }
        let stored = (try? library.catalog.tracks(rows: rows)) ?? [:]
        sources = rows.compactMap { stored[$0] }.map { DiscSource(track: $0.track, url: library.url(for: $0.file)) }
        // Le bilan de santé passe avant la gravure : un disque gravé ne se corrige pas.
        healthNote = (try? SetHealth.check(library.catalog, rows: rows, folders: library.availableLocations))?
            .summary(of: [.quality, .duplicate])
        replan()
    }

    /// Les réglages et le support dont dépend un plan : un plan n'est gravé que s'ils n'ont pas changé depuis.
    private struct PlanBasis: Equatable {
        var kind: DiscKind
        var gapSeconds: Int
        var burnerID: String?
        var capacity: Int?
    }

    private var currentBasis: PlanBasis {
        PlanBasis(kind: kind, gapSeconds: gapSeconds, burnerID: burner.selected?.id, capacity: mediaCapacity)
    }

    /// Sur quoi le plan affiché a été calculé.
    @ObservationIgnored private var planBasis: PlanBasis?

    /// Recalcule le plan (les fichiers sont ouverts hors du fil principal).
    /// L'ancien plan est retiré tout de suite : la gravure reste inactive pendant le calcul.
    func replan() {
        planTask?.cancel()
        plan = nil
        let sources = sources, kind = kind, gap = gapSeconds
        let capacity = mediaCapacity
        let basis = currentBasis
        planTask = Task {
            let result = await Task.detached {
                switch kind {
                case .audio: DiscPlanner.audioPlan(sources: sources, gapSeconds: gap, capacitySectors: capacity)
                case .mp3: DiscPlanner.mp3Plan(sources: sources, capacityBytes: capacity.map { Int64($0) * Int64(DiscMath.dataSectorBytes) })
                }
            }.value
            if !Task.isCancelled {
                plan = result
                planBasis = basis
            }
        }
    }

    // MARK: Gravure

    var canBurn: Bool {
        guard let plan, plan.canBurn, let burner = burner.selected, burner.isReady else { return false }
        return !isBusy && planBasis == currentBasis
    }

    func burn() {
        guard let plan, canBurn, let basis = planBasis else { return }
        message = nil
        preparing = (0, plan.burnable.count)
        let options = BurnOptions(speed: speed == 0 ? nil : speed, verify: verifies, ejectAtEnd: ejects,
                                  cdText: nil)
        let title = discTitle
        let wantsText = writesCDText && kind == .audio && burner.selected?.canWriteCDText == true
        preparationTask = Task {
            do {
                let space = try DiscWorkspace(needed: plan.workspaceBytes)
                workspace = space
                switch plan.kind {
                case .audio:
                    let work = Task.detached {
                        try DiscAudioPreparer.prepare(plan: plan, in: space) { done, total in
                            Task { @MainActor in self.preparing = (done, total) }
                        }
                    }
                    // Annuler la tâche d'ici doit aussi arrêter la préparation, qui tourne à part.
                    let disc = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    try check(failures: disc.failures.map(\.source.track.title))
                    guard disc.fits(capacity: Int(plan.capacity)) else { throw DiscError.doesNotFit }
                    guard disc.tracks.count <= DiscMath.maxAudioTracks else { throw DiscError.tooManyTracks }
                    var withText = options
                    if wantsText { withText.cdText = DiscCDText.make(discTitle: title, tracks: disc.tracks.map(\.source.track)) }
                    try readyToBurn(basis)
                    preparing = nil
                    burner.burnAudio(disc, options: withText) { self.cleanUp() }
                case .mp3:
                    let work = Task.detached {
                        try DiscMP3Preparer.prepare(plan: plan, in: space) { done, total in
                            Task { @MainActor in self.preparing = (done, total) }
                        }
                    }
                    let disc = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    try check(failures: disc.failures.map(\.source.track.title))
                    guard disc.fits(capacity: plan.capacity + DiscMath.dataReserve) else { throw DiscError.doesNotFit }
                    try readyToBurn(basis)
                    preparing = nil
                    burner.burnMP3(disc, volumeName: Self.volumeName(for: title), options: options) { self.cleanUp() }
                }
            } catch is CancellationError {
                preparing = nil
                cleanUp()
            } catch {
                preparing = nil
                message = error.localizedDescription
                cleanUp()
            }
        }
    }

    /// Juste avant l'appel qui lance l'écriture (irréversible) : l'annulation, puis le graveur et le disque,
    /// doivent être ceux du plan. Aucune attente entre cette vérification et l'appel.
    private func readyToBurn(_ basis: PlanBasis) throws {
        try Task.checkCancellation()
        burner.refresh()
        guard let selected = burner.selected, selected.isReady, currentBasis == basis else { throw DiscError.deviceChanged }
    }

    /// Un morceau qui n'a pas pu être préparé arrête tout : un CD auquel il manque un morceau se gravera à la main.
    private func check(failures: [String]) throws {
        guard !failures.isEmpty else { return }
        throw DiscBurnFailure(titles: failures)
    }

    /// Annule la préparation ou la gravure en cours ; le dossier temporaire est supprimé.
    func cancel() {
        if preparing != nil { preparationTask?.cancel() }
        burner.cancel()
    }

    func cleanUp() {
        workspace?.remove()
        workspace = nil
    }

    /// Le nom du volume ISO 9660 : majuscules, chiffres et « _ », 32 caractères au plus.
    static func volumeName(for title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
        let kept = String(folded.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" })
        let name = String(kept.prefix(32))
        return name.isEmpty ? "SILLON" : name
    }
}

private struct DiscBurnFailure: LocalizedError {
    let titles: [String]
    var errorDescription: String? {
        String(localized: "Ces morceaux n'ont pas pu être préparés, rien n'a été gravé : \(titles.joined(separator: ", ")).")
    }
}

/// La demande venue d'un menu : quel contenu proposer à l'ouverture de la fenêtre.
@Observable
final class DiscBurnRequest {
    static let shared = DiscBurnRequest()
    var content: DiscBurnContent = .selection
    /// Change à chaque demande, pour que la fenêtre déjà ouverte la relise.
    var serial = 0
    /// Vrai pendant la préparation et la gravure : la mise à jour en un clic attend la fin.
    var isBusy = false

    func ask(_ content: DiscBurnContent) {
        self.content = content
        serial += 1
    }
}

/// Fichier → « Graver un CD… ».
struct DiscBurnMenuButton: View {
    let model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Graver un CD…") {
            // Les morceaux choisis d'abord ; sinon la playlist affichée.
            if model.selectedTrackRows().isEmpty, case .playlist(let id)? = model.selection {
                DiscBurnRequest.shared.ask(.playlist(id))
            } else {
                DiscBurnRequest.shared.ask(.selection)
            }
            openWindow(id: DiscBurnWindow.id)
        }
    }
}

struct DiscBurnWindow: View {
    static let id = "discBurn"
    let model: LibraryModel
    @State private var session = DiscBurnSession()
    @Bindable private var request = DiscBurnRequest.shared
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Graver un CD").font(.title3)
            options
            trackList
            summary
            burnerStatus
            if let progress = session.preparing {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                    Text("Préparation du son… \(progress.done) / \(progress.total)").monospacedDigit()
                }
            }
            burnProgress
            if let message = session.message {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(width: 560, alignment: .leading)
        .onAppear {
            session.content = request.content
            session.burner.start()
            session.load(from: model)
        }
        .onDisappear { session.burner.stop() }
        .onChange(of: request.serial) {
            session.content = request.content
            session.load(from: model)
        }
        // Un disque inséré ou retiré change la capacité : le plan se recalcule.
        .onChange(of: session.burner.selected) { session.replan() }
        .onChange(of: session.kind) { session.replan() }
        .onChange(of: session.gapSeconds) { session.replan() }
        .onChange(of: session.content) { session.load(from: model) }
        .onChange(of: session.isBusy) { _, busy in request.isBusy = busy }
    }

    // MARK: Réglages

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Contenu", selection: $session.content) {
                Text("Morceaux sélectionnés").tag(DiscBurnContent.selection)
                Divider()
                ForEach(model.exportablePlaylists, id: \.id) { playlist in
                    Text(playlist.name).tag(DiscBurnContent.playlist(playlist.id))
                }
            }
            Picker("Type de disque", selection: $session.kind) {
                Text("CD audio").tag(DiscKind.audio)
                Text("CD de MP3").tag(DiscKind.mp3)
            }
            .pickerStyle(.segmented)
            if session.kind == .audio {
                Picker("Silence entre les pistes", selection: $session.gapSeconds) {
                    Text("Aucun").tag(0)
                    Text("2 secondes").tag(2)
                }
                .pickerStyle(.segmented)
                Toggle("Écrire les titres et les artistes (CD-Text)", isOn: $session.writesCDText)
                    .disabled(session.burner.selected?.canWriteCDText == false)
                if session.burner.selected?.canWriteCDText == false {
                    Text("Ce graveur n'écrit pas le CD-Text.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Vérifier le disque après la gravure", isOn: $session.verifies)
            Toggle("Éjecter le disque à la fin", isOn: $session.ejects)
            if let speeds = session.burner.selected?.speeds, !speeds.isEmpty {
                Picker("Vitesse", selection: $session.speed) {
                    Text("La plus rapide").tag(0)
                    ForEach(speeds, id: \.self) { Text("\($0)x").tag($0) }
                }
            }
        }
        .disabled(session.isBusy)
    }

    // MARK: Morceaux

    private var trackList: some View {
        List {
            if let plan = session.plan {
                ForEach(Array(plan.entries.enumerated()), id: \.element.id) { index, entry in
                    HStack {
                        Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 28, alignment: .trailing)
                        VStack(alignment: .leading) {
                            Text(PlaylistExport.label(of: entry.source.track)).lineLimit(1)
                            if let problem = entry.problem {
                                Text(problem + " " + String(localized: "Ce morceau ne sera pas gravé.")).font(.caption).foregroundStyle(.red)
                            } else if !entry.fits {
                                Text("Ne tient pas sur le disque.").font(.caption).foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        if entry.isBurnable {
                            Text(DiscMath.text(sectors: DiscMath.sectors(forSeconds: entry.duration))).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(height: 200)
        .overlay {
            if session.plan?.entries.isEmpty ?? true {
                Text("Aucun morceau.").foregroundStyle(.secondary)
            }
        }
    }

    private var summary: some View {
        Group {
            if let plan = session.plan, !plan.entries.isEmpty {
                let count = plan.burnable.count
                if plan.exceedsTrackLimit {
                    Text(DiscError.tooManyTracks.localizedDescription).foregroundStyle(.red)
                }
                if plan.kind == .audio {
                    let remaining = Int(plan.remaining)
                    Text(remaining >= 0
                         ? "\(count) morceaux, \(DiscMath.text(sectors: plan.totalSectors)) sur \(DiscMath.text(sectors: Int(plan.capacity))) : \(DiscMath.text(sectors: remaining)) restantes."
                         : "\(count) morceaux, \(DiscMath.text(sectors: plan.totalSectors)) sur \(DiscMath.text(sectors: Int(plan.capacity))) : \(DiscMath.text(sectors: -remaining)) de trop.")
                } else {
                    let format = ByteCountFormatter()
                    Text(plan.remaining >= 0
                         ? "\(count) morceaux, \(format.string(fromByteCount: plan.totalBytes)) sur \(format.string(fromByteCount: plan.capacity)) : \(format.string(fromByteCount: plan.remaining)) restants."
                         : "\(count) morceaux, \(format.string(fromByteCount: plan.totalBytes)) sur \(format.string(fromByteCount: plan.capacity)) : \(format.string(fromByteCount: -plan.remaining)) de trop.")
                }
                if !plan.capacityIsReal {
                    Text(plan.kind == .audio ? "Capacité supposée : 80 minutes." : "Capacité supposée : 700 Mo.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let note = session.healthNote {
                    Text("Bilan de santé : \(note).").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Graveur

    private var burnerStatus: some View {
        Group {
            if let burner = session.burner.selected {
                Text("Graveur : \(burner.name)")
                Text(discText(burner)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Aucun graveur détecté").foregroundStyle(.secondary)
            }
        }
    }

    private func discText(_ burner: BurnerInfo) -> String {
        if !burner.hasMedia { return String(localized: "Aucun disque dans le graveur.") }
        if !burner.isCD { return String(localized: "Ce disque n'est pas un CD.") }
        if !burner.isBlank { return String(localized: "Ce CD n'est pas vierge.") }
        return String(localized: "CD vierge prêt.")
    }

    @ViewBuilder private var burnProgress: some View {
        switch session.burner.phase {
        case .idle, .cancelled: EmptyView()
        case .preparing: ProgressView("Préparation du graveur…")
        case .writing(let fraction): ProgressView(value: fraction) { Text("Gravure… \(fraction.formatted(.percent.precision(.fractionLength(0))))") }
        case .verifying(let fraction): ProgressView(value: fraction) { Text("Vérification… \(fraction.formatted(.percent.precision(.fractionLength(0))))") }
        case .finishing: ProgressView("Finalisation du disque…")
        case .done: Text("Le CD est gravé.")
        case .failed(let text): Text("La gravure a échoué : \(text)").foregroundStyle(.red)
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if session.isBusy {
                Button("Annuler", role: .cancel) { session.cancel() }
            } else {
                Button("Fermer") {
                    session.burner.resetPhase()
                    dismissWindow(id: Self.id)
                }
                .keyboardShortcut(.cancelAction)
                Button("Graver") { session.burn() }
                    .keyboardShortcut(.defaultAction).prominentButton()
                    .disabled(!session.canBurn)
            }
        }
    }
}
