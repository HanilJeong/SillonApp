import Foundation
import Testing
@testable import SillonCore

@Suite("File d'attente")
struct PlayQueueTests {
    @Test func demarreSurLeMorceauChoisi() {
        var queue = PlayQueue()
        #expect(queue.current == nil)
        queue.start([10, 11, 12, 13], at: 1)
        #expect(queue.current == 11)
        #expect(Array(queue.upcoming) == [12, 13])
    }

    @Test func avanceJusquAuBoutPuisSeVide() {
        var queue = PlayQueue()
        queue.start([10, 11], at: 0)
        #expect(queue.advance() == 11)
        #expect(queue.advance() == nil)
        #expect(queue == PlayQueue())
        #expect(queue.advance() == nil)
    }

    @Test func revientEnArriereSaufAuPremier() {
        var queue = PlayQueue()
        queue.start([10, 11, 12], at: 2)
        #expect(queue.goBack() == 11)
        #expect(queue.goBack() == 10)
        #expect(queue.goBack() == nil)
        #expect(queue.current == 10)
    }

    @Test func lireEnsuitePasseDevantLeReste() {
        var queue = PlayQueue()
        queue.start([10, 11, 12], at: 0)
        queue.playNext([20, 21])
        queue.append([30])
        #expect(queue.current == 10)
        #expect(Array(queue.upcoming) == [20, 21, 11, 12, 30])
    }

    @Test func uneFileVideDemarreAvecCeQuOnLuiDonne() {
        var queue = PlayQueue()
        queue.append([30, 31])
        #expect(queue.current == 30)
        var other = PlayQueue()
        other.playNext([40])
        #expect(other.current == 40)
    }

    @Test func retireCeQuiVientApres() {
        var queue = PlayQueue()
        queue.start([10, 11, 12], at: 1)
        queue.removeUpcoming()
        #expect(queue.items == [10, 11])
        #expect(queue.current == 11)
    }

    /// Un hasard prévisible : les mêmes graines donnent le même mélange.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    @Test func repeterUnMorceauLeRejoueSeulementEnFinDeMorceau() {
        var queue = PlayQueue()
        queue.repeatMode = .one
        queue.start([10, 11], at: 0)
        #expect(queue.advance(naturalEnd: true) == 10)
        #expect(queue.advance() == 11)
    }

    @Test func toutRepeterRepartDuDebut() {
        var queue = PlayQueue()
        queue.repeatMode = .all
        queue.start([10, 11], at: 1)
        #expect(queue.advance() == 10)
        #expect(queue.advance() == 11)
        queue.repeatMode = .off
        #expect(queue.advance() == nil)
        #expect(queue.current == nil)
    }

    @Test func melangeGardeLeMorceauEnCoursEtRetrouveLOrdre() {
        var generator = Seeded(state: 7)
        var queue = PlayQueue()
        queue.start([1, 2, 3, 4, 5, 6, 7, 8], at: 2)
        queue.setShuffled(true, using: &generator)
        #expect(queue.current == 3)
        #expect(Array(queue.items.prefix(3)) == [1, 2, 3])
        #expect(queue.upcoming.sorted() == [4, 5, 6, 7, 8])
        queue.advance()
        queue.setShuffled(false, using: &generator)
        #expect(queue.items.prefix(3) == [1, 2, 3])
        #expect(queue.items.count == 8)
        // Après le morceau en cours, ce qui reste est de nouveau dans l'ordre d'origine.
        #expect(Array(queue.upcoming) == Array(queue.upcoming).sorted())
    }

    @Test func melangeActifDemarreSurLeMorceauChoisi() {
        var generator = Seeded(state: 3)
        var queue = PlayQueue()
        queue.setShuffled(true, using: &generator)
        queue.start([1, 2, 3, 4, 5], at: 3, using: &generator)
        #expect(queue.current == 4)
        #expect(queue.upcoming.sorted() == [1, 2, 3, 5])
        queue.setShuffled(false, using: &generator)
        #expect(Array(queue.upcoming) == [1, 2, 3, 5])
    }

    @Test func deplaceEtRetireCeQuiVient() {
        var queue = PlayQueue()
        queue.start([10, 11, 12, 13, 14], at: 0)
        queue.moveUpcoming(from: IndexSet(integer: 0), to: 3)
        #expect(queue.items == [10, 12, 13, 11, 14])
        queue.moveUpcoming(from: IndexSet(integer: 3), to: 0)
        #expect(queue.items == [10, 14, 12, 13, 11])
        queue.removeUpcoming(at: IndexSet([0, 2]))
        #expect(queue.items == [10, 12, 11])
        #expect(queue.current == 10)
    }

    @Test func unDepartHorsDeLaListeNeJoueRien() {
        var queue = PlayQueue()
        queue.start([], at: 0)
        #expect(queue.current == nil)
        #expect(queue.upcoming.isEmpty)
    }
}

@Suite("Compteurs de lecture")
struct PlayCountTests {
    @Test func compteLesLecturesEtLesSauts() throws {
        var track = Track(title: "Acid Tracks")
        track.playCount = 4
        let catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: [track, Track(title: "Autre")], playlists: []))
        let rows = try catalog.trackRows(matching: TrackQuery(scope: .allTracks))
        let row = try #require(try catalog.tracks(rows: rows).first { $0.value.track.title == "Acid Tracks" }?.key)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try catalog.recordPlay(row: row, at: now)
        try catalog.recordSkip(row: row)
        try catalog.recordSkip(row: row)

        let stored = try catalog.tracks(rows: rows)
        let played = try #require(stored[row]?.track)
        #expect(played.playCount == 5)
        #expect(played.skipCount == 2)
        #expect(played.lastPlayed == now)
        let other = try #require(stored.first { $0.key != row }?.value.track)
        #expect(other.playCount == 0 && other.skipCount == 0 && other.lastPlayed == nil)
    }
}
