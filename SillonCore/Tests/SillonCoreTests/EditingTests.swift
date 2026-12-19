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
        // Les compteurs ne vivent que dans le catalogue : aucun fichier à réécrire. (La note, elle, va dans le fichier
        // depuis la 1.2.)
        try catalog.edit(rows: rows) { $0.playCount = 5; $0.skipCount = 2 }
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
        #expect(try catalog.pendingWrites()[rows[0]]?.fields == [.genre, .track, .rating])
    }
}

@Suite("Début et fin de lecture d'un morceau")
struct TrackBoundsEditingTests {
    @Test("Le début et la fin se gardent dans le catalogue, s'annulent, et ne s'écrivent jamais dans le fichier")
    func gardesSansEcriture() throws {
        let catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: [Track(title: "A")], playlists: []))
        let row = try #require(try catalog.trackRows(matching: TrackQuery(scope: .allTracks)).first)
        let undo = try catalog.edit(rows: [row]) { $0.startTime = 12.5; $0.stopTime = 200 }
        let track = try #require(try catalog.tracks(rows: [row])[row]?.track)
        #expect(track.startTime == 12.5 && track.stopTime == 200)
        #expect(try catalog.pendingWrites().isEmpty)
        try catalog.restore(undo)
        let restored = try #require(try catalog.tracks(rows: [row])[row]?.track)
        #expect(restored.startTime == nil && restored.stopTime == nil)
    }
}
