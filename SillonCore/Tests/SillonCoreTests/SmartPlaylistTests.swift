import Foundation
import Testing
@testable import SillonCore

/// Quatre morceaux analysés, reliés à un disque « A ».
@Suite("Playlists intelligentes")
struct SmartPlaylistTests {
    let catalog: Catalog
    let location = MusicLocation(id: UUID(), name: "A")
    /// Techno 128 BPM 8A en MP3, Techno 140 BPM 9A en AIFF, House 124 BPM 3B, Ambient sans BPM.
    let rows: [Int64]

    init() throws {
        catalog = try Catalog.inMemory()
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/A"))
        let specs: [(genre: String, bpm: Double?, key: Int?, path: String, rating: Int, days: Double)] = [
            ("Techno", 128, 21, "1.mp3", 5, 1),     // la mineur = 8A
            ("Techno", 140, 16, "2.aiff", 3, 10),   // mi mineur = 9A
            ("House", 124, 1, "3.mp3", 0, 100),     // ré♭ majeur = 3B
            ("Ambient", nil, nil, "4.mp3", 4, 400),
        ]
        var rows: [Int64] = []
        for (number, spec) in specs.enumerated() {
            var track = Track(title: "Morceau \(number + 1)")
            track.artist = "Artiste \(number + 1)"
            track.genre = spec.genre
            track.rating = spec.rating
            track.playCount = number
            track.dateAdded = Date().addingTimeInterval(-spec.days * 86_400)
            let row = try catalog.add(track, file: FileReference(locationID: location.id, path: spec.path))
            let lossless = spec.path.hasSuffix(".aiff")
            var analysis = TrackAnalysis(waveform: Waveform(levels: [0]), bpm: spec.bpm, key: spec.key.flatMap(MusicalKey.init(index:)))
            analysis.quality = QualityReport(
                format: AudioQuality(isLossless: lossless, bitRate: lossless ? 1411 : 320, sampleRate: 44_100, bitDepth: lossless ? 16 : 0),
                isAAC: false, channels: 2,
                measured: .init(cutoff: number == 2 ? 16_000 : nil, clipEvents: 0, isPadded16Bit: false, isMono: false,
                                decodedSeconds: 300, expectedSeconds: 300, readFailed: false))
            try catalog.saveAnalysis(analysis, row: row)
            rows.append(row)
        }
        self.rows = rows
    }

    func contents(_ rules: SmartRules) throws -> [Int64] {
        let id = try catalog.createSmartPlaylist(named: "Intelligente", rules: rules).id
        return try catalog.trackRows(matching: TrackQuery(scope: .playlist(id)))
    }

    @Test func lesConditionsFiltrent() throws {
        #expect(try contents(SmartRules(conditions: [.init(.genre, .is, text: "techno")])) == [rows[0], rows[1]])
        #expect(try contents(SmartRules(conditions: [.init(.genre, .contains, text: "o")])) == [rows[0], rows[1], rows[2]])
        #expect(try contents(SmartRules(conditions: [.init(.genre, .doesNotContain, text: "o")])) == [rows[3]])
        #expect(try contents(SmartRules(conditions: [.init(.bpm, .between, number: 130, number2: 120)])) == [rows[0], rows[2]])
        #expect(try contents(SmartRules(conditions: [.init(.bpm, .is, number: 128.2)])) == [rows[0]])
        #expect(try contents(SmartRules(conditions: [.init(.rating, .greaterThan, number: 3)])) == [rows[0], rows[3]])
        #expect(try contents(SmartRules(conditions: [.init(.dateAdded, .inLast, number: 30)])) == [rows[0], rows[1]])
        #expect(try contents(SmartRules(conditions: [.init(.format, .is, text: "AIFF")])) == [rows[1]])
        #expect(try contents(SmartRules(conditions: [.init(.bitRate, .lessThan, number: 1000)])) == [rows[0], rows[2], rows[3]])
        #expect(try contents(SmartRules(conditions: [.init(.quality, .hasIssue, text: "transcoded")])) == [rows[2]])
        #expect(try contents(SmartRules(conditions: [.init(.quality, .hasNoIssue)])) == [rows[0], rows[1], rows[3]])
    }

