import AppKit
import SwiftUI
import SillonCore

/// Un disque amovible branché (baladeur, carte SD, clé) : là où l'on peut exporter des playlists.
nonisolated struct Device: Identifiable, Hashable, Sendable {
    var id: URL { root }
    let root: URL
    let volumeName: String
    /// La mémoire que Sillon a rangée sur l'appareil ; `nil` s'il n'y a jamais servi.
    let memory: DeviceMemory?

    /// Le nom donné au baladeur dans Sillon, ou à défaut celui du disque.
    var name: String { memory.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? volumeName }

    /// Les disques amovibles branchés, sauf ceux qui portent une bibliothèque Sillon.
    static func connected() -> [Device] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey,
                                      .volumeIsReadOnlyKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsRemovable == true || values.volumeIsEjectable == true || values.volumeIsInternal == false,
                  // Les disques que l'on voit dans le Finder, et où l'on peut écrire (pas les images internes d'autres apps).
                  url.path.hasPrefix("/Volumes/"), values.volumeIsReadOnly != true,
                  LocationFolder.identity(of: url.appending(path: "Sillon")) == nil
            else { return nil }
            return Device(root: url, volumeName: values.volumeName ?? url.lastPathComponent,
                          memory: try? DeviceMemory.load(from: url))
        }
    }

    /// Le nom de disque tiré de `name` : sans accents, en majuscules, 11 caractères au plus (la limite des
    /// cartes FAT32, que tous les baladeurs lisent).
    static func volumeLabel(for name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .uppercased()
        let kept = String(folded.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-") ? Character(scalar) : " "
        })
        let words = kept.split(separator: " ").joined(separator: " ")
        return String(words.prefix(11)).trimmingCharacters(in: .whitespaces)
    }

    /// Donne au disque le nom `label`.
    func renameVolume(to label: String) throws {
        var url = root
        var values = URLResourceValues()
        values.volumeName = label
        try url.setResourceValues(values)
    }
}

extension ExportFormat {
    /// Les choix proposés : l'original d'abord.
    static let choices: [ExportFormat] = [.original] + mp3Bitrates.map { .mp3(kbps: $0) } + aacBitrates.map { .aac(kbps: $0) }

    var label: String {
        switch self {
        case .original: String(localized: "Fichiers d'origine (aucune conversion)")
        case .mp3(let kbps): "MP3 \(kbps) kbps"
        case .aac(let kbps): "AAC \(kbps) kbps"
        }
    }
}


/// Une synchronisation en cours, suivie dans sa propre fenêtre : l'app reste utilisable pendant ce temps.
@Observable
final class DeviceSyncJob {
    enum Phase {
        /// Lecture des fichiers et calcul de ce qu'il faut faire.
        case preparing
        /// Le plan est prêt : on attend le feu vert.
        case ready(SyncPlan)
        case copying
        case finished
        case failed(String)
    }

    let device: Device
    var memory: DeviceMemory
    /// Le nom à donner au disque à la fin, s'il faut le renommer.
    let volumeLabel: String?
    var phase = Phase.preparing
    var done = 0
    var total = 0
    /// Les octets écrits sur l'appareil depuis le début de la copie, pour afficher le débit.
    var written: Int64 = 0
    var copyStarted: ContinuousClock.Instant?
    /// Ce que l'on sait avant de commencer, ou le bilan à la fin.
    var lines: [String] = []
    var unavailable = 0
    var task: Task<Void, Never>?

    init(device: Device, memory: DeviceMemory, volumeLabel: String?) {
        self.device = device
        self.memory = memory
        self.volumeLabel = volumeLabel
    }

    var isRunning: Bool {
        switch phase {
        case .preparing, .ready, .copying: true
        case .finished, .failed: false
        }
    }
}

/// Les changements faits sur l'appareil, et ce que l'on a décidé d'en faire.
struct DeviceChangeDecision {
    var changes: DeviceChanges
    /// Vrai : les ramener dans la bibliothèque ; faux : garder la bibliothèque, le baladeur sera remis à jour.
    var bringBack: Bool
}

