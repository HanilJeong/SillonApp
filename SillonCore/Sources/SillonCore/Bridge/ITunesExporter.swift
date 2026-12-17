import Foundation

/// Écrit le catalogue au format de l'export XML d'iTunes.
///
/// rekordbox, Traktor et les autres logiciels DJ savent lire ce fichier : c'est
/// par lui qu'ils affichent la bibliothèque et les playlists de Sillon, comme
/// ils affichaient celles d'iTunes. C'est le « pont ».
public enum ITunesExporter {

    /// Ce qui part dans le fichier.
    public struct Contents: Sendable {
        public struct Item: Sendable {
            /// Numéro du morceau dans le fichier : son numéro de ligne dans le catalogue.
            public var number: Int64
            public var track: Track
            public var file: URL
        }

        public struct List: Sendable {
            public var number: Int64
            public var id: Playlist.ID
            public var name: String
            public var parentID: Playlist.ID?
            public var isFolder: Bool
            public var externalIDs: [String: String]
            /// Les numéros des morceaux, dans l'ordre.
            public var items: [Int64]
        }

        /// Le dossier `Musique` de l'emplacement principal.
        public var musicFolder: URL?
        /// Les morceaux reliés à un fichier. Un morceau sans fichier ne sert à rien dans un logiciel DJ.
        public var tracks: [Item]
        /// Dans l'ordre d'affichage, chaque dossier avant ce qu'il contient.
        public var playlists: [List]
    }