    @Test func lesCoeursFiltrentEtSeTrient() throws {
        try catalog.edit(rows: [rows[1], rows[3]]) { $0.isLoved = true }
        #expect(try contents(SmartRules(conditions: [.init(.loved, .is)])) == [rows[1], rows[3]])
        #expect(try contents(SmartRules(conditions: [.init(.loved, .isNot)])) == [rows[0], rows[2]])
        // Les aimés d'abord, et entre eux la meilleure note.
        var query = TrackQuery()
        query.sortKey = .loved
        query.ascending = false
        #expect(try Array(catalog.trackRows(matching: query).prefix(2)) == [rows[3], rows[1]])
    }

    @Test func remixeurInvitesEtVersionFiltrent() throws {
        try catalog.edit(rows: [rows[0]]) { $0.remixer = "Jeff Mills" }
        try catalog.edit(rows: [rows[1]]) { $0.featuring = "Jeff Mills" }
        try catalog.edit(rows: [rows[2]]) { $0.mixName = "Extended Mix" }
        #expect(try contents(SmartRules(conditions: [.init(.remixer, .contains, text: "mills")])) == [rows[0]])
        #expect(try contents(SmartRules(conditions: [.init(.featuring, .contains, text: "mills")])) == [rows[1]])
        #expect(try contents(SmartRules(conditions: [.init(.mixName, .is, text: "extended mix")])) == [rows[2]])
        #expect(try contents(SmartRules(conditions: [.init(.mixName, .doesNotContain, text: "extended")])) == [rows[0], rows[1], rows[3]])
    }

    @Test func toutesOuUneSeule() throws {
        let conditions: [SmartCondition] = [.init(.genre, .is, text: "Techno"), .init(.bpm, .lessThan, number: 130)]
        #expect(try contents(SmartRules(match: .all, conditions: conditions)) == [rows[0]])
        #expect(try contents(SmartRules(match: .any, conditions: conditions)) == [rows[0], rows[1], rows[2]])
        // Sans condition : toute la bibliothèque.
        #expect(try contents(SmartRules()) == rows)
    }

    @Test func lesTonalitesCompatiblesSuiventLaRoueCamelot() throws {
        // 8A : 7A, 8A, 9A et 8B.
        let compatible = SmartCondition.compatibleKeys(with: MusicalKey(index: 21)!).map(\.camelot).sorted()
        #expect(compatible == ["7A", "8A", "8B", "9A"])
        // 12A et 1A sont voisines.
        #expect(SmartCondition.compatibleKeys(with: MusicalKey(tonic: 1, isMinor: true)).map(\.camelot).contains("1A"))
        #expect(try contents(SmartRules(conditions: [.init(.key, .compatibleWith, number: 21)])) == [rows[0], rows[1]])
    }

    @Test func laLimiteGardeLesPlusRecents() throws {
        #expect(try contents(SmartRules(limit: 2, limitOrder: .recentlyAdded)) == [rows[0], rows[1]])
        #expect(try contents(SmartRules(limit: 1, limitOrder: .mostPlayed)) == [rows[3]])
    }

    @Test func laColonneDeGaucheEtLExportVoientLeContenuCalcule() throws {
        let rules = SmartRules(conditions: [.init(.genre, .is, text: "Techno")])
        let id = try catalog.createSmartPlaylist(named: "Techno", rules: rules).id
        let summary = try #require(try catalog.playlistSummaries().first { $0.id == id })
        #expect(summary.isSmart && summary.trackCount == 2)
        let exported = try #require(try catalog.exportContents().playlists.first { $0.id == id })
        #expect(exported.items == [rows[0], rows[1]])
        // Le contenu ne se modifie pas à la main.
        #expect(throws: Catalog.PlaylistError.smartPlaylist) { try catalog.setEntries([rows[2]], of: id) }
    }

