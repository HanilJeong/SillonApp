import Foundation
import Testing
@testable import SillonCore

@Suite("Bilan de santé d'un set")
struct SetHealthTests {
    let location = MusicLocation(id: UUID(), name: "A")
    var folders: [MusicLocation.ID: URL] { [location.id: URL(filePath: "/tmp/A")] }

    /// Un morceau analysé, avec un fichier MP3 44,1 kHz par défaut ; `edit` en change ce qu'il faut.
    func track(_ title: String = "Titre", path: String = "Musique/a.mp3", format: String = "MP3", sampleRate: Double = 44_100,
               bitDepth: Int = 0, analyzed: Bool = true, bpm: Double? = 128, doubtful: Bool = false,
               issues: [QualityReport.Issue] = []) -> StoredTrack {
        var stored = StoredTrack(track: Track(title: title), file: FileReference(locationID: location.id, path: path))
        stored.isAnalyzed = analyzed
        stored.bpm = bpm
        stored.isBPMDoubtful = doubtful
        stored.qualityIssues = issues
        stored.properties = FileProperties(format: format, isLossless: bitDepth > 0, bitRate: 320, sampleRate: sampleRate, bitDepth: bitDepth, channels: 2)
        return stored
    }

    func report(_ tracks: [Int64: StoredTrack], rows: [Int64]? = nil, player: CDJProfile.Model = .cdj2000,
                folders: [MusicLocation.ID: URL]? = nil, hotCues: [Int64: Int] = [:],
                size: @escaping (URL) -> Int64? = { _ in 1_000 }) -> SetHealth.Report {
        SetHealth.check(rows: rows ?? tracks.keys.sorted(), stored: tracks, player: player, folders: folders ?? self.folders,
                        hotCueCounts: hotCues, fileSize: size)
    }

    func findings(_ kind: SetHealth.Kind, _ report: SetHealth.Report) -> [SetHealth.Finding] {
        report.findings.filter { $0.kind == kind }
    }

    @Test func rienATrouverDonneUnBilanVide() {
        let result = report([1: track()])
        #expect(result.isClean)
        #expect(result.affectedRows.isEmpty)
        #expect(result.summary == String(format: localized("%lld morceau"), 1))
        // Jamais une garantie, dans aucune des deux langues.
        let text = SetHealth.Report.nothingFoundText.lowercased()
        #expect(!text.contains("prêt") && !text.contains("ready"))
        #expect(text.contains("problème") || text.contains("problem"))
    }

    @Test func unFichierAbsentEtUnDisqueDebranche() {
        var other = track()
        other.file = FileReference(locationID: UUID(), path: "Musique/b.mp3")
        var unlinked = track()
        unlinked.file = nil
        let result = report([1: track(), 2: other, 3: unlinked], size: { $0.lastPathComponent == "a.mp3" ? nil : 5 })
        #expect(findings(.missingFile, result).map(\.row) == [1, 3])
        #expect(findings(.unpluggedDisk, result).map(\.row) == [2])
        #expect(findings(.missingFile, result).allSatisfy { $0.severity == .blocking })
        #expect(result.tracksWithoutSize == 3)
    }

    @Test func pasEncoreAnalyse() {
        let result = report([1: track(analyzed: false, bpm: nil)])
        #expect(findings(.notAnalyzed, result).count == 1)
        // Pas de BPM en plus : il n'est simplement pas encore connu.
        #expect(findings(.bpm, result).isEmpty)
    }

