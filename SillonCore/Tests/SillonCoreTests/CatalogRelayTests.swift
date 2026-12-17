import Foundation
import GRDB
import Testing
@testable import SillonCore

/// Un Mac de test : son catalogue de travail dans un dossier à lui, et son relais.
private struct Mac {
    let directory: URL
    let catalog: Catalog
    let relay: CatalogRelay

    init(_ name: String, directory: URL? = nil) throws {
        self.directory = directory ?? FileManager.default.temporaryDirectory.appending(path: "sillon-relais-\(UUID().uuidString)")
        catalog = try Catalog(directory: self.directory)
        relay = CatalogRelay(catalog: catalog, directory: self.directory, deviceName: name, appVersion: "1.2")
    }

    /// Trois morceaux, un dossier et une playlist ordonnée.
    func fill() throws {
        let a = Track(title: "Café Noir"), b = Track(title: "Piste 2"), c = Track(title: "Acid Tracks")
        let folder = Playlist(name: "Techno", kind: .folder)
        let peak = Playlist(name: "Peak time", parentID: folder.id, kind: .list(trackIDs: [c.id, a.id, c.id, b.id]))
        try catalog.replaceContents(with: Library(tracks: [a, b, c], playlists: [folder, peak]))
    }

    /// Le contenu qui doit ressortir à l'identique : les playlists dans l'ordre, et les titres de chacune.
    func contents() throws -> [String] {
        try catalog.db.read { db in
            try String.fetchAll(db, sql: """
                SELECT name || ' : ' || COALESCE((
                    SELECT GROUP_CONCAT(title, ', ') FROM (
                        SELECT title FROM playlistEntry JOIN track ON track.rowid = trackRowID
                        WHERE playlistRowID = playlist.rowid ORDER BY position
                    )
                ), '')
                FROM playlist ORDER BY name
                """)
        }
    }
}

/// Le disque de la bibliothèque : un dossier `Sillon` avec son identité.
private func makeDisk() throws -> (folder: URL, id: MusicLocation.ID) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "sillon-disque-\(UUID().uuidString)/Sillon")
    return (folder, try LocationFolder.prepare(folder, name: "Disque").id)
}

private func files(in disk: URL, suffix: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: disk.appending(path: LocationFolder.catalogue).path)) ?? [])
        .filter { $0.hasSuffix(suffix) }
}

@Suite("Catalogue qui voyage")
struct CatalogRelayTests {
    @Test("Le dépôt porte la signature du Mac, et ne se refait que s'il y a du nouveau")
    func depot() throws {
        let mac = try Mac("Mac A"), disk = try makeDisk()
        try mac.fill()
        #expect(mac.relay.state(of: disk.folder, id: disk.id) == .nothing)

        #expect(try mac.relay.deposit(onto: disk.folder, id: disk.id) == .current(modified: false))
        let first = try #require(CatalogRelay.deposit(in: disk.folder))
        #expect(first.deviceName == "Mac A")
        #expect(first.deviceID == mac.relay.deviceID)
        #expect(first.trackCount == 3)
        #expect(first.playlistCount == 2)

        // Rien n'a changé : pas de nouveau dépôt.
        try mac.relay.deposit(onto: disk.folder, id: disk.id)
        #expect(CatalogRelay.deposit(in: disk.folder)?.id == first.id)

        _ = try mac.catalog.createPlaylist(named: "Nouvelle")
        #expect(mac.relay.state(of: disk.folder, id: disk.id) == .current(modified: true))
        try mac.relay.deposit(onto: disk.folder, id: disk.id)
        let second = try #require(CatalogRelay.deposit(in: disk.folder))
        #expect(second.id != first.id)
        #expect(second.playlistCount == 3)
        // L'ancien dépôt ne traîne pas sur le disque.
        #expect(files(in: disk.folder, suffix: ".sqlite") == ["\(second.id.uuidString).sqlite"])
    }

