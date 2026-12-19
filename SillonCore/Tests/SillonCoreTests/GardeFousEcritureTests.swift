import Foundation
import Testing
@testable import SillonCore

/// Les cas relevés par la relecture de Codex (2026-12-19) : ce que Sillon ne doit jamais effacer ni écraser dans un fichier.
func made(_ title: String, _ change: (inout Track) -> Void) -> Track {
    var track = Track(title: title)
    change(&track)
    return track
}

@Suite("Garde-fous de l'écriture dans les fichiers")
struct GardeFousEcritureTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Disque/Sillon"))
        try FileManager.default.createDirectory(at: library.appending(path: "Musique"), withIntermediateDirectories: true)
        for (index, name) in ["id3v23.mp3", "tags.flac", "id3v23.mp3"].enumerated() {
            let path = "Musique/\(index)-\(name)"
            try FileManager.default.copyItem(at: TagReaderTests.fixture(name), to: library.appending(path: path))
            try catalog.add(made("Morceau \(index)") { $0.artist = "Vrai Artiste" }, file: FileReference(locationID: location.id, path: path))
        }
    }

    func rows() throws -> [Int64] { try catalog.trackRows(matching: TrackQuery()).sorted() }
    func url(_ index: Int) -> URL {
        let name = ["id3v23.mp3", "tags.flac", "id3v23.mp3"][index]
        return library.appending(path: "Musique/\(index)-\(name)")
    }
    func flush() throws { _ = try TagSync.flush(catalog, locations: [location.id: library]) }

    @Test func unChampASoiNommeCommeUnVraiTagNEcraseRien() throws {
        let row = try rows()[1]
        let before = TagWriter.properties(of: url(1))["ARTIST"]
        try catalog.edit(rows: [row]) { $0.customFields = ["ARTIST": "Faux", "REPLAYGAIN_TRACK_GAIN": "0 dB", "Énergie": "8"] }
        try flush()
        let found = TagWriter.properties(of: url(1))
        #expect(found["ARTIST"] == before && before != nil)
        #expect(found["REPLAYGAIN_TRACK_GAIN"] == nil)
        #expect(found["ENERGIE"] == "8")
        #expect(TagWriter.isReservedCustomName("artist") && TagWriter.isReservedCustomName("ReplayGain_Album_Peak"))
        #expect(!TagWriter.isReservedCustomName("Énergie"))
    }

    @Test func unChampRetireNEstEffaceQueDuFichierDeCeMorceau() throws {
        let all = try rows()
        // Le morceau 2 porte un champ « HUMEUR » mis par un autre logiciel ; le morceau 0 a le même champ dans Sillon.
        try TagWriter.write(Track(title: "Morceau 2"), fields: .customFields, customNames: ["HUMEUR"], to: url(2))
        let other = made("x") { $0.customFields = ["HUMEUR": "sombre"] }
        try TagWriter.write(other, fields: .customFields, customNames: ["HUMEUR"], to: url(2))
        try catalog.edit(rows: [all[0]]) { $0.customFields = ["HUMEUR": "joyeux"] }
        try flush()
        #expect(TagWriter.properties(of: url(0))["HUMEUR"] == "joyeux")
        // Un autre champ à soi sur le morceau 2 : son HUMEUR, que Sillon ne connaît pas pour lui, reste.
        try catalog.edit(rows: [all[2]]) { $0.customFields = ["Salle": "Club"] }
        try flush()
        #expect(TagWriter.properties(of: url(2))["HUMEUR"] == "sombre")
        #expect(TagWriter.properties(of: url(2))["SALLE"] == "Club")
        // Le champ retiré du morceau 0 quitte son fichier, et seulement le sien.
        try catalog.edit(rows: [all[0]]) { $0.customFields = [:] }
        try flush()
        #expect(TagWriter.properties(of: url(0))["HUMEUR"] == nil)
        #expect(TagWriter.properties(of: url(2))["HUMEUR"] == "sombre")
    }

    @Test func uneAnalyseRateeNEffacePasLeBPMNiLaTonaliteDuFichier() throws {
        let row = try rows()[0]
        try TagWriter.write(Track(title: "Morceau 0"), fields: .analysis, bpm: 126, key: MusicalKey(tonic: 9, isMinor: true), to: url(0))
        // Une analyse qui trouve un BPM mais pas de tonalité, puis une analyse ratée.
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 128, key: nil), row: row)
        try flush()
        #expect(TagWriter.properties(of: url(0))["BPM"] == "128")
        #expect(TagWriter.properties(of: url(0))["INITIALKEY"] == "Am")
        try catalog.saveAnalysis(nil, row: row)
        try flush()
        #expect(TagWriter.properties(of: url(0))["BPM"] == "128")
        #expect(TagWriter.properties(of: url(0))["INITIALKEY"] == "Am")
    }

    @Test func ecrireLesInfosDJNEffacePasUneNoteQueSillonNAPas() throws {
        let all = try rows()
        try TagWriter.write(made("Morceau 0") { $0.rating = 4 }, fields: .rating, to: url(0))
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 124, key: nil), row: all[0])
        try flush()
        try catalog.edit(rows: [all[1]]) { $0.rating = 2 }
        try flush()
        #expect(try catalog.queueDJInfoWrites() == 2)
        #expect(try catalog.pendingWrites()[all[0]]?.fields == .analysis)
        #expect(try catalog.pendingWrites()[all[1]]?.fields == .rating)
        try flush()
        #expect(TagWriter.properties(of: url(0))["POPM"] == "204")
    }

    @Test func unBPMCorrigeDeuxFoisPendantLEcritureResteEnAttente() throws {
        let row = try rows()[0]
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 120, key: nil), row: row)
        let read = try #require(try catalog.pendingWrites()[row])
        // Pendant l'écriture, le BPM est corrigé : même champ, même masque.
        try catalog.setBPM([row: 60])
        try catalog.clearPendingWrite(row: row, written: read.stored.track, fields: read.fields, generation: read.generation)
        #expect(try catalog.pendingWrites()[row] != nil)
        try flush()
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(TagWriter.properties(of: url(0))["BPM"] == "60")
    }

    @Test func annulerUneCorrectionDuBPMLeRendALAnalyse() throws {
        let row = try rows()[0]
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 70, key: nil), row: row)
        let flags = try catalog.bpmEdited(rows: [row])
        #expect(flags[row] == false)
        let old = try catalog.multiplyBPM(rows: [row], by: 2)
        #expect(try catalog.bpmEdited(rows: [row])[row] == true)
        try catalog.setBPM(old, edited: flags)
        #expect(try catalog.bpmEdited(rows: [row])[row] == false)
        // L'analyse peut de nouveau changer ce BPM.
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 140, key: nil), row: row)
        #expect(try catalog.bpms(rows: [row])[row] == 140)
    }

    @Test func uneNoteChangeeAilleursEstVueAvantDEtreEcrasee() {
        let sillon = made("T") { $0.rating = 3 }, file = made("T") { $0.rating = 5; $0.isLoved = true }
        let found = FileChanges.differences(of: sillon, fileTrack: file, fileName: "T", pending: .rating)
        #expect(Set(found.map { $0.field.rawValue }) == [TagFields.rating.rawValue, TagFields.loved.rawValue])
        // Un fichier sans note ni cœur ne dit rien.
        #expect(FileChanges.differences(of: sillon, fileTrack: Track(title: "T"), fileName: "T", pending: []).isEmpty)
    }
}
