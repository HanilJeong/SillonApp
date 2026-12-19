import AppKit
import SwiftUI
import SillonCore

extension ConversionTarget {
    var label: String {
        switch self {
        case .cdj: String(localized: "Compatible CDJ (AIFF)")
        case .aiff: "AIFF"
        case .wav: "WAV"
        case .flac: "FLAC"
        case .alac: String(localized: "Apple Lossless (ALAC)")
        case .mp3: "MP3"
        case .aac: "AAC"
        }
    }

    var detail: String {
        switch self {
        case .cdj: String(localized: "Lisible par toutes les CDJ et XDJ, jusqu'à la CDJ-2000 d'origine : AIFF à 44,1 ou 48 kHz, 16 ou 24 bits, choisis automatiquement. Les MP3 et AAC, que ces lecteurs lisent déjà, sont copiés tels quels.")
        case .aiff, .wav: String(localized: "Sans perte, non compressé : lisible partout (logiciels de son, moteurs de jeu, vidéo).")
        case .flac, .alac: String(localized: "Sans perte, compressé : environ deux fois plus léger qu'un AIFF, le même son.")
        case .mp3, .aac: String(localized: "Avec perte : bien plus léger, mais une partie du son est retirée pour de bon.")
        }
    }
}

extension ConversionSettings {
    /// Les réglages retenus d'une fois sur l'autre ; à défaut, ceux de l'ancien choix de format (« MP3 320 »…).
    static func stored(_ text: String) -> ConversionSettings {
        if let data = text.data(using: .utf8), let settings = try? JSONDecoder().decode(ConversionSettings.self, from: data) {
            return settings
        }
        switch UserDefaults.standard.string(forKey: "conversionTarget") {
        case "mp3_320": return ConversionSettings(target: .mp3)
        case "mp3_v0": return ConversionSettings(target: .mp3, mp3Bitrate: 0)
        case "aac_256": return ConversionSettings(target: .aac)
        case let raw?: return ConversionSettings(target: ConversionTarget(rawValue: raw) ?? .cdj)
        case nil: return ConversionSettings(target: .cdj)
        }
    }

    var storedText: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

/// Des fichiers à convertir, en attente du format et du dossier.
struct ConversionRequest: Identifiable {
    let id = UUID()
    /// Le fichier, et les infos du catalogue pour un morceau de la bibliothèque.
    let items: [(file: URL, track: Track?)]
    /// Le morceau du catalogue de chaque fichier (`nil` pour un fichier pris dans le Finder), dans le même ordre.
    var rows: [Int64?] = []
    /// Morceaux choisis dont le fichier n'est pas disponible (disque débranché, fichier manquant).
    let unavailable: Int
    /// Le format et la destination proposés à l'ouverture (par une IA), à la place des derniers choisis.
    var suggestedTarget: ConversionTarget?
    var suggestsReplacing = false

    /// Tous les fichiers sont des morceaux de la bibliothèque : ils peuvent y être remplacés par leur version convertie.
    var canReplaceInLibrary: Bool { !items.isEmpty && rows.count == items.count && rows.allSatisfy { $0 != nil } }
}

extension LibraryModel {
    /// Le dossier proposé la première fois : à côté du dossier « À importer », pas dedans.
    var defaultConversionFolder: URL {
        inboxFolder.deletingLastPathComponent().appending(path: "Conversions", directoryHint: .isDirectory)
    }

    /// Prépare la conversion de morceaux de la bibliothèque.
    func requestConversion(of rows: [Int64], target: ConversionTarget? = nil, replacing: Bool = false) {
        guard !rows.isEmpty else { return }
        let stored = (try? catalog.tracks(rows: rows)) ?? [:]
        let found = rows.compactMap { row in stored[row].map { (row: row, file: url(for: $0.file), track: $0.track) } }
        let available = found.filter { $0.file != nil }
        conversionRequest = ConversionRequest(items: available.map { ($0.file!, $0.track) }, rows: available.map(\.row),
                                              unavailable: found.count - available.count,
                                              suggestedTarget: target, suggestsReplacing: replacing)
    }

