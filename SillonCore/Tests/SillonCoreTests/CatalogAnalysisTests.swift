import Foundation
import Testing
@testable import SillonCore

/// Trois morceaux reliés à un disque « A », ajoutés dans l'ordre 1, 2, 3.
@Suite("Analyse dans le catalogue")
struct CatalogAnalysisTests {
    let catalog: Catalog
    let location = MusicLocation(id: UUID(), name: "A")
    let rows: [Int64]

    init() throws {
        catalog = try Catalog.inMemory()
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/A"))
        var rows: [Int64] = []
        for number in 1...3 {
            var track = Track(title: "Morceau \(number)")
            track.dateAdded = Date(timeIntervalSince1970: Double(number))
            rows.append(try catalog.add(track, file: FileReference(locationID: location.id, path: "Musique/\(number).mp3")))
        }
        self.rows = rows
    }

    func analysis(bpm: Double?, key: Int?) -> TrackAnalysis {
        TrackAnalysis(waveform: Waveform(levels: [0, 128, 255]), bpm: bpm, key: key.flatMap(MusicalKey.init(index:)))
    }

    @Test func laDureeTotaleAdditionneLesMorceauxDemandes() throws {
        #expect(try catalog.totalDuration(ofRows: []) == 0)
        var first = Track(title: "Long"), second = Track(title: "Court")
        first.duration = 200
        second.duration = 100.5
        let a = try catalog.add(first, file: FileReference(locationID: location.id, path: "Musique/a.mp3"))
        let b = try catalog.add(second, file: FileReference(locationID: location.id, path: "Musique/b.mp3"))
        #expect(try catalog.totalDuration(ofRows: [a, b]) == 300.5)
        #expect(try catalog.totalDuration(ofRows: [a, rows[0]]) == 200)
        // Le même morceau deux fois dans une playlist compte deux fois.
        #expect(try catalog.totalDuration(ofRows: [b, a, b]) == 401)
    }

    @Test func lesMorceauxAAnalyserSontLesPlusRecentsDAbord() throws {
        #expect(try catalog.analysisBacklog() == 3)
        #expect(try catalog.tracksToAnalyze(in: [location.id], limit: 2).map(\.row) == [rows[2], rows[1]])
        // Un disque débranché : rien à analyser.
        #expect(try catalog.tracksToAnalyze(in: [UUID()], limit: 10).isEmpty)

        try catalog.saveAnalysis(analysis(bpm: 128, key: 21), row: rows[2])
        try catalog.saveAnalysis(nil, row: rows[1])
        #expect(try catalog.analysisBacklog() == 1)
        #expect(try catalog.tracksToAnalyze(in: [location.id], limit: 10).map(\.row) == [rows[0]])
    }

    @Test func leResultatSeRelitAvecLeMorceau() throws {
        try catalog.saveAnalysis(analysis(bpm: 124.5, key: 21), row: rows[0])
        let stored = try #require(try catalog.tracks(rows: [rows[0]])[rows[0]])
        #expect(stored.bpm == 124.5)
        #expect(stored.key?.camelot == "8A")
        #expect(try catalog.waveform(row: rows[0])?.levels == [0, 128, 255])
        #expect(try catalog.waveform(row: rows[1]) == nil)
    }