    @Test("Un catalogue vide ne se dépose pas")
    func catalogueVide() throws {
        let mac = try Mac("Mac B"), disk = try makeDisk()
        #expect(try mac.relay.deposit(onto: disk.folder, id: disk.id) == .nothing)
        #expect(CatalogRelay.deposit(in: disk.folder) == nil)
    }

    @Test("Retenir où un disque est branché ne compte pas comme une modification")
    func emplacementVu() throws {
        let mac = try Mac("Mac A"), disk = try makeDisk()
        try mac.fill()
        try mac.relay.deposit(onto: disk.folder, id: disk.id)
        try mac.catalog.saveLocation(MusicLocation(id: disk.id, name: "Disque"), folder: disk.folder)
        #expect(mac.relay.state(of: disk.folder, id: disk.id) == .current(modified: false))
    }

    @Test("Le relais se souvient de son dernier dépôt après une relance")
    func relance() throws {
        let mac = try Mac("Mac A"), disk = try makeDisk()
        try mac.fill()
        try mac.relay.deposit(onto: disk.folder, id: disk.id)
        try mac.catalog.db.close()

        let again = try Mac("Mac A", directory: mac.directory)
        #expect(again.relay.deviceID == mac.relay.deviceID)
        #expect(again.relay.state(of: disk.folder, id: disk.id) == .current(modified: false))
    }

    @Test("Un dépôt interrompu ne passe pas pour un dépôt")
    func depotInterrompu() throws {
        let mac = try Mac("Mac A"), disk = try makeDisk()
        try mac.fill()
        let folder = disk.folder.appending(path: LocationFolder.catalogue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("moitié".utf8).write(to: folder.appending(path: ".\(UUID().uuidString).tmp"))
        #expect(mac.relay.state(of: disk.folder, id: disk.id) == .nothing)

        try mac.relay.deposit(onto: disk.folder, id: disk.id)
        #expect(files(in: disk.folder, suffix: ".tmp").isEmpty)
        #expect(CatalogRelay.deposit(in: disk.folder) != nil)
    }

    @Test("Un Mac vide reprend le dépôt : playlists et ordre à l'identique, puis le relais continue dans l'autre sens")
    func reprise() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        try a.relay.deposit(onto: disk.folder, id: disk.id)

        let deposit = try #require(CatalogRelay.deposit(in: disk.folder))
        #expect(b.relay.state(of: disk.folder, id: disk.id) == .other(deposit, localModified: false))
        // Sans reprise, le Mac vide ne touche pas au dépôt.
        try b.relay.deposit(onto: disk.folder, id: disk.id)
        #expect(CatalogRelay.deposit(in: disk.folder) == deposit)

        try b.relay.adopt(from: disk.folder, id: disk.id)
        #expect(try b.contents() == a.contents())
        #expect(try b.contents() == ["Peak time : Acid Tracks, Café Noir, Acid Tracks, Piste 2", "Techno : "])
        #expect(b.relay.state(of: disk.folder, id: disk.id) == .current(modified: false))
        // Le catalogue d'avant la reprise est gardé sur le Mac.
        let backups = try FileManager.default.contentsOfDirectory(atPath: b.directory.appending(path: LocationFolder.backups).path)
        #expect(backups.count == 1)

        // Le Mac B travaille et dépose à son tour ; le Mac A, resté tel quel, peut reprendre.
        _ = try b.catalog.createPlaylist(named: "Faite sur B")
        #expect(try b.relay.deposit(onto: disk.folder, id: disk.id) == .current(modified: false))
        let fromB = try #require(CatalogRelay.deposit(in: disk.folder))
        #expect(fromB.deviceName == "Mac B")
        #expect(a.relay.state(of: disk.folder, id: disk.id) == .other(fromB, localModified: false))
        try a.relay.adopt(from: disk.folder, id: disk.id)
        #expect(try a.contents() == b.contents())
        #expect(try a.contents().contains("Faite sur B : "))
    }

    @Test("Deux Mac modifiés chacun de leur côté : le dépôt de l'autre n'est remplacé que sur demande")
    func divergence() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        try b.relay.adopt(from: disk.folder, id: disk.id)

