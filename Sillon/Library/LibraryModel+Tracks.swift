import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    // MARK: - Infos des morceaux

    /// Les morceaux d'un album, dans l'ordre du disque.
    func rows(of album: AlbumSummary) -> [Int64] {
        (try? catalog.trackRows(matching: TrackQuery(scope: .album(title: album.title, artist: album.artist)))) ?? []
    }

    /// Montre dans le Finder les fichiers de ces morceaux (ceux dont le disque est branché).
    func revealInFinder(_ rows: [Int64]) {
        let files = ((try? catalog.tracks(rows: rows)) ?? [:]).values.compactMap { url(for: $0.file) }
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    func showInfo(of rows: [Int64]) {
        if !rows.isEmpty { infoRequest = InfoRequest(rows: rows) }
    }

    /// Lecture / Pause (menu Commandes, espace dans la liste). Lecteur vide : lance la liste affichée
    /// au premier morceau sélectionné, comme un double-clic ; sans sélection, un bip.
    func playOrPause() {
        guard player.current == nil else { return player.togglePlayPause() }
        guard let first = selectedTrackRows().first, let index = rows.firstIndex(of: first) else { return NSSound.beep() }
        player.play(rows, at: index)
    }

    /// Morceau → « Lire les informations » (⌘I) : la sélection de la liste ; depuis le mini lecteur, le morceau en cours.
    /// La fiche s'ouvre sur la fenêtre principale : si le mini lecteur l'a effacée, elle revient pour la montrer.
    func showInfoFromMenu() {
        let fromMiniPlayer = NSApp.keyWindow?.identifier?.rawValue.hasPrefix(MiniPlayerWindow.id) == true
        let rows = fromMiniPlayer ? (player.currentRow.map { [$0] } ?? []) : selectedTrackRows()
        guard !rows.isEmpty else { return }
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }), !main.isVisible {
            main.makeKeyAndOrderFront(nil)
        }
        showInfo(of: rows)
    }

    /// Modifie les infos de plusieurs morceaux : dans le catalogue tout de suite, puis dans leurs fichiers.
    /// `kind` et `detail` disent au registre d'où vient le changement (une fiche de disque, par exemple).
    func edit(_ rows: [Int64], kind: TrackEvent.Kind = .edited, detail: [String: String]? = nil, _ change: (inout Track) -> Void) {
        guard !refusesEdits() else { return }
        guard let old = try? catalog.edit(rows: rows, kind: kind, detail: detail, change), !old.isEmpty else { return }
        registerUndo(ofTracks: old)
        // Une note ou un nombre d'écoutes ne change ni les doublons ni les pochettes : pas la peine de les recompter.
        let new = try? catalog.tracks(rows: Array(old.keys))
        tracksChanged(full: new.map { Self.changesIdentity(from: old, to: $0) } ?? true)
    }

    /// Vrai si l'un des morceaux a changé de titre, d'artiste, d'album ou de durée : ce qui décide des doublons et des albums.
    private static func changesIdentity(from old: [Int64: Track], to new: [Int64: StoredTrack]) -> Bool {
        for (row, before) in old {
            guard let after = new[row]?.track else { return true }
            if before.title != after.title || before.artist != after.artist || before.album != after.album
                || before.albumArtist != after.albumArtist || before.isCompilation != after.isCompilation
                || before.duration != after.duration { return true }
        }
        return false
    }

    private func registerUndo(ofTracks old: [Int64: Track]) {
        undoManager?.registerUndo(withTarget: self) { model in
            guard let redo = try? model.catalog.restore(old), !redo.isEmpty else { return }
            model.registerUndo(ofTracks: redo)
            model.tracksChanged()
        }
        undoManager?.setActionName(String(localized: "Modifier les informations"))
    }

    private func tracksChanged(full: Bool = true) {
        try? reload(full: full)
        player.refreshInfo()
        mix.refreshInfo()
        updateBridge()
        writePendingTags()
        // Le début ou la fin du morceau déjà préparé pour suivre sans blanc ont peut-être changé.
        player.prepareFollowing()
    }

    /// Fichier → « Écrire les infos DJ dans les fichiers… » : le BPM, la tonalité, la note et le cœur de toute la
    /// bibliothèque vont dans les fichiers, en arrière-plan. Les modifications suivantes s'y écrivent ensuite d'elles-mêmes.
    func writeDJInfoToFiles() {
        guard !refusesEdits() else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Écrire les infos DJ dans les fichiers ?")
        alert.informativeText = String(localized: "Le BPM, la tonalité (notation classique, « Am »), la note et le cœur de chaque morceau vont dans son fichier, pour le suivre dans rekordbox, Traktor ou un autre logiciel. Le son n'est pas touché, et l'original de chaque fichier est gardé dans l'archive avant la première modification. Ça se fait en arrière-plan, disque par disque. Votre sauvegarde (Time Machine, NAS) recopiera tous ces fichiers une fois.")
        alert.addButton(withTitle: String(localized: "Écrire"))
        alert.addButton(withTitle: String(localized: "Annuler"))
        guard alert.runModal() == .alertFirstButtonReturn, let count = try? catalog.queueDJInfoWrites() else { return }
        notice = Notice(title: String(localized: "Écriture en cours"),
                        message: String(localized: "\(count) fichiers vont recevoir leurs infos DJ, en arrière-plan. Ceux dont le disque est débranché attendent son retour."))
        writePendingTags()
    }

    /// Reporte dans les fichiers les modifications en attente, en arrière-plan et une écriture à la fois.
    func writePendingTags() {
        guard !isReadOnly else { return }
        let previous = tagTask, locations = availableLocations
        tagTask = Task { [catalog] in
            await previous?.value
            let report = try? await Task.detached(priority: .utility) { try TagSync.flush(catalog, locations: locations) }.value
            // Une écriture ratée reste en attente et sera retentée : on ne prévient qu'une fois pour les mêmes morceaux.
            guard let report, !report.failed.isEmpty, report.failed != lastTagFailures else { return lastTagFailures = report?.failed ?? [] }
            lastTagFailures = report.failed
            let titles = report.failed.prefix(5).joined(separator: ", ") + (report.failed.count > 5 ? "…" : "")
            notice = Notice(title: String(localized: "Fichier non modifié"),
                            message: String(localized: "Les informations sont à jour dans Sillon, mais n'ont pas pu être écrites dans le fichier de : \(titles). Sillon réessaiera."))
        }
    }
}
