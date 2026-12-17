import AppKit
import Foundation
import SillonCore

/// Ce que Sillon offre aux IA, selon le protocole MCP (Model Context Protocol) : chercher dans la
/// bibliothèque, faire des playlists, corriger des infos, lancer la lecture et préparer une conversion.
/// Tout s'annule avec ⌘Z, et une conversion attend toujours l'accord de l'utilisateur.
/// Les textes d'ici sont en anglais : c'est l'IA qui les lit, et elle répond dans la langue de l'utilisateur.
struct MCPHandler {
    let model: LibraryModel

    private var catalog: Catalog { model.catalog }

    /// Répond à une ligne JSON-RPC ; `nil` pour une notification, qui n'attend pas de réponse.
    func reply(to line: Data) -> Data? {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = request["id"] else { return nil }
        var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
        do {
            guard AIAccess.isAllowed else {
                throw RPCError(code: -32000, message: "Access for AI is turned off in Sillon (Sillon > Settings > AI). Ask the user to turn it on.")
            }
            response["result"] = try result(of: request["method"] as? String ?? "", params: request["params"] as? [String: Any] ?? [:])
        } catch let error as RPCError {
            response["error"] = ["code": error.code, "message": error.message]
        } catch {
            response["error"] = ["code": -32603, "message": error.localizedDescription]
        }
        return encode(response)
    }

    private func result(of method: String, params: [String: Any]) throws -> Any {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return [
                "protocolVersion": Self.versions.contains(asked) ? asked : Self.versions.last!,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "sillon", "title": "Sillon",
                               "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"],
                "instructions": Self.instructions,
            ] as [String: Any]
        case "ping":
            return [String: Any]()
        case "tools/list":
            return ["tools": MCPTool.allCases.map(\.definition)]
        case "tools/call":
            guard let name = params["name"] as? String, let tool = MCPTool(rawValue: name) else {
                throw RPCError(code: -32602, message: "Unknown tool: \(params["name"] ?? "")")
            }
            do {
                let output = try call(tool, Arguments(params["arguments"] as? [String: Any] ?? [:]))
                return ["content": [["type": "text", "text": String(decoding: encode(output) ?? Data(), as: UTF8.self)]]]
            } catch {
                let message = (error as? ToolProblem)?.message ?? error.localizedDescription
                return ["content": [["type": "text", "text": message]], "isError": true] as [String: Any]
            }
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    private static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    private static let instructions = """
        Sillon is the user's music library app on this Mac, made for DJs (rekordbox, CDJ). \
        Tracks are identified by the numeric id that find_tracks returns, playlists by the id that list_playlists returns. \
        Every change made here can be undone in Sillon with Cmd-Z. \
        Converting files never starts by itself: convert_tracks opens Sillon's Convert window and the user confirms there.
        """

    private func call(_ tool: MCPTool, _ arguments: Arguments) throws -> Any {
        switch tool {
        case .overview: try overview()
        case .findTracks: try findTracks(arguments)
        case .listPlaylists: try catalog.playlistSummaries().map(describe)
        case .listGroups: try listGroups(arguments)
        case .createPlaylist: try createPlaylist(arguments)
        case .addToPlaylist: try addToPlaylist(arguments)
        case .editTracks: try editTracks(arguments)
        case .convertTracks: try convertTracks(arguments)
        case .player: try player(arguments)
        }
    }

    // MARK: - Lire la bibliothèque

    private func overview() throws -> Any {
        let rows = try catalog.trackRows(matching: TrackQuery())
        let stored = try catalog.tracks(rows: rows)
        var formats: [String: Int] = [:], issues: [String: Int] = [:]
        var withoutFile = 0, offline = 0, notAnalyzed = 0
        for track in stored.values {
            formats[Self.format(of: track) ?? "none", default: 0] += 1
            for issue in track.qualityIssues { issues[issue.rawValue, default: 0] += 1 }
            if track.file == nil { withoutFile += 1 } else if model.url(for: track.file) == nil { offline += 1 }
            if !track.isAnalyzed { notAnalyzed += 1 }
        }
        let playlists = try catalog.playlistSummaries()
        return [
            "tracks": rows.count, "formats": formats, "quality_issues": issues,
            "tracks_without_file": withoutFile, "tracks_on_disconnected_drive": offline, "tracks_not_analyzed": notAnalyzed,
            "playlists": playlists.filter { !$0.isFolder }.count, "playlist_folders": playlists.filter(\.isFolder).count,
        ] as [String: Any]
    }

