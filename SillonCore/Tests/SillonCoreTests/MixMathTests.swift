import Testing
@testable import SillonCore

@Suite("Mini mix")
struct MixMathTests {
    @Test func laSynchroCaleLeTempo() throws {
        let (tempo, factor) = try #require(MixMath.syncedTempo(bpm: 124, target: 128))
        #expect(factor == 1)
        #expect(abs(124 * (1 + tempo) - 128) < 1e-9)
    }

    @Test func laSynchroPrendLeDoubleOuLaMoitie() throws {
        let half = try #require(MixMath.syncedTempo(bpm: 87, target: 174))
        #expect(half.factor == 2)
        #expect(abs(half.tempo) < 1e-9)
        let double = try #require(MixMath.syncedTempo(bpm: 170, target: 86))
        #expect(double.factor == 0.5)
        #expect(abs(170 * 0.5 * (1 + double.tempo) - 86) < 1e-9)
    }

    @Test func desTemposTropEloignesNeSeSynchronisentPas() {
        #expect(MixMath.syncedTempo(bpm: 100, target: 0) == nil)
        // 100 contre 290 : même en doublant, il faudrait +45 %… possible ; 100 contre 330 ne l'est plus.
        #expect(MixMath.syncedTempo(bpm: 100, target: 290) != nil)
        #expect(MixMath.syncedTempo(bpm: 100, target: 330) == nil)
    }

    @Test func leCrossfaderLaisseToutPasserAuMilieu() {
        #expect(MixMath.crossfaderGains(0) == (1, 1))
        #expect(MixMath.crossfaderGains(-1).a == 1)
        #expect(abs(MixMath.crossfaderGains(-1).b) < 1e-6)
        #expect(abs(MixMath.crossfaderGains(1).a) < 1e-6)
        let quarter = MixMath.crossfaderGains(0.5)
        #expect(quarter.b == 1)
        #expect(quarter.a > 0.6 && quarter.a < 0.8)
    }
}
