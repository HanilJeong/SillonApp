import Foundation
import Testing
@testable import SillonCore

/// Une bibliothèque sur un disque de test, avec un MP3 et un AIFF.
@Suite("Report des modifications dans les fichiers")
struct TagSyncTests {
    let sandbox = try! Sandbox()
    let catalog: Catalog
    let location: MusicLocation
    var library: URL { sandbox.root.appending(path: "Disque/Sillon") }

    init() throws {
        catalog = try Catalog.inMemory()
        location = try LocationFolder.prepare(sandbox.root.appending(path: "Disque/Sillon"), name: "Disque")
        try catalog.saveLocation(location, folder: sandbox.root.appending(path: "Disque/Sillon"))
        for name in ["id3v23.mp3", "id3.aiff"] {
            let path = "Musique/Artiste/Album/\(name)"
            try FileManager.default.createDirectory(at: library.appending(path: "Musique/Artiste/Album"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: TagReaderTests.fixture(name), to: library.appending(path: path))
            try catalog.add(Track(title: name), file: FileReference(locationID: location.id, path: path))
        }
    }

    /// Les morceaux du catalogue avec leur numéro de ligne, dans l'ordre d'ajout.
    func stored() throws -> [(rowID: Int64, track: Track, file: FileReference?)] {
        let rows = try catalog.trackRows(matching: TrackQuery()).sorted()
        let tracks = try catalog.tracks(rows: rows)
        return rows.compactMap { row in tracks[row].map { (row, $0.track, $0.file) } }
    }

    func file(of track: (rowID: Int64, track: Track, file: FileReference?)) -> URL { library.appending(path: track.file!.path) }

    @Test func uneModificationArriveDansLeFichierEtLOriginalEstGarde() async throws {
        let before = try stored()
        let originals = try before.map { try Data(contentsOf: file(of: $0)) }
        try catalog.edit(rows: before.map(\.rowID)) { $0.artist = "Nouvel Artiste" }

        let report = try TagSync.flush(catalog, locations: [location.id: library])
        #expect(report == TagSync.Report(written: 2, failed: []))
        #expect(try catalog.pendingWrites().isEmpty)

        for (track, original) in zip(try stored(), originals) {
            #expect(try await TagReader.read(file(of: track)).artist == "Nouvel Artiste")
            // L'original est dans l'archive, au même chemin que dans « Musique ».
            let kept = library.appending(path: "Archive/Originaux/" + track.file!.path.dropFirst("Musique/".count))
            #expect(try Data(contentsOf: kept) == original)
        }
    }

    /// Un fichier laissé où il est (import « sur place » depuis rekordbox) : l'analyse ne le réécrit pas,
    /// mais une modification faite à la main, si.
    @Test func lAnalyseNeReecritPasUnFichierLaisseSurPlace() throws {
        try FileManager.default.createDirectory(at: library.appending(path: "Collection rekordbox"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TagReaderTests.fixture("id3v23.mp3"), to: library.appending(path: "Collection rekordbox/sur place.mp3"))
        try catalog.add(Track(title: "Sur place"), file: FileReference(locationID: location.id, path: "Collection rekordbox/sur place.mp3"))
        let tracks = try stored()
        let copied = tracks[0].rowID, inPlace = try #require(tracks.first { $0.track.title == "Sur place" }).rowID

        for row in [copied, inPlace] {
            try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 124, key: nil), row: row)
        }
        #expect(try catalog.pendingWrites()[copied]?.fields == .analysis)
        #expect(try catalog.pendingWrites()[inPlace] == nil)

        try catalog.edit(rows: [inPlace]) { $0.title = "Corrigé à la main" }
        #expect(try catalog.pendingWrites()[inPlace] != nil)
    }

