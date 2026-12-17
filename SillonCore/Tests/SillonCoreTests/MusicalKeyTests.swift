import Testing
@testable import SillonCore

@Suite("Tonalités")
struct MusicalKeyTests {
    @Test func notationsCamelotEtClassique() {
        let aMinor = MusicalKey(tonic: 9, isMinor: true)
        #expect(aMinor.camelot == "8A")
        #expect(aMinor.classic == "Am")
        #expect(MusicalKey(tonic: 0, isMinor: false).camelot == "8B")
        #expect(MusicalKey(tonic: 6, isMinor: false).camelot == "2B")
        #expect(MusicalKey(tonic: 6, isMinor: false).classic == "F♯")
        #expect(MusicalKey(tonic: 3, isMinor: true).camelot == "2A")
        #expect(MusicalKey(tonic: 1, isMinor: true).classic == "C♯m")
    }

    @Test func seRangeDansLeCatalogueParUnNombre() {
        for index in 0..<24 {
            #expect(MusicalKey(index: index)?.index == index)
        }
        #expect(MusicalKey(index: 24) == nil)
        // Les 24 tonalités ont chacune leur case sur la roue.
        #expect(Set((0..<24).compactMap { MusicalKey(index: $0)?.camelot }).count == 24)
    }
}
