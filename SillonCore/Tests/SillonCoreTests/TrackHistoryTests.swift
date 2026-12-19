import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Le registre de provenance : ce qui est arrivé à chaque morceau.
@Suite("Registre de provenance")
struct TrackHistoryTests {
    let catalog: Catalog
    let location = MusicLocation(id: UUID(), name: "A")

    init() throws {
        catalog = try Catalog.inMemory()
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/Sillon"))
    }

    func addTrack(_ title: String, path: String? = nil, added: Date? = nil) throws -> Int64 {
        var track = Track(title: title)
        track.artist = "Artiste"
        track.dateAdded = added
        return try catalog.add(track, file: FileReference(locationID: location.id, path: path ?? "Musique/\(title).aiff"))
    }

    @Test func laMigrationReconstitueUneLigneParMorceau() throws {
        let sandbox = try Sandbox()
        let directory = sandbox.root.appending(path: "Catalogue")
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        do {
            let old = try Catalog(directory: directory)
            var first = Track(title: "Un")
            first.dateAdded = date
            first.sourceLocation = URL(string: "file:///Users/dj/Un.mp3")
            try old.replaceContents(with: Library(tracks: [first, Track(title: "Deux")], playlists: []))
            // Retour à l'état d'une 1.1 : ni table, ni étape de migration.
            try old.db.write { db in
                try db.execute(sql: "DROP TABLE trackEvent")
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v12 : registre de provenance'")
            }
        }
        let catalog = try Catalog(directory: directory)
        let rows = try catalog.trackRows(matching: TrackQuery())
        #expect(rows.count == 2)
        let tracks = try catalog.tracks(rows: rows)
        let one = try #require(rows.first { tracks[$0]?.track.title == "Un" })
        let two = try #require(rows.first { tracks[$0]?.track.title == "Deux" })
        let lines = try catalog.history(row: one)
        #expect(lines.count == 1)
        #expect(lines[0].kind == .added)
        #expect(abs(lines[0].date.timeIntervalSince(date)) < 1)
        #expect(lines[0].detail["sourceLocation"] == "file:///Users/dj/Un.mp3")
        #expect(lines[0].detail["reconstitue"] == "1")
        let other = try catalog.history(row: two)
        #expect(other.count == 1 && other[0].detail["sourceLocation"] == nil)
    }

    @Test func ajouterUnMorceauLaisseUneLigne() throws {
        let row = try addTrack("Un", path: "Musique/Un.aiff")
        let lines = try catalog.history(row: row)
        #expect(lines.map(\.kind) == [.added])
        #expect(lines[0].detail["file"] == "Musique/Un.aiff")
    }

    @Test func modifierLaisseUneLigneParInfoChangee() throws {
        let row = try addTrack("Un")
        try catalog.edit(rows: [row]) { $0.genre = "Techno"; $0.rating = 4; $0.playCount = 12 }
        let lines = try catalog.history(row: row).filter { $0.kind == .edited }
        #expect(Set(lines.compactMap(\.field)) == ["genre", "rating"])
        let genre = try #require(lines.first { $0.field == "genre" })
        #expect(genre.old == nil && genre.new == "Techno")
        // Rien ne change : rien n'est écrit.
        try catalog.edit(rows: [row]) { $0.genre = "Techno" }
        #expect(try catalog.history(row: row).count == 3)
    }

    @Test func uneAnnulationLaisseUneLigne() throws {
        let row = try addTrack("Un")
        let undo = try catalog.edit(rows: [row]) { $0.title = "Deux" }
        try catalog.restore(undo)
        let lines = try catalog.history(row: row)
        let last = try #require(lines.first)
        #expect(last.kind == .undone && last.field == "title" && last.old == "Deux" && last.new == "Un")
    }

