import AppKit
import Foundation
import SillonCore

/// Les fichiers modifiés dans un autre logiciel (rekordbox, un éditeur de tags, le Finder) : Sillon le remarque, montre
/// les différences, et l'utilisateur décide. Rien n'est appliqué sans son clic, dans un sens comme dans l'autre.
extension LibraryModel {

    // MARK: - Comparer

    /// Avant d'écrire les infos en attente (disque branché, lancement) : compare d'abord les fichiers qui les attendent,
    /// pour qu'un fichier changé ailleurs ne reçoive pas une ancienne valeur sans que la différence soit montrée.
    /// Le reste de la bibliothèque est comparé ensuite, en tâche de fond.
    func compareThenWritePendingTags() {
        let rows = Array(((try? catalog.pendingWrites()) ?? [:]).keys)
        Task {
            if !rows.isEmpty { await scanFileChanges(rows: rows) }
            writePendingTags()
            scanAllFileChanges()
        }
    }

    /// Compare les empreintes de tous les fichiers des disques branchés, à basse priorité. Une nouvelle passe annule la précédente.
    func scanAllFileChanges() {
        fileScanTask?.cancel()
        fileScanTask = Task(priority: .background) {
            // Le temps que la fenêtre s'installe.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await scanFileChanges(rows: nil, priority: .background)
        }
    }

    /// Clic droit → « Relire les infos du fichier » : relit les fichiers de la sélection, que leur empreinte ait changé ou non.
    func rereadFiles(of rows: [Int64]) {
        guard !rows.isEmpty else { return }
        Task {
            let (found, reread) = await scanFileChanges(rows: rows, force: true)
            if found.isEmpty {
                // Dire lesquels ont été relus : des fichiers identiques ne sont pas des fichiers introuvables.
                let missing = rows.count - reread
                let message = missing == 0
                    ? String(localized: "Les infos des fichiers sont les mêmes que celles de Sillon.")
                    : reread == 0
                        ? String(localized: "Sillon n'a pas pu lire ces fichiers : leur disque n'est peut-être pas branché.")
                        : String(localized: "Fichiers relus, mêmes infos que Sillon : \(reread). Fichiers illisibles : \(missing) (disque débranché ?).")
                notice = Notice(title: String(localized: "Rien à relire"), message: message)
            } else {
                fileChangesWindowRequests += 1
            }
        }
    }

    /// Lance une comparaison et range ce qu'elle trouve. Rend ce qui a été trouvé pour `rows`, et le nombre de fichiers relus.
    /// En lecture seule (un autre Mac a la main), on compare mais on n'écrit rien dans le catalogue.
    @discardableResult
    func scanFileChanges(rows: [Int64]?, force: Bool = false, priority: TaskPriority = .utility) async -> (found: [FileChanges.Change], reread: Int) {
        let catalog = catalog, locations = availableLocations, recording = !isReadOnly
        let work = Task.detached(priority: priority) {
            try? await FileChanges.scan(catalog, locations: locations, rows: rows, force: force, recordingStamps: recording)
        }
        // Annuler la passe annule aussi la lecture des fichiers.
        let report = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        // Une passe annulée n'a pas tout vu : ce qu'elle a trouvé ne remplace pas la liste.
        guard let report, !Task.isCancelled else { return ([], 0) }
        // Une différence réglée pendant la passe ne revient pas : son empreinte est déjà à jour.
        // Sauf à la relecture forcée : elle cherche justement les différences que l'empreinte ne montre pas.
        let found = force ? report.changes : report.changes.filter { change in
            guard let known = try? catalog.stamp(row: change.row) else { return true }
            return !known.matches(change.stamp)
        }
        let scanned = Set(rows ?? [])
        fileChanges.removeAll { change in rows == nil ? locations[change.file.locationID] != nil : scanned.contains(change.row) }
        fileChanges += found
        fileChanges.sort { ($0.artist ?? "", $0.title) < ($1.artist ?? "", $1.title) }
        return (found, report.reread)
    }

    // MARK: - Décider

    /// Prend les valeurs du fichier (`fields`, ou toutes celles qui diffèrent) pour ces changements.
    func takeFileValues(of changes: [FileChanges.Change], fields: TagFields? = nil) {
        settle(changes.map { ($0, fields ?? $0.fields, []) }, actionName: String(localized: "Prendre les valeurs du fichier"))
    }

    /// Garde les valeurs de Sillon (`fields`, ou toutes celles qui diffèrent) : elles sont mises en attente d'écriture dans le fichier.
    func keepSillonValues(of changes: [FileChanges.Change], fields: TagFields? = nil) {
        settle(changes.map { ($0, [], fields ?? $0.fields) }, actionName: String(localized: "Garder les valeurs de Sillon"))
    }

    private func settle(_ decisions: [(change: FileChanges.Change, file: TagFields, sillon: TagFields)], actionName: String) {
        guard !refusesEdits() else { return }
        var old: [Int64: Track] = [:]
        var soundChanged: [Track.ID] = []
        for decision in decisions {
            guard let result = try? catalog.resolve(decision.change, takingFile: decision.file, keepingSillon: decision.sillon) else {
                // Une différence d'un catalogue remplacé depuis : elle n'a plus lieu d'être montrée.
                fileChanges.removeAll { $0.row == decision.change.row && $0.trackID == decision.change.trackID }
                continue
            }
            old.merge(result.old) { first, _ in first }
            if decision.change.sound != nil { soundChanged.append(decision.change.trackID) }
            fileChanges.removeAll { $0.row == decision.change.row }
            if !result.remaining.isEmpty { fileChanges.append(result.remaining) }
        }
        fileChanges.sort { ($0.artist ?? "", $0.title) < ($1.artist ?? "", $1.title) }
        if !old.isEmpty { registerFileValuesUndo(old, actionName: actionName) }
        if !soundChanged.isEmpty {
            // Le son a changé : la pochette affichée et l'analyse sont refaites.
            artwork.forget(soundChanged)
            artworkVersion += 1
            player.refreshCover()
            coversChanged(rows: decisions.filter { $0.change.sound != nil }.map(\.change.row))
        }
        try? reload(full: true)
        player.refreshInfo()
        mix.refreshInfo()
        updateBridge()
        writePendingTags()
    }

    private func registerFileValuesUndo(_ old: [Int64: Track], actionName: String) {
        undoManager?.registerUndo(withTarget: self) { model in
            guard let redo = try? model.catalog.restore(old), !redo.isEmpty else { return }
            model.registerFileValuesUndo(redo, actionName: actionName)
            try? model.reload(full: true)
            model.player.refreshInfo()
            model.mix.refreshInfo()
            model.updateBridge()
            model.writePendingTags()
        }
        undoManager?.setActionName(actionName)
    }
}
