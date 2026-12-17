import Foundation
import Testing
@testable import SillonCore

/// Deux morceaux « A » et « B » de l'artiste « Avant ».
@Suite("Modifier les infos des morceaux")
struct EditingTests {
    let catalog: Catalog
    let rows: [Int64]

    init() throws {
        let tracks = ["A", "B"].map { title in
            var track = Track(title: title)
            track.artist = "Avant"
            return track
        }
        catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: tracks, playlists: []))
        rows = try catalog.trackRows(matching: TrackQuery(scope: .allTracks)).sorted()
    }

    func artists() throws -> [String?] {
        let stored = try catalog.tracks(rows: rows)
        return rows.map { stored[$0]?.track.artist }
    }

    @Test func modifiePlusieursMorceauxPuisAnnuleEtRetablit() throws {
        let undo = try catalog.edit(rows: rows) { $0.artist = "Après" }
        #expect(try artists() == ["Après", "Après"])
        #expect(undo.count == 2)

        let redo = try catalog.restore(undo)
        #expect(try artists() == ["Avant", "Avant"])
        try catalog.restore(redo)
        #expect(try artists() == ["Après", "Après"])
    }

    @Test func laRechercheSuitLaModification() throws {
        try catalog.edit(rows: [rows[0]]) { $0.artist = "Zébulon" }
        var query = TrackQuery()
        query.search = "zebulon"
        #expect(try catalog.trackRows(matching: query) == [rows[0]])
    }

    @Test func seulCeQuiVaDansLeFichierAttendUneEcriture() throws {
        // La note ne vit que dans le catalogue : aucun fichier à réécrire.
        try catalog.edit(rows: rows) { $0.rating = 5 }
        #expect(try catalog.pendingWrites().isEmpty)

        try catalog.edit(rows: [rows[1]]) { $0.genre = "Techno" }
        #expect(try Array(catalog.pendingWrites().keys) == [rows[1]])
        try catalog.clearPendingWrite(row: rows[1])
        #expect(try catalog.pendingWrites().isEmpty)
    }

    @Test func uneModificationSansEffetNeLaisseRien() throws {
        let undo = try catalog.edit(rows: rows) { $0.artist = "Avant" }
        #expect(undo.isEmpty)
        #expect(try catalog.pendingWrites().isEmpty)
    }

    @Test func annulerNeTouchePasAuxCompteursDeLecture() throws {
        let undo = try catalog.edit(rows: [rows[0]]) { $0.title = "A bis" }
        try catalog.recordPlay(row: rows[0])
        try catalog.restore(undo)
        let track = try #require(try catalog.tracks(rows: [rows[0]])[rows[0]]?.track)
        #expect(track.title == "A")
        #expect(track.playCount == 1)
    }

    @Test func lesChampsAEcrireSAdditionnentJusquALEcriture() throws {
        try catalog.edit(rows: [rows[0]]) { $0.genre = "Techno" }
        try catalog.edit(rows: [rows[0]]) { $0.trackCount = 12; $0.rating = 4 }
        #expect(try catalog.pendingWrites()[rows[0]]?.fields == [.genre, .track])
    }
}