    @Test func unEditionEnMasseEcritToutesLesLignesEnUneTransaction() throws {
        let rows = try (0..<50).map { try addTrack("M\($0)") }
        // Une erreur au milieu de la transaction : ni la modification ni ses lignes ne restent.
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try catalog.db.write { db in
                for row in rows { try Catalog.record(db, row: row, kind: .edited, field: "x") }
                throw Boom()
            }
        }
        #expect(try catalog.history(row: rows[0]).count == 1)
        try catalog.edit(rows: rows) { $0.genre = "House" }
        for row in rows { #expect(try catalog.history(row: row).count == 2) }
    }

    @Test func leBPMEtLaGrilleCorrigesALaMainLaissentUneLigne() throws {
        let row = try addTrack("Un")
        try catalog.saveAnalysis(TrackAnalysis(waveform: Waveform(levels: [0]), bpm: 120, key: nil), row: row)
        // L'analyse automatique ne laisse rien.
        #expect(try catalog.history(row: row).count == 1)
        try catalog.setBPM([row: 128])
        try catalog.setGrid(BeatGrid(firstBeat: 0.25, downbeat: 2), row: row)
        let lines = try catalog.history(row: row)
        let bpm = try #require(lines.first { $0.field == "bpm" })
        #expect(bpm.old == "120.0" && bpm.new == "128.0")
        let grid = try #require(lines.first { $0.field == "grid" })
        #expect(grid.new == "0.25|2")
        // Remettre la même valeur n'écrit rien.
        try catalog.setBPM([row: 128])
        #expect(try catalog.history(row: row).count == 3)
    }

    @Test func relierUnAutreFichierLaisseUneLigne() throws {
        let row = try addTrack("Un", path: "Musique/Un.aiff")
        try catalog.setFiles([row: FileReference(locationID: location.id, path: "Musique/Un.aiff")])
        #expect(try catalog.history(row: row).count == 1)
        try catalog.setFiles([row: FileReference(locationID: location.id, path: "Musique/Neuf.aiff")])
        let line = try #require(try catalog.history(row: row).first)
        #expect(line.kind == .file && line.old == "Musique/Un.aiff" && line.new == "Musique/Neuf.aiff")
    }

    @Test func lImportDUneSourceNommeLeLogiciel() throws {
        let row = try addTrack("Un")
        try catalog.edit(rows: [row], kind: .sourceImport, detail: ["software": "rekordbox"]) { $0.rating = 5 }
        let line = try #require(try catalog.history(row: row).first)
        #expect(line.kind == .sourceImport && line.detail["software"] == "rekordbox" && line.field == "rating")
    }

    @Test func lesPochettesEtLesFichesLaissentUneLigne() throws {
        let row = try addTrack("Un")
        try catalog.recordCover(rows: [row])
        #expect(try catalog.history(row: row).first?.kind == .cover)
        try catalog.edit(rows: [row], kind: .release, detail: ["source": "discogs", "id": "123"]) { $0.label = "Warp" }
        let line = try #require(try catalog.history(row: row).first)
        #expect(line.kind == .release && line.detail["id"] == "123" && line.field == "label")
    }

    @Test func uneFusionGardeLHistoriqueSurLeMorceauGarde() throws {
        let kept = try addTrack("Un")
        let removed = try addTrack("Un bis")
        try catalog.edit(rows: [removed]) { $0.genre = "Acid" }
        try catalog.setFiles([removed: FileReference(locationID: location.id, path: "Musique/Autre.aiff")])
        let before = try catalog.history(row: removed).count
        #expect(before == 3)
        _ = try catalog.mergeDuplicates(keeping: kept, removing: [removed], folders: [:])
        let lines = try catalog.history(row: kept)
        // Les siennes (1), celles du retiré (3), et la ligne de fusion.
        #expect(lines.count == 1 + before + 1)
        #expect(lines.contains { $0.kind == .edited && $0.field == "genre" && $0.new == "Acid" })
        let merge = try #require(lines.first { $0.kind == .merged })
        #expect(merge.detail["removed"]?.contains("Un bis") == true)
        #expect(try catalog.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM trackEvent WHERE trackRowID = ?", arguments: [removed]) } == 0)
    }