    /// Prépare la conversion de fichiers ou de dossiers pris dans le Finder, comme dans XLD.
    func chooseFilesToConvert() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choisir des fichiers son ou des dossiers à convertir.")
        panel.prompt = String(localized: "Choisir")
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var files: [URL] = []
        for url in panel.urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let found = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                    .compactMap { $0 as? URL } ?? []
                files += found.filter { BatchConverter.readableExtensions.contains($0.pathExtension.lowercased()) }
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else if BatchConverter.readableExtensions.contains(url.pathExtension.lowercased()) {
                files.append(url)
            }
        }
        guard !files.isEmpty else {
            notice = Notice(title: String(localized: "Rien à convertir"),
                            message: String(localized: "Aucun fichier son lisible dans ce choix."))
            return
        }
        conversionRequest = ConversionRequest(items: files.map { ($0, nil) }, unavailable: 0)
    }

    /// Un dossier où le convertisseur ne doit pas écrire : celui d'un disque de la bibliothèque, que Sillon range lui-même.
    func isInsideLibrary(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return availableLocations.values.contains { path.hasPrefix($0.standardizedFileURL.resolvingSymlinksInPath().path + "/") }
    }

    /// Convertit les fichiers quatre à la fois. `folder` : là où les ranger, puis le dossier s'ouvre dans le Finder ;
    /// `nil` : chaque morceau de la bibliothèque est remplacé par sa version convertie (l'ancien fichier part dans l'archive).
    func convert(_ request: ConversionRequest, settings: ConversionSettings, in folder: URL?) {
        let items = request.items, rows = request.rows, unavailable = request.unavailable
        let replacing = folder == nil
        guard !replacing || request.canReplaceInLibrary else { return }
        let destination = location(forReplacing: replacing)
        guard !replacing || destination != nil else { return }
        let outputFolder = folder ?? FileManager.default.temporaryDirectory.appending(path: "Sillon-conversion-\(UUID().uuidString)")
        let locations = availableLocations
        let trackIDs = items.compactMap { $0.track?.id }
        let label = String(localized: "Conversion…")
        run(label, { [catalog] _ in
            defer { if replacing { try? FileManager.default.removeItem(at: outputFolder) } }
            let jobs = BatchConverter.plan(items, target: settings.target, folder: outputFolder)
            var results: [Int: ConversionResult] = [:]
            var failures: [String] = []
            var done = 0
            await withTaskGroup(of: (Int, Result<ConversionResult, Error>).self) { group in
                var pending = jobs.enumerated().makeIterator()
                func addNext() {
                    guard let (index, job) = pending.next() else { return }
                    group.addTask(priority: .userInitiated) {
                        do { return (index, .success(try await BatchConverter.run(job, settings: settings))) } catch { return (index, .failure(error)) }
                    }
                }
                for _ in 0..<4 { addNext() }
                for await (index, result) in group {
                    done += 1
                    switch result {
                    case .success(let result): results[index] = result
                    case .failure(let error):
                        failures.append("\(jobs[index].track?.title ?? jobs[index].source.lastPathComponent) : \(error.localizedDescription)")
                    }
                    let progress = "\(label) \(done) / \(jobs.count)"
                    Task { @MainActor in if self.activity != nil { self.activity = progress } }
                    addNext()
                }
            }
            let converted = results.values.count { $0.outcome == .converted }
            let copied = results.values.count { $0.outcome == .copied }
            var lines: [String] = []

            if let folder {
                if !results.isEmpty { await MainActor.run { _ = NSWorkspace.shared.open(folder) } }
                lines.append(String(localized: "\(converted) convertis, \(copied) copiés tels quels (déjà dans ce format), dans « \(folder.lastPathComponent) »."))
            } else if let (location, libraryFolder) = destination {
                // Un fichier copié tel quel est déjà dans le bon format : rien à remplacer.
                var usedPaths = try catalog.usedPaths(in: location.id)
                var replaced = 0
                var left: [String] = []
                for (index, result) in results.sorted(by: { $0.key < $1.key }) where result.outcome == .converted {
                    guard let row = rows[index] else { continue }
                    do {
                        let done = try await FileReplacement.replace(rows: [row], with: result.file, convertForCDJ: false, into: libraryFolder,
                                                                     location: location, catalog: catalog, locations: locations, usedPaths: &usedPaths)
                        replaced += 1
                        left += done.oldFilesLeft
                    } catch {
                        failures.append("\(items[index].track?.title ?? result.file.lastPathComponent) : \(error.localizedDescription)")
                    }
                }
                if left.isEmpty {
                    lines.append(String(localized: "\(replaced) morceaux remplacés par leur version convertie ; les anciens fichiers sont dans le dossier « Archive » de la bibliothèque."))
                } else {
                    lines.append(String(localized: "\(replaced) morceaux remplacés par leur version convertie."))
                    lines.append(LibraryModel.oldFilesLeftLine(left))
                }
                if copied > 0 { lines.append(String(localized: "\(copied) étaient déjà dans ce format : inchangés.")) }
            }
            if unavailable > 0 {
                lines.append(String(localized: "\(unavailable) morceaux sans fichier disponible n'ont pas été convertis."))
            }
            if !failures.isEmpty {
                lines.append(String(localized: "Échecs :") + "\n• " + failures.prefix(10).joined(separator: "\n• "))
            }
            return Notice(title: String(localized: "Conversion terminée"), message: lines.joined(separator: "\n\n"))
        }, failureTitle: {
            String(localized: "Conversion impossible")
        }, completion: { [self] in
            guard replacing else { return }
            artwork.forget(trackIDs)
            artworkVersion += 1
            player.refreshCover()
        })
    }

    /// Le disque où ranger les fichiers qui remplacent des morceaux.
    private func location(forReplacing replacing: Bool) -> (MusicLocation, URL)? {
        replacing ? locationForNewMusic() : nil
    }
}

