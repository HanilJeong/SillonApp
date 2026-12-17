import Foundation
import SillonCore

/// Les outils que Sillon montre aux IA, avec ce qu'elles doivent savoir pour s'en servir.
enum MCPTool: String, CaseIterable {
    case overview = "library_overview"
    case findTracks = "find_tracks"
    case listPlaylists = "list_playlists"
    case listGroups = "list_groups"
    case createPlaylist = "create_playlist"
    case addToPlaylist = "add_to_playlist"
    case editTracks = "edit_tracks"
    case convertTracks = "convert_tracks"
    case player

    var definition: [String: Any] {
        [
            "name": rawValue,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required] as [String: Any],
            "annotations": annotations,
        ]
    }

    private var title: String {
        switch self {
        case .overview: "Library overview"
        case .findTracks: "Find tracks"
        case .listPlaylists: "List playlists"
        case .listGroups: "List artists or genres"
        case .createPlaylist: "Create a playlist"
        case .addToPlaylist: "Add tracks to a playlist"
        case .editTracks: "Edit track info"
        case .convertTracks: "Convert tracks"
        case .player: "Player"
        }
    }

    private var description: String {
        switch self {
        case .overview:
            "Counts for the whole library: tracks, file formats, quality problems, missing files, playlists."
        case .findTracks:
            """
            Find tracks in the library. Filters can be combined: one scope (playlist_id, artist, genre or duplicates_only), \
            plus search, format, quality_issue and unavailable_only. Returns the total number of matches and one page of tracks. \
            For bulk work (converting or editing hundreds of tracks), set ids_only to get up to 10000 ids at once. \
            BPM and key (Camelot notation) come from Sillon's audio analysis.
            """
        case .listPlaylists:
            "All playlists and playlist folders, in the order of Sillon's sidebar. folder_id is the folder a playlist sits in."
        case .listGroups:
            "Artist or genre names with their track counts. Use a name as the artist or genre filter of find_tracks."
        case .createPlaylist:
            "Create a playlist, optionally filled with tracks and placed in a folder, or create a folder (is_folder). The user can undo it with Cmd-Z."
        case .addToPlaylist:
            "Add tracks at the end of a playlist, in the order given. Smart playlists and folders can't take tracks. The user can undo it with Cmd-Z."
        case .editTracks:
            """
            Change the info of tracks: every field given is set on every track listed (at most 200 tracks per call: use smaller batches); \
            an empty string or null clears it. Sillon writes the change into the audio files' tags too. The user can undo it with Cmd-Z.
            """
        case .convertTracks:
            """
            Prepare converting tracks to another file format. This opens Sillon's Convert window with the files and the format chosen; \
            the user checks the settings and clicks Convert. With replace_in_library, the converted files take the place of the old ones \
            in the library (playlists, ratings and play counts are kept; the old files go to the library's Archive folder). \
            cdj = AIFF that every Pioneer CDJ/XDJ can read; MP3 and AAC files are copied as they are.
            """
        case .player:
            "Play tracks in Sillon, control playback, or ask what is playing (action status)."
        }
    }

    private var properties: [String: Any] {
        let trackIDs: [String: Any] = ["type": "array", "items": ["type": "integer"], "description": "Track ids from find_tracks."]
        switch self {
        case .overview, .listPlaylists:
            return [:]
        case .findTracks:
            return [
                "search": text("Words to look for in titles, artists, albums, genres… like Sillon's search field."),
                "playlist_id": text("Only the tracks of this playlist, in its order."),
                "artist": text("Only this artist (exact name, see list_groups)."),
                "genre": text("Only this genre (exact name, see list_groups)."),
                "duplicates_only": flag("Only tracks that are in the library more than once, grouped."),
                "format": choice(["MP3", "AAC", "ALAC", "AIFF", "WAV", "FLAC", "OGG", "OPUS", "AC3", "MP2", "WMA", "APE", "WV", "MPC", "DSF", "SHN", "SPC", "VGM", "NSF", "GBS", "GYM", "HES", "KSS", "AY", "SAP", "M4A"], "Only this file format (M4A: not analyzed yet, AAC or ALAC)."),
                "quality_issue": choice(["any"] + QualityReport.Issue.allCases.map(\.rawValue), """
                    Only tracks with this problem found by Sillon's quality check: damaged (decoding errors), \
                    fakeLossless (lossless file made from a lossy one), transcoded (re-encoded from a lower bitrate), \
                    lowBitRate, fakeHighResolution (upsampled), fakeBitDepth (24 bits padded from 16), clipping, \
                    fakeStereo (mono in stereo); any for all of them.
                    """),
                "unavailable_only": flag("Only tracks whose file is missing or on a disconnected drive."),
                "sort": choice(TrackQuery.SortKey.allCases.map(\.rawValue), "Sort order; by default, the playlist's order or artist then album."),
                "descending": flag("Sort from highest to lowest."),
                "offset": integer("Skip this many matches (paging)."),
                "limit": integer("How many tracks to return: 50 by default, 500 at most (10000 with ids_only)."),
                "ids_only": flag("Return only the track ids."),
            ]
        case .listGroups:
            return [
                "kind": choice(["artist", "genre"], "artist (default) or genre."),
                "contains": text("Only names that contain this text."),
            ]
        case .createPlaylist:
            return [
                "name": text("The playlist's name."),
                "folder_id": text("Put it in this folder (id from list_playlists)."),
                "is_folder": flag("Create a folder of playlists instead."),
                "track_ids": trackIDs,
            ]
        case .addToPlaylist:
            return ["playlist_id": text("The playlist (id from list_playlists)."), "track_ids": trackIDs]
        case .editTracks:
            return [
                "track_ids": trackIDs,
                "title": text("Title."), "artist": text("Artist."), "album_artist": text("Album artist."), "album": text("Album."),
                "genre": text("Genre."), "grouping": text("Grouping."), "composer": text("Composer."), "comments": text("Comments."),
                "year": integer("Year."), "rating": integer("Rating, 0 to 5 stars."),
            ]
        case .convertTracks:
            return [
                "track_ids": trackIDs,
                "format": choice(ConversionTarget.allCases.map(\.rawValue), "The format to convert to."),
                "replace_in_library": flag("Replace the tracks in the library by their converted files, instead of saving copies in a folder."),
            ]
        case .player:
            return [
                "action": choice(["status", "play", "pause", "resume", "next", "previous", "stop"], "What to do; play needs track_ids."),
                "track_ids": trackIDs,
            ]
        }
    }

    private var required: [String] {
        switch self {
        case .overview, .findTracks, .listPlaylists, .listGroups: []
        case .createPlaylist: ["name"]
        case .addToPlaylist: ["playlist_id", "track_ids"]
        case .editTracks: ["track_ids"]
        case .convertTracks: ["track_ids", "format"]
        case .player: ["action"]
        }
    }

    /// Ce que l'outil fait aux données, pour que l'IA (et l'utilisateur) sachent s'il faut demander avant.
    private var annotations: [String: Any] {
        switch self {
        case .overview, .findTracks, .listPlaylists, .listGroups:
            ["readOnlyHint": true, "openWorldHint": false]
        case .createPlaylist, .addToPlaylist, .convertTracks, .player:
            ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
        case .editTracks:
            ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false]
        }
    }

    private func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private func flag(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    private func integer(_ description: String) -> [String: Any] { ["type": "integer", "description": description] }
    private func choice(_ values: [String], _ description: String) -> [String: Any] {
        ["type": "string", "enum": values, "description": description]
    }
}
