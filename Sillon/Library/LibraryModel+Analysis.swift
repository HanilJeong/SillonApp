import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    // MARK: - Analyse du son

    /// Analyse en arrière-plan les morceaux qui ne l'ont pas encore été : deux à la fois, à la
    /// priorité la plus basse, pour ne jamais gêner la lecture. S'arrête quand tout est analysé.
    func analyzeLibrary() {
        analysisBacklog = (try? catalog.analysisBacklog()) ?? 0
        analysisTotal = (try? catalog.analysableCount()) ?? 0
        // En pause, seuls les morceaux demandés un à un (« Analyser le son ») passent.
        guard analysisTask == nil, !isReadOnly, !isAnalysisPaused || !analysisPriority.isEmpty, analysisBacklog > 0, !availableLocations.isEmpty else { return }
        let locations = availableLocations
        analysisStarted = .now
        analysisDoneSinceStart = 0
        analysisBytesSinceStart = 0
        analysisTask = Task { [catalog] in
            var lastRefresh = ContinuousClock.now
            while !Task.isCancelled {
                if isAnalysisPaused && analysisPriority.isEmpty { break }
                let batch = (try? catalog.tracksToAnalyze(in: Set(locations.keys), excluding: analysisSkipped, limit: 8)) ?? []
                guard !batch.isEmpty else { break }
                let names = (try? catalog.tracks(rows: batch.map(\.row))) ?? [:]
                await withTaskGroup(of: (Int64, Bool, Int64).self) { group in
                    var pending = batch.makeIterator()
                    /// Lance l'analyse suivante, en prenant d'abord les morceaux demandés ; rend son morceau.
                    @MainActor func addNext() -> Int64? {
                        // En pause : les morceaux en cours finissent, rien de neuf ne part.
                        if Task.isCancelled { return nil }
                        while let row = analysisPriority.popLast() {
                            guard analysisInProgress[row] == nil, (try? catalog.isAnalyzed(row: row)) == false,
                                  let file = try? catalog.tracks(rows: [row])[row]?.file,
                                  let folder = locations[file.locationID] else { continue }
                            group.addTask(priority: .userInitiated) {
                                Self.analyzeCounting(folder.appending(path: file.path), row: row, catalog: catalog)
                            }
                            return row
                        }
                        if isAnalysisPaused { return nil }
                        // Un morceau de ce lot a pu être analysé entre-temps, à la demande.
                        while let (row, file) = pending.next() {
                            guard analysisInProgress[row] == nil, (try? catalog.isAnalyzed(row: row)) == false,
                                  let folder = locations[file.locationID] else { continue }
                            group.addTask(priority: .background) {
                                Self.analyzeCounting(folder.appending(path: file.path), row: row, catalog: catalog)
                            }
                            return row
                        }
                        return nil
                    }
                    markAnalyzing(addNext(), names: names)
                    markAnalyzing(addNext(), names: names)
                    for await (row, found, bytes) in group {
                        analysisInProgress[row] = nil
                        if found {
                            analysisBacklog -= 1
                            analysisDoneSinceStart += 1
                            analysisBytesSinceStart += bytes
                        } else {
                            analysisSkipped.insert(row)
                        }
                        if row == player.currentRow { player.loadWaveform() }
                        mix.analysisFinished(row)
                        markAnalyzing(addNext(), names: names)
                    }
                }
                // Les nouveaux BPM apparaissent dans le tableau, sans le redessiner sans cesse.
                if ContinuousClock.now - lastRefresh > .seconds(3) {
                    analysisResultsChanged()
                    lastRefresh = .now
                }
            }
            analysisResultsChanged()
            analysisBacklog = (try? catalog.analysisBacklog()) ?? 0
            if !Task.isCancelled {
                analysisTask = nil
                analysisInProgress = [:]
                analysisStarted = nil
            }
        }
    }

    /// Met l'analyse en pause : les morceaux en cours finissent, puis plus rien ne part jusqu'à la reprise.
    func pauseAnalysis() {
        isAnalysisPaused = true
        analysisTask?.cancel()
        analysisTask = nil
        analysisInProgress = [:]
        analysisStarted = nil
    }

    /// Reprend l'analyse là où elle s'était arrêtée, en réessayant les fichiers restés introuvables
    /// (un disque a pu être rebranché entre-temps).
    func resumeAnalysis() {
        isAnalysisPaused = false
        analysisSkipped = []
        analyzeLibrary()
    }

    /// Remet toute la bibliothèque dans la file de l'analyse, après confirmation : c'est long.
    /// Les BPM et les grilles corrigés à la main sont gardés.
    func reanalyzeLibrary() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Réanalyser toute la bibliothèque ?")
        alert.informativeText = String(localized: "Les \(analysisTotal) morceaux dont le fichier a été retrouvé repassent par l'analyse, en arrière-plan : cela peut prendre des heures. Les résultats actuels restent affichés en attendant, et les BPM et grilles corrigés à la main sont gardés.")
        alert.addButton(withTitle: String(localized: "Tout réanalyser"))
        alert.addButton(withTitle: String(localized: "Annuler"))
        guard alert.runModal() == .alertFirstButtonReturn, (try? catalog.requestFullAnalysis()) != nil else { return }
        contentVersion += 1
        resumeAnalysis()
    }

    /// De nouveaux résultats d'analyse : le tableau se redessine, et la liste « Contrôle qualité » se met à jour.
    private func analysisResultsChanged() {
        contentVersion += 1
        // Le BPM et la tonalité trouvés vont dans le fichier (seulement s'ils ont changé).
        writePendingTags()
        let count = (try? catalog.qualityIssueCount()) ?? qualityIssueCount
        if count != qualityIssueCount {
            qualityIssueCount = count
            if selection == .quality { refresh(sameList: true) }
        }
        // Une playlist intelligente peut dépendre du BPM, de la tonalité ou de la qualité.
        if isShowingSmartPlaylist { refresh(sameList: true) }
    }

    /// Affiche le contrôle qualité d'un morceau : ce qui ne va pas, et ce qu'on peut faire.
    func showQuality(of row: Int64) {
        guard let stored = try? catalog.tracks(rows: [row])[row] else { return }
        let report = try? catalog.qualityReport(row: row)
        notice = QualityText.notice(for: stored, report: report)
    }

    /// Note qu'un morceau est en cours d'analyse, pour la fenêtre de progression.
    private func markAnalyzing(_ row: Int64?, names: [Int64: StoredTrack]) {
        guard let row else { return }
        let stored = names[row] ?? (try? catalog.tracks(rows: [row])[row])
        analysisInProgress[row] = stored.map { Self.displayName(of: $0.track) } ?? ""
    }

    /// « Analyser le son » : analyse ou réanalyse les morceaux `rows`, avant le reste de la file.
    /// Un BPM ou une grille corrigés à la main sont gardés.
    func analyze(_ rows: [Int64]) {
        let stored = (try? catalog.tracks(rows: rows)) ?? [:]
        let reachable = rows.filter { row in stored[row]?.file.map { availableLocations[$0.locationID] != nil } ?? false }
        guard !reachable.isEmpty else {
            notice = Notice(title: String(localized: "Rien à analyser"),
                            message: String(localized: "Le fichier de ces morceaux est introuvable ou sur un disque débranché."))
            return
        }
        try? catalog.requestAnalysis(rows: reachable)
        analysisSkipped.subtract(reachable)
        // Une pile : la dernière demande passe en premier, dans l'ordre de la sélection.
        let waiting = Set(analysisPriority)
        analysisPriority += reachable.filter { !waiting.contains($0) }.reversed()
        contentVersion += 1
        if analysisTask == nil {
            analyzeLibrary()
        } else {
            analysisBacklog = (try? catalog.analysisBacklog()) ?? analysisBacklog
        }
    }

    /// « Artiste — Titre », ou le titre seul.
    static func displayName(of track: Track) -> String {
        guard let artist = track.artist?.trimmingCharacters(in: .whitespaces), !artist.isEmpty else { return track.title }
        return "\(artist) — \(track.title)"
    }

    /// Analyse tout de suite le morceau `row` (celui qu'on vient de lancer), pour afficher sa forme d'onde.
    func analyzeNow(_ row: Int64) {
        guard (try? catalog.isAnalyzed(row: row)) == false,
              let stored = try? catalog.tracks(rows: [row])[row], let url = url(for: stored.file) else { return }
        let trackID = stored.track.id
        Task { [catalog] in
            // Le résultat n'est rangé que sur le même morceau : la bibliothèque a pu être remplacée pendant l'analyse.
            let found = await Task.detached(priority: .userInitiated) { Self.analyze(url, row: row, catalog: catalog, trackID: trackID) }.value
            guard found else { return }
            analysisBacklog = max(0, analysisBacklog - 1)
            analysisResultsChanged()
            if row == player.currentRow { player.loadWaveform() }
            mix.analysisFinished(row)
        }
    }

    /// Analyse un fichier et range le résultat. Faux si le fichier est introuvable : rien n'est enregistré.
    /// Analyse un morceau ; rend aussi la taille de son fichier, pour le débit.
    nonisolated private static func analyzeCounting(_ url: URL, row: Int64, catalog: Catalog) -> (Int64, Bool, Int64) {
        let found = analyze(url, row: row, catalog: catalog)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return (row, found, size)
    }

    nonisolated private static func analyze(_ url: URL, row: Int64, catalog: Catalog, trackID: Track.ID? = nil) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        // Un fichier illisible est noté comme analysé, sans résultat, pour ne pas réessayer sans fin.
        try? catalog.saveAnalysis(try? TrackAnalyzer.analyze(url), row: row, ifTrack: trackID)
        return true
    }

    /// Double ou divise par deux le BPM des morceaux : l'analyse a trouvé la moitié ou le double du tempo.
    func multiplyBPM(of rows: [Int64], by factor: Double) {
        // Aucun BPM dans la sélection : rien n'a changé, on le fait entendre.
        let wasEdited = (try? catalog.bpmEdited(rows: rows)) ?? [:]
        guard let old = try? catalog.multiplyBPM(rows: rows, by: factor), !old.isEmpty else { return NSSound.beep() }
        registerUndo(ofBPM: old, edited: wasEdited)
        bpmChanged(Array(old.keys))
    }

    /// `edited` : l'état « corrigé à la main » à remettre avec les valeurs (absent : corrigé).
    private func registerUndo(ofBPM values: [Int64: Double], edited: [Int64: Bool] = [:]) {
        undoManager?.registerUndo(withTarget: self) { model in
            let current = (try? model.catalog.bpmEdited(rows: Array(values.keys))) ?? [:]
            guard let redo = try? model.catalog.setBPM(values, edited: edited) else { return }
            model.registerUndo(ofBPM: redo, edited: current)
            model.bpmChanged(Array(redo.keys))
        }
        undoManager?.setActionName(String(localized: "Modifier le BPM"))
    }

    private func bpmChanged(_ rows: [Int64]) {
        contentVersion += 1
        if sortKey == .bpm { refresh(sameList: true) }
        // Une platine qui a chargé le morceau prend le nouveau BPM (Sync, boucles, écho), comme après une analyse.
        for row in rows { mix.analysisFinished(row) }
        writePendingTags()
    }
}

/// Les corrections de BPM proposées : l'analyse se trompe d'un rapport simple (double, moitié, 4/3…).
/// « Ce BPM est juste » garde le BPM et le retient comme vérifié (il n'est plus signalé).
enum BPMCorrection: String, CaseIterable {
    case double, half, threeQuarters, fourThirds, twoThirds, threeHalves, confirm

    var factor: Double {
        switch self {
        case .double: 2
        case .half: 0.5
        case .threeQuarters: 0.75
        case .fourThirds: 4.0 / 3
        case .twoThirds: 2.0 / 3
        case .threeHalves: 1.5
        case .confirm: 1
        }
    }

    var title: String {
        switch self {
        case .double: String(localized: "× 2 (le double)")
        case .half: String(localized: "÷ 2 (la moitié)")
        case .threeQuarters: String(localized: "× 3/4 (ex. 140 → 105)")
        case .fourThirds: String(localized: "× 4/3 (ex. 105 → 140)")
        case .twoThirds: String(localized: "× 2/3 (ex. 174 → 116)")
        case .threeHalves: String(localized: "× 3/2 (ex. 116 → 174)")
        case .confirm: String(localized: "Ce BPM est juste")
        }
    }
}