    @Test func lesReglesSeModifientEtSAnnulent() throws {
        let id = try catalog.createSmartPlaylist(named: "Techno", rules: SmartRules(conditions: [.init(.genre, .is, text: "Techno")])).id
        let undo = try catalog.setSmartRules(SmartRules(conditions: [.init(.genre, .is, text: "House")]), of: id)
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .playlist(id))) == [rows[2]])
        _ = try catalog.restorePlaylists(undo)
        #expect(try catalog.smartRules(of: id)?.conditions.first?.text == "Techno")
        // Une playlist ordinaire n'a pas de règles.
        let plain = try catalog.createPlaylist(named: "Main").id
        #expect(try catalog.smartRules(of: plain) == nil)
        #expect(throws: Catalog.PlaylistError.notSmart) { try catalog.setSmartRules(SmartRules(), of: plain) }
    }
}

@Suite("Doublons")
struct DuplicateTests {
    @Test func lesDoublonsSeTrouventEtSeFusionnent() throws {
        let catalog = try Catalog.inMemory()
        let folder = FileManager.default.temporaryDirectory.appending(path: "doublons-\(UUID())")
        let location = MusicLocation(id: UUID(), name: "A")
        try catalog.saveLocation(location, folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }

        func add(_ title: String, _ artist: String, duration: Double, path: String, plays: Int, lossless: Bool) throws -> Int64 {
            var track = Track(title: title)
            track.artist = artist
            track.duration = duration
            track.playCount = plays
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("son".utf8).write(to: file)
            let row = try catalog.add(track, file: FileReference(locationID: location.id, path: path))
            var analysis = TrackAnalysis(waveform: Waveform(levels: [0]), bpm: nil, key: nil)
            analysis.quality = QualityReport(
                format: AudioQuality(isLossless: lossless, bitRate: lossless ? 1411 : 320, sampleRate: 44_100, bitDepth: lossless ? 16 : 0),
                isAAC: false, channels: 2,
                measured: .init(cutoff: nil, clipEvents: 0, isPadded16Bit: false, isMono: false,
                                decodedSeconds: duration, expectedSeconds: duration, readFailed: false))
            try catalog.saveAnalysis(analysis, row: row)
            return row
        }
        let mp3 = try add("Strings of Life", "Rhythim Is Rhythim", duration: 300, path: "Musique/a.mp3", plays: 4, lossless: false)
        let aiff = try add("strings of life", "RHYTHIM IS RHYTHIM", duration: 301.5, path: "Musique/a.aiff", plays: 1, lossless: true)
        _ = try add("Strings of Life", "Rhythim Is Rhythim", duration: 420, path: "Musique/remix.mp3", plays: 0, lossless: false)
        _ = try add("Autre", "Rhythim Is Rhythim", duration: 300, path: "Musique/b.mp3", plays: 0, lossless: false)

        // La version longue n'est pas un doublon ; l'AIFF passe en premier.
        #expect(try catalog.duplicateGroups() == [[aiff, mp3]])
        #expect(Set(try catalog.trackRows(matching: TrackQuery(scope: .duplicates))) == [aiff, mp3])

        let set = try catalog.createPlaylist(named: "Set").id
        try catalog.setEntries([mp3, aiff, mp3], of: set)
        let report = try catalog.mergeDuplicates(keeping: aiff, removing: [mp3], folders: [location.id: folder])

        #expect(try catalog.trackRows(matching: TrackQuery(scope: .playlist(set))) == [aiff, aiff, aiff])
        #expect(try catalog.tracks(rows: [aiff])[aiff]?.track.playCount == 5)
        #expect(try catalog.tracks(rows: [mp3]).isEmpty)
        #expect(report.archived.map(\.path) == ["Musique/a.mp3"])
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "Archive/a.mp3").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Musique/a.mp3").path))
        #expect(try catalog.duplicateGroups().isEmpty)
    }
}
