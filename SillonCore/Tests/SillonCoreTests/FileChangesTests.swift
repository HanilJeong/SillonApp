import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Les fichiers modifiés ailleurs que dans Sillon : empreintes, différences, décisions.
@Suite("Tags modifiés ailleurs")
struct FileChangesTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }
    var locations: [MusicLocation.ID: URL] { [location.id: library] }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: library)
    }

    /// Importe des fichiers de test dans la bibliothèque (leurs empreintes sont notées à l'ajout) ; rend les numéros de ligne.
    @discardableResult
    func importFiles(_ names: String...) async throws -> [Int64] {
        // Les fichiers de test portent tous les mêmes tags : un titre à chacun, sans quoi ils seraient pris pour des doublons.
        var urls: [URL] = []
        for (number, name) in names.enumerated() {
            let copy = sandbox.root.appending(path: "Arrivées/\(number)/\(name)")
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: try TagReaderTests.fixture(name), to: copy)
            var track = try await TagReader.read(copy)
            track.title = "Piste \(number + 1)"
            try TagWriter.write(track, fields: .title, to: copy)
            urls.append(copy)
        }
        _ = try await MusicImporter.add(urls, into: library, location: location, catalog: catalog)
        return try catalog.trackRows(matching: TrackQuery()).sorted()
    }

    func url(of row: Int64) throws -> URL {
        let file = try #require(try catalog.tracks(rows: [row])[row]?.file)
        return library.appending(path: file.path)
    }

    func track(_ row: Int64) throws -> Track { try #require(try catalog.tracks(rows: [row])[row]).track }

    /// Ce que ferait un autre logiciel : il écrit dans le fichier, et sa date de modification est nettement plus tard.
    func editElsewhere(_ file: URL, _ change: (inout Track) -> Void, fields: TagFields) async throws {
        var track = try await TagReader.read(file)
        change(&track)
        let before = try #require(FileFingerprint(of: file))
        try TagWriter.write(track, fields: fields, to: file)
        try FileManager.default.setAttributes([.modificationDate: before.modified.addingTimeInterval(30)], ofItemAtPath: file.path)
    }

    func scan(rows: [Int64]? = nil, force: Bool = false, recording: Bool = true) async throws -> FileChanges.Report {
        try await FileChanges.scan(catalog, locations: locations, rows: rows, force: force, recordingStamps: recording)
    }

    func events(_ row: Int64) throws -> [TrackEvent] { try catalog.history(row: row) }

    // MARK: - Migration et première passe

    @Test func laMigrationLaisseLesEmpreintesInconnuesEtLaPremierePasseLesNoteSansRienRelire() async throws {
        let directory = sandbox.root.appending(path: "Catalogue")
        let file = try TagReaderTests.fixture("id3v23.mp3")
        let place = library.appending(path: "Musique/a.mp3")
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: place)
        do {
            let old = try Catalog(directory: directory)
            try old.saveLocation(location, folder: library)
            try old.add(try await TagReader.read(place), file: FileReference(locationID: location.id, path: "Musique/a.mp3"))
            // Retour à l'état d'une 1.1 : sans les colonnes, ni l'étape de migration.
            try await old.db.write { db in
                try db.execute(sql: "ALTER TABLE trackFile DROP COLUMN size")
                try db.execute(sql: "ALTER TABLE trackFile DROP COLUMN modified")
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v14 : empreintes de fichiers'")
            }
        }
        let catalog = try Catalog(directory: directory)
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        #expect(try catalog.stamp(row: row) == nil)

        // Même si le fichier change entre-temps, une empreinte inconnue n'est jamais un changement.
        try await Task.sleep(for: .milliseconds(50))
        let report = try await FileChanges.scan(catalog, locations: locations)
        #expect(report.recorded == 1 && report.reread == 0 && report.changes.isEmpty)
        #expect(try catalog.stamp(row: row)?.size == FileFingerprint(of: place)?.size)

        // Seconde passe : plus rien à noter.
        let again = try await FileChanges.scan(catalog, locations: locations)
        #expect(again.recorded == 0 && again.reread == 0)
    }

    @Test func unFichierAjoute_UnRemplacement_EtUneEcritureDeSillonSontDejaConnus() async throws {
        let rows = try await importFiles("id3v23.mp3", "id3.aiff")
        for row in rows { #expect(try catalog.stamp(row: row) != nil) }
        let report = try await scan()
        #expect(report.recorded == 0 && report.reread == 0 && report.changes.isEmpty)
    }

    // MARK: - Une empreinte qui change

    @Test func uneModificationFaiteAilleursDonneLesBonnesDifferences() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let row = rows[0]
        let before = try track(row)
        try await editElsewhere(try url(of: row), { $0.genre = "Acid"; $0.year = 1999; $0.trackNumber = 7 }, fields: [.genre, .year, .track])

        let report = try await scan()
        #expect(report.reread == 1)
        let change = try #require(report.changes.first)
        #expect(change.row == row)
        #expect(Set(change.differences.map(\.field)) == [.genre, .year, .track])
        let genre = try #require(change.differences.first { $0.field == .genre })
        #expect(genre.sillon == before.genre && genre.file == "Acid" && !genre.hasPendingWrite)
        #expect(change.differences.first { $0.field == .year }?.file == "1999")
        // Rien n'est appliqué sans décision : le catalogue et l'empreinte sont restés tels quels.
        #expect(try track(row).genre == before.genre)
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(try await scan().changes.count == 1)
    }

    @Test func seulLaDateChangeRienNeDiffere_L_EmpreinteEstMiseAJourSansBruit() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let file = try url(of: rows[0])
        let stamp = try #require(FileFingerprint(of: file))
        try FileManager.default.setAttributes([.modificationDate: stamp.modified.addingTimeInterval(60)], ofItemAtPath: file.path)
        let report = try await scan()
        #expect(report.reread == 1 && report.refreshed == 1 && report.changes.isEmpty)
        #expect(try catalog.stamp(row: rows[0])?.matches(try #require(FileFingerprint(of: file))) == true)
        #expect(try await scan().reread == 0)
    }

    @Test func lesInfosQueSillonNEcritPasNeSontPasDesDifferences() async throws {
        let rows = try await importFiles("id3v23.mp3")
        try catalog.edit(rows: rows) { $0.rating = 80; $0.playCount = 12; $0.country = "FR" }
        try catalog.clearPendingWrite(row: rows[0])
        let report = try await scan(force: true)
        #expect(report.reread == 1 && report.changes.isEmpty)
    }

    @Test func surDemandeLeFichierEstRelumemeSiSonEmpreinteNaPasChange() async throws {
        let rows = try await importFiles("id3v23.mp3")
        try catalog.edit(rows: rows) { $0.album = "Autre album" }
        try catalog.clearPendingWrite(row: rows[0])
        #expect(try await scan().reread == 0)
        let report = try await scan(rows: rows, force: true)
        let change = try #require(report.changes.first)
        #expect(change.differences.map(\.field) == [.album] && change.differences[0].sillon == "Autre album")
    }

    @Test func uneDifferenceDunAutreCatalogueNEstPasAppliqueeALaLigne() async throws {
        let rows = try await importFiles("id3v23.mp3")
        try catalog.edit(rows: rows) { $0.album = "Autre album" }
        try catalog.clearPendingWrite(row: rows[0])
        let report = try await scan(rows: rows, force: true)
        let change = try #require(report.changes.first)
        // La ligne désigne maintenant un autre morceau (catalogue remplacé) : la décision est refusée, rien ne bouge.
        try await catalog.db.write { try $0.execute(sql: "UPDATE track SET id = ? WHERE rowID = ?", arguments: [UUID().uuidString, rows[0]]) }
        #expect(throws: FileChanges.StaleChange.self) { try catalog.resolve(change, takingFile: change.fields, keepingSillon: []) }
        #expect(try track(rows[0]).album == "Autre album")
    }

    @Test func unFichierDisparuEstIgnore() async throws {
        let rows = try await importFiles("id3v23.mp3")
        try FileManager.default.removeItem(at: try url(of: rows[0]))
        let report = try await scan(force: true)
        #expect(report.reread == 0 && report.changes.isEmpty && report.unreadable == 0)
    }

    @Test func enLectureSeuleOnCompareSansRienEcrire() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let file = try url(of: rows[0])
        try await editElsewhere(file, { $0.genre = "Dub" }, fields: .genre)
        let report = try await scan(recording: false)
        #expect(report.changes.count == 1)
        // Une empreinte inconnue n'est pas notée non plus.
        try await catalog.db.write { try $0.execute(sql: "UPDATE trackFile SET size = NULL, modified = NULL") }
        #expect(try await scan(recording: false).recorded == 1)
        #expect(try catalog.stamp(row: rows[0]) == nil)
    }

    // MARK: - Les écritures de Sillon ne se signalent pas

    @Test func uneEcritureDeTagsDeSillonNeDeclencheRien() async throws {
        let rows = try await importFiles("id3v23.mp3", "id3.aiff")
        try catalog.edit(rows: rows) { $0.artist = "Écrit par Sillon" }
        let flushed = try TagSync.flush(catalog, locations: locations)
        #expect(flushed.written == 2 && flushed.changedElsewhere.isEmpty)
        let report = try await scan()
        #expect(report.reread == 0 && report.changes.isEmpty)
    }

    @Test func uneEcritureDePochetteDeSillonNeDeclencheRien() async throws {
        let rows = try await importFiles("id3v23.mp3", "id3.aiff")
        let jpeg = try #require(CoverWriter.prepare(try CoverTests.png(width: 600, height: 600)))
        let stored = Array(try catalog.tracks(rows: rows).values)
        let report = CoverWriter.apply(jpeg, to: stored, locations: locations, catalog: catalog)
        #expect(report.written == 2)
        let scanned = try await scan()
        #expect(scanned.reread == 0 && scanned.changes.isEmpty)
    }

    @Test func unRemplacementDeFichierNeDeclencheRien() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let new = sandbox.root.appending(path: "Arrivées/nouveau.wav")
        try sandbox.writeSilence(seconds: 1, to: "Arrivées/nouveau.wav")
        var used = try catalog.usedPaths(in: location.id)
        _ = try await FileReplacement.replace(rows: rows, with: new, convertForCDJ: false, into: library, location: location,
                                              catalog: catalog, locations: locations, usedPaths: &used)
        let report = try await scan()
        #expect(report.reread == 0 && report.changes.isEmpty)
        #expect(try catalog.stamp(row: rows[0]) != nil)
    }

    // MARK: - Les décisions

    @Test func prendreLesValeursDuFichier_SansEcritureEnRetour_AvecRegistreEtAnnulation() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let row = rows[0]
        let before = try track(row)
        let file = try url(of: row)
        try await editElsewhere(file, { $0.genre = "Acid"; $0.year = 1999 }, fields: [.genre, .year])
        let change = try #require(try await scan().changes.first)

        let result = try catalog.resolve(change, takingFile: change.fields, keepingSillon: [])
        #expect(try track(row).genre == "Acid" && track(row).year == 1999)
        // Le fichier a déjà ces valeurs : rien n'est mis en attente.
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(result.remaining.isEmpty)
        let lines = try events(row).filter { $0.kind == .fileRead }
        #expect(Set(lines.compactMap(\.field)) == ["genre", "year"])
        #expect(lines.allSatisfy { $0.detail["source"] == "fichier" })
        // Décidé : l'empreinte est à jour, plus rien n'est signalé.
        #expect(try await scan().reread == 0)

        // ⌘Z : le catalogue retrouve ses valeurs d'avant.
        try catalog.restore(result.old)
        #expect(try track(row).genre == before.genre && track(row).year == before.year)
    }

    @Test func garderCellesDeSillonMetLeursValeursEnAttentePuisLesEcrit() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let row = rows[0]
        let sillonGenre = try track(row).genre
        let file = try url(of: row)
        try await editElsewhere(file, { $0.genre = "Acid" }, fields: .genre)
        let change = try #require(try await scan().changes.first)

        let result = try catalog.resolve(change, takingFile: [], keepingSillon: change.fields)
        #expect(try track(row).genre == sillonGenre)
        #expect(try catalog.pendingWrites()[row]?.fields == .genre)
        #expect(result.old.isEmpty)
        // L'écriture part, puis le fichier a les valeurs de Sillon sans être signalé.
        #expect(try TagSync.flush(catalog, locations: locations).written == 1)
        #expect(try await TagReader.read(file).genre == sillonGenre)
        #expect(try await scan().changes.isEmpty)
    }

    @Test func uneEcritureEnAttenteSurLeMemeChampEstUnConflitEtLEcritureNePartPas() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let row = rows[0]
        let file = try url(of: row)
        try await editElsewhere(file, { $0.artist = "Venu d'ailleurs"; $0.genre = "Dub" }, fields: [.artist, .genre])
        try catalog.edit(rows: [row]) { $0.artist = "Choisi dans Sillon" }

        // L'écriture en attente ne doit pas écraser ce qui a été changé ailleurs.
        let flushed = try TagSync.flush(catalog, locations: locations)
        #expect(flushed.written == 0 && flushed.changedElsewhere.count == 1)
        #expect(try await TagReader.read(file).artist == "Venu d'ailleurs")
        #expect(try catalog.pendingWrites()[row]?.fields == .artist)

        let change = try #require(try await scan().changes.first)
        let artist = try #require(change.differences.first { $0.field == .artist })
        #expect(artist.hasPendingWrite && artist.sillon == "Choisi dans Sillon" && artist.file == "Venu d'ailleurs")
        #expect(change.differences.first { $0.field == .genre }?.hasPendingWrite == false)
        #expect(change.conflicts.map(\.field) == [.artist])

        // Premier choix : le fichier pour l'artiste. L'écriture en attente de l'artiste disparaît ; le genre reste à décider.
        let first = try catalog.resolve(change, takingFile: .artist, keepingSillon: [])
        #expect(try track(row).artist == "Venu d'ailleurs")
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(first.remaining.differences.map(\.field) == [.genre])
        // Tant que tout n'est pas décidé, le fichier reste signalé.
        #expect(try await scan().changes.count == 1)
        _ = try catalog.resolve(first.remaining, takingFile: .genre, keepingSillon: [])
        #expect(try await scan().reread == 0)
    }

    @Test func conflitResoluEnFaveurDeSillon() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let row = rows[0]
        let file = try url(of: row)
        try await editElsewhere(file, { $0.artist = "Venu d'ailleurs" }, fields: .artist)
        try catalog.edit(rows: [row]) { $0.artist = "Choisi dans Sillon" }
        let change = try #require(try await scan().changes.first)
        _ = try catalog.resolve(change, takingFile: [], keepingSillon: .artist)
        #expect(try TagSync.flush(catalog, locations: locations).written == 1)
        #expect(try await TagReader.read(file).artist == "Choisi dans Sillon")
        #expect(try await scan().reread == 0)
    }

    // MARK: - Le son a changé

    @Test func uneDureeQuiChangeRefaitL_AnalyseEtLaPochetteEtLeRegistreLeDit() async throws {
        try sandbox.writeSilence(seconds: 1, to: "Arrivées/un.wav")
        _ = try await MusicImporter.add([sandbox.root.appending(path: "Arrivées/un.wav")], into: library, location: location, catalog: catalog)
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: [1, 2]), bpm: 120, key: nil), row: row)
        try await catalog.db.write { try $0.execute(sql: "INSERT INTO cover (trackRowID, hasCover) VALUES (?, 1)", arguments: [row]) }
        let file = try url(of: row)
        #expect(try catalog.tracks(rows: [row])[row]?.isAnalyzed == true)

        // Un autre logiciel remplace le son par un plus long, au même nom.
        try sandbox.writeSilence(seconds: 3, to: "Arrivées/trois.wav")
        _ = try FileManager.default.replaceItemAt(file, withItemAt: sandbox.root.appending(path: "Arrivées/trois.wav"))
        let before = try #require(FileFingerprint(of: file))
        try FileManager.default.setAttributes([.modificationDate: before.modified.addingTimeInterval(30)], ofItemAtPath: file.path)

        let change = try #require(try await scan().changes.first)
        let sound = try #require(change.sound)
        #expect(sound.newDuration.map { abs($0 - 3) < 0.1 } == true && sound.oldDuration.map { abs($0 - 1) < 0.1 } == true)
        // Rien n'est appliqué avant le clic.
        #expect(try catalog.tracks(rows: [row])[row]?.isAnalyzed == true)

        _ = try catalog.resolve(change, takingFile: change.fields, keepingSillon: [])
        let stored = try #require(try catalog.tracks(rows: [row])[row])
        #expect(stored.isAnalyzed == false)
        #expect(abs((stored.track.duration ?? 0) - 3) < 0.1)
        let covers = try await catalog.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cover WHERE trackRowID = ?", arguments: [row]) }
        #expect(covers == 0)
        let line = try #require(try events(row).first { $0.kind == .soundChanged })
        #expect(line.field == "duration")
        #expect(try await scan().reread == 0)
    }

    // MARK: - La tolérance

    @Test func laToleranceCoupleLaFinesseDesDatesSansCacherUneVraieModification() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        let stamp = FileFingerprint(size: 100, modified: date)
        // Une date arrondie à 2 s (exFAT) reste le même fichier.
        #expect(stamp.matches(FileFingerprint(size: 100, modified: date.addingTimeInterval(1.9))))
        #expect(stamp.matches(FileFingerprint(size: 100, modified: date.addingTimeInterval(-2))))
        // Plus de 2 s d'écart, ou une autre taille : modifié.
        #expect(!stamp.matches(FileFingerprint(size: 100, modified: date.addingTimeInterval(2.5))))
        #expect(!stamp.matches(FileFingerprint(size: 101, modified: date)))
    }

    @Test func unEcartDeDateDansLaFinesseNeDeclenchePasDeRelecture() async throws {
        let rows = try await importFiles("id3v23.mp3")
        let file = try url(of: rows[0])
        let stamp = try #require(FileFingerprint(of: file))
        try FileManager.default.setAttributes([.modificationDate: stamp.modified.addingTimeInterval(1.5)], ofItemAtPath: file.path)
        #expect(try await scan().reread == 0)
    }

    // MARK: - Branchement d'un disque : comparer avant d'écrire

    @Test func auBranchementOnComparePuisLesEcrituresPartentSeulementPourLesFichiersInchanges() async throws {
        let rows = try await importFiles("id3v23.mp3", "id3.aiff")
        try catalog.edit(rows: rows) { $0.comments = "De Sillon" }
        let changed = try url(of: rows[0]), untouched = try url(of: rows[1])
        try await editElsewhere(changed, { $0.comments = "D'ailleurs" }, fields: .comments)

        // Dans l'ordre du branchement : comparer, puis écrire.
        let report = try await scan()
        let conflict = try #require(report.changes.first)
        #expect(conflict.row == rows[0] && conflict.conflicts.map(\.field) == [.comments])
        let flushed = try TagSync.flush(catalog, locations: locations)
        #expect(flushed.written == 1 && flushed.changedElsewhere.count == 1)
        #expect(try await TagReader.read(changed).comments == "D'ailleurs")
        #expect(try await TagReader.read(untouched).comments == "De Sillon")
    }

    @Test func apresUneRestaurationLesEcrituresRetenuesNePartentPasMaisLaComparaisonSeFait() async throws {
        // Le verrou se pose dans le dossier du catalogue : il en faut un vrai.
        let held = try Catalog(directory: sandbox.root.appending(path: "Catalogue"))
        try held.saveLocation(location, folder: library)
        let file = try TagReaderTests.fixture("id3v23.mp3")
        _ = try await MusicImporter.add([file], into: library, location: location, catalog: held)
        let row = try #require(try held.trackRows(matching: TrackQuery()).first)
        let path = library.appending(path: try #require(try held.tracks(rows: [row])[row]?.file).path)
        try held.edit(rows: [row]) { $0.comments = "Ancienne valeur" }
        try held.holdPendingWrites(true)
        try await editElsewhere(path, { $0.comments = "Nouvelle valeur" }, fields: .comments)

        let report = try await FileChanges.scan(held, locations: locations)
        #expect(report.changes.first?.conflicts.map(\.field) == [.comments])
        #expect(try TagSync.flush(held, locations: locations) == TagSync.Report())
        #expect(try await TagReader.read(path).comments == "Nouvelle valeur")
        #expect(try held.pendingWrites().count == 1)
    }
}
