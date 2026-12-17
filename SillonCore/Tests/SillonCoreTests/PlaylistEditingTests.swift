import Foundation
import Testing
@testable import SillonCore

/// Trois morceaux, une playlist « Set » (A, B, A) rangée dans le dossier « Soirées ».
@Suite("Modifier les playlists")
struct PlaylistEditingTests {
    let catalog: Catalog
    let folder: Playlist
    let set: Playlist
    /// Les numéros de ligne des morceaux A, B et C.
    let rows: [Int64]

    init() throws {
        let tracks = ["A", "B", "C"].map { Track(title: $0) }
        folder = Playlist(name: "Soirées", kind: .folder)
        set = Playlist(name: "Set", parentID: folder.id, kind: .list(trackIDs: [tracks[0].id, tracks[1].id, tracks[0].id]))
        catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: tracks, playlists: [folder, set]))
        let stored = try catalog.tracks(rows: try catalog.trackRows(matching: TrackQuery()))
        rows = try ["A", "B", "C"].map { title in try #require(stored.first { $0.value.track.title == title }?.key) }
    }

    /// L'arbre sous une forme lisible : « nom (parent) [contenu] ».
    func tree() throws -> [String] {
        let summaries = try catalog.playlistSummaries()
        let stored = try catalog.tracks(rows: rows)
        return try summaries.map { summary in
            let parent = summaries.first { $0.id == summary.parentID }?.name ?? "-"
            let content = try catalog.trackRows(matching: TrackQuery(scope: .playlist(summary.id)))
                .map { stored[$0]!.track.title }.joined()
            return "\(summary.name) (\(parent)) [\(content)]"
        }
    }

    @Test func creeUnePlaylistEtUnDossier() throws {
        let created = try catalog.createPlaylist(named: "Nouvelle", in: folder.id)
        _ = try catalog.createPlaylist(named: "Archives", isFolder: true)
        #expect(try tree() == ["Archives (-) []", "Soirées (-) []", "Nouvelle (Soirées) []", "Set (Soirées) [ABA]"])
        #expect(try catalog.playlistSummaries().contains { $0.id == created.id && !$0.isFolder })
    }

    @Test func rangeParNomCommeITunes() throws {
        for name in ["Dj Set 10", "dj set 9", "Dj Set 2"] { _ = try catalog.createPlaylist(named: name) }
        #expect(try catalog.playlistSummaries().map(\.name) == ["Soirées", "Dj Set 2", "dj set 9", "Dj Set 10", "Set"])
    }

    @Test func renommeEtAnnule() throws {
        let undo = try catalog.renamePlaylist(set.id, to: "Set du samedi")
        #expect(try tree() == ["Soirées (-) []", "Set du samedi (Soirées) [ABA]"])
        let redo = try catalog.restorePlaylists(undo)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]"])
        _ = try catalog.restorePlaylists(redo)
        #expect(try tree() == ["Soirées (-) []", "Set du samedi (Soirées) [ABA]"])
    }

    @Test func deplaceVersLaRacineEtDansUnDossier() throws {
        let undo = try catalog.movePlaylist(set.id, into: nil)
        #expect(try tree() == ["Soirées (-) []", "Set (-) [ABA]"])
        _ = try catalog.restorePlaylists(undo)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]"])

        let sub = try catalog.createPlaylist(named: "2026", in: folder.id, isFolder: true)
        _ = try catalog.movePlaylist(set.id, into: sub.id)
        #expect(try tree() == ["2026 (Soirées) []", "Soirées (-) []", "Set (2026) [ABA]"])
    }

    @Test func refuseUnDossierDansLuiMemeOuDansUnePlaylist() throws {
        let sub = try catalog.createPlaylist(named: "2026", in: folder.id, isFolder: true)
        #expect(throws: Catalog.PlaylistError.invalidParent) { try catalog.movePlaylist(folder.id, into: sub.id) }
        #expect(throws: Catalog.PlaylistError.invalidParent) { try catalog.movePlaylist(folder.id, into: folder.id) }
        #expect(throws: Catalog.PlaylistError.invalidParent) { try catalog.movePlaylist(sub.id, into: set.id) }
        #expect(throws: Catalog.PlaylistError.invalidParent) { try catalog.createPlaylist(named: "X", in: set.id) }
        #expect(throws: Catalog.PlaylistError.unknownPlaylist) { try catalog.renamePlaylist(UUID(), to: "X") }
    }

    @Test func supprimeUnDossierAvecSonContenuPuisLeFaitRevenir() throws {
        let undo = try catalog.deletePlaylist(folder.id)
        #expect(try tree().isEmpty)
        #expect(try catalog.trackCount() == 3)

        let redo = try catalog.restorePlaylists(undo)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]"])
        // Mêmes identifiants qu'avant : une sélection ou un lien vers la playlist reste valable.
        #expect(Set(try catalog.playlistSummaries().map(\.id)) == [folder.id, set.id])

        _ = try catalog.restorePlaylists(redo)
        #expect(try tree().isEmpty)
    }

    @Test func supprimePlusieursPlaylistsPuisLesFaitToutesRevenir() throws {
        let other = try catalog.createPlaylist(named: "Autre")
        try catalog.setEntries([rows[2], rows[1]], of: other.id)
        let undo = try catalog.deletePlaylists([set.id, other.id])
        #expect(try tree() == ["Soirées (-) []"])
        _ = try catalog.restorePlaylists(undo)
        let restored = try tree()
        #expect(restored.sorted() == ["Autre (-) [CB]", "Set (Soirées) [ABA]", "Soirées (-) []"], "\(restored)")
    }

    @Test func annulerUneCreationLaFaitDisparaitre() throws {
        let created = try catalog.createPlaylist(named: "Nouvelle")
        try catalog.setEntries([rows[2]], of: created.id)
        let redo = try catalog.restorePlaylists(created.undo)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]"])
        _ = try catalog.restorePlaylists(redo)
        #expect(try tree() == ["Soirées (-) []", "Nouvelle (-) [C]", "Set (Soirées) [ABA]"])
    }

    @Test func remplaceLeContenuEnGardantOrdreEtDoublons() throws {
        try catalog.setEntries([rows[2], rows[0], rows[2], rows[1]], of: set.id)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [CACB]"])
        #expect(try catalog.playlistSummaries().last?.trackCount == 4)
        try catalog.setEntries([], of: set.id)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) []"])
    }

    @Test func dupliqueUnePlaylistDansLeMemeDossierEtAnnule() throws {
        let created = try catalog.duplicatePlaylist(set.id, named: "Set copie")
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]", "Set copie (Soirées) [ABA]"])
        // La copie est indépendante de l'original.
        try catalog.setEntries([rows[2]], of: created.id)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]", "Set copie (Soirées) [C]"])
        _ = try catalog.restorePlaylists(created.undo)
        #expect(try tree() == ["Soirées (-) []", "Set (Soirées) [ABA]"])
    }

    @Test func neDupliquePasUnDossier() throws {
        #expect(throws: Catalog.PlaylistError.folder) { try catalog.duplicatePlaylist(folder.id, named: "X") }
    }

    @Test func listeLesPlaylistsQuiContiennentUnMorceau() throws {
        let other = try catalog.createPlaylist(named: "Autre")
        try catalog.setEntries([rows[0]], of: other.id)
        #expect(try catalog.playlistIDs(containingTrack: rows[0]) == [other.id, set.id])
        #expect(try catalog.playlistIDs(containingTrack: rows[1]) == [set.id])
        #expect(try catalog.playlistIDs(containingTrack: rows[2]).isEmpty)
    }

    @Test func additionneLesDurees() throws {
        for (row, duration) in zip(rows, [100.0, 50.5, 20]) {
            _ = try catalog.edit(rows: [row]) { $0.duration = duration }
        }
        #expect(try catalog.totalDuration(ofRows: rows) == 170.5)
        #expect(try catalog.totalDuration(ofRows: [rows[1]]) == 50.5)
        #expect(try catalog.totalDuration(ofRows: []) == 0)
    }
}