    private func findTracks(_ arguments: Arguments) throws -> Any {
        var query = TrackQuery(scope: try scope(arguments))
        query.search = try arguments.text("search") ?? ""
        if let sort = try arguments.text("sort") {
            guard let key = TrackQuery.SortKey(rawValue: sort) else { throw ToolProblem("Unknown sort: \(sort).") }
            query.sortKey = key
            query.ascending = try !(arguments.flag("descending") ?? false)
        }
        var rows = try catalog.trackRows(matching: query)
        let format = try arguments.text("format")?.uppercased()
        let issue = try arguments.text("quality_issue")
        if let issue, issue != "any", QualityReport.Issue(rawValue: issue) == nil { throw ToolProblem("Unknown quality_issue: \(issue).") }
        let unavailableOnly = try arguments.flag("unavailable_only") ?? false
        var stored: [Int64: StoredTrack] = [:]
        if format != nil || issue != nil || unavailableOnly {
            stored = try catalog.tracks(rows: rows)
            rows = rows.filter { row in
                guard let track = stored[row] else { return false }
                if let format, Self.format(of: track) != format { return false }
                if let issue, issue == "any" ? track.qualityIssues.isEmpty : !track.qualityIssues.contains(where: { $0.rawValue == issue }) { return false }
                if unavailableOnly, model.url(for: track.file) != nil { return false }
                return true
            }
        }
        let idsOnly = try arguments.flag("ids_only") ?? false
        let ceiling = idsOnly ? 10_000 : 500
        let offset = max(0, try arguments.integer("offset") ?? 0)
        let limit = min(max(1, try arguments.integer("limit") ?? (idsOnly ? ceiling : 50)), ceiling)
        let page = Array(rows.dropFirst(offset).prefix(limit))
        var output: [String: Any] = ["total": rows.count, "offset": offset]
        if idsOnly {
            output["ids"] = page
        } else {
            if stored.isEmpty { stored = try catalog.tracks(rows: page) }
            output["tracks"] = page.compactMap { row in stored[row].map { describe($0, row: row) } }
        }
        return output
    }

    /// Où chercher : toute la bibliothèque, une playlist, un artiste, un genre ou les doublons.
    private func scope(_ arguments: Arguments) throws -> TrackQuery.Scope {
        var scopes: [TrackQuery.Scope] = []
        if let id = try arguments.text("playlist_id") {
            let playlist = try summary(id)
            guard !playlist.isFolder else { throw ToolProblem("\(playlist.name) is a folder, not a playlist.") }
            scopes.append(.playlist(playlist.id))
        }
        if let artist = try arguments.text("artist") { scopes.append(.artist(artist)) }
        if let genre = try arguments.text("genre") { scopes.append(.genre(genre)) }
        if try arguments.flag("duplicates_only") == true { scopes.append(.duplicates) }
        guard scopes.count <= 1 else { throw ToolProblem("Use only one of playlist_id, artist, genre and duplicates_only.") }
        return scopes.first ?? .allTracks
    }

    private func listGroups(_ arguments: Arguments) throws -> Any {
        let kind = try arguments.text("kind") ?? "artist"
        guard kind == "artist" || kind == "genre" else { throw ToolProblem("kind must be artist or genre.") }
        let contains = try arguments.text("contains")
        let groups = try catalog.groups(by: kind == "genre" ? .genre : .artist)
            .filter { contains == nil || $0.name.localizedCaseInsensitiveContains(contains!) }
        return [
            "total": groups.count,
            "groups": groups.prefix(1000).map { ["name": $0.name, "tracks": $0.trackCount] as [String: Any] },
        ] as [String: Any]
    }

    // MARK: - Modifier

    private func createPlaylist(_ arguments: Arguments) throws -> Any {
        guard let name = try arguments.text("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw ToolProblem("name is required.")
        }
        let isFolder = try arguments.flag("is_folder") ?? false
        var parent: Playlist.ID?
        if let id = try arguments.text("folder_id") {
            let folder = try summary(id)
            guard folder.isFolder else { throw ToolProblem("\(folder.name) is a playlist, not a folder.") }
            parent = folder.id
        }
        let rows = arguments.has("track_ids") ? try trackRows(arguments) : []
        if isFolder, !rows.isEmpty { throw ToolProblem("A folder holds playlists, not tracks.") }
        let created = try catalog.createPlaylist(named: name, in: parent, isFolder: isFolder)
        // Une seule étape à annuler : la playlist disparaît avec ses morceaux.
        model.registerUndo(isFolder ? String(localized: "Nouveau dossier de playlists") : String(localized: "Nouvelle playlist"), created.undo)
        if !rows.isEmpty { try catalog.setEntries(rows, of: created.id) }
        model.playlistsChanged()
        return ["id": created.id.uuidString, "name": name, "tracks": rows.count] as [String: Any]
    }