    /// Format, fréquence et bits : une ligne par lecteur.
    /// (format, fréquence, bits) → gravité attendue par lecteur : nil = rien à signaler.
    static let formatCases: [(String, Double, Int, [CDJProfile.Model: SetHealth.Severity?])] = [
        ("MP3", 44_100, 0, [.cdj2000: nil, .cdj2000NXS: nil, .cdj2000NXS2: nil, .cdj3000: nil, .cdj3000X: nil]),
        ("AIFF", 48_000, 24, [.cdj2000: nil, .cdj2000NXS: nil, .cdj2000NXS2: nil, .cdj3000: nil, .cdj3000X: nil]),
        ("FLAC", 44_100, 16, [.cdj2000: .blocking, .cdj2000NXS: .blocking, .cdj2000NXS2: nil, .cdj3000: nil, .cdj3000X: nil]),
        ("ALAC", 44_100, 16, [.cdj2000: .blocking, .cdj2000NXS: .blocking, .cdj2000NXS2: nil, .cdj3000: nil, .cdj3000X: nil]),
        ("OGG", 44_100, 0, [.cdj2000: .blocking, .cdj2000NXS: .blocking, .cdj2000NXS2: .blocking, .cdj3000: .blocking, .cdj3000X: .blocking]),
        ("WAV", 96_000, 24, [.cdj2000: .blocking, .cdj2000NXS: .blocking, .cdj2000NXS2: nil, .cdj3000: nil, .cdj3000X: nil]),
        ("WAV", 44_100, 32, [.cdj2000: .blocking, .cdj2000NXS: .blocking, .cdj2000NXS2: .blocking, .cdj3000: .blocking, .cdj3000X: .toCheck]),
    ]

    @Test(arguments: formatCases)
    func formatParLecteur(format: String, rate: Double, depth: Int, expected: [CDJProfile.Model: SetHealth.Severity?]) {
        for model in CDJProfile.Model.allCases {
            let result = report([1: track(format: format, sampleRate: rate, bitDepth: depth)], player: model)
            let found = findings(.format, result)
            let worst = found.map(\.severity).min()
            #expect(worst == expected[model]!, "\(format) \(rate) \(depth) sur \(model.name)")
            #expect(found.count <= 1)
        }
    }

    @Test func plusieursProblemesDeFormatSurUnMemeFichierSontTousDits() {
        let result = report([1: track(format: "FLAC", sampleRate: 96_000, bitDepth: 32)])
        #expect(findings(.format, result).count == 3)
        #expect(result.counts[.format] == 1)
    }

    @Test func sansAnalyseLeFormatVientDeLExtension() {
        var stored = track(path: "Musique/a.flac", analyzed: false)
        stored.properties = nil
        #expect(findings(.format, report([1: stored])).count == 1)
        stored.file = FileReference(locationID: location.id, path: "Musique/a.m4a")
        #expect(findings(.format, report([1: stored])).first?.severity == .blocking)
    }

    @Test func defautsDuControleQualite() {
        let result = report([1: track(issues: [.damaged, .lowBitRate, .fakeLossless])])
        let found = findings(.quality, result)
        #expect(found.map(\.severity) == [.blocking, .toCheck, .information])
        // Un fichier abîmé n'a pas de BPM : pas de constat de plus.
        let damaged = report([1: track(bpm: nil, issues: [.damaged])])
        #expect(findings(.bpm, damaged).isEmpty)
    }

    @Test func bpmDouteuxOuAbsent() {
        let result = report([1: track(bpm: 140, doubtful: true), 2: track(bpm: nil), 3: track()])
        #expect(findings(.bpm, result).map(\.row) == [1, 2])
        #expect(findings(.bpm, result).map(\.message) == [localized("BPM douteux"), localized("Pas de BPM")])
    }

    @Test func hotCuesAuDelaDeCeQueLeLecteurA() {
        let tracks: [Int64: StoredTrack] = [1: track(), 2: track(), 3: track()]
        let counts: [Int64: Int] = [1: 4, 2: 3]
        // CDJ-2000 : 3 hot cues. Le morceau 3, sans nombre fourni, n'est pas signalé.
        #expect(findings(.hotCues, report(tracks, hotCues: counts)).map(\.row) == [1])
        // NXS2 et 3000 : 8 hot cues.
        for model in [CDJProfile.Model.cdj2000NXS2, .cdj3000] {
            #expect(findings(.hotCues, report(tracks, player: model, hotCues: [1: 9, 2: 8])).map(\.row) == [1])
        }
        // NXS et 3000X : la limite n'a pas pu être vérifiée, rien n'est inventé.
        for model in [CDJProfile.Model.cdj2000NXS, .cdj3000X] {
            #expect(findings(.hotCues, report(tracks, player: model, hotCues: [1: 16])).isEmpty)
            #expect(CDJProfile.profile(for: model).hotCueLimit == nil)
        }
        #expect(findings(.hotCues, report(tracks)).isEmpty)
    }