    @Test func supprimerUnMorceauSupprimeSonHistorique() throws {
        let row = try addTrack("Un")
        try catalog.db.write { try $0.execute(sql: "DELETE FROM track WHERE rowID = ?", arguments: [row]) }
        #expect(try catalog.history(row: row).isEmpty)
    }
}

@Suite("Nouveaux champs du morceau")
struct NewTrackFieldsTests {
    @Test func remixeurInvitesVersionParolesEtChampsASoiSontGardesCherchesEtNotes() throws {
        let catalog = try Catalog.inMemory()
        var track = Track(title: "Nuit blanche")
        track.artist = "Hanil"
        let row = try catalog.add(track, file: FileReference(locationID: UUID(), path: "Musique/a.mp3"))
        try catalog.edit(rows: [row]) { track in
            track.remixer = "Lua"
            track.featuring = "Yeshe"
            track.mixName = "Extended Mix"
            track.lyrics = "La la la"
            track.customFields = ["Énergie": "8", "Salle": "Club"]
        }
        let stored = try #require(try catalog.tracks(rows: [row])[row]).track
        #expect(stored.remixer == "Lua" && stored.featuring == "Yeshe" && stored.mixName == "Extended Mix")
        #expect(stored.lyrics == "La la la" && stored.customFields == ["Énergie": "8", "Salle": "Club"])
        // La recherche trouve le remixeur, l'invité et la version.
        for text in ["Lua", "Yeshe", "Extended"] {
            var query = TrackQuery()
            query.search = text
            #expect(try catalog.trackRows(matching: query) == [row])
        }
        // Le tri par remixeur fonctionne.
        var sorted = TrackQuery()
        sorted.sortKey = .remixer
        #expect(try catalog.trackRows(matching: sorted) == [row])
        // Le registre note chaque champ.
        let fields = Set(try catalog.history(row: row).compactMap(\.field))
        #expect(fields.isSuperset(of: ["remixer", "featuring", "mixName", "lyrics", "customFields"]))
    }
}

@Suite("Infos DJ en attente d'écriture")
struct DJInfoWritesTests {
    @Test func lAnalyseNeReecritLeFichierQueSiLeBPMArrondiOuLaTonaliteChangent() throws {
        let catalog = try Catalog.inMemory()
        let location = MusicLocation(name: "Essai")
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/Sillon"))
        let row = try catalog.add(Track(title: "Beat"), file: FileReference(locationID: location.id, path: "Musique/b.mp3"))
        func pending() throws -> TagFields { try catalog.pendingWrites()[row]?.fields ?? [] }
        var analysis = TrackAnalysis(waveform: Waveform(levels: []), bpm: 124.02, key: MusicalKey(tonic: 9, isMinor: true))
        try catalog.saveAnalysis(analysis, row: row)
        #expect(try pending() == .analysis)
        try catalog.clearPendingWrite(row: row)
        // Même BPM arrondi, même tonalité : rien à réécrire.
        analysis.bpm = 123.98
        try catalog.saveAnalysis(analysis, row: row)
        #expect(try pending().isEmpty)
        // Une correction à la main (×2) : le BPM suit.
        try catalog.setBPM([row: 248])
        #expect(try pending() == .bpm)
        try catalog.clearPendingWrite(row: row)
        // Une écoute ne réécrit rien ; une note, oui.
        try catalog.edit(rows: [row]) { $0.playCount += 1 }
        #expect(try pending().isEmpty)
        try catalog.edit(rows: [row]) { $0.rating = 3 }
        #expect(try pending() == .rating)
        // « Écrire les infos dans les fichiers » : ce que Sillon a (BPM, tonalité, note), pas le cœur qu'il n'a pas.
        #expect(try catalog.queueDJInfoWrites() == 1)
        #expect(try pending() == [.analysis, .rating])
    }
}
