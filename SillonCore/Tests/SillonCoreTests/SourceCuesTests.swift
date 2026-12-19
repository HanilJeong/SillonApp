import AVFoundation
import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Un export rekordbox : une collection de `TRACK`, sans playlists.
private func rekordboxXML(_ tracks: [String]) -> Data {
    Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <DJ_PLAYLISTS Version="1.0.0">
      <PRODUCT Name="rekordbox" Version="6.8.5" Company="AlphaTheta"/>
      <COLLECTION Entries="\(tracks.count)">
      \(tracks.joined(separator: "\n"))
      </COLLECTION>
      <PLAYLISTS><NODE Type="0" Name="ROOT" Count="0"/></PLAYLISTS>
    </DJ_PLAYLISTS>
    """.utf8)
}

/// L'emplacement d'un fichier comme rekordbox l'écrit : `file://localhost/`, encodé en pourcentage.
private func rekordboxLocation(_ path: String) -> String {
    "file://localhost" + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
}

/// Une entrée de collection avec deux hot cues, un memory cue et une ancre (ou `marks` à la place).
private func entry(_ id: Int, name: String, location: String, marks: String? = nil) -> String {
    let marks = marks ?? """
        <TEMPO Inizio="0.050" Bpm="126.00" Metro="4/4" Battito="1"/>
        <POSITION_MARK Name="" Type="0" Start="0.050" Num="-1"/>
        <POSITION_MARK Name="Drop" Type="0" Start="61.000" Num="0" Red="40" Green="226" Blue="20"/>
        <POSITION_MARK Name="" Type="0" Start="92.000" Num="1" Red="255" Green="0" Blue="0"/>
        """
    return "<TRACK TrackID=\"\(id)\" Name=\"\(name)\" Artist=\"DJ\" TotalTime=\"1\" AverageBpm=\"126.00\" Tonality=\"Am\" Location=\"\(location)\">\(marks)</TRACK>"
}

// MARK: - Lecture de l'XML

@Suite("Cues rekordbox : lecture de l'export")
struct RekordboxCueReadingTests {

    @Test("Hot cues, boucles hot et memory, fondus, chargement, couleurs, plusieurs ancres, type inconnu")
    func exportEnrichi() throws {
        let xml = rekordboxXML(["""
            <TRACK TrackID="1" Name="Nuit" Artist="DJ" TotalTime="372" AverageBpm="124.00" Tonality="Am" Location="file://localhost/Musique/nuit.aiff">
              <TEMPO Inizio="0.025" Bpm="124.00" Metro="4/4" Battito="1"/>
              <TEMPO Inizio="64.541" Bpm="124.00" Metro="4/4" Battito="3"/>
              <TEMPO Inizio="120.000" Bpm="125.50" Metro="3/4" Battito="2"/>
              <POSITION_MARK Name="" Type="0" Start="0.025" Num="-1"/>
              <POSITION_MARK Name="Drop" Type="0" Start="64.541" Num="0" Red="40" Green="226" Blue="20"/>
              <POSITION_MARK Name="" Type="0" Start="96.123" Num="7" Red="255" Green="0" Blue="0"/>
              <POSITION_MARK Name="Boucle" Type="4" Start="32.000" End="35.871" Num="2" Red="0" Green="0" Blue="255"/>
              <POSITION_MARK Name="" Type="4" Start="128.000" End="130.000" Num="-1"/>
              <POSITION_MARK Name="" Type="1" Start="1.000" End="4.000" Num="-1"/>
              <POSITION_MARK Name="" Type="2" Start="360.000" End="372.000" Num="-1"/>
              <POSITION_MARK Name="" Type="3" Start="0.500" Num="-1"/>
              <POSITION_MARK Name="Nouveau" Type="9" Start="10.000" Num="-1"/>
              <POSITION_MARK Name="" Type="0" Start="abc" Num="-1"/>
              <TEMPO Bpm="120.00"/>
            </TRACK>
            """,
            #"<TRACK TrackID="2" Name="Sans rien" Location="file://localhost/Musique/rien.aiff"/>"#,
            #"<TRACK TrackID="3" Name="Pas analysé" AverageBpm="0.00" Tonality="" Location="file://localhost/Musique/vide.aiff"/>"#,
        ])
        let result = try RekordboxImporter.importLibrary(from: xml)
        #expect(result.library.tracks.count == 3)
        #expect(result.cueEntries.count == 1)
        let found = try #require(result.cueEntries.first)
        #expect(found.source == "rekordbox" && found.title == "Nuit" && found.artist == "DJ" && found.duration == 372)
        #expect(found.location == "file://localhost/Musique/nuit.aiff")
        #expect(found.trackID == result.library.tracks.first { $0.title == "Nuit" }?.id)
        let marks = found.marks
        #expect(marks.bpm == 124 && marks.key == "Am")
        #expect(marks.anchors == [SourceGridAnchor(time: 0.025, bpm: 124, meter: "4/4", beat: 1),
                                  SourceGridAnchor(time: 64.541, bpm: 124, meter: "4/4", beat: 3),
                                  SourceGridAnchor(time: 120, bpm: 125.5, meter: "3/4", beat: 2)])
        #expect(marks.cues == [
            SourceCue(type: 0, slot: -1, start: 0.025),
            SourceCue(type: 0, slot: 0, start: 64.541, name: "Drop", color: 0x28E214),
            SourceCue(type: 0, slot: 7, start: 96.123, color: 0xFF0000),
            SourceCue(type: 4, slot: 2, start: 32, end: 35.871, name: "Boucle", color: 0x0000FF),
            SourceCue(type: 4, slot: -1, start: 128, end: 130),
            SourceCue(type: 1, slot: -1, start: 1, end: 4),
            SourceCue(type: 2, slot: -1, start: 360, end: 372),
            SourceCue(type: 3, slot: -1, start: 0.5),
            // Un type que Sillon ne connaît pas : gardé tel quel.
            SourceCue(type: 9, slot: -1, start: 10, name: "Nouveau"),
        ])
        #expect(marks.cues.count { $0.isHotCue } == 3)
        // Une position illisible n'est pas inventée : elle est signalée.
        #expect(result.skipped.contains { $0.contains("2") && $0.contains("rekordbox") })
    }

    @Test("Les nombres se lisent avec un point, quelle que soit la langue du Mac")
    func nombres() throws {
        let xml = rekordboxXML([entry(1, name: "Virgule", location: "file://localhost/Musique/v.aiff", marks: """
            <TEMPO Inizio="0,5" Bpm="128" Metro="4/4" Battito="1"/>
            <POSITION_MARK Name="" Type="0" Start="1234.5" Num="-1"/>
            """)])
        let marks = try #require(try RekordboxImporter.importLibrary(from: xml).cueEntries.first?.marks)
        #expect(marks.anchors.first?.time == 0.5 && marks.anchors.first?.bpm == 128)
        #expect(marks.cues.first?.start == 1234.5)
    }
}

// MARK: - Comparer les emplacements

@Suite("Cues rekordbox : emplacements comparés")
struct CuePathTests {
    @Test("Encodage, file://localhost/, accents composés ou non, casse")
    func comparaisons() throws {
        var index = PathMatcher.Index()
        index.insert("/Musique/Été/Café.aiff", row: 1)
        let decomposed = "/Musique/Été/Café.aiff".decomposedStringWithCanonicalMapping
        #expect(index.rows(at: decomposed, ignoringCase: false) == [1])
        #expect(index.rows(at: "/musique/été/CAFÉ.aiff", ignoringCase: false).isEmpty)
        #expect(index.rows(at: "/musique/été/CAFÉ.aiff", ignoringCase: true) == [1])
        #expect(index.rows(at: "/Musique/Été/Cafe.aiff", ignoringCase: true).isEmpty)

        let url = try #require(SourceImport.fileURL(fromURLString: rekordboxLocation(decomposed)))
        #expect(PathMatcher.exactKey(url.path) == PathMatcher.exactKey("/Musique/Été/Café.aiff"))
        let plain = try #require(SourceImport.fileURL(fromURLString: "file:///Musique/%C3%89t%C3%A9/Caf%C3%A9.aiff"))
        #expect(index.rows(at: plain.standardizedFileURL.path, ignoringCase: false) == [1])
        #expect(SourceImport.fileURL(fromURLString: "http://exemple.com/a.mp3") == nil)
        // rekordbox laisse « # » et « ? » tels quels : le chemin n'est pas coupé.
        #expect(SourceImport.fileURL(fromURLString: "file://localhost/Musique/Face%20A/Piste%20#3%20(quoi%20?).mp3")?.path == "/Musique/Face A/Piste #3 (quoi ?).mp3")
        #expect(SourceImport.fileURL(fromURLString: "file://localhost/Musique/100%25%20%231.mp3")?.path == "/Musique/100% #1.mp3")
        #expect(PathMatcher.sameName("Café.aiff", "CAFE\u{301}.AIFF", ignoringCase: true))
        #expect(!PathMatcher.sameName("Café.aiff", "CAFÉ.aiff", ignoringCase: false))
    }

    @Test("La casse compte selon le disque ; un disque introuvable la fait compter")
    func casseDuDisque() throws {
        var matcher = PathMatcher()
        let temporary = FileManager.default.temporaryDirectory.appending(path: "inexistant/a.mp3")
        let sensitive = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        #expect(matcher.ignoresCase(temporary) == (sensitive == false))
        #expect(!matcher.ignoresCase(URL(filePath: "/Volumes/Disque-\(UUID().uuidString)/a.mp3")) || sensitive == false)
    }
}

// MARK: - Rattacher, mettre de côté, garder

@Suite("Cues rekordbox : rattachés seulement quand c'est certain")
struct SourceCuesTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }
    var backups: URL { sandbox.root.appending(path: "Catalogue/Sauvegardes") }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Disque/Sillon"))
    }

    @discardableResult
    func writeSound(_ path: String, seconds: Double = 1) throws -> URL {
        let url = sandbox.root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        var settings = format.settings
        if url.pathExtension == "m4a" {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 64_000]
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 44_100))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            let sample = 0.5 * Float(sin(2 * Double.pi * 440 * Double(frame) / 44_100))
            buffer.floatChannelData![0][frame] = sample
            buffer.floatChannelData![1][frame] = sample
        }
        try file.write(from: buffer)
        return url
    }

    /// Ajoute un fichier par la porte d'entrée ; rend son morceau et le chemin complet de son fichier dans la bibliothèque.
    func addToLibrary(_ path: String, seconds: Double = 1) async throws -> (row: Int64, file: URL) {
        let source = try writeSound(path, seconds: seconds)
        let report = try await MusicImporter.add([source], into: library, location: location, catalog: catalog)
        let row = try #require(report.rows[source])
        let stored = try #require(try catalog.tracks(rows: [row])[row]?.file)
        return (row, library.appending(path: stored.path))
    }

    func importXML(_ tracks: [String]) async throws -> SourceImport.ApplyReport {
        let result = try RekordboxImporter.importLibrary(from: rekordboxXML(tracks))
        return try await SourceImport.apply(result, named: "rekordbox", software: "rekordbox", into: library, location: location,
                                           catalog: catalog, backups: backups)
    }

    func count(_ table: String) throws -> Int {
        try catalog.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    /// Une colonne de chaque mise de côté, dans l'ordre (hors des tests `async`, où la lecture serait asynchrone).
    func stash(_ column: String) throws -> [String?] {
        try catalog.db.read { try String?.fetchAll($0, sql: "SELECT \(column) FROM cueStash ORDER BY id") }
    }

    func playlistRows() throws -> [Int64] {
        try catalog.db.read { try Int64.fetchAll($0, sql: "SELECT trackRowID FROM playlistEntry") }
    }

    func markReplaced(_ row: Int64) throws {
        try catalog.db.write { try Catalog.record($0, row: row, kind: .replaced) }
    }

    func stashReasons() throws -> [String] {
        try catalog.db.read { try String.fetchAll($0, sql: "SELECT reason FROM cueStash ORDER BY id") }
    }

    /// Des cues posés directement sur un morceau, pour les tests qui ne passent pas par un import.
    func giveCues(_ row: Int64, start: Double, location: String = "file://localhost/ailleurs.aiff") throws {
        let marks = SourceCues(cues: [SourceCue(type: 0, slot: 0, start: start)], anchors: [SourceGridAnchor(time: 0.1, bpm: 120)], bpm: 120)
        try catalog.storeSourceCues(attaching: [(row, SourceCueEntry(source: "rekordbox", location: location, title: nil, artist: nil,
                                                                     duration: nil, trackID: nil, marks: marks))],
                                    settingAside: [], backups: nil)
    }

    // MARK: Règle 1

    @Test("Règle 1 : l'emplacement rekordbox est le fichier actuel, écrit autrement (accents décomposés, encodage)")
    func regleFichierActuel() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Été café.wav")
        let path = file.path.decomposedStringWithCanonicalMapping
        let report = try await importXML([entry(1, name: "Été café", location: rekordboxLocation(path))])
        #expect(report.cueTracks == 1 && report.cuesSetAside == 0)
        let cues = try catalog.cues(row: row)
        #expect(cues.cues.count == 3 && cues.anchors.count == 1 && cues.bpm == 126 && cues.key == "Am")
        #expect(try catalog.hotCueCounts(rows: [row]) == [row: 2])
        #expect(try catalog.cueTrackCount() == 1 && catalog.cueStashCount() == 0)
        // L'analyse de Sillon n'est pas touchée.
        #expect(try count("analysis") == 0)
        // Une ligne au registre, avec les comptes.
        let line = try #require(try catalog.history(row: row).first { $0.kind == .sourceCues })
        #expect(line.detail["software"] == "rekordbox" && line.detail["cues"] == "3" && line.detail["hotCues"] == "2"
                && line.detail["anchors"] == "1")
        // Une sauvegarde juste avant.
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)
    }

    @Test("Règle 1 : la casse diffère, sur un disque qui ne la distingue pas")
    func regleCasse() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Minuscules.wav")
        var matcher = PathMatcher()
        let ignoresCase = matcher.ignoresCase(file)
        let report = try await importXML([entry(1, name: "M", location: rekordboxLocation(file.path.uppercased()))])
        #expect(report.cueTracks == (ignoresCase ? 1 : 0))
        #expect(try catalog.cues(row: row).cues.isEmpty == !ignoresCase)
    }

    // MARK: Règle 2

    @Test("Règle 2 : l'ancien emplacement iTunes, même nom de fichier ; pas si le nom a changé ou si le fichier a été remplacé")
    func regleAncienEmplacement() async throws {
        let old = "/Users/dj/Music/iTunes/iTunes Media/Music/DJ/"
        func iTunesTrack(_ title: String, file: String) throws -> Int64 {
            var track = Track(title: title)
            track.sourceLocation = URL(string: rekordboxLocation(old + "\(title).aiff"))
            return try catalog.add(track, file: FileReference(locationID: location.id, path: "Musique/DJ/\(file)"))
        }
        let same = try iTunesTrack("Même nom", file: "Même nom.aiff")
        let renamed = try iTunesTrack("Converti", file: "Converti.mp3")
        let replaced = try iTunesTrack("Remplacé", file: "Remplacé.aiff")
        try markReplaced(replaced)
        let report = try await importXML([
            entry(1, name: "Même nom", location: rekordboxLocation(old + "Même nom.aiff")),
            entry(2, name: "Converti", location: rekordboxLocation(old + "Converti.aiff")),
            entry(3, name: "Remplacé", location: rekordboxLocation(old + "Remplacé.aiff")),
        ])
        #expect(report.cueTracks == 1 && report.cuesSetAside == 2)
        #expect(try catalog.cues(row: same).cues.count == 3)
        #expect(try catalog.cues(row: renamed).cues.isEmpty && catalog.cues(row: replaced).cues.isEmpty)
        #expect(try stashReasons() == ["aucun morceau sûr", "aucun morceau sûr"])
    }

    // MARK: Règle 3

    @Test("Règle 3 : un fichier ajouté par cet import ; un fichier « déjà là » est mis de côté")
    func regleFichierAjoute() async throws {
        let fresh = try writeSound("rekordbox/Nouveau.wav", seconds: 2)
        // Le même morceau (même titre, même durée) que celui déjà dans la bibliothèque, mais un autre fichier.
        _ = try await addToLibrary("Arrivées/Doublon.wav")
        let duplicate = try writeSound("rekordbox/Doublon.wav")
        let report = try await importXML([
            entry(1, name: "Nouveau", location: rekordboxLocation(fresh.path)),
            entry(2, name: "Doublon", location: rekordboxLocation(duplicate.path)),
        ])
        #expect(report.music.added == 1 && report.music.alreadyThere == 1)
        #expect(report.cueTracks == 1 && report.cuesSetAside == 1)
        let row = try #require(report.music.rows.first { $0.key.path == fresh.path }?.value)
        #expect(try catalog.cues(row: row).cues.count == 3)
        #expect(try stashReasons() == ["aucun morceau sûr"])
        // Le réimport retrouve le morceau ajouté la première fois (même emplacement déjà rattaché), sans rien doubler.
        let again = try await importXML([
            entry(1, name: "Nouveau", location: rekordboxLocation(fresh.path)),
            entry(2, name: "Doublon", location: rekordboxLocation(duplicate.path)),
        ])
        #expect(again.cueTracks == 1 && again.cuesSetAside == 1)
        #expect(try count("cue") == 3 && count("cueStash") == 1)
    }

    @Test("La porte d'entrée dit quel morceau a reçu chaque fichier entier")
    func lignesDeLaPorteDEntree() async throws {
        let first = try writeSound("Arrivées/Un.wav")
        let report = try await MusicImporter.add([first], into: library, location: location, catalog: catalog)
        let row = try #require(report.rows[first])
        #expect(try catalog.tracks(rows: [row])[row]?.track.title == "Un")
        // Le même fichier une seconde fois : laissé de côté, aucune ligne.
        let second = try await MusicImporter.add([first], into: library, location: location, catalog: catalog)
        #expect(second.alreadyThere == 1 && second.rows.isEmpty)
    }

    // MARK: Mises de côté

    @Test("Deux entrées pour un même morceau, une entrée pour deux morceaux, un emplacement illisible : mis de côté")
    func ambiguites() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Partagé.wav")
        let (other, otherFile) = try await addToLibrary("Arrivées/Deux fois.wav", seconds: 2)
        // Deux morceaux reliés au même fichier.
        let shared = try #require(try catalog.tracks(rows: [other])[other]?.file)
        var copy = Track(title: "Copie")
        copy.duration = 9
        let twin = try catalog.add(copy, file: shared)
        let report = try await importXML([
            entry(1, name: "A", location: rekordboxLocation(file.path.precomposedStringWithCanonicalMapping)),
            entry(2, name: "A bis", location: rekordboxLocation(file.path.decomposedStringWithCanonicalMapping)),
            entry(3, name: "B", location: rekordboxLocation(otherFile.path)),
            entry(4, name: "Web", location: "http://exemple.com/a.mp3"),
            "<TRACK TrackID=\"5\" Name=\"Sans emplacement\">\(#"<POSITION_MARK Type="0" Start="1.0" Num="0"/>"#)</TRACK>",
        ])
        #expect(report.cueTracks == 0 && report.cuesSetAside == 5)
        #expect(try stashReasons() == ["plusieurs entrées pour un morceau", "plusieurs entrées pour un morceau",
                                       "plusieurs morceaux", "emplacement illisible", "emplacement illisible"])
        #expect(try catalog.cueTrackCount(rows: [row, other, twin]) == 0)
        // Ce qui est gardé suffit à rattacher plus tard : emplacement, titre, artiste, durée, cues.
        #expect(try stash("path")[2] == rekordboxLocation(otherFile.path) && stash("title")[2] == "B")
        #expect(try stash("artist")[2] == "DJ" && stash("duration")[2] == "1.0" && stash("source")[2] == "rekordbox")
        let data = try #require(try stash("data")[2]?.data(using: .utf8))
        #expect(try JSONDecoder().decode(SourceCues.self, from: data).cues.count == 3)
    }

    @Test("Le même export deux fois ne double rien ; un export sans cues n'efface rien ; une grille seule ne touche pas aux cues")
    func reimport() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Morceau.wav")
        let location = rekordboxLocation(file.path)
        let tracks = [entry(1, name: "Morceau", location: location), entry(2, name: "Perdu", location: rekordboxLocation("/nulle/part.aiff"))]
        _ = try await importXML(tracks)
        let second = try await importXML(tracks)
        #expect(second.cueTracks == 1 && second.cuesSetAside == 1)
        #expect(try count("cue") == 3 && count("gridAnchor") == 1 && count("cueStash") == 1)
        #expect(try catalog.history(row: row).count { $0.kind == .sourceCues } == 1)

        // Sans cues ni grille : rien ne part.
        _ = try await importXML([entry(1, name: "Morceau", location: location, marks: "")])
        #expect(try catalog.cues(row: row).cues.count == 3 && catalog.cues(row: row).anchors.count == 1)

        // Une nouvelle grille seule : la grille change, les cues restent.
        _ = try await importXML([entry(1, name: "Morceau", location: location,
                                       marks: #"<TEMPO Inizio="0.2" Bpm="127" Metro="4/4" Battito="2"/><TEMPO Inizio="30" Bpm="128" Metro="4/4" Battito="1"/>"#)])
        let cues = try catalog.cues(row: row)
        #expect(cues.cues.count == 3 && cues.anchors.map(\.bpm) == [127, 128])
        // De nouveaux cues remplacent les anciens.
        _ = try await importXML([entry(1, name: "Morceau", location: location, marks: #"<POSITION_MARK Type="0" Start="5" Num="3"/>"#)])
        #expect(try catalog.cues(row: row).cues == [SourceCue(type: 0, slot: 3, start: 5)])
        #expect(try catalog.history(row: row).count { $0.kind == .sourceCues } == 3)
    }

    // MARK: Réimports douteux

    @Test("Un fichier remplacé depuis l'import : le réimport de l'ancien emplacement ne touche pas aux cues, il les met de côté")
    func reimportApresRemplacement() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Version.wav")
        let location = rekordboxLocation(file.path)
        _ = try await importXML([entry(1, name: "Version", location: location)])
        let before = try catalog.cues(row: row)
        let other = try writeSound("Achats/Version.wav", seconds: 1)
        var used = try catalog.usedPaths(in: self.location.id)
        try await FileReplacement.replace(rows: [row], with: other, convertForCDJ: false, into: library, location: self.location,
                                          catalog: catalog, locations: [self.location.id: library], usedPaths: &used)

        let report = try await importXML([entry(1, name: "Version", location: location,
                                                marks: #"<POSITION_MARK Type="0" Start="5" Num="3"/>"#)])
        #expect(report.cueTracks == 0 && report.cuesSetAside == 1)
        #expect(try catalog.cues(row: row) == before)
        #expect(try stashReasons() == ["aucun morceau sûr"])
    }

    @Test("Un repère illisible ou un TrackID en double : l'entrée est mise de côté, les cues déjà gardés restent")
    func entreeDouteuse() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Douteux.wav")
        let location = rekordboxLocation(file.path)
        _ = try await importXML([entry(1, name: "Douteux", location: location)])
        let before = try catalog.cues(row: row)

        // Un repère de plus mais l'un est illisible : rien ne remplace l'ancien ensemble.
        let partial = try await importXML([entry(1, name: "Douteux", location: location, marks: """
            <POSITION_MARK Type="0" Start="1.0" Num="0"/><POSITION_MARK Type="0" Start="abc" Num="1"/>
            """)])
        #expect(partial.cueTracks == 0 && partial.cuesSetAside == 1)
        #expect(try catalog.cues(row: row) == before)
        #expect(try stashReasons() == ["entrée douteuse"])

        // Le même TrackID deux fois : les deux sont gardés à part, aucun n'est rattaché.
        let twice = try await importXML([entry(1, name: "Douteux", location: location,
                                               marks: #"<POSITION_MARK Type="0" Start="7" Num="0"/>"#),
                                         entry(1, name: "Douteux", location: location,
                                               marks: #"<POSITION_MARK Type="0" Start="8" Num="0"/>"#)])
        #expect(twice.cueTracks == 0 && twice.cuesSetAside == 2)
        #expect(try catalog.cues(row: row) == before)
        #expect(try count("cueStash") == 3)
    }

    @Test("De nouveaux cues valides remplacent les anciens, qui sont mis de côté")
    func ancienEnsembleMisDeCote() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Change.wav")
        let location = rekordboxLocation(file.path)
        _ = try await importXML([entry(1, name: "Change", location: location)])
        _ = try await importXML([entry(1, name: "Change", location: location, marks: #"<POSITION_MARK Type="0" Start="5" Num="3"/>"#)])
        #expect(try catalog.cues(row: row).cues == [SourceCue(type: 0, slot: 3, start: 5)])
        #expect(try stashReasons() == ["cues remplacés par un import"])
        let data = try #require(try stash("data")[0]?.data(using: .utf8))
        #expect(try JSONDecoder().decode(SourceCues.self, from: data).cues.count == 3)
    }

    @Test("Un fichier qui n'améliore que la ligne 20 : la playlist suit les cues, pas la ligne 10")
    func playlistEtCuesSurLeMemeMorceau() async throws {
        // Ligne 1 : le fichier sans perte ; ligne 2 : un doublon plus faible, à améliorer.
        let (first, _) = try await addToLibrary("Arrivées/Double.wav")
        let weak = try writeSound("Faible/Double.m4a")
        let stored = FileReference(locationID: location.id, path: "Musique/Autre/Double.m4a")
        try FileManager.default.createDirectory(at: library.appending(path: "Musique/Autre"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: weak, to: library.appending(path: stored.path))
        var track = Track(title: "Double")
        track.duration = 1
        let second = try catalog.add(track, file: stored)
        #expect(first < second)

        let better = try writeSound("rekordbox/Double.wav")
        let xml = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <DJ_PLAYLISTS Version="1.0.0"><COLLECTION Entries="1">
            \(entry(1, name: "Double", location: rekordboxLocation(better.path)))
            </COLLECTION><PLAYLISTS><NODE Type="0" Name="ROOT" Count="1">
            <NODE Name="Set" Type="1" KeyType="0" Entries="1"><TRACK Key="1"/></NODE></NODE></PLAYLISTS></DJ_PLAYLISTS>
            """.utf8)
        let result = try RekordboxImporter.importLibrary(from: xml)
        let report = try await SourceImport.apply(result, named: "rekordbox", software: "rekordbox", into: library, location: location,
                                                  catalog: catalog, backups: backups)
        #expect(report.music.rows[better] == second)
        #expect(try catalog.cues(row: second).cues.count == 3 && catalog.cues(row: first).cues.isEmpty)
        #expect(try playlistRows() == [second])
    }

    // MARK: Ne jamais partir en silence

    @Test("Fusion de doublons : les cues passent au morceau gardé, ou sont mis de côté s'il a déjà les siens")
    func fusion() throws {
        func track(_ title: String) throws -> Int64 {
            try catalog.add(Track(title: title), file: FileReference(locationID: location.id, path: "Musique/\(title).aiff"))
        }
        let keep = try track("Gardé"), first = try track("Premier"), second = try track("Second")
        try giveCues(first, start: 1)
        try giveCues(second, start: 2)
        _ = try catalog.mergeDuplicates(keeping: keep, removing: [first, second], folders: [:])
        #expect(try catalog.cues(row: keep).cues.map(\.start) == [1])
        #expect(try stashReasons() == ["fusion de doublons"])
        #expect(try count("cue") == 1 && count("gridAnchor") == 1 && count("sourceAnalysis") == 1)

        let other = try track("Autre")
        try giveCues(other, start: 3)
        _ = try catalog.mergeDuplicates(keeping: keep, removing: [other], folders: [:])
        #expect(try catalog.cues(row: keep).cues.map(\.start) == [1])
        #expect(try stashReasons() == ["fusion de doublons", "fusion de doublons"])
    }

    @Test("Retirer un morceau met ses cues de côté")
    func retrait() async throws {
        let (row, file) = try await addToLibrary("Arrivées/À retirer.wav")
        _ = try await importXML([entry(1, name: "À retirer", location: rekordboxLocation(file.path))])
        let report = try catalog.removeFromLibrary(rows: [row], folders: [location.id: library], trash: { _ in })
        #expect(report.removed == 1)
        #expect(try stashReasons() == ["morceau retiré"])
        #expect(try count("cue") == 0 && count("sourceAnalysis") == 0)
        #expect(try stash("path") == [rekordboxLocation(file.path)])
    }

    @Test("Réimport iTunes complet : sauvegarde juste avant, cues mis de côté")
    func reimportITunes() throws {
        let row = try catalog.add(Track(title: "Ancien"), file: FileReference(locationID: location.id, path: "Musique/Ancien.aiff"))
        try giveCues(row, start: 4)
        try catalog.replaceContents(with: Library(tracks: [Track(title: "Nouveau")], playlists: []), backups: backups)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).count == 1)
        #expect(try count("cue") == 0 && catalog.cueTrackCount() == 0)
        #expect(try stashReasons() == ["réimport iTunes"])
        let title = try catalog.db.read { try String.fetchOne($0, sql: "SELECT title FROM cueStash") }
        #expect(title == "Ancien")
    }

    @Test("Remplacer le fichier d'un morceau qui a des cues : le compte est dans la proposition, les cues restent")
    func remplacement() async throws {
        let (row, file) = try await addToLibrary("Arrivées/Remplacer.wav")
        _ = try await importXML([entry(1, name: "Remplacer", location: rekordboxLocation(file.path))])
        let other = try writeSound("Achats/Remplacer.wav", seconds: 1)
        let proposal = try #require(try await FileReplacement.proposal(for: other, row: row, catalog: catalog,
                                                                       locations: [location.id: library]))
        #expect(proposal.cueTracks == 1)
        var used = try catalog.usedPaths(in: location.id)
        try await FileReplacement.replace(rows: [row], with: other, convertForCDJ: false, into: library, location: location,
                                          catalog: catalog, locations: [location.id: library], usedPaths: &used)
        #expect(try catalog.cues(row: row).cues.count == 3)
    }

    @Test("Un catalogue de la v12 passe à la v13 : sauvegarde faite, morceaux intacts, tables des cues prêtes")
    func migration() throws {
        let directory = sandbox.root.appending(path: "Ancien")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = try DatabaseQueue(path: directory.appending(path: "Sillon.sqlite").path)
        try Catalog.migrator.migrate(old, upTo: "v12 : registre de provenance")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO track(id,title,isCompilation,rating,isLoved,playCount,skipCount,externalIDs)
                VALUES ('00000000-0000-0000-0000-000000000001','Café',0,4,1,28,0,'{}')
                """)
        }
        try old.close()
        let catalog = try Catalog(directory: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: LocationFolder.backups).path).count == 1)
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        #expect(try catalog.tracks(rows: [row])[row]?.track.playCount == 28)
        #expect(try catalog.cues(row: row) == SourceCues())
        #expect(try catalog.cueTrackCount() == 0 && catalog.cueStashCount() == 0 && catalog.hotCueCounts(rows: [row]).isEmpty)
        let tables = try catalog.db.read { db in
            try ["cue", "gridAnchor", "sourceAnalysis", "cueStash"].filter { try db.tableExists($0) }
        }
        #expect(tables.count == 4)
        #expect(try catalog.db.read { try String.fetchOne($0, sql: "PRAGMA integrity_check") } == "ok")
    }
}