        _ = try a.catalog.createPlaylist(named: "Faite sur A")
        _ = try b.catalog.createPlaylist(named: "Faite sur B")
        try b.relay.deposit(onto: disk.folder, id: disk.id)
        let fromB = try #require(CatalogRelay.deposit(in: disk.folder))

        #expect(try a.relay.deposit(onto: disk.folder, id: disk.id) == .other(fromB, localModified: true))
        #expect(CatalogRelay.deposit(in: disk.folder) == fromB)

        #expect(try a.relay.deposit(onto: disk.folder, id: disk.id, replacing: true) == .current(modified: false))
        #expect(CatalogRelay.deposit(in: disk.folder)?.deviceName == "Mac A")
        // Celui du Mac B est mis de côté sur le disque, lisible, avec sa playlist.
        let backups = disk.folder.appending(path: LocationFolder.backups)
        let aside = try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix("Mis de côté") && $0.hasSuffix("Mac B.sqlite") }
        #expect(aside.count == 1)
        let kept = try DatabaseQueue(path: backups.appending(path: try #require(aside.first)).path)
        #expect(try kept.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM playlist WHERE name = 'Faite sur B'") } == 1)
        #expect(files(in: disk.folder, suffix: ".sqlite").count == 1)
    }

    @Test("Un dépôt illisible ou d'une version plus récente n'est pas repris, et le catalogue du Mac ne bouge pas")
    func depotRefuse() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        _ = try b.catalog.createPlaylist(named: "À moi")
        let deposit = try #require(CatalogRelay.deposit(in: disk.folder))
        let file = disk.folder.appending(path: "\(LocationFolder.catalogue)/\(deposit.id.uuidString).sqlite")

        // Une version future de Sillon a ajouté une étape à la structure.
        let future = try DatabaseQueue(path: file.path)
        try future.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99 : futur')") }
        try future.close()
        #expect(throws: Catalog.OpenError.self) { try b.relay.adopt(from: disk.folder, id: disk.id) }
        #expect(try b.contents() == ["À moi : "])

        try Data("ceci n'est pas un catalogue".utf8).write(to: file)
        #expect(throws: CatalogRelay.RelayError.self) { try b.relay.adopt(from: disk.folder, id: disk.id) }
        #expect(try b.contents() == ["À moi : "])
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.directory.path).filter { $0.hasPrefix(".reprise") }.isEmpty)
    }

    @Test("Un seul Mac a la main : l'autre passe en lecture seule, peut suivre, et la prend sur demande")
    func verrou() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        #expect(a.relay.take(in: disk.folder) == nil)
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        try b.relay.adopt(from: disk.folder, id: disk.id)

        // Le Mac B arrive pendant que le Mac A travaille.
        let holder = try #require(b.relay.take(in: disk.folder))
        #expect(holder.deviceName == "Mac A")
        b.relay.isReadOnly = true
        #expect(throws: (any Error).self) { try b.catalog.createPlaylist(named: "Refusée") }
        #expect(try !b.contents().contains("Refusée : "))

        // Il peut suivre ce que le Mac A dépose, sans rien écrire sur le disque.
        _ = try a.catalog.createPlaylist(named: "Faite sur A")
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        let fromA = try #require(CatalogRelay.deposit(in: disk.folder))
        #expect(try b.relay.deposit(onto: disk.folder, id: disk.id) == .other(fromA, localModified: false))
        try b.relay.adopt(from: disk.folder, id: disk.id)
        #expect(try b.contents().contains("Faite sur A : "))
        #expect(b.relay.isReadOnly)
        #expect(throws: (any Error).self) { try b.catalog.createPlaylist(named: "Refusée") }

        // Rendre la main ne retire que son propre verrou.
        b.relay.release(in: disk.folder)
        #expect(CatalogRelay.holder(in: disk.folder)?.deviceName == "Mac A")

        // Le Mac B prend la main : il modifie et dépose, et le Mac A ne dépose plus.
        #expect(b.relay.take(in: disk.folder, force: true) == nil)
        b.relay.isReadOnly = false
        _ = try b.catalog.createPlaylist(named: "Faite sur B")
        #expect(try b.relay.deposit(onto: disk.folder, id: disk.id) == .current(modified: false))
        #expect(a.relay.take(in: disk.folder)?.deviceName == "Mac B")
        _ = try a.catalog.createPlaylist(named: "Trop tard")
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        #expect(CatalogRelay.deposit(in: disk.folder)?.deviceName == "Mac B")

        b.relay.release(in: disk.folder)
        #expect(CatalogRelay.holder(in: disk.folder) == nil)
        #expect(a.relay.take(in: disk.folder) == nil)
    }

    @Test("Garder sa version : si le dépôt de l'autre Mac ne peut pas être mis de côté, il reste en place et rien n'est remplacé")
    func miseDeCoteImpossible() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        try b.relay.adopt(from: disk.folder, id: disk.id)
        _ = try a.catalog.createPlaylist(named: "Seulement sur A")
        _ = try b.catalog.createPlaylist(named: "Seulement sur B")
        try b.relay.deposit(onto: disk.folder, id: disk.id)
        let fromB = try #require(CatalogRelay.deposit(in: disk.folder))
        let kept = try Data(contentsOf: disk.folder.appending(path: LocationFolder.catalogue).appending(path: "\(fromB.id.uuidString).sqlite"))

        // Le dossier des sauvegardes du disque est inutilisable : un fichier porte son nom.
        let backups = disk.folder.appending(path: LocationFolder.backups)
        try? FileManager.default.removeItem(at: backups)
        try Data().write(to: backups)
        #expect(throws: CatalogRelay.RelayError.self) { try a.relay.deposit(onto: disk.folder, id: disk.id, replacing: true) }
        // Le dépôt de B est toujours celui du disque, intact, et rien d'autre ne traîne.
        #expect(CatalogRelay.deposit(in: disk.folder) == fromB)
        #expect(files(in: disk.folder, suffix: ".sqlite") == ["\(fromB.id.uuidString).sqlite"])
        #expect(files(in: disk.folder, suffix: ".tmp").isEmpty)
        #expect(try Data(contentsOf: disk.folder.appending(path: LocationFolder.catalogue).appending(path: "\(fromB.id.uuidString).sqlite")) == kept)

        // Le dossier revenu, le choix se refait : le dépôt de B est alors dans les sauvegardes, identique, et reprenable.
        try FileManager.default.removeItem(at: backups)
        #expect(try a.relay.deposit(onto: disk.folder, id: disk.id, replacing: true) == .current(modified: false))
        let aside = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("Mis de côté") }
        #expect(aside.count == 1)
        #expect(try Data(contentsOf: try #require(aside.first)) == kept)
        let reopened = try DatabaseQueue(path: try #require(aside.first).path)
        #expect(try reopened.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM playlist WHERE name = 'Seulement sur B'") } == 1)
    }

    @Test("Deux dépôts mis de côté à la même seconde ne s'écrasent pas")
    func deuxMisesDeCote() throws {
        let a = try Mac("Mac A"), b = try Mac("Mac B"), disk = try makeDisk()
        try a.fill()
        try a.relay.deposit(onto: disk.folder, id: disk.id)
        try b.relay.adopt(from: disk.folder, id: disk.id)
        _ = try a.catalog.createPlaylist(named: "A")
        _ = try b.catalog.createPlaylist(named: "B")
        try b.relay.deposit(onto: disk.folder, id: disk.id)
        let fromB = try #require(CatalogRelay.deposit(in: disk.folder))
        // Une sauvegarde porte déjà le nom que prendrait celle-ci.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let backups = disk.folder.appending(path: LocationFolder.backups)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let taken = backups.appending(path: "Mis de côté \(formatter.string(from: fromB.date)) Mac B.sqlite")
        try Data("une autre sauvegarde".utf8).write(to: taken)

        try a.relay.deposit(onto: disk.folder, id: disk.id, replacing: true)
        #expect(try Data(contentsOf: taken) == Data("une autre sauvegarde".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix("Mis de côté") }.count == 2)
    }

    @Test("Un verrou impossible à écrire ou à lire n'est jamais pris pour acquis")
    func verrouImpossible() throws {
        let mac = try Mac("Mac A"), disk = try makeDisk()
        let lock = disk.folder.appending(path: LocationFolder.catalogue).appending(path: "verrou.json")
        // Un dossier à la place du verrou : ni lisible, ni remplaçable.
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        #expect(mac.relay.take(in: disk.folder) == .unknown)
        #expect(mac.relay.take(in: disk.folder, force: true) == .unknown)
        #expect(CatalogRelay.Holder.unknown.isUnknown)

        // Un verrou abîmé (Mac éteint en pleine écriture) : pas pris d'office, mais « Prendre la main » le remplace.
        try FileManager.default.removeItem(at: lock)
        try Data("{".utf8).write(to: lock)
        #expect(mac.relay.take(in: disk.folder) == .unknown)
        #expect(mac.relay.take(in: disk.folder, force: true) == nil)
        #expect(CatalogRelay.holder(in: disk.folder)?.deviceName == "Mac A")
        // Reprendre un verrou qu'on a déjà reste permis.
        #expect(mac.relay.take(in: disk.folder) == nil)
    }

    @Test("Deux Mac qui arrivent en même temps : un seul obtient la main, l'autre apprend qui l'a")
    func deuxMacEnMemeTemps() async throws {
        let a = try Mac("Mac A").relay, b = try Mac("Mac B").relay
        for _ in 0..<60 {
            let disk = try makeDisk()
            async let first = Task.detached { a.take(in: disk.folder) }.value
            async let second = Task.detached { b.take(in: disk.folder) }.value
            let results = await [first, second]
            let winners = results.filter { $0 == nil }.count
            #expect(winners == 1)
            let holder = try #require(CatalogRelay.holder(in: disk.folder))
            #expect(results.compactMap { $0 }.allSatisfy { $0.deviceID == holder.deviceID })
        }
    }

    @Test("Un catalogue de la version 1.0 s'ouvre dans la 1.1 : sauvegarde faite, playlists dans l'ordre, rien de perdu")
    func miseANiveauDepuisLaV9() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "sillon-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = try DatabaseQueue(path: directory.appending(path: "Sillon.sqlite").path)
        try Catalog.migrator.migrate(old, upTo: "v9 : confiance du BPM et grille des temps")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO track(id,title,isCompilation,rating,isLoved,playCount,skipCount,externalIDs)
                VALUES ('00000000-0000-0000-0000-000000000001','Café',0,4,1,28,0,'{}'),
                       ('00000000-0000-0000-0000-000000000002','Test',0,3,0,7,0,'{}');
                INSERT INTO playlist(id,name,parentRowID,isFolder,position,externalIDs)
                VALUES ('00000000-0000-0000-0000-000000000003','Dossier',NULL,1,0,'{}'),
                       ('00000000-0000-0000-0000-000000000004','Nuit',1,0,0,'{}');
                INSERT INTO playlistEntry(playlistRowID,position,trackRowID) VALUES (2,0,2),(2,1,1),(2,2,2);
                """)
        }
        try old.close()
        let catalog = try Catalog(directory: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: LocationFolder.backups).path).count == 1)
        try catalog.db.read { db in
            let titles = try String.fetchAll(db, sql: """
                SELECT title FROM track JOIN playlistEntry ON track.rowID = trackRowID JOIN playlist ON playlist.rowID = playlistRowID
                WHERE playlist.parentRowID = 1 ORDER BY playlistEntry.position
                """)
            #expect(titles == ["Test", "Café", "Test"])
            #expect(try Int.fetchOne(db, sql: "SELECT playCount FROM track WHERE rating = 4") == 28)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trackSearch WHERE trackSearch MATCH 'cafe'") == 1)
            #expect(try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok")
        }
    }
}
