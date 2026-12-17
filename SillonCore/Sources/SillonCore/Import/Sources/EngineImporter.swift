import Foundation
import GRDB

/// Lit la bibliothèque d'Engine DJ (Denon / inMusic) : la base SQLite `Database2/m.db`.
///
/// On reprend toute la collection, les playlists dans leur ordre réel et leurs dossiers, puis par morceau :
/// titre, artiste, album, genre, durée, note, dernière écoute, date d'ajout, commentaire.
/// Engine ne tient pas de compteur d'écoutes : il n'est pas repris. Ni BPM, ni tonalité, ni cues.
///
/// On ne touche jamais à la bibliothèque d'Engine : la base est copiée dans un dossier temporaire,
/// et c'est la copie qui est lue.
public enum EngineImporter {

    /// Accepte le dossier « Engine Library », son sous-dossier `Database2`, ou le fichier `m.db`.
    public static func importLibrary(at url: URL) throws -> SourceImport.Result {
        let dbFile = try locateDatabase(url)
        let folder = dbFile.deletingLastPathComponent()

        // Copie de travail : la base (et son journal s'il existe), jamais l'original.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("EngineImport-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: dbFile.path + suffix)
                if FileManager.default.fileExists(atPath: source.path) {
                    try FileManager.default.copyItem(at: source, to: temp.appendingPathComponent("m.db" + suffix))
                }
            }
        } catch {
            throw SourceImport.ImportError.unreadable(dbFile, underlying: error)
        }

        var configuration = Configuration()
        configuration.readonly = true
        let queue: DatabaseQueue
        do { queue = try DatabaseQueue(path: temp.appendingPathComponent("m.db").path, configuration: configuration) }
        catch { throw SourceImport.ImportError.unreadable(dbFile, underlying: error) }

        do {
            return try queue.read { db in try read(db, dbFile: dbFile, folder: folder) }
        } catch let error as SourceImport.ImportError {
            throw error
        } catch {
            // Un fichier qui n'est pas du SQLite arrive ici aussi : on le dit comme un format inattendu.
            throw SourceImport.ImportError.invalid(dbFile, reason: localized("base SQLite illisible (\(error.localizedDescription))"))
        }
    }

    private static func locateDatabase(_ url: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw SourceImport.ImportError.unreadable(url, underlying: CocoaError(.fileNoSuchFile))
        }
        if !isDirectory.boolValue { return url }
        for candidate in [url.appendingPathComponent("Database2/m.db"), url.appendingPathComponent("m.db")]
        where FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        throw SourceImport.ImportError.invalid(url, reason: localized("pas de Database2/m.db"))
    }

    // MARK: - Lecture de la base

    private struct Entry {
        var id: Int64
        var parent: Int64
        var next: Int64
        var name = ""
    }

    private static func read(_ db: Database, dbFile: URL, folder: URL) throws -> SourceImport.Result {
        for table in ["Track", "Playlist", "PlaylistEntity"] where try !db.tableExists(table) {
            throw SourceImport.ImportError.invalid(dbFile, reason: localized("table « \(table) » absente"))
        }

        // Les morceaux. `SELECT *` + noms de colonnes : une colonne absente dans cette version donne « rien ».
        var rows: [Int64: Row] = [:]
        var trackOrder: [Int64] = []
        for row in try Row.fetchAll(db, sql: "SELECT * FROM Track ORDER BY id") {
            guard let id: Int64 = row["id"] else { continue }
            rows[id] = row
            trackOrder.append(id)
        }

        var builder = SourceLibraryBuilder()
        var withoutPath = 0
        var unknownEntries = 0

        @discardableResult
        func resolve(_ id: Int64) -> Track.ID? {
            guard let row = rows[id] else { unknownEntries += 1; return nil }
            // Chemin relatif au dossier de la base (« ../Musique/x.mp3 »), parfois déjà absolu.
            guard let path = (row["path"] as String?)?.trimmingCharacters(in: .whitespaces), !path.isEmpty else {
                withoutPath += 1
                return nil
            }
            let file = path.hasPrefix("/")
                ? URL(fileURLWithPath: path)
                : URL(fileURLWithPath: folder.path + "/" + path)
            return builder.track(
                at: file,
                title: row["title"], artist: row["artist"], album: row["album"], genre: row["genre"],
                duration: row["length"] as Double?,
                rating: stars(row["rating"] as Double?),
                lastPlayed: date(row["timeLastPlayed"] as Int64?),
                dateAdded: date(row["dateAdded"] as Int64?),
                comments: row["comment"])
        }

        // Les playlists, par parent, puis les morceaux de chacune dans l'ordre de la chaîne.
        var lists: [Entry] = []
        for row in try Row.fetchAll(db, sql: "SELECT * FROM Playlist ORDER BY id") {
            guard let id: Int64 = row["id"] else { continue }
            lists.append(Entry(id: id, parent: row["parentListId"] ?? 0, next: row["nextListId"] ?? 0,
                               name: (row["title"] as String?) ?? ""))
        }
        var entities: [Int64: [Entry]] = [:]
        var trackOfEntity: [Int64: Int64] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM PlaylistEntity ORDER BY id") {
            guard let id: Int64 = row["id"], let list: Int64 = row["listId"], let track: Int64 = row["trackId"] else { continue }
            entities[list, default: []].append(Entry(id: id, parent: list, next: row["nextEntityId"] ?? 0))
            trackOfEntity[id] = track
        }

        let listIDs = Set(lists.map(\.id))
        var byParent: [Int64: [Entry]] = [:]
        for list in lists {
            // Un parent inconnu (chaîne cassée) : on rattache à la racine plutôt que de perdre la playlist.
            let parent = listIDs.contains(list.parent) ? list.parent : 0
            byParent[parent, default: []].append(list)
        }

        var visited: Set<Int64> = []
        func node(_ list: Entry) -> PlaylistTreeNode {
            visited.insert(list.id)
            // Pas d'entrée : un dossier (ou une playlist vide, qui devient une liste vide si elle n'a pas d'enfants).
            let ids = entities[list.id].map { chained($0).compactMap { resolve(trackOfEntity[$0.id] ?? -1) } }
            let children = chained(byParent[list.id] ?? []).filter { !visited.contains($0.id) }.map(node)
            return PlaylistTreeNode(name: list.name, trackIDs: ids, children: children)
        }
        for top in chained(byParent[0] ?? []) where !visited.contains(top.id) {
            builder.add(node(top), parent: nil)
        }
        // Des playlists dans une boucle de parents (jamais atteintes depuis la racine) : on les ajoute quand même.
        for list in lists where !visited.contains(list.id) {
            builder.add(node(list), parent: nil)
        }

        // Le reste de la collection : les morceaux qui ne sont dans aucune playlist.
        for id in trackOrder { resolve(id) }

        if withoutPath > 0 {
            builder.skipped.append(localized("Engine DJ : \(withoutPath) morceau(x) sans chemin de fichier non repris"))
        }
        if unknownEntries > 0 {
            builder.skipped.append(localized("Engine DJ : \(unknownEntries) entrée(s) de playlist vers un morceau inconnu non reprise(s)"))
        }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("hm.db").path) {
            builder.skipped.append(localized("Engine DJ : l'historique des sets n'est pas repris"))
        }
        return builder.finish()
    }

    /// Remet des éléments chaînés (`next` = identifiant du suivant, 0 = fin) dans l'ordre réel.
    /// Chaîne cassée ou en boucle : ce qui n'a pas été parcouru est ajouté à la fin, par identifiant.
    private static func chained(_ items: [Entry]) -> [Entry] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let referenced = Set(items.map(\.next))
        var result: [Entry] = []
        var seen: Set<Int64> = []
        for head in items.sorted(by: { $0.id < $1.id }) where !referenced.contains(head.id) {
            var current: Entry? = head
            while let item = current, !seen.contains(item.id) {
                seen.insert(item.id)
                result.append(item)
                current = byID[item.next]
            }
        }
        for item in items.sorted(by: { $0.id < $1.id }) where !seen.contains(item.id) {
            seen.insert(item.id)
            result.append(item)
        }
        return result
    }

    /// Engine note de 0 à 100 (20 par étoile).
    private static func stars(_ value: Double?) -> Int {
        guard let value else { return 0 }
        return min(5, max(0, Int((value / 20).rounded())))
    }

    /// Dates d'Engine : secondes depuis 1970 ; 0 ou absent = inconnu.
    private static func date(_ seconds: Int64?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}