    @Test func leControleQualiteSeRangeSeFiltreEtSeTrie() throws {
        let format = AudioQuality(isLossless: false, bitRate: 320, sampleRate: 44_100, bitDepth: 0)
        func report(cutoff: Double?) -> QualityReport {
            QualityReport(format: format, isAAC: false, channels: 2,
                          measured: .init(cutoff: cutoff, clipEvents: 0, isPadded16Bit: false, isMono: false,
                                          decodedSeconds: 300, expectedSeconds: 300, readFailed: false))
        }
        var transcoded = analysis(bpm: 128, key: nil)
        transcoded.quality = report(cutoff: 16_000)
        var clean = analysis(bpm: 128, key: nil)
        clean.quality = report(cutoff: 20_068)
        try catalog.saveAnalysis(transcoded, row: rows[0])
        try catalog.saveAnalysis(clean, row: rows[1])
        try catalog.saveAnalysis(nil, row: rows[2])   // illisible : noté comme abîmé

        let stored = try catalog.tracks(rows: rows)
        #expect(stored[rows[0]]?.qualityIssues == [.transcoded])
        #expect(stored[rows[1]]?.qualityIssues == [])
        #expect(stored[rows[2]]?.qualityIssues == [.damaged])
        #expect(try catalog.qualityReport(row: rows[0])?.sourceBitRate == 128)
        #expect(try catalog.qualityIssueCount() == 2)

        // « Contrôle qualité » : les morceaux à défaut, le plus grave d'abord.
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .qualityIssues)) == [rows[2], rows[0]])
        var query = TrackQuery()
        query.sortKey = .quality
        #expect(try catalog.trackRows(matching: query) == [rows[2], rows[0], rows[1]])
    }

    @Test func lesProprietesDuFichierSeLisentEtSeTrient() throws {
        func analysis(bitRate: Int) -> TrackAnalysis {
            var result = self.analysis(bpm: nil, key: nil)
            result.quality = QualityReport(
                format: AudioQuality(isLossless: false, bitRate: bitRate, sampleRate: 44_100, bitDepth: 0), isAAC: false, channels: 2,
                measured: .init(cutoff: nil, clipEvents: 0, isPadded16Bit: false, isMono: false,
                                decodedSeconds: 300, expectedSeconds: 300, readFailed: false))
            return result
        }
        try catalog.saveAnalysis(analysis(bitRate: 320), row: rows[0])
        try catalog.saveAnalysis(analysis(bitRate: 128), row: rows[1])
        let stored = try catalog.tracks(rows: rows)
        #expect(stored[rows[0]]?.properties == FileProperties(format: "MP3", isLossless: false, bitRate: 320,
                                                              sampleRate: 44_100, bitDepth: 0, channels: 2))
        #expect(stored[rows[2]]?.properties == nil)   // pas encore analysé
        var query = TrackQuery()
        query.sortKey = .bitRate
        #expect(try catalog.trackRows(matching: query) == [rows[1], rows[0], rows[2]])
        query.sortKey = .format
        #expect(try catalog.trackRows(matching: query).last == rows[2])
        #expect(FileProperties.formatName(path: "a/b.m4a", isLossless: true) == "ALAC")
        #expect(FileProperties.formatName(path: "a/b.aiff", isLossless: true) == "AIFF")
    }

    @Test func doublerOuDiviserLeBPMSAnnuleEtSurvitAUneNouvelleAnalyse() throws {
        try catalog.saveAnalysis(analysis(bpm: 87, key: nil), row: rows[0])
        let undo = try catalog.multiplyBPM(rows: [rows[0], rows[1]], by: 2)
        #expect(undo == [rows[0]: 87])
        #expect(try catalog.tracks(rows: [rows[0]])[rows[0]]?.bpm == 174)

        // Une nouvelle analyse (fichier remplacé) garde la correction.
        try catalog.setFiles([rows[0]: FileReference(locationID: location.id, path: "Musique/1.aiff")])
        #expect(try catalog.tracksToAnalyze(in: [location.id], limit: 10).map(\.row).contains(rows[0]))
        try catalog.saveAnalysis(analysis(bpm: 87, key: 3), row: rows[0])
        #expect(try catalog.tracks(rows: [rows[0]])[rows[0]]?.bpm == 174)

        try catalog.setBPM(undo)
        #expect(try catalog.tracks(rows: [rows[0]])[rows[0]]?.bpm == 87)
    }

    @Test func reanalyserRemetDansLaFileEtGardeLesCorrections() throws {
        try catalog.saveAnalysis(analysis(bpm: 87, key: 3), row: rows[0])
        try catalog.saveAnalysis(analysis(bpm: 120, key: nil), row: rows[1])
        try catalog.multiplyBPM(rows: [rows[0]], by: 2)
        try catalog.setGrid(BeatGrid(firstBeat: 0.25, downbeat: 1), row: rows[0])
        #expect(try catalog.analysisBacklog() == 1)

        // rows[2] n'a jamais été analysé : il est déjà dans la file, rien ne change pour lui.
        try catalog.requestAnalysis(rows: [rows[0], rows[2]])
        #expect(try !catalog.isAnalyzed(row: rows[0]))
        #expect(try catalog.isAnalyzed(row: rows[1]))
        #expect(try catalog.analysisBacklog() == 2)
        // En attendant, les résultats restent.
        #expect(try catalog.tracks(rows: [rows[0]])[rows[0]]?.bpm == 174)
        #expect(try catalog.waveform(row: rows[0]) != nil)

        // La nouvelle analyse garde le BPM et la grille corrigés à la main, et met à jour le reste.
        var redone = analysis(bpm: 87, key: 5)
        redone.grid = BeatGrid(firstBeat: 0.5, downbeat: 0)
        try catalog.saveAnalysis(redone, row: rows[0])
        let stored = try #require(try catalog.tracks(rows: [rows[0]])[rows[0]])
        #expect(stored.bpm == 174)
        #expect(stored.key == MusicalKey(index: 5))
        #expect(try catalog.grid(row: rows[0]) == BeatGrid(firstBeat: 0.25, downbeat: 1))
        #expect(try catalog.isAnalyzed(row: rows[0]))
    }

    @Test func toutReanalyserRemetToutLaBibliothequeDansLaFile() throws {
        try catalog.saveAnalysis(analysis(bpm: 120, key: nil), row: rows[0])
        try catalog.saveAnalysis(analysis(bpm: 128, key: 3), row: rows[1])
        try catalog.requestFullAnalysis()
        #expect(try catalog.analysisBacklog() == rows.count)
        // Les résultats restent affichés en attendant.
        #expect(try catalog.tracks(rows: [rows[1]])[rows[1]]?.bpm == 128)
    }

    @Test func relierLeMemeFichierNeRelancePasLAnalyse() throws {
        try catalog.saveAnalysis(analysis(bpm: 120, key: nil), row: rows[0])
        try catalog.setFiles([rows[0]: FileReference(locationID: location.id, path: "Musique/1.mp3")])
        #expect(!(try catalog.tracksToAnalyze(in: [location.id], limit: 10).map(\.row).contains(rows[0])))
    }

    @Test func trieParBPMEtParTonaliteLesMorceauxNonAnalysesALaFin() throws {
        try catalog.saveAnalysis(analysis(bpm: 140, key: 21), row: rows[0])   // 8A
        try catalog.saveAnalysis(analysis(bpm: 90, key: 0), row: rows[2])     // 8B
        var query = TrackQuery()
        query.sortKey = .bpm
        #expect(try catalog.trackRows(matching: query) == [rows[2], rows[0], rows[1]])
        query.ascending = false
        #expect(try catalog.trackRows(matching: query) == [rows[0], rows[2], rows[1]])
        query.sortKey = .key
        query.ascending = true
        #expect(try catalog.trackRows(matching: query) == [rows[0], rows[2], rows[1]])
    }

    @Test func uneAnalyseNArrivePasSurUneLigneDevenueUnAutreMorceau() throws {
        let other = Track(title: "Autre")
        try catalog.saveAnalysis(analysis(bpm: 120, key: nil), row: rows[0], ifTrack: other.id)
        #expect(try catalog.isAnalyzed(row: rows[0]) == false)
        let own = try #require(try catalog.tracks(rows: [rows[0]])[rows[0]]).track.id
        try catalog.saveAnalysis(analysis(bpm: 120, key: nil), row: rows[0], ifTrack: own)
        #expect(try catalog.isAnalyzed(row: rows[0]))
    }
}