    private func addToPlaylist(_ arguments: Arguments) throws -> Any {
        guard let id = try arguments.text("playlist_id") else { throw ToolProblem("playlist_id is required.") }
        let playlist = try summary(id)
        guard !playlist.isFolder, !playlist.isSmart else {
            throw ToolProblem("\(playlist.name) is a \(playlist.isFolder ? "folder" : "smart playlist"): tracks can't be added to it.")
        }
        let rows = try trackRows(arguments)
        model.add(rows, toPlaylist: playlist.id)
        return ["id": id, "name": playlist.name, "tracks": try catalog.trackRows(matching: TrackQuery(scope: .playlist(playlist.id))).count] as [String: Any]
    }

    private func editTracks(_ arguments: Arguments) throws -> Any {
        let rows = try trackRows(arguments)
        // Limite les dégâts d'une consigne cachée dans un tag (injection de prompt) : pas de modification en masse.
        guard Set(rows).count <= 200 else {
            throw ToolProblem("Too many tracks for one edit (\(Set(rows).count), the limit is 200). Proceed in smaller batches of at most 200 tracks.")
        }
        var changes: [(inout Track) -> Void] = []
        if let title = try arguments.text("title") {
            guard !title.isEmpty else { throw ToolProblem("title can't be empty.") }
            changes.append { $0.title = title }
        }
        let fields: [(String, WritableKeyPath<Track, String?>)] = [
            ("artist", \.artist), ("album_artist", \.albumArtist), ("album", \.album), ("genre", \.genre),
            ("grouping", \.grouping), ("composer", \.composer), ("comments", \.comments),
        ]
        for (name, field) in fields where arguments.has(name) {
            // Une valeur vide ou `null` efface l'info.
            let value = try arguments.text(name).flatMap { $0.isEmpty ? nil : $0 }
            changes.append { $0[keyPath: field] = value }
        }
        if arguments.has("year") {
            let year = try arguments.integer("year").flatMap { $0 > 0 ? $0 : nil }
            changes.append { $0.year = year }
        }
        if let rating = try arguments.integer("rating") {
            guard (0...5).contains(rating) else { throw ToolProblem("rating goes from 0 to 5 stars.") }
            changes.append { $0.rating = rating }
        }
        guard !changes.isEmpty else { throw ToolProblem("Nothing to change: give at least one field.") }
        model.edit(rows) { track in
            for change in changes { change(&track) }
        }
        return ["edited": Set(rows).count]
    }

    private func convertTracks(_ arguments: Arguments) throws -> Any {
        let rows = try trackRows(arguments)
        guard let format = try arguments.text("format"), let target = ConversionTarget(rawValue: format) else {
            throw ToolProblem("format must be one of \(ConversionTarget.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let replacing = try arguments.flag("replace_in_library") ?? false
        model.requestConversion(of: rows, target: target, replacing: replacing)
        guard let request = model.conversionRequest, !request.items.isEmpty else {
            model.conversionRequest = nil
            throw ToolProblem("None of these tracks has a file available (missing file or disconnected drive).")
        }
        NSApp.unhide(nil)
        NSApp.activate()
        return [
            "status": "waiting_for_user",
            "files": request.items.count,
            "unavailable": request.unavailable,
            "message": "Sillon's Convert window is open with these files. Nothing is converted until the user checks the settings and clicks Convert.",
        ] as [String: Any]
    }

    private func player(_ arguments: Arguments) throws -> Any {
        let player = model.player
        switch try arguments.text("action") ?? "status" {
        case "status": break
        case "play":
            let rows = try trackRows(arguments)
            // Vérifié avant : un morceau illisible fait biper le lecteur.
            let first = try catalog.tracks(rows: [rows[0]])[rows[0]]
            guard model.url(for: first?.file) != nil else {
                throw ToolProblem("The first track can't be played: its file is missing or on a disconnected drive.")
            }
            player.play(rows, at: 0)
            guard player.currentRow == rows.first else { throw ToolProblem("The first track can't be played.") }
        case "pause": if player.isPlaying { player.togglePlayPause() }
        case "resume": if !player.isPlaying, player.current != nil { player.togglePlayPause() }
        case "next": player.next()
        case "previous": player.previous()
        case "stop": player.stop()
        case let other: throw ToolProblem("Unknown action: \(other).")
        }
        var status: [String: Any] = ["playing": player.isPlaying]
        if let track = player.current, let row = player.currentRow {
            status["track"] = ["id": row, "title": track.title, "artist": track.artist ?? ""] as [String: Any]
            status["position_seconds"] = Int(player.position)
        }
        return status
    }

    // MARK: - Outils communs

    private func summary(_ id: String) throws -> PlaylistSummary {
        guard let uuid = UUID(uuidString: id), let found = try catalog.playlistSummaries().first(where: { $0.id == uuid }) else {
            throw ToolProblem("Unknown playlist id: \(id). Use list_playlists.")
        }
        return found
    }

    /// Les morceaux désignés par `track_ids`, tous connus du catalogue.
    private func trackRows(_ arguments: Arguments) throws -> [Int64] {
        guard let list = arguments.values["track_ids"] as? [Any], !list.isEmpty else {
            throw ToolProblem("track_ids is required: a list of track ids from find_tracks.")
        }
        let rows = list.compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? String).flatMap { Int64($0) } }
        let known = try catalog.tracks(rows: rows)
        let unknown = rows.filter { known[$0] == nil }
        guard rows.count == list.count, unknown.isEmpty else {
            throw ToolProblem("Unknown track ids: \(unknown.prefix(20).map(String.init).joined(separator: ", ")). Use find_tracks.")
        }
        return rows
    }

