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

    @Test func leMelangeLaisseLireEnsuiteEnTete() {
        var generator = Seeded(state: 7)
        var queue = PlayQueue()
        queue.start(Array(10...19), at: 0)
        queue.playNext([20, 21])
        queue.setShuffled(true, using: &generator)
        #expect(Array(queue.upcoming.prefix(2)) == [20, 21])
        #expect(Set(queue.upcoming.dropFirst(2)) == Set(11...19))
        // Coupé, le mélange rend l'ordre d'origine derrière eux, pas au bout.
        queue.setShuffled(false, using: &generator)
        #expect(Array(queue.upcoming) == [20, 21] + Array(11...19))
        // Une fois joué, un morceau de « Lire ensuite » ne retient plus rien.
        queue.advance()
        queue.setShuffled(true, using: &generator)
        #expect(queue.upcoming.first == 21)
        queue.advance()
        queue.removeUpcoming(at: [0])
        queue.playNext([30])
        queue.moveUpcoming(from: [0], to: 3)
        queue.setShuffled(false, using: &generator)
        #expect(queue.current == 21)
        #expect(queue.upcoming.count == 9)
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

    @Test func melangeGardeLeMorceauEnCoursEtRetrouveLOrdre() throws {
        var generator = Seeded(state: 7)
        var queue = PlayQueue()
        queue.start([1, 2, 3, 4, 5, 6, 7, 8], at: 2)
        queue.setShuffled(true, using: &generator)
        #expect(queue.current == 3)
        #expect(Array(queue.items.prefix(3)) == [1, 2, 3])
        #expect(queue.upcoming.sorted() == [4, 5, 6, 7, 8])
        queue.advance()
        let current = try #require(queue.current)
        queue.setShuffled(false, using: &generator)
        #expect(queue.items.prefix(3) == [1, 2, 3])
        #expect(queue.items.count == 8)
        // Après le morceau en cours, la suite reprend l'ordre d'origine à partir de lui ; ce qui le précédait
        // sans avoir été joué vient ensuite.
        #expect(Array(queue.upcoming) == Array((current + 1)...8) + Array(4..<current))
    }

    @Test func couperLeMelangeRepartApresLeMorceauEnCours() {
        var generator = Seeded(state: 11)
        var queue = PlayQueue()
        queue.start(Array(1...10), at: 4)
        // Plusieurs bascules rapides : l'ordre revient, et la suite part du morceau en cours.
        for shuffled in [true, false, true, false, true, false] { queue.setShuffled(shuffled, using: &generator) }
        #expect(queue.current == 5)
        #expect(Array(queue.upcoming) == [6, 7, 8, 9, 10])
        // Un morceau présent deux fois : la suite part de la place jouée.
        var twice = PlayQueue()
        twice.start([1, 2, 3, 1, 4], at: 3)
        twice.setShuffled(true, using: &generator)
        twice.setShuffled(false, using: &generator)
        #expect(twice.current == 1)
        #expect(Array(twice.upcoming) == [4])
    }

    @Test func desMorceauxRetiresDeLaListeQuittentLaFile() {
        var queue = PlayQueue()
        queue.start([1, 2, 3, 4, 5, 3], at: 1)
        queue.playNext([4])
        // 4 retiré de la playlist : « Lire ensuite » le garde ; 3 retiré une fois : une seule place part ;
        // le morceau en cours (2) continue.
        queue.removeFromSource([4, 3, 2])
        #expect(queue.current == 2)
        #expect(Array(queue.upcoming) == [4, 5, 3])
        // Mélangée puis remise dans l'ordre : les morceaux retirés ne reviennent pas.
        var generator = Seeded(state: 5)
        var shuffled = PlayQueue()
        shuffled.start([1, 2, 3, 4, 5], at: 0)
        shuffled.setShuffled(true, using: &generator)
        shuffled.removeFromSource([3])
        shuffled.setShuffled(false, using: &generator)
        #expect(Array(shuffled.upcoming) == [2, 4, 5])
    }

    @Test func melangeActifDemarreSurLeMorceauChoisi() {
        var generator = Seeded(state: 3)
        var queue = PlayQueue()
        queue.setShuffled(true, using: &generator)
        queue.start([1, 2, 3, 4, 5], at: 3, using: &generator)
        #expect(queue.current == 4)
        #expect(queue.upcoming.sorted() == [1, 2, 3, 5])
        queue.setShuffled(false, using: &generator)
        // Coupé, la suite reprend après lui ; ce qui le précédait vient ensuite.
        #expect(Array(queue.upcoming) == [5, 1, 2, 3])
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

@Suite("Arrêter après ce morceau")
struct StopAfterTrackTests {
    @Test("Armé, il arrête à la fin du morceau une seule fois, puis s'éteint")
    func agitUneFois() {
        var rule = StopAfterTrack()
        #expect(!rule.isArmed)
        let finished1 = rule.trackFinished()
        #expect(!finished1)
        rule.toggle()
        #expect(rule.isArmed)
        let finished2 = rule.trackFinished()
        #expect(finished2)
        #expect(!rule.isArmed)
        let finished3 = rule.trackFinished()
        #expect(!finished3)
    }

    @Test("Suivant, précédent ou une lecture lancée à la main l'éteignent ; le menu le désarme aussi")
    func sEteintALaMain() {
        var rule = StopAfterTrack()
        rule.toggle()
        rule.trackChangedByHand()
        #expect(!rule.isArmed)
        let finished4 = rule.trackFinished()
        #expect(!finished4)
        rule.toggle()
        rule.toggle()
        let finished5 = rule.trackFinished()
        #expect(!finished5)
    }
}

@Suite("Forme d'onde du passage joué")
struct WaveformCropTests {
    @Test("Seules les tranches du passage restent ; des fractions impossibles rendent tout")
    func decoupe() {
        let waveform = Waveform(levels: (0..<100).map { UInt8($0) })
        #expect(waveform.cropped(from: 0.25, to: 0.5).levels == (25..<50).map { UInt8($0) })
        #expect(waveform.cropped(from: 0, to: 1) == waveform)
        #expect(waveform.cropped(from: 0.8, to: 0.2) == waveform)
        #expect(waveform.cropped(from: -1, to: 2) == waveform)
    }
}
