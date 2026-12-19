import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Tout le contenu d'un catalogue, table par table, pour vérifier qu'une restauration le rend à l'identique.
private func dump(_ catalog: Catalog) throws -> [String] {
    try catalog.db.read { db in
        var lines: [String] = []
        for table in ["track", "playlist", "playlistEntry", "location", "trackFile", "pendingWrite", "analysis", "cover"] {
            for row in try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid") {
                lines.append("\(table) \(row.description)")
            }
        }
        return lines
    }
}

/// Trois morceaux, un dossier et une playlist ordonnée.
private func fill(_ catalog: Catalog) throws {
    let a = Track(title: "Café Noir"), b = Track(title: "Piste 2"), c = Track(title: "Acid Tracks")
    let folder = Playlist(name: "Techno", kind: .folder)
    let peak = Playlist(name: "Peak time", parentID: folder.id, kind: .list(trackIDs: [c.id, a.id, c.id, b.id]))
    try catalog.replaceContents(with: Library(tracks: [a, b, c], playlists: [folder, peak]))
}

private func leftovers(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".restauration") }
}

@Suite("Sauvegarder et restaurer la bibliothèque")
struct LibraryBackupTests {
    let sandbox = try! Sandbox()
    var directory: URL { sandbox.root.appending(path: "Catalogue") }
    var target: URL { sandbox.root.appending(path: "NAS") }

    @Test("Aller-retour : la bibliothèque restaurée est identique à celle sauvegardée, et l'actuelle est gardée")
    func allerRetour() throws {
        let catalog = try Catalog(directory: directory)
        try fill(catalog)
        let saved = try dump(catalog)
        let settings = try LibraryBackup.settingsData(from: ["volume": 0.8, "libraryFolders": ["/Volumes/Musique"], "discogsToken": "secret"])
        let folder = try LibraryBackup.save(catalog, settings: settings, into: target, appVersion: "1.2")

        // Le dossier se reconnaît, avec sa fiche.
        let candidate = try LibraryBackup.candidate(at: folder)
        guard case .saved(let manifest) = candidate.kind else { Issue.record("fiche absente"); return }
        #expect(manifest.appVersion == "1.2")
        #expect(manifest.trackCount == 3)
        #expect(manifest.playlistCount == 2)
        #expect(manifest.hasSettings)
        #expect(manifest.migrations.contains("v11 : fiches de disque"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).filter { $0.hasPrefix(".") }.isEmpty)
        // Les réglages reviennent, sans rien de secret.
        let restoredSettings = try LibraryBackup.settings(of: candidate)
        #expect(restoredSettings["volume"] as? Double == 0.8)
        #expect(restoredSettings["libraryFolders"] as? [String] == ["/Volumes/Musique"])
        #expect(restoredSettings["discogsToken"] == nil)

        // La bibliothèque change ensuite…
        _ = try catalog.createPlaylist(named: "Faite après")
        try catalog.edit(rows: catalog.trackRows(matching: TrackQuery())) { $0.genre = "Acid" }
        let changed = try dump(catalog)
        #expect(changed != saved)

        // … puis revient à l'identique.
        let result = try LibraryBackup.restore(candidate.catalogFile, into: catalog, relay: nil)
        #expect(result == LibraryBackup.RestoreResult(trackCount: 3, playlistCount: 2, pendingWrites: 0))
        #expect(try dump(catalog) == saved)
        #expect(try leftovers(in: directory).isEmpty)

        // L'état d'avant la restauration est dans les sauvegardes du Mac, et se restaure à son tour.
        let automatic = LibraryBackup.automaticBackups(in: directory.appending(path: LocationFolder.backups))
        let before = try #require(automatic.first)
        #expect(before.kind == .automatic)
        try LibraryBackup.restore(before.catalogFile, into: catalog, relay: nil)
        #expect(try dump(catalog) == changed)

        // Le catalogue restauré se rouvre normalement.
        let reopened = try Catalog(directory: directory)
        #expect(try dump(reopened) == changed)
    }