    /// Relecture de Codex : un dossier laissé sur place qui a son propre sous-dossier « Musique » n'est pas rangé par Sillon.
    @Test func unDossierMusiqueLaisseSurPlaceNEstPasCeluiDeSillon() throws {
        let folder = sandbox.root.appending(path: "DJ")
        let own = try LocationFolder.prepare(folder, name: "DJ", createMusicFolder: false)
        try catalog.saveLocation(own, folder: folder)
        try FileManager.default.createDirectory(at: folder.appending(path: "Musique"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TagReaderTests.fixture("id3v23.mp3"), to: folder.appending(path: "Musique/a.mp3"))
        try catalog.add(Track(title: "À moi"), file: FileReference(locationID: own.id, path: "Musique/a.mp3"))
        let row = try #require(try stored().first { $0.track.title == "À moi" }).rowID
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: []), bpm: 124, key: nil), row: row)
        #expect(try catalog.pendingWrites()[row] == nil)
    }

    /// Relecture de Codex : renommer « ambiance » en « Ambiance » retire l'ancien nom avant d'écrire le nouveau.
    @Test func unChampRenommeSeulementEnCasseResteDansLeFichier() throws {
        let track = try stored()[0]
        try catalog.edit(rows: [track.rowID]) { $0.customFields["ambiance"] = "nuit" }
        _ = try TagSync.flush(catalog, locations: [location.id: library])
        try catalog.edit(rows: [track.rowID]) { $0.customFields = ["Ambiance": "nuit"] }
        let names = try catalog.customFieldNamesToWrite(row: track.rowID, track: try stored()[0].track)
        #expect(names == ["ambiance", "Ambiance"])
        _ = try TagSync.flush(catalog, locations: [location.id: library])
        #expect(TagWriter.properties(of: file(of: track))["AMBIANCE"] == "nuit")
    }

    @Test func uneModificationArriveePendantLEcritureResteEnAttente() throws {
        let track = try stored()[0]
        try catalog.edit(rows: [track.rowID]) { $0.artist = "Un" }
        let read = try #require(try catalog.pendingWrites()[track.rowID])
        // Pendant l'écriture : un autre champ change.
        try catalog.edit(rows: [track.rowID]) { $0.album = "Nouvel album" }
        try catalog.clearPendingWrite(row: track.rowID, written: read.stored.track, fields: read.fields)
        #expect(try catalog.pendingWrites()[track.rowID]?.fields == [.artist, .album])

        // Pendant l'écriture : le même champ change une seconde fois.
        let second = try #require(try catalog.pendingWrites()[track.rowID])
        try catalog.edit(rows: [track.rowID]) { $0.artist = "Deux" }
        try catalog.clearPendingWrite(row: track.rowID, written: second.stored.track, fields: second.fields)
        #expect(try catalog.pendingWrites()[track.rowID] != nil)

        // Sans rien de nouveau, l'écriture est acquittée.
        let last = try #require(try catalog.pendingWrites()[track.rowID])
        try catalog.clearPendingWrite(row: track.rowID, written: last.stored.track, fields: last.fields)
        #expect(try catalog.pendingWrites().isEmpty)
    }

    @Test func lArchiveGardeLeToutPremierOriginal() async throws {
        let track = try stored()[0]
        let original = try Data(contentsOf: file(of: track))
        for artist in ["Un", "Deux"] {
            try catalog.edit(rows: [track.rowID]) { $0.artist = artist }
            _ = try TagSync.flush(catalog, locations: [location.id: library])
        }
        let kept = library.appending(path: "Archive/Originaux/" + track.file!.path.dropFirst("Musique/".count))
        #expect(try Data(contentsOf: kept) == original)
        #expect(try await TagReader.read(file(of: track)).artist == "Deux")
    }

    @Test func disqueDebrancheLaModificationAttend() async throws {
        let track = try stored()[0]
        let original = try Data(contentsOf: file(of: track))
        try catalog.edit(rows: [track.rowID]) { $0.title = "Plus tard" }

        #expect(try TagSync.flush(catalog, locations: [:]) == TagSync.Report())
        #expect(try Array(catalog.pendingWrites().keys) == [track.rowID])
        #expect(try Data(contentsOf: file(of: track)) == original)

        // Le disque revient : l'écriture se fait.
        #expect(try TagSync.flush(catalog, locations: [location.id: library]).written == 1)
        #expect(try await TagReader.read(file(of: track)).title == "Plus tard")
    }

    @Test func unFichierDisparuEstSignaleSansBloquerLesAutres() async throws {
        let tracks = try stored()
        try FileManager.default.removeItem(at: file(of: tracks[0]))
        try catalog.edit(rows: tracks.map(\.rowID)) { $0.genre = "Ambient" }

        let report = try TagSync.flush(catalog, locations: [location.id: library])
        #expect(report == TagSync.Report(written: 1, failed: [tracks[0].track.title]))
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(try await TagReader.read(file(of: tracks[1])).genre == "Ambient")
    }

    @Test func uneEcritureImpossibleResteEnAttente() async throws {
        let track = try stored()[0]
        let folder = file(of: track).deletingLastPathComponent()
        try catalog.edit(rows: [track.rowID]) { $0.title = "Protégé" }

        // Fichier et dossier protégés en écriture : le fichier est là, mais on ne peut ni le modifier ni le remplacer.
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file(of: track).path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let report = try TagSync.flush(catalog, locations: [location.id: library])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file(of: track).path)
        #expect(report.failed == ["Protégé"])
        #expect(try Array(catalog.pendingWrites().keys) == [track.rowID])

        // La protection levée : l'écriture se fait à la fois suivante.
        #expect(try TagSync.flush(catalog, locations: [location.id: library]).written == 1)
        #expect(try await TagReader.read(file(of: track)).title == "Protégé")
        #expect(try catalog.pendingWrites().isEmpty)
    }
}
