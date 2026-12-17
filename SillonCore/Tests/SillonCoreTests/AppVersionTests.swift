import Testing
@testable import SillonCore

@Suite("Numéros de version")
struct AppVersionTests {
    @Test("Une version plus récente est reconnue, quel que soit le nombre de chiffres")
    func comparaison() {
        #expect(AppVersion.isNewer("1.2", than: "1.1"))
        #expect(AppVersion.isNewer("v1.10", than: "1.9"))
        #expect(AppVersion.isNewer("1.1.1", than: "1.1"))
        #expect(AppVersion.isNewer("2.0", than: "1.99.9"))
        #expect(!AppVersion.isNewer("1.1", than: "1.1"))
        #expect(!AppVersion.isNewer("1.1.0", than: "1.1"))
        #expect(!AppVersion.isNewer("1.0", than: "1.1"))
        #expect(!AppVersion.isNewer("v1.1-beta", than: "1.1"))
    }

    @Test("Un numéro illisible ne propose jamais de mise à jour")
    func illisible() {
        #expect(!AppVersion.isNewer("", than: "1.1"))
        #expect(!AppVersion.isNewer("dernière", than: "1.1"))
        #expect(!AppVersion.isNewer("1.x", than: "1.1"))
    }
}