    /// Écrit le fichier d'un seul coup : un logiciel qui le lit au même moment ne voit jamais un fichier à moitié écrit.
    public static func write(_ catalog: Catalog, to file: URL) throws {
        let data = xml(for: try catalog.exportContents())
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    public static func xml(for contents: Contents, date: Date = Date()) -> Data {
        let dates = ISO8601DateFormatter()
        var out = ""
        out.reserveCapacity(contents.tracks.count * 1200)

        func string(_ key: String, _ value: String?, indent: String) {
            guard let value, !value.isEmpty else { return }
            out += "\(indent)<key>\(key)</key><string>\(escaped(value))</string>\n"
        }
        func integer(_ key: String, _ value: Int?, indent: String) {
            guard let value else { return }
            out += "\(indent)<key>\(key)</key><integer>\(value)</integer>\n"
        }

        out += """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \t<key>Major Version</key><integer>1</integer>
            \t<key>Minor Version</key><integer>1</integer>
            \t<key>Date</key><date>\(dates.string(from: date))</date>
            \t<key>Application Version</key><string>\(applicationVersion)</string>
            \t<key>Features</key><integer>5</integer>
            \t<key>Show Content Ratings</key><true/>
            \t<key>Music Folder</key><string>\(escaped(contents.musicFolder.map { location(of: $0) + "/" } ?? "file:///"))</string>
            \t<key>Library Persistent ID</key><string>\(libraryPersistentID)</string>
            \t<key>Tracks</key>
            \t<dict>

            """

        // Mêmes champs, même ordre et même mise en page que dans un export d'iTunes : rekordbox
        // ne lit pas ce fichier comme du XML ordinaire, il y cherche ces lignes telles quelles.
        let t = "\t\t\t"
        for item in contents.tracks {
            let track = item.track
            out += "\t\t<key>\(item.number)</key>\n\t\t<dict>\n"
            integer("Track ID", Int(item.number), indent: t)
            string("Name", track.title, indent: t)
            string("Artist", track.artist, indent: t)
            string("Album Artist", track.albumArtist, indent: t)
            string("Composer", track.composer, indent: t)
            string("Album", track.album, indent: t)
            string("Grouping", track.grouping, indent: t)
            string("Genre", track.genre, indent: t)
            integer("Total Time", track.duration.map { Int(($0 * 1000).rounded()) }, indent: t)
            integer("Disc Number", track.discNumber, indent: t)
            integer("Disc Count", track.discCount, indent: t)
            integer("Track Number", track.trackNumber, indent: t)
            integer("Track Count", track.trackCount, indent: t)
            integer("Year", track.year, indent: t)
            if let added = track.dateAdded {
                out += "\(t)<key>Date Added</key><date>\(dates.string(from: added))</date>\n"
            }
            string("Comments", track.comments, indent: t)
            if track.playCount > 0 { integer("Play Count", track.playCount, indent: t) }
            if let played = track.lastPlayed {
                out += "\(t)<key>Play Date UTC</key><date>\(dates.string(from: played))</date>\n"
            }
            if track.skipCount > 0 { integer("Skip Count", track.skipCount, indent: t) }
            // iTunes note sur 100 : 20 par étoile.
            if track.rating > 0 { integer("Rating", track.rating * 20, indent: t) }
            if track.isLoved { out += "\(t)<key>Loved</key><true/>\n" }
            if track.isCompilation { out += "\(t)<key>Compilation</key><true/>\n" }
            string("Persistent ID", persistentID(track.externalIDs, track.id), indent: t)
            string("Track Type", "File", indent: t)
            string("Location", location(of: item.file), indent: t)
            out += "\t\t</dict>\n"
        }
        out += "\t</dict>\n\t<key>Playlists</key>\n\t<array>\n"

        func playlist(name: String, number: Int64, persistentID: String, parent: String? = nil,
                      isMaster: Bool = false, isFolder: Bool = false, items: [Int64]?) {
            out += "\t\t<dict>\n"
            string("Name", name, indent: t)
            out += "\(t)<key>Description</key><string></string>\n"
            if isMaster { out += "\(t)<key>Master</key><true/>\n" }
            integer("Playlist ID", Int(number), indent: t)
            string("Playlist Persistent ID", persistentID, indent: t)
            string("Parent Persistent ID", parent, indent: t)
            if isMaster { out += "\(t)<key>Visible</key><false/>\n" }
            out += "\(t)<key>All Items</key><true/>\n"
            if isFolder { out += "\(t)<key>Folder</key><true/>\n" }
            if let items {
                out += "\(t)<key>Playlist Items</key>\n\(t)<array>\n"
                for number in items {
                    out += "\(t)\t<dict>\n\(t)\t\t<key>Track ID</key><integer>\(number)</integer>\n\(t)\t</dict>\n"
                }
                out += "\(t)</array>\n"
            }
            out += "\t\t</dict>\n"
        }

        // Comme iTunes, la première playlist est la bibliothèque entière, invisible.
        playlist(name: "Bibliothèque", number: (contents.playlists.map(\.number).max() ?? 0) + 1,
                 persistentID: "0000000000000001", isMaster: true, items: contents.tracks.map(\.number))

        let persistentIDs = Dictionary(uniqueKeysWithValues: contents.playlists.map { ($0.id, persistentID($0.externalIDs, $0.id)) })
        for list in contents.playlists {
            playlist(name: list.name, number: list.number, persistentID: persistentIDs[list.id] ?? "",
                     parent: list.parentID.flatMap { persistentIDs[$0] }, isFolder: list.isFolder,
                     items: list.isFolder ? nil : list.items)
        }
        out += "\t</array>\n</dict>\n</plist>\n"
        return Data(out.utf8)
    }

    // MARK: - Détails du format

    /// Le numéro de version qu'écrit l'app Musique : rekordbox lit cette ligne, on lui donne ce qu'il connaît.
    static let applicationVersion = "1.5.6.12"
    /// L'identifiant de la bibliothèque : toujours le même, pour que rekordbox reconnaisse celle de Sillon.
    static let libraryPersistentID = "53494C4C4F4E0001"

    /// L'identifiant sur 16 caractères qu'iTunes donne à chaque morceau et à chaque playlist.
    /// Ce qui vient d'iTunes garde le sien ; le reste en reçoit un tiré de son identifiant Sillon.
    static func persistentID(_ externalIDs: [String: String], _ id: UUID) -> String {
        externalIDs["itunes"] ?? String(id.uuidString.replacing("-", with: "").prefix(16))
    }

    /// L'adresse d'un fichier comme iTunes l'écrit : `file:///Volumes/…`, espaces et accents codés.
    static func location(of file: URL) -> String {
        "file://" + (file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path)
    }

    /// Un texte prêt à entrer dans le XML : `&`, `<` et `>` codés comme le fait iTunes,
    /// et sans les caractères de contrôle qu'un fichier XML n'accepte pas.
    static func escaped(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 < 0x20 || $0 == UInt8(ascii: "&") || $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: ">") })
        else { return text }
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&#38;"
            case "<": result += "&#60;"
            case ">": result += "&#62;"
            case "\t", "\n", "\r": result.unicodeScalars.append(scalar)
            case _ where scalar.value < 0x20: break
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
