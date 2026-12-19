import AppKit
import Foundation
import UniformTypeIdentifiers
import SillonCore

/// Vrai pendant qu'on glisse des morceaux de Sillon : la fenêtre ne doit pas réimporter leurs fichiers
/// quand ils sont lâchés sur elle-même.
enum OwnDrag {
    @MainActor static var isActive = false
    /// Les morceaux glissés depuis le tableau, dans l'ordre affiché : la colonne de gauche reçoit les lignes
    /// dans un ordre quelconque, et s'en sert pour remettre le bon.
    @MainActor static var rows: [Int64] = []
}

extension LibraryModel {
    // MARK: - Dupliquer une playlist

    /// Copie la playlist (même dossier, mêmes morceaux dans le même ordre) sous le nom « <nom> copie ».
    func duplicatePlaylist(_ id: Playlist.ID) {
        guard !refusesEdits() else { return }
        guard let summary = summaries[id], !summary.isFolder,
              let created = try? catalog.duplicatePlaylist(id, named: String(localized: "\(summary.name) copie")) else { return }
        registerUndo(String(localized: "Dupliquer"), created.undo)
        playlistsChanged()
        selection = .playlist(created.id)
    }

    // MARK: - Exporter une playlist

    /// Écrit la playlist dans un fichier : liste M3U8 (chemins absolus) ou liste en texte, au choix dans le panneau.
    func exportPlaylist(_ id: Playlist.ID) {
        guard let summary = summaries[id], !summary.isFolder,
              let rows = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))),
              let stored = try? catalog.tracks(rows: rows) else { return }
        let picker = ExportFormatPicker()
        let panel = NSSavePanel()
        panel.title = String(localized: "Exporter la playlist")
        panel.nameFieldStringValue = summary.name + ".m3u8"
        panel.allowedContentTypes = [ExportFormatPicker.m3u8]
        panel.accessoryView = picker.view
        picker.panel = panel
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let tracks = rows.compactMap { stored[$0] }
        let content: String
        var skipped = 0
        if picker.isText {
            content = PlaylistExport.textList(tracks.map(\.track))
        } else {
            // Un morceau dont le disque n'est pas branché n'a pas de chemin : il est laissé de côté.
            let entries = tracks.compactMap { item in url(for: item.file).map { (track: item.track, path: $0.path) } }
            skipped = tracks.count - entries.count
            content = PlaylistExport.m3u8(entries: entries)
        }
        do {
            try Data(content.utf8).write(to: destination, options: .atomic)
        } catch {
            notice = Notice(title: String(localized: "Export impossible"), message: error.localizedDescription)
            return
        }
        if skipped > 0 {
            notice = Notice(title: String(localized: "Playlist exportée"),
                            message: String(localized: "\(skipped) morceaux n'ont pas été écrits dans la liste : leur disque n'est pas branché."))
        }
    }

    // MARK: - Dans quelles playlists

    /// Les playlists (ni dossiers ni intelligentes) qui contiennent ce morceau.
    func playlists(containing row: Int64) -> [PlaylistSummary] {
        ((try? catalog.playlistIDs(containingTrack: row)) ?? []).compactMap { summaries[$0] }
    }

    // MARK: - Supprimer de la bibliothèque

    /// Retire ces morceaux de la bibliothèque et met leurs fichiers à la corbeille, après confirmation.
    ///
    /// Pas d'annulation par ⌘Z : le catalogue ne sait pas remettre un morceau avec son analyse, ses
    /// playlists et ses compteurs. L'alerte le dit, et les fichiers se récupèrent dans la corbeille.
    func removeFromLibrary(_ rows: [Int64]) {
        guard !refusesEdits() else { return }
        guard !rows.isEmpty else { return }
        let unavailable = (try? catalog.titlesOnUnavailableLocations(rows: rows, available: Set(availableLocations.keys))) ?? []
        guard unavailable.isEmpty else {
            let titles = unavailable.prefix(5).joined(separator: ", ") + (unavailable.count > 5 ? "…" : "")
            notice = Notice(title: String(localized: "Suppression impossible"),
                            message: String(localized: "Le disque de ces morceaux n'est pas branché : \(titles). Il faut le brancher avant de les supprimer."))
            return
        }
        let alert = NSAlert()
        alert.messageText = rows.count == 1 ? String(localized: "Supprimer ce morceau de la bibliothèque ?")
                                            : String(localized: "Supprimer ces \(rows.count) morceaux de la bibliothèque ?")
        alert.informativeText = String(localized: "Leurs fichiers seront mis à la corbeille et ils disparaîtront de toutes les playlists. Cette action ne s'annule pas avec ⌘Z : pour les récupérer, il faudra les sortir de la corbeille et les rajouter à Sillon.")
        alert.alertStyle = .critical
        let removeButton = alert.addButton(withTitle: String(localized: "Supprimer"))
        removeButton.hasDestructiveAction = true
        removeButton.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Annuler")).keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Un morceau qui joue, ou qui attend dans la file, ne doit plus être lu une fois son fichier parti.
        let removing = Set(rows)
        if let current = player.currentRow, removing.contains(current) || player.queue.upcoming.contains(where: removing.contains) {
            player.stop()
        }
        let folders = availableLocations
        run(String(localized: "Suppression…")) { [catalog] _ in
            let report = try catalog.removeFromLibrary(rows: rows, folders: folders)
            guard !report.failures.isEmpty else { return nil }
            let titles = report.failures.prefix(5).map(\.title).joined(separator: ", ") + (report.failures.count > 5 ? "…" : "")
            return Notice(title: String(localized: "Certains morceaux sont restés"),
                          message: String(localized: "Leur fichier n'a pas pu être mis à la corbeille : \(titles). \(report.removed) morceaux supprimés."))
        } failureTitle: {
            String(localized: "Suppression impossible")
        }
    }
}

/// Le choix du format dans le panneau d'enregistrement : M3U8 ou texte.
@MainActor
private final class ExportFormatPicker: NSObject {
    static let m3u8 = UTType(filenameExtension: "m3u8") ?? .plainText

    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    weak var panel: NSSavePanel?

    var isText: Bool { popup.indexOfSelectedItem == 1 }

    /// Le menu des formats, avec sa marge, à poser sous le nom du fichier.
    var view: NSView {
        let label = NSTextField(labelWithString: String(localized: "Format :"))
        let stack = NSStackView(views: [label, popup])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        return stack
    }

    override init() {
        super.init()
        popup.addItems(withTitles: [String(localized: "Liste M3U8 (chemins des fichiers)"),
                                    String(localized: "Texte (« 01. Artiste – Titre »)")])
        popup.target = self
        popup.action = #selector(changed)
    }

    @objc private func changed() {
        guard let panel else { return }
        let name = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.allowedContentTypes = [isText ? .plainText : Self.m3u8]
        panel.nameFieldStringValue = name + (isText ? ".txt" : ".m3u8")
    }
}