    @Test func doublonsDansLaPlaylist() {
        let result = report([1: track(), 2: track()], rows: [1, 2, 1, 1])
        let found = findings(.duplicate, result)
        #expect(found.map(\.position) == [3, 4])
        #expect(found.allSatisfy { $0.row == 1 && $0.severity == .information })
        #expect(result.trackCount == 4)
        #expect(result.counts[.duplicate] == 1)
        #expect(result.affectedRows == [1])
        // Le doublon ne compte qu'une fois dans la place prise sur la clé.
        #expect(result.sizeOnStick == 2_000)
    }

    @Test func placeSurLaCleAvecDesFichiersAbsents() {
        var missing = track()
        missing.file = FileReference(locationID: location.id, path: "Musique/absent.mp3")
        let result = report([1: track(path: "Musique/a.mp3"), 2: track(path: "Musique/b.mp3"), 3: missing],
                            size: { $0.lastPathComponent == "absent.mp3" ? nil : ($0.lastPathComponent == "a.mp3" ? 700 : 300) })
        #expect(result.sizeOnStick == 1_000)
        #expect(result.tracksWithoutSize == 1)
    }

    @Test func leResumeCompteLesMorceauxParSorteDeConstat() {
        var tracks: [Int64: StoredTrack] = [:]
        for row in 1...3 { tracks[Int64(row)] = track(format: "FLAC", bitDepth: 16) }
        tracks[4] = track(path: "Musique/absent.mp3")
        let result = report(tracks, size: { $0.lastPathComponent == "absent.mp3" ? nil : 1 })
        #expect(result.summary == [String(format: localized("%lld morceaux"), 4), String(format: SetHealth.Kind.missingFile.summaryFormat(1), 1),
                                   String(format: SetHealth.Kind.format.summaryFormat(3), 3)].joined(separator: ", "))
        #expect(result.affectedRows == [1, 2, 3, 4])
        #expect(result.rows(of: .format) == [1, 2, 3])
        #expect(!result.isClean)
    }

    @Test func lAvertissementDeLaCDJ3000XEtLesLacunesSontDits() {
        #expect(CDJProfile.profile(for: .cdj2000).notes.isEmpty)
        let notes = CDJProfile.profile(for: .cdj3000X).notes
        #expect(notes.contains { $0.contains("OneLibrary") && $0.contains("6.7.2") })
        for model in [CDJProfile.Model.cdj2000NXS, .cdj3000X] {
            #expect(!CDJProfile.profile(for: model).notes.isEmpty)
        }
        for model in [CDJProfile.Model.cdj2000NXS2, .cdj3000] {
            #expect(CDJProfile.profile(for: model).notes.isEmpty)
        }
    }

    @Test func leBilanLitUneVraiePlaylistDuCatalogue() throws {
        let catalog = try Catalog.inMemory()
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/A"))
        let a = try catalog.add(Track(title: "A"), file: FileReference(locationID: location.id, path: "Musique/a.flac"))
        let b = try catalog.add(Track(title: "B"), file: FileReference(locationID: location.id, path: "Musique/b.mp3"))
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: [0, 128]), bpm: 120, key: nil), row: b)
        var steps: [Int] = []
        let result = try SetHealth.check(catalog, rows: [b, a, b], player: .cdj2000, folders: folders,
                                         fileSize: { _ in 10 }, progress: { done, _ in steps.append(done) })
        #expect(result.trackCount == 3)
        #expect(findings(.notAnalyzed, result).map(\.row) == [a])
        #expect(findings(.format, result).map(\.row) == [a])
        #expect(findings(.duplicate, result).map(\.row) == [b])
        #expect(result.sizeOnStick == 20)
        #expect(steps.last == 2)
    }
}
