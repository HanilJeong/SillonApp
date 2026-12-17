import Foundation
import GRDB

/// Lit la bibliothèque de Swinsian : la base SQLite `~/Library/Application Support/Swinsian/Library.sqlite`.
///
/// On reprend toute la collection, les playlists dans leur ordre et leurs dossiers, puis par morceau : titre,
/// artiste, album, genre, durée, note, écoutes, dernière écoute, date d'ajout, commentaire. Les playlists
/// intelligentes ne sont pas reprises. Ni BPM, ni tonalité.
///
/// On ne touche jamais à la bibliothèque de Swinsian : la base est copiée dans un dossier temporaire,
/// et c'est la copie qui est lue.
public enum SwinsianImporter {

    public static var defaultLibrary: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Swinsian/Library.sqlite")
    }

    /// Accepte le fichier `Library.sqlite`, ou le dossier qui le contient.
    public static func importLibrary(at url: URL) throws -> SourceImport.Result {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let dbFile = isFolder ? url.appendingPathComponent("Library.sqlite") : url
        guard FileManager.default.fileExists(atPath: dbFile.path) else {
            throw SourceImport.ImportError.unreadable(dbFile, underlying: CocoaError(.fileNoSuchFile))
        }

        // Copie de travail : la base (et son journal s'il existe), jamais l'original.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("SwinsianImport-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let queue: DatabaseQueue
        do {
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: dbFile.path + suffix) {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: dbFile.path + suffix),
                                                 to: temp.appendingPathComponent("Library.sqlite" + suffix))
            }
            queue = try DatabaseQueue(path: temp.appendingPathComponent("Library.sqlite").path)
        } catch {
            throw SourceImport.ImportError.unreadable(dbFile, underlying: error)
        }

        do {
            return try queue.read { db in try read(db, dbFile: dbFile) }
        } catch let error as SourceImport.ImportError {
            throw error
        } catch {
            throw SourceImport.ImportError.invalid(dbFile, reason: localized("base SQLite illisible (\(error.localizedDescription))"))
        }
    }

    private static func read(_ db: Database, dbFile: URL) throws -> SourceImport.Result {
        for table in ["track", "playlist", "playlisttrack"] where try !db.tableExists(table) {
            throw SourceImport.ImportError.invalid(dbFile, reason: localized("table « \(table) » absente"))
        }

        var rows: [Int64: Row] = [:]
        var trackOrder: [Int64] = []
        for row in try Row.fetchAll(db, sql: "SELECT * FROM track ORDER BY track_id") {
            guard let id: Int64 = row["track_id"] else { continue }
            rows[id] = row
            trackOrder.append(id)
        }

        var builder = SourceLibraryBuilder()
        var withoutPath = 0

        @discardableResult
        func resolve(_ id: Int64) -> Track.ID? {
            guard let row = rows[id] else { return nil }
            guard let path = row["path"] as String?, path.hasPrefix("/") else {
                withoutPath += 1
                return nil
            }
            return builder.track(
                at: URL(fileURLWithPath: path),
                title: row["title"], artist: row["artist"], album: row["album"], genre: row["genre"],
                duration: row["length"] as Double?,
                rating: row["rating"] ?? 0, playCount: row["playcount"] ?? 0,
                lastPlayed: date(row["lastplayed"]), dateAdded: date(row["dateadded"]),
                comments: row["comment"])
        }

        // Les playlists : celles de premier niveau (`topplaylist`), puis le contenu de chaque dossier.
        var playlists: [Int64: Row] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM playlist") {
            if let id: Int64 = row["playlist_id"] { playlists[id] = row }
        }
        var children: [Int64: [Int64]] = [:]
        var isChild: Set<Int64> = []
        if try db.tableExists("playlistfolderplaylist") {
            for row in try Row.fetchAll(db, sql: "SELECT playlistfolder_id, playlist_id FROM playlistfolderplaylist ORDER BY pindex, id") {
                guard let folder: Int64 = row["playlistfolder_id"], let child: Int64 = row["playlist_id"] else { continue }
                children[folder, default: []].append(child)
                isChild.insert(child)
            }
        }
        var tops: [Int64] = try db.tableExists("topplaylist")
            ? Int64.fetchAll(db, sql: "SELECT playlist_id FROM topplaylist WHERE playlist_id IS NOT NULL ORDER BY pindex") : []
        // Une playlist que rien ne range (ni premier niveau, ni dossier) arrive quand même, à la suite.
        tops += playlists.keys.sorted().filter { !tops.contains($0) && !isChild.contains($0) }

        var smart = 0
        var visited: Set<Int64> = []
        func emit(_ id: Int64, parent: Playlist.ID?) throws {
            guard let row = playlists[id], visited.insert(id).inserted else { return }
            let name = (row["name"] as String?) ?? ""
            if (row["folder"] as Int?) ?? 0 != 0 {
                let folder = builder.addFolder(name, parent: parent)
                for child in children[id] ?? [] { try emit(child, parent: folder) }
            } else if (row["smart"] as Int?) ?? 0 != 0 {
                smart += 1
            } else {
                let ids = try Int64.fetchAll(db, sql: "SELECT track_id FROM playlisttrack WHERE playlist_id = ? ORDER BY tindex, id",
                                             arguments: [id])
                builder.addList(name, parent: parent, trackIDs: ids.compactMap { resolve($0) })
            }
        }
        for id in tops { try emit(id, parent: nil) }

        // Le reste de la collection : les morceaux qui ne sont dans aucune playlist.
        for id in trackOrder { resolve(id) }

        if smart > 0 {
            builder.skipped.append(localized("Swinsian : \(smart) playlist(s) intelligente(s) non reprise(s)"))
        }
        if withoutPath > 0 {
            builder.skipped.append(localized("Swinsian : \(withoutPath) morceau(x) sans chemin de fichier non repris"))
        }
        return builder.finish()
    }

    /// Dates de Swinsian : secondes depuis 2001 (l'origine des dates sur Mac) ; 0 ou absent = inconnu.
    private static func date(_ seconds: Double?) -> Date? {
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