extension LibraryModel {
    /// Les playlists exportables (pas les dossiers), avec le chemin de leurs dossiers : « Sets / Techno ».
    var exportablePlaylists: [(id: Playlist.ID, name: String)] {
        func walk(_ nodes: [PlaylistNode], path: [String]) -> [(id: Playlist.ID, name: String)] {
            nodes.flatMap { node -> [(id: Playlist.ID, name: String)] in
                if let children = node.children { return walk(children, path: path + [node.summary.name]) }
                return [(node.id, (path + [node.summary.name]).joined(separator: " / "))]
            }
        }
        return walk(playlistTree, path: [])
    }

    /// Le chemin des dossiers d'une playlist, du plus haut au plus bas.
    private func folders(of id: Playlist.ID) -> [String] {
        var result: [String] = []
        var parent = summaries[id]?.parentID
        while let current = parent, let folder = summaries[current], result.count < 32 {
            result.insert(folder.name, at: 0)
            parent = folder.parentID
        }
        return result
    }

    /// Prépare la synchronisation de `device` dans la fenêtre « Baladeur » : on y voit le plan, on confirme,
    /// on suit la copie. Seules les différences avec la dernière fois sont écrites ; la mémoire de
    /// l'appareil est rangée sur l'appareil lui-même.
    func startDeviceSync(_ device: Device, memory: DeviceMemory, decision: DeviceChangeDecision?, volumeLabel: String?) {
        var memory = memory
        var applied: [String] = []
        if let decision {
            if decision.bringBack { applied = bringBack(decision.changes, from: device, memory: memory) }
            // Ce qui vient d'ailleurs que de Sillon n'est plus proposé : ramené, il est désormais dans la
            // bibliothèque ; laissé, c'est un choix. Une playlist de Sillon modifiée sera simplement réécrite.
            memory.ignoredPaths = Array(Set(memory.ignoredPaths + decision.changes.foreignPaths)).sorted()
        }

        // Les playlists à lire (nom et dossiers viennent du fil principal) ; leur contenu se lit plus bas, hors du fil principal.
        let wanted: [(id: Playlist.ID, name: String, folders: [String])] = memory.syncedPlaylistIDs.compactMap { id in
            guard let summary = summaries[id], !summary.isFolder else { return nil }
            return (id, summary.name, folders(of: id))
        }
        let syncsWholeLibrary = memory.syncsWholeLibrary
        let catalog = catalog

        let job = DeviceSyncJob(device: device, memory: memory, volumeLabel: volumeLabel)
        job.lines = applied
        deviceSyncJob = job
        let format = memory.format
        job.task = Task {
            // Le contenu des playlists et des morceaux : toute la bibliothèque peut être lue ici.
            let (tracks, playlists) = await Task.detached { () -> ([Int64: StoredTrack], [ExportPlaylist]) in
                var tracks: [Int64: StoredTrack] = [:]
                var playlists: [ExportPlaylist] = []
                for list in wanted {
                    guard let rows = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(list.id))),
                          let stored = try? catalog.tracks(rows: rows) else { continue }
                    tracks.merge(stored) { first, _ in first }
                    playlists.append(ExportPlaylist(id: list.id, name: list.name, folders: list.folders,
                                                    trackIDs: rows.compactMap { stored[$0]?.track.id }))
                }
                if syncsWholeLibrary, let rows = try? catalog.trackRows(matching: TrackQuery()),
                   let stored = try? catalog.tracks(rows: rows) {
                    tracks.merge(stored) { first, _ in first }
                }
                return (tracks, playlists)
            }.value
            guard !Task.isCancelled else { return job.phase = .finished }
            // L'emplacement des fichiers : le fil principal connaît les disques.
            let files = tracks.values.map { ($0.track, url(for: $0.file)) }
            job.unavailable = files.filter { $0.1 == nil }.count
            let plan = await Task.detached { [memory, playlists] () -> SyncPlan in
                var seen = Set<Track.ID>()
                let sources = files.compactMap { track, file -> ExportSource? in
                    guard let file, seen.insert(track.id).inserted,
                          let fingerprint = try? SourceFingerprint(file: file) else { return nil }
                    // Le débit ne sert qu'à éviter de réencoder un MP3 ou un AAC déjà léger.
                    let bitRate = format == .original ? nil : (try? AudioQuality(file: file))?.bitRate
                    return ExportSource(track: track, file: file, fingerprint: fingerprint, bitRate: bitRate)
                }
                var plan = DeviceExporter.plan(memory: memory, sources: sources, playlists: playlists, on: device.root)
                // Un morceau dont le disque de bibliothèque est débranché n'est pas « retiré » : sa copie reste sur l'appareil.
                let unreachable = Set(files.filter { $0.1 == nil }.map(\.0.id))
                plan.unchanged += plan.removals.filter { unreachable.contains($0.trackID) }
                plan.removals.removeAll { unreachable.contains($0.trackID) }
                return plan
            }.value
            guard !Task.isCancelled else { return job.phase = .finished }
            job.lines += Self.summary(of: plan, unavailable: job.unavailable)
            job.phase = .ready(plan)
        }
    }

    /// Lance la copie une fois le plan accepté.
    func confirmDeviceSync(_ job: DeviceSyncJob) {
        guard case .ready(let plan) = job.phase else { return }
        job.phase = .copying
        job.total = plan.jobCount
        job.copyStarted = .now
        let device = job.device, memory = job.memory, label = job.volumeLabel, unavailable = job.unavailable
        job.task = Task {
            do {
                let copy = Task.detached {
                    try await DeviceExporter.run(plan, on: device.root, memory: memory) { done, total, written in
                        Task { @MainActor in
                            job.done = done
                            job.total = total
                            job.written = written
                        }
                    }
                }
                // « Arrêter » annule la tâche de la fenêtre : la copie, à part, doit l'apprendre.
                let (_, report) = try await withTaskCancellationHandler { try await copy.value } onCancel: { copy.cancel() }
                var lines = Self.result(of: report, unavailable: unavailable)
                if let label, label.caseInsensitiveCompare(device.volumeName) != .orderedSame, !report.cancelled {
                    do {
                        try device.renameVolume(to: label)
                        lines.append(String(localized: "Le disque s'appelle maintenant « \(label) »."))
                    } catch {
                        lines.append(String(localized: "Le disque n'a pas pu être renommé : \(error.localizedDescription)"))
                    }
                }
                lines.append(String(localized: "L'appareil peut être éjecté depuis le Finder."))
                job.lines = lines
                job.phase = .finished
            } catch {
                job.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Ramène dans la bibliothèque les changements faits sur l'appareil ; renvoie ce qui a été fait, en phrases.
    private func bringBack(_ changes: DeviceChanges, from device: Device, memory: DeviceMemory) -> [String] {
        var lines: [String] = []
        let rows = (try? catalog.rows(ofTrackIDs: changes.playlists.flatMap(\.trackIDs))) ?? [:]
        let onDevice = Set(memory.exported.map(\.trackID))
        undoManager?.beginUndoGrouping()
        for change in changes.playlists {
            let entries = change.trackIDs.compactMap { rows[$0] }
            if let id = change.playlistID, summaries[id] != nil {
                guard let current = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))),
                      let stored = try? catalog.tracks(rows: current) else { continue }
                // Les morceaux de la playlist qui ne sont pas sur l'appareil y restent, à leur place.
                var rowOf = rows
                for row in current { if let track = stored[row]?.track { rowOf[track.id] = row } }
                let merged = DeviceChanges.merged(device: change.trackIDs, library: current.compactMap { stored[$0]?.track.id },
                                                  onDevice: onDevice).compactMap { rowOf[$0] }
                guard merged != current else { continue }
                setEntries(merged, of: id, actionName: String(localized: "Récupérer depuis l'appareil"))
                lines.append(String(localized: "Playlist « \(change.name) » mise à jour comme sur l'appareil."))
            } else if let created = try? catalog.createPlaylist(named: change.name) {
                registerUndo(String(localized: "Récupérer depuis l'appareil"), created.undo)
                try? catalog.setEntries(entries, of: created.id)
                lines.append(String(localized: "Playlist « \(change.name) » créée depuis l'appareil."))
            }
        }
        undoManager?.endUndoGrouping()
        undoManager?.setActionName(String(localized: "Récupérer depuis l'appareil"))
        playlistsChanged()
        if !changes.newFiles.isEmpty {
            addFiles(changes.newFiles.map { device.root.appending(path: $0) })
            lines.append(String(localized: "\(changes.newFiles.count) morceaux ajoutés sur l'appareil sont copiés dans la bibliothèque."))
        }
        return lines
    }

    nonisolated private static func summary(of plan: SyncPlan, unavailable: Int) -> [String] {
        var lines = [
            String(localized: "\(plan.copies.count) morceaux à copier, \(plan.conversions.count) à convertir, \(plan.unchanged.count) déjà à jour."),
            String(localized: "\(plan.playlists.count) playlists copiées sur l'appareil."),
        ]
        if !plan.removals.isEmpty {
            lines.append(String(localized: "\(plan.removals.count) morceaux copiés lors de la dernière synchronisation ne sont plus demandés : leurs fichiers seront retirés de l'appareil. Les autres fichiers de l'appareil ne sont jamais touchés."))
        }
        if unavailable > 0 {
            lines.append(String(localized: "\(unavailable) morceaux ignorés : leur fichier n'est pas disponible (disque débranché ou fichier manquant)."))
        }
        return lines
    }

    nonisolated private static func result(of report: ExportReport, unavailable: Int) -> [String] {
        var lines = [String(localized: "\(report.copied) copiés, \(report.converted) convertis, \(report.unchanged) déjà à jour, \(report.removed) retirés.")]
        if report.cancelled {
            lines.append(String(localized: "Synchronisation arrêtée : ce qui est copié reste, les playlists n'ont pas été copiées."))
        }
        if unavailable > 0 {
            lines.append(String(localized: "\(unavailable) morceaux sans fichier disponible n'ont pas été copiés sur l'appareil."))
        }
        if !report.failures.isEmpty {
            let shown = report.failures.prefix(10).map { "\($0.title) : \($0.reason)" }.joined(separator: "\n• ")
            lines.append(String(localized: "Échecs :") + "\n• " + shown)
        }
        return lines
    }
}