    private func describe(_ playlist: PlaylistSummary) -> [String: Any] {
        var info: [String: Any] = ["id": playlist.id.uuidString, "name": playlist.name]
        info["folder_id"] = playlist.parentID?.uuidString
        if playlist.isFolder { info["is_folder"] = true } else { info["tracks"] = playlist.trackCount }
        if playlist.isSmart { info["smart"] = true }
        return info
    }

    private func describe(_ stored: StoredTrack, row: Int64) -> [String: Any] {
        let track = stored.track
        var info: [String: Any] = ["id": row, "title": track.title]
        info["artist"] = track.artist
        info["album"] = track.album
        info["genre"] = track.genre
        info["year"] = track.year
        info["duration_seconds"] = track.duration.map { Int($0.rounded()) }
        // En `Decimal` : un `Double` sortirait en « 123.09999999999999 ».
        info["bpm"] = stored.bpm.map { Decimal(Int(($0 * 100).rounded())) / 100 }
        info["key"] = stored.key?.camelot
        info["format"] = Self.format(of: stored)
        if let properties = stored.properties {
            if properties.isLossless {
                info["bit_depth"] = properties.bitDepth
            } else {
                info["bitrate_kbps"] = properties.bitRate
            }
            info["sample_rate_hz"] = Int(properties.sampleRate)
        }
        if track.rating > 0 { info["rating"] = track.rating }
        if track.playCount > 0 { info["play_count"] = track.playCount }
        info["date_added"] = track.dateAdded.map { $0.formatted(.iso8601.year().month().day()) }
        if !stored.qualityIssues.isEmpty { info["quality_issues"] = stored.qualityIssues.map(\.rawValue) }
        if stored.file == nil {
            info["file"] = "none"
        } else if model.url(for: stored.file) == nil {
            info["file"] = "on_disconnected_drive"
        }
        return info
    }

    /// « MP3 », « AIFF »… d'après l'analyse, sinon d'après l'extension du fichier.
    private static func format(of track: StoredTrack) -> String? {
        if let properties = track.properties { return properties.format }
        guard let path = track.file?.path else { return nil }
        return ["m4a", "m4p", "mp4"].contains((path as NSString).pathExtension.lowercased())
            ? "M4A" : FileProperties.formatName(path: path, isLossless: false)
    }

    private func encode(_ object: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

/// Une erreur du protocole lui-même (méthode inconnue…), et non d'un outil.
private struct RPCError: Error {
    let code: Int
    let message: String
}

/// Un outil n'a pas pu faire ce qu'on lui demandait : l'IA lit pourquoi et peut corriger sa demande.
private struct ToolProblem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Les paramètres d'un appel d'outil, lus avec leur type attendu.
private struct Arguments {
    let values: [String: Any]

    init(_ values: [String: Any]) { self.values = values }

    /// Le paramètre est présent, même à `null`.
    func has(_ name: String) -> Bool { values[name] != nil }

    func text(_ name: String) throws -> String? {
        switch values[name] {
        case nil, is NSNull: return nil
        case let text as String: return text
        default: throw ToolProblem("\(name) must be a string.")
        }
    }

    func integer(_ name: String) throws -> Int? {
        switch values[name] {
        case nil, is NSNull: return nil
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): return number.intValue
        default: throw ToolProblem("\(name) must be a whole number.")
        }
    }

    func flag(_ name: String) throws -> Bool? {
        switch values[name] {
        case nil, is NSNull: return nil
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue
        default: throw ToolProblem("\(name) must be true or false.")
        }
    }
}