    @Test("Une copie abîmée ou d'une version plus récente est refusée, et le catalogue ne bouge pas")
    func refus() throws {
        let catalog = try Catalog(directory: directory)
        try fill(catalog)
        let folder = try LibraryBackup.save(catalog, settings: nil, into: target, appVersion: "1.2")
        _ = try catalog.createPlaylist(named: "À moi")
        let current = try dump(catalog)
        let file = folder.appending(path: "Sillon.sqlite")

        // Une version future de Sillon a ajouté une étape à la structure.
        let future = try DatabaseQueue(path: file.path)
        try future.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99 : futur')") }
        try future.close()
        #expect(throws: Catalog.OpenError.self) { try LibraryBackup.restore(file, into: catalog, relay: nil) }
        #expect(try dump(catalog) == current)

        // Une copie abîmée : le début est bon, le reste n'est que du bruit.
        var bytes = try Data(contentsOf: file)
        bytes.replaceSubrange(4096..<bytes.count, with: Data(repeating: 0x5A, count: bytes.count - 4096))
        try bytes.write(to: file)
        #expect(throws: (any Error).self) { try LibraryBackup.restore(file, into: catalog, relay: nil) }
        #expect(try dump(catalog) == current)

        try Data("ceci n'est pas un catalogue".utf8).write(to: file)
        #expect(throws: LibraryBackup.RestoreError.unreadable) { try LibraryBackup.restore(file, into: catalog, relay: nil) }
        #expect(try dump(catalog) == current)
        #expect(try leftovers(in: directory).isEmpty)

        // Si l'actuel ne peut pas être mis de côté, rien n'est remplacé et rien n'est retenu.
        let good = try LibraryBackup.save(catalog, settings: nil, into: target, appVersion: "1.2").appending(path: "Sillon.sqlite")
        try catalog.edit(rows: catalog.trackRows(matching: TrackQuery())) { $0.artist = "En attente" }
        let pending = try dump(catalog)
        let backups = directory.appending(path: LocationFolder.backups)
        try? FileManager.default.removeItem(at: backups)
        try Data().write(to: backups)
        #expect(throws: (any Error).self) { try LibraryBackup.restore(good, into: catalog, relay: nil) }
        #expect(try dump(catalog) == pending)
        #expect(!catalog.arePendingWritesHeld)
        #expect(try leftovers(in: directory).isEmpty)

        // Un dossier quelconque n'est pas une sauvegarde.
        #expect(throws: LibraryBackup.RestoreError.notABackup) { try LibraryBackup.candidate(at: sandbox.root) }
    }