/// La fenêtre « Synchroniser un baladeur » : l'appareil et son nom, ce qui a changé dessus, le format, ce qu'on y met.
struct DeviceSyncSheet: View {
    @Bindable var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var devices = Device.connected()
    @State private var device: Device?
    @State private var memory = DeviceMemory(name: "")
    @State private var renamesVolume = true
    @State private var changes: DeviceChanges?
    @State private var bringBack = true
    /// L'appareil dont les réglages sont affichés.
    @State private var chosenRoot: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Synchroniser un appareil").font(.title3)
            if devices.isEmpty {
                ContentUnavailableView("Aucun appareil branché", systemImage: "externaldrive",
                                       description: Text("Brancher l'appareil (ou sa carte SD) en mode stockage, puis cliquer sur Actualiser."))
            } else if let device {
                Picker("Appareil", selection: $device) {
                    ForEach(devices) { Text($0.name).tag(Optional($0)) }
                }
                if device.memory != nil {
                    Text("Appareil déjà synchronisé : ses réglages sont repris.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField("Nom", text: $memory.name, prompt: Text(device.volumeName))
                if let label = volumeLabel, label.caseInsensitiveCompare(device.volumeName) != .orderedSame {
                    Toggle("Renommer aussi le disque « \(device.volumeName) » en « \(label) »", isOn: $renamesVolume)
                }
                Toggle("Toujours considérer la bibliothèque comme l'originale", isOn: $memory.libraryIsMaster)
                    .help("Ce qui change sur l'appareil n'est jamais proposé : chaque synchronisation le remet comme la bibliothèque. Sillon ne retire toujours que ses propres fichiers.")
                if let changes, !changes.isEmpty, !memory.libraryIsMaster { changesBox(changes) }
                Picker("Format", selection: $memory.format) {
                    ForEach(ExportFormat.choices, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Copier aussi des playlists .m3u (anciens appareils)", isOn: $memory.writesM3UCopies)
                Toggle("Copier toute la bibliothèque (\(model.trackCount) morceaux)", isOn: $memory.syncsWholeLibrary)
                HStack {
                    Text(memory.syncsWholeLibrary ? "Playlists à copier" : "Playlists à copier sur l'appareil").font(.headline)
                    Spacer()
                    Button("Tout sélectionner") { memory.syncedPlaylistIDs = model.exportablePlaylists.map(\.id) }
                    Button("Aucune") { memory.syncedPlaylistIDs = [] }
                }
                List(model.exportablePlaylists, id: \.id) { playlist in
                    Toggle(playlist.name, isOn: Binding(
                        get: { memory.syncedPlaylistIDs.contains(playlist.id) },
                        set: { isOn in
                            memory.syncedPlaylistIDs.removeAll { $0 == playlist.id }
                            if isOn { memory.syncedPlaylistIDs.append(playlist.id) }
                        }))
                }
                .frame(minHeight: 200)
                Text("La musique va dans le dossier Music de l'appareil, rangée par artiste et album ; les playlists à sa racine, et dans « _explaylist_data » pour les Shanling (menu Playlist → Importer). Sillon ne retire jamais un fichier qu'il n'a pas mis lui-même.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Actualiser") { devices = Device.connected(); choose(devices.first) }
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Synchroniser") { start() }
                    .keyboardShortcut(.defaultAction).prominentButton()
                    .disabled(device == nil || (memory.syncedPlaylistIDs.isEmpty && !memory.syncsWholeLibrary)
                              || model.deviceSyncJob?.isRunning == true)
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 300)
        .onAppear { choose(devices.first) }
        .onChange(of: device) { _, new in if new?.root != chosenRoot { choose(new) } }
        .onChange(of: memory.libraryIsMaster) { _, isMaster in
            // Décoché : on regarde maintenant ce qui a changé sur le baladeur.
            if !isMaster, changes == nil, let device, let known = device.memory { scanChanges(on: device, memory: known) }
        }
    }

    /// Le nom de disque tiré du nom choisi ; `nil` s'il n'en reste rien.
    private var volumeLabel: String? {
        let label = Device.volumeLabel(for: memory.name)
        return label.isEmpty ? nil : label
    }

    private func changesBox(_ changes: DeviceChanges) -> some View {
        GroupBox("Changé sur l'appareil depuis la dernière synchronisation") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(changes.playlists.prefix(8)) { change in
                    Text(change.playlistID == nil
                         ? "Playlist « \(change.name) » créée sur l'appareil (\(change.trackIDs.count) morceaux)"
                         : "Playlist « \(change.name) » modifiée (\(change.trackIDs.count) morceaux)")
                }
                if changes.playlists.count > 8 {
                    Text("et \(changes.playlists.count - 8) autres playlists")
                }
                if !changes.newFiles.isEmpty {
                    Text("\(changes.newFiles.count) morceaux ajoutés hors de Sillon")
                }
                Picker("", selection: $bringBack) {
                    Text("Récupérer ces changements dans la bibliothèque").tag(true)
                    Text("Garder la bibliothèque telle quelle (ses playlists seront copiées sur l'appareil)").tag(false)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text("Les notes et les compteurs d'écoute ne reviennent pas : l'appareil les garde dans un format qu'il ne partage pas.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private func start() {
        guard let device else { return }
        var memory = memory
        memory.name = memory.name.trimmingCharacters(in: .whitespaces)
        if memory.name.isEmpty { memory.name = device.volumeName }
        let label = renamesVolume ? volumeLabel : nil
        let decision = memory.libraryIsMaster ? nil
            : changes.flatMap { $0.isEmpty ? nil : DeviceChangeDecision(changes: $0, bringBack: bringBack) }
        dismiss()
        model.startDeviceSync(device, memory: memory, decision: decision, volumeLabel: label)
        openWindow(id: DeviceSyncWindow.id)
    }

    /// Relit la mémoire de l'appareil choisi (un appareil déjà vu garde ses réglages), puis cherche ce qui y a changé.
    private func choose(_ new: Device?) {
        chosenRoot = new?.root
        if device != new { device = new }
        changes = nil
        guard let new else { return }
        memory = new.memory ?? DeviceMemory(name: new.volumeName)
        // Seul un appareil déjà synchronisé a une version de référence à laquelle se comparer. Si la bibliothèque
        // est toujours l'originale, inutile de chercher.
        guard let known = new.memory, !known.libraryIsMaster else { return }
        scanChanges(on: new, memory: known)
    }

    private func scanChanges(on device: Device, memory: DeviceMemory) {
        Task {
            let found = await Task.detached { DeviceChanges.scan(root: device.root, memory: memory) }.value
            if self.device == device { changes = found }
        }
    }
}

/// La petite fenêtre où se suit une synchronisation : le plan, le feu vert, la copie, le bilan.
struct DeviceSyncWindow: View {
    static let id = "deviceSync"
    let model: LibraryModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let job = model.deviceSyncJob {
                Text("Appareil « \(job.memory.name) »").font(.title3)
                switch job.phase {
                case .preparing:
                    ProgressView("Lecture des fichiers…")
                    lines(job)
                    HStack {
                        Spacer()
                        Button("Annuler", role: .cancel) { close(job) }
                    }
                case .ready:
                    lines(job)
                    HStack {
                        Spacer()
                        Button("Annuler", role: .cancel) { close(job) }
                            .keyboardShortcut(.cancelAction)
                        Button("Synchroniser") { model.confirmDeviceSync(job) }
                            .keyboardShortcut(.defaultAction).prominentButton()
                    }
                case .copying:
                    ProgressView(value: Double(job.done), total: Double(max(job.total, 1))) {
                        Text("Copie vers l'appareil… \(job.done) / \(job.total)").monospacedDigit()
                    }
                    Text(throughputText(bytes: job.written, since: job.copyStarted))
                        .monospacedDigit()
                    Text("Sillon reste utilisable. Ne pas débrancher l'appareil avant la fin.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Arrêter") { job.task?.cancel() }
                    }
                case .finished:
                    lines(job)
                    HStack {
                        Spacer()
                        Button("Fermer") { close(job) }.keyboardShortcut(.defaultAction).prominentButton()
                    }
                case .failed(let message):
                    Text("La synchronisation n'a pas pu se faire : \(message)")
                    HStack {
                        Spacer()
                        Button("Fermer") { close(job) }.keyboardShortcut(.defaultAction).prominentButton()
                    }
                }
            } else {
                Text("Aucune synchronisation en cours.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func lines(_ job: DeviceSyncJob) -> some View {
        ForEach(Array(job.lines.enumerated()), id: \.offset) { _, line in
            Text(line).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func close(_ job: DeviceSyncJob) {
        job.task?.cancel()
        model.deviceSyncJob = nil
        dismissWindow(id: Self.id)
    }
}

/// Le débit affiché sous une barre de progression : « Débit : 12,4 Mo/s ».
func throughputText(bytes: Int64, since start: ContinuousClock.Instant?) -> String {
    guard let start, bytes > 0 else { return String(localized: "Vitesse : calcul en cours…") }
    let seconds = max((ContinuousClock.now - start) / .seconds(1), 0.1)
    let rate = ByteCountFormatter.string(fromByteCount: Int64(Double(bytes) / seconds), countStyle: .file)
    return String(localized: "Vitesse : \(rate)/s")
}

/// « Synchroniser un baladeur… » : une synchronisation en cours se retrouve dans sa fenêtre.
struct DeviceSyncMenuButton: View {
    let model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Synchroniser un appareil…") {
            if model.deviceSyncJob?.isRunning == true {
                openWindow(id: DeviceSyncWindow.id)
            } else {
                model.isShowingDeviceSync = true
            }
        }
    }
}