/// La fenêtre « Convertir » : le format, ses réglages, ce qu'il faut savoir avant, et où vont les fichiers.
struct ConverterSheet: View {
    let request: ConversionRequest
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("conversionSettings") private var storedSettings = ""
    @AppStorage("conversionFolder") private var folderPath = ""
    @State private var settings = ConversionSettings(target: .cdj)
    @State private var replaceInLibrary = false
    @State private var showsAdvanced = false
    /// Le codage et la qualité de chaque fichier, lus à l'ouverture : pour les avertissements.
    @State private var sources: [(codec: AudioCodec, quality: AudioQuality)] = []
    /// Les morceaux choisis qui portent des cues rekordbox : à signaler avant de remplacer leurs fichiers.
    @State private var cueTracks = 0

    private var folder: URL {
        folderPath.isEmpty ? model.defaultConversionFolder : URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.items.count == 1 ? "Convertir 1 fichier" : "Convertir \(request.items.count) fichiers").font(.title3)
            if request.unavailable > 0 {
                Text("\(request.unavailable) morceaux choisis n'ont pas de fichier disponible (disque débranché ou fichier manquant) : ils sont ignorés.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Format", selection: $settings.target) {
                ForEach(ConversionTarget.allCases) { Text($0.label).tag($0) }
            }
            Text(settings.target.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GroupBox { formatSettings.padding(6) }
            DisclosureGroup("Avancé", isExpanded: $showsAdvanced) {
                Toggle("Réencoder aussi les fichiers déjà dans ce format", isOn: $settings.reencodeSameFormat)
                    .padding(.top, 4)
                Text("Sinon ils sont copiés tels quels : réencoder un fichier avec perte l'abîme encore.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            destination
            HStack {
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replaceInLibrary ? "Convertir et remplacer" : "Convertir") {
                    storedSettings = settings.storedText
                    model.convert(request, settings: settings, in: replaceInLibrary ? nil : folder)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).prominentButton()
                .disabled(request.items.isEmpty || (!replaceInLibrary && model.isInsideLibrary(folder)))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            settings = .stored(storedSettings)
            if let target = request.suggestedTarget { settings.target = target }
            replaceInLibrary = request.suggestsReplacing && request.canReplaceInLibrary
        }
        .task {
            cueTracks = (try? model.catalog.cueTrackCount(rows: request.rows.compactMap { $0 })) ?? 0
            let files = request.items.map(\.file)
            sources = await Task.detached(priority: .userInitiated) {
                files.compactMap { file in
                    guard let quality = try? AudioQuality(file: file), let codec = AudioCodec(file: file, quality: quality) else { return nil }
                    return (codec, quality)
                }
            }.value
        }
    }

    /// Les réglages du format choisi.
    @ViewBuilder private var formatSettings: some View {
        switch settings.target {
        case .cdj:
            Text("Fréquence d'échantillonnage et profondeur de bits choisies automatiquement, pour que toutes les CDJ le lisent.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        case .mp3:
            Picker("Débit binaire", selection: mp3Choice) {
                ForEach([320, 256, 192, 128], id: \.self) { Text("\($0) kbps (constant)").tag($0) }
                Divider()
                Text("Variable V0 (≈ 245 kbps, la meilleure)").tag(-0)
                Text("Variable V2 (≈ 190 kbps)").tag(-2)
                Text("Variable V4 (≈ 165 kbps)").tag(-4)
            }
            lossyRatePicker
        case .aac:
            Picker("Débit binaire", selection: $settings.aacBitrate) {
                ForEach([320, 256, 192, 128], id: \.self) { Text("\($0) kbps").tag($0) }
            }
            lossyRatePicker
        case .aiff, .wav, .flac, .alac:
            Picker("Profondeur de bits", selection: $settings.bitDepth) {
                Text("Comme l'original").tag(Int?.none)
                Text("16 bits").tag(Int?.some(16))
                Text("24 bits").tag(Int?.some(24))
            }
            Picker("Fréquence d'échantillonnage", selection: $settings.sampleRate) {
                Text("Comme l'original").tag(Double?.none)
                ForEach([44_100.0, 48_000, 88_200, 96_000], id: \.self) { Text(FileText.sampleRate($0)).tag(Double?.some($0)) }
            }
        }
    }

    private var lossyRatePicker: some View {
        Picker("Fréquence d'échantillonnage", selection: $settings.sampleRate) {
            Text("Comme l'original (44,1 ou 48 kHz)").tag(Double?.none)
            Text(FileText.sampleRate(44_100)).tag(Double?.some(44_100))
            Text(FileText.sampleRate(48_000)).tag(Double?.some(48_000))
        }
    }

    /// Un seul choix pour le débit MP3 : un nombre positif pour le débit constant, -0, -2, -4 pour V0, V2, V4.
    private var mp3Choice: Binding<Int> {
        Binding {
            settings.mp3Bitrate == 0 ? -settings.mp3Quality : settings.mp3Bitrate
        } set: { value in
            if value > 0 {
                settings.mp3Bitrate = value
            } else {
                settings.mp3Bitrate = 0
                settings.mp3Quality = -value
            }
        }
    }

    /// Ce qu'il faut savoir avant de convertir : rien n'est interdit, mais tout est dit.
    private var warnings: [String] {
        var lines: [String] = []
        let target = settings.target
        let fake = sources.count { BatchConverter.isFakeLossless(codec: $0.codec, target: target) }
        if fake > 0 {
            lines.append(fake == 1
                ? String(localized: "1 fichier est avec perte (MP3, AAC) : en \(target.label), il sera plus gros sans sonner mieux. Le son perdu ne revient pas (faux sans perte). Utile seulement si un logiciel exige ce format.")
                : String(localized: "\(fake) fichiers sont avec perte (MP3, AAC) : en \(target.label), ils seront plus gros sans sonner mieux. Le son perdu ne revient pas (faux sans perte). Utile seulement si un logiciel exige ce format."))
        }
        if !target.isLossless {
            let lossless = sources.count { $0.codec.isLossless }
            if lossless > 0 {
                lines.append(lossless == 1
                    ? String(localized: "Perte irréversible : 1 fichier sans perte deviendra un \(target.label). Une partie du son est retirée pour de bon ; conserver l'original.")
                    : String(localized: "Perte irréversible : \(lossless) fichiers sans perte deviendront des \(target.label). Une partie du son est retirée pour de bon ; conserver les originaux."))
            }
            let sameCodec: AudioCodec = target == .mp3 ? .mp3 : .aac
            let reencoded = sources.count { !$0.codec.isLossless && ($0.codec != sameCodec || settings.reencodeSameFormat) }
            if reencoded > 0 {
                lines.append(reencoded == 1
                    ? String(localized: "1 fichier avec perte sera réencodé : chaque réencodage abîme encore un peu le son.")
                    : String(localized: "\(reencoded) fichiers avec perte seront réencodés : chaque réencodage abîme encore un peu le son."))
            }
        }
        if let rate = settings.sampleRate, target != .cdj, sources.contains(where: { $0.quality.sampleRate > 0 && $0.quality.sampleRate < rate }) {
            lines.append(String(localized: "Une fréquence plus haute que celle de l'original n'ajoute aucun détail, seulement du poids."))
        }
        if let depth = settings.bitDepth, target.isLossless, sources.contains(where: { $0.codec.isLossless && $0.quality.bitDepth < depth }) {
            lines.append(String(localized: "Passer de 16 à 24 bits n'ajoute aucun détail, seulement du poids."))
        }
        if replaceInLibrary, !target.isLossless || fake > 0 {
            lines.append(String(localized: "Les morceaux de la bibliothèque seront remplacés par ces fichiers ; les anciens restent dans le dossier « Archive »."))
        }
        if replaceInLibrary, cueTracks > 0 {
            lines.append(cueTracks == 1
                ? String(localized: "1 morceau a des cues rekordbox. Ils sont gardés, mais la version convertie peut commencer un peu plus tôt ou plus tard : leurs positions sont à vérifier.")
                : String(localized: "\(cueTracks) morceaux ont des cues rekordbox. Ils sont gardés, mais la version convertie peut commencer un peu plus tôt ou plus tard : leurs positions sont à vérifier."))
        }
        return lines
    }

    /// Où vont les fichiers convertis : un dossier, ou à la place des morceaux dans la bibliothèque.
    @ViewBuilder private var destination: some View {
        if request.canReplaceInLibrary {
            Picker("Destination", selection: $replaceInLibrary) {
                Text("Ranger les fichiers convertis dans un dossier").tag(false)
                Text("Remplacer les morceaux dans la bibliothèque").tag(true)
            }
            .pickerStyle(.radioGroup)
        }
        if replaceInLibrary {
            Text("Chaque morceau garde ses playlists, sa note, ses compteurs et sa pochette. L'ancien fichier part dans le dossier « Archive » de la bibliothèque.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            HStack {
                Text("Dossier :")
                Text(folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button("Choisir…", action: chooseFolder)
            }
            Text("Les informations, le BPM, la tonalité et les pochettes suivent les fichiers. Les originaux ne sont pas touchés, et les fichiers convertis n'entrent pas dans la bibliothèque.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.isInsideLibrary(folder) {
                Text("Ce dossier fait partie de la bibliothèque, que Sillon range lui-même : en choisir un autre.")
                    .font(.callout).foregroundStyle(.red)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choisir le dossier où ranger les fichiers convertis.")
        panel.prompt = String(localized: "Choisir")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { folderPath = url.path(percentEncoded: false) }
    }
}
