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

    /// Modifie les infos de plusieurs morceaux : dans le catalogue tout de suite, puis dans leurs fichiers.
    func edit(_ rows: [Int64], _ change: (inout Track) -> Void) {
        guard !refusesEdits() else { return }
        guard let old = try? catalog.edit(rows: rows, change), !old.isEmpty else { return }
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
        updateBridge()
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