    @Test("Les sauvegardes automatiques du Mac et du disque sont trouvées, de la plus récente à la plus ancienne")
    func sauvegardesAutomatiques() throws {
        let folder = sandbox.root.appending(path: "Sauvegardes")
        for name in ["Sillon-2026-12-01-101500.sqlite", "Sillon-2026-12-03-090000-2.sqlite",
                     "Mis de côté 2026-12-02-200000 Mac de studio.sqlite", "notes.txt", "autre.sqlite"] {
            try sandbox.write("x", to: "Sauvegardes/\(name)")
        }
        let found = LibraryBackup.automaticBackups(in: folder)
        #expect(found.map(\.catalogFile.lastPathComponent) == ["Sillon-2026-12-03-090000-2.sqlite",
                                                                "Mis de côté 2026-12-02-200000 Mac de studio.sqlite",
                                                                "Sillon-2026-12-01-101500.sqlite"])
        #expect(found[1].kind == .setAside(deviceName: "Mac de studio"))
        #expect(Calendar.current.dateComponents([.day, .hour], from: found[0].date) == DateComponents(day: 3, hour: 9))
    }

    @Test("Les écritures en attente du catalogue restauré ne partent pas seules, même après une relance")
    func ecrituresRetenues() async throws {
        let disk = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(disk, name: "Disque")
        let path = "Musique/Artiste/Album/id3v23.mp3"
        try FileManager.default.createDirectory(at: disk.appending(path: "Musique/Artiste/Album"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TagReaderTests.fixture("id3v23.mp3"), to: disk.appending(path: path))
        let locations = [location.id: disk]

        var catalog = try Catalog(directory: directory)
        try catalog.saveLocation(location, folder: disk)
        try catalog.add(Track(title: "Morceau"), file: FileReference(locationID: location.id, path: path))
        let row = try #require(try catalog.trackRows(matching: TrackQuery()).first)

        // Une modification attend son disque au moment de la sauvegarde ; plus tard, une autre arrive dans le fichier.
        try catalog.edit(rows: [row]) { $0.artist = "Ancien" }
        let folder = try LibraryBackup.save(catalog, settings: nil, into: target, appVersion: "1.2")
        try catalog.edit(rows: [row]) { $0.artist = "Nouveau" }
        #expect(try TagSync.flush(catalog, locations: locations).written == 1)
        #expect(try await TagReader.read(disk.appending(path: path)).artist == "Nouveau")

        let result = try LibraryBackup.restore(folder.appending(path: "Sillon.sqlite"), into: catalog, relay: nil)
        #expect(result.pendingWrites == 1)
        #expect(catalog.arePendingWritesHeld)
        #expect(try TagSync.flush(catalog, locations: locations).written == 0)
        #expect(try await TagReader.read(disk.appending(path: path)).artist == "Nouveau")

        // Après une relance, toujours retenues.
        catalog = try Catalog(directory: directory)
        #expect(catalog.arePendingWritesHeld)
        #expect(try TagSync.flush(catalog, locations: locations).written == 0)
        #expect(try catalog.pendingWrites().count == 1)

        // Confirmées : elles partent.
        try catalog.releasePendingWrites()
        #expect(try TagSync.flush(catalog, locations: locations).written == 1)
        #expect(try await TagReader.read(disk.appending(path: path)).artist == "Ancien")

        // Une nouvelle restauration, cette fois abandonnée : le fichier garde ce qu'il a, le catalogue aussi.
        try catalog.edit(rows: [row]) { $0.artist = "Encore" }
        _ = try TagSync.flush(catalog, locations: locations)
        try LibraryBackup.restore(folder.appending(path: "Sillon.sqlite"), into: catalog, relay: nil)
        try catalog.discardPendingWrites()
        #expect(!catalog.arePendingWritesHeld)
        #expect(try catalog.pendingWrites().isEmpty)
        #expect(try TagSync.flush(catalog, locations: locations).written == 0)
        #expect(try await TagReader.read(disk.appending(path: path)).artist == "Encore")
        #expect(try catalog.tracks(rows: [row])[row]?.track.artist == "Ancien")

        // Sans écriture en attente, rien n'est retenu.
        let clean = try LibraryBackup.save(catalog, settings: nil, into: target, appVersion: "1.2")
        try LibraryBackup.restore(clean.appending(path: "Sillon.sqlite"), into: catalog, relay: nil)
        #expect(!catalog.arePendingWritesHeld)
    }

    @Test("Deux Mac, dont un en lecture seule : il ne peut pas restaurer ; l'autre restaure sans déposer tout de suite")
    func deuxCatalogues() throws {
        let disk = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(disk, name: "Disque")
        let dirA = sandbox.root.appending(path: "MacA"), dirB = sandbox.root.appending(path: "MacB")
        let a = try Catalog(directory: dirA), b = try Catalog(directory: dirB)
        var relayA = CatalogRelay(catalog: a, directory: dirA, deviceName: "Mac A", appVersion: "1.2")
        let relayB = CatalogRelay(catalog: b, directory: dirB, deviceName: "Mac B", appVersion: "1.2")
        try fill(a)
        let backup = try LibraryBackup.save(a, settings: nil, into: target, appVersion: "1.2").appending(path: "Sillon.sqlite")
        _ = try a.createPlaylist(named: "Faite sur A")
        #expect(relayA.take(in: disk) == nil)
        try relayA.deposit(onto: disk, id: location.id)
        let first = try #require(CatalogRelay.deposit(in: disk))
        try relayB.adopt(from: disk, id: location.id)

        // Le Mac B suit en lecture seule : il ne restaure pas, son catalogue ne bouge pas.
        #expect(relayB.take(in: disk)?.deviceName == "Mac A")
        relayB.isReadOnly = true
        let onB = try dump(b)
        #expect(throws: LibraryBackup.RestoreError.readOnly) { try LibraryBackup.restore(backup, into: b, relay: relayB) }
        #expect(try dump(b) == onB)

        // Le Mac A restaure : le catalogue restauré ne part pas sur le disque tout seul, même après une relance.
        try LibraryBackup.restore(backup, into: a, relay: relayA)
        #expect(relayA.state(of: disk, id: location.id) == .current(modified: true))
        try relayA.deposit(onto: disk, id: location.id)
        #expect(CatalogRelay.deposit(in: disk)?.id == first.id)
        relayA = CatalogRelay(catalog: a, directory: dirA, deviceName: "Mac A", appVersion: "1.2")
        try relayA.deposit(onto: disk, id: location.id)
        #expect(CatalogRelay.deposit(in: disk)?.id == first.id)

        // Ce que Sillon remplit seul (pochettes vues, analyse) ne compte pas comme une modification.
        let row = try #require(try a.trackRows(matching: TrackQuery()).first)
        try a.saveCoverChecks([row: true])
        try relayA.deposit(onto: disk, id: location.id)
        #expect(CatalogRelay.deposit(in: disk)?.id == first.id)

        // La prochaine modification fait repartir les dépôts.
        _ = try a.createPlaylist(named: "Après la restauration")
        #expect(try relayA.deposit(onto: disk, id: location.id) == .current(modified: false))
        let second = try #require(CatalogRelay.deposit(in: disk))
        #expect(second.id != first.id)
        #expect(second.playlistCount == 3)
    }

    @Test("Un dépôt, même demandé, attend la décision sur les écritures retenues ; la reprise du disque les lève")
    func depotDemandeEtReprise() throws {
        let disk = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(disk, name: "Disque")
        let dirA = sandbox.root.appending(path: "MacA"), dirB = sandbox.root.appending(path: "MacB")
        let a = try Catalog(directory: dirA), b = try Catalog(directory: dirB)
        let relayA = CatalogRelay(catalog: a, directory: dirA, deviceName: "Mac A", appVersion: "1.2")
        let relayB = CatalogRelay(catalog: b, directory: dirB, deviceName: "Mac B", appVersion: "1.2")
        try fill(a)
        let row = try #require(try a.trackRows(matching: TrackQuery()).first)
        try a.edit(rows: [row]) { $0.artist = "En attente" }
        let backup = try LibraryBackup.save(a, settings: nil, into: target, appVersion: "1.2").appending(path: "Sillon.sqlite")

        // Le Mac B dépose sa bibliothèque, puis le Mac A restaure : la retenue tient, mais « Garder celle de ce Mac » dépose.
        _ = try b.createPlaylist(named: "Faite sur B")
        try relayB.deposit(onto: disk, id: location.id)
        try LibraryBackup.restore(backup, into: a, relay: relayA)
        #expect(a.arePendingWritesHeld)
        try relayA.deposit(onto: disk, id: location.id)
        #expect(CatalogRelay.deposit(in: disk)?.deviceName == "Mac B")
        // Tant que les écritures restaurées ne sont pas décidées, rien ne part : même demandé, le dépôt est refusé.
        #expect(throws: CatalogRelay.RelayError.writesHeld) { try relayA.deposit(onto: disk, id: location.id, replacing: true) }
        #expect(CatalogRelay.deposit(in: disk)?.deviceName == "Mac B")
        try a.discardPendingWrites()
        try relayA.deposit(onto: disk, id: location.id, replacing: true)
        #expect(CatalogRelay.deposit(in: disk)?.deviceName == "Mac A")

        // Reprendre la bibliothèque du disque remplace celle qui avait des écritures retenues.
        try a.holdPendingWrites(true)
        _ = try b.createPlaylist(named: "Encore sur B")
        try relayB.deposit(onto: disk, id: location.id, replacing: true)
        try relayA.adopt(from: disk, id: location.id)
        #expect(!a.arePendingWritesHeld)
    }

    @Test("Une base vide ou étrangère n'est pas une sauvegarde : elle est refusée avant toute migration")
    func baseEtrangere() throws {
        let catalog = try Catalog(directory: directory)
        try fill(catalog)
        let current = try dump(catalog)

        let empty = sandbox.root.appending(path: "vide.sqlite")
        try Data().write(to: empty)
        #expect(throws: LibraryBackup.RestoreError.notABackup) { try LibraryBackup.restore(empty, into: catalog, relay: nil) }

        let foreign = sandbox.root.appending(path: "autre.sqlite")
        let queue = try DatabaseQueue(path: foreign.path)
        try queue.write { try $0.execute(sql: "CREATE TABLE track (id TEXT); CREATE TABLE playlist (id TEXT)") }
        try queue.close()
        #expect(throws: LibraryBackup.RestoreError.notABackup) { try LibraryBackup.restore(foreign, into: catalog, relay: nil) }

        #expect(try dump(catalog) == current)
        #expect(try leftovers(in: directory).isEmpty)
    }

    @Test("Les dernières transactions restées dans le journal WAL de la source sont restaurées")
    func journalWAL() throws {
        let source = sandbox.root.appending(path: "Source")
        let open = try Catalog(directory: source)
        try fill(open)
        _ = try open.createPlaylist(named: "Seulement dans le WAL")
        // Copie du catalogue resté ouvert : fichier principal et journal, sans passer par le moteur.
        let copied = sandbox.root.appending(path: "Copie")
        try FileManager.default.createDirectory(at: copied, withIntermediateDirectories: true)
        for suffix in ["", "-wal"] {
            let from = source.appending(path: "Sillon.sqlite" + suffix)
            if FileManager.default.fileExists(atPath: from.path) { try FileManager.default.copyItem(at: from, to: copied.appending(path: "Sillon.sqlite" + suffix)) }
        }
        let catalog = try Catalog(directory: directory)
        let result = try LibraryBackup.restore(copied.appending(path: "Sillon.sqlite"), into: catalog, relay: nil)
        #expect(result.trackCount == 3 && result.playlistCount == 3)
    }

    @Test("Abandonner les écritures restaurées garde celles faites depuis")
    func abandonnerSeulementLesRestaurees() throws {
        let catalog = try Catalog(directory: directory)
        try fill(catalog)
        let rows = try catalog.trackRows(matching: TrackQuery())
        try catalog.edit(rows: [rows[0]]) { $0.artist = "Restaurée" }
        let backup = try LibraryBackup.save(catalog, settings: nil, into: target, appVersion: "1.2").appending(path: "Sillon.sqlite")
        #expect(try LibraryBackup.restore(backup, into: catalog, relay: nil).pendingWrites == 1)

        try catalog.edit(rows: [rows[1]]) { $0.artist = "Nouvelle" }
        #expect(try catalog.pendingWrites().count == 2)
        try catalog.discardPendingWrites()
        #expect(!catalog.arePendingWritesHeld)
        #expect(Set(try catalog.pendingWrites().keys) == [rows[1]])
    }

    @Test("Noter l'empreinte des fichiers après une restauration ne lève pas la retenue du dépôt")
    func empreintesApresRestauration() throws {
        let disk = sandbox.root.appending(path: "Disque/Sillon")
        let location = try LocationFolder.prepare(disk, name: "Disque")
        let dir = sandbox.root.appending(path: "MacA")
        let a = try Catalog(directory: dir)
        let relay = CatalogRelay(catalog: a, directory: dir, deviceName: "Mac A", appVersion: "1.2")
        try fill(a)
        try a.saveLocation(location, folder: disk)
        let row = try a.add(Track(title: "Avec fichier"), file: FileReference(locationID: location.id, path: "Musique/a.mp3"))
        let backup = try LibraryBackup.save(a, settings: nil, into: target, appVersion: "1.2").appending(path: "Sillon.sqlite")
        try LibraryBackup.restore(backup, into: a, relay: relay)

        try a.setStamps([row: FileFingerprint(size: 10, modified: Date(timeIntervalSince1970: 1_000))])
        try relay.deposit(onto: disk, id: location.id)
        #expect(CatalogRelay.deposit(in: disk) == nil)
    }
}
