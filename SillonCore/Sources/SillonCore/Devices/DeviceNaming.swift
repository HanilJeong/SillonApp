import Foundation

/// Les noms de fichiers, de dossiers et de playlists sur l'appareil.
///
/// Ils doivent passer sur FAT32 et exFAT, que lisent presque tous les baladeurs.
enum DeviceNaming {
    static let maxComponentLength = 100
    static let musicFolder = "Music"
    /// Le dossier où les baladeurs Shanling (M0, M0 Pro…) vont chercher les playlists à importer.
    static let shanlingFolder = "_explaylist_data"

    private static let forbidden = Set("<>:\"/\\|?*".unicodeScalars)

    /// Un nom de dossier ou de fichier sûr : sans caractères interdits ni de contrôle, sans point ni
    /// espace à la fin, en Unicode NFC, d'au plus `maxLength` caractères. Peut renvoyer un texte vide.
    static func safe(_ text: String, maxLength: Int = maxComponentLength) -> String {
        let cleaned = String(String.UnicodeScalarView(
            text.precomposedStringWithCanonicalMapping.unicodeScalars.filter {
                !forbidden.contains($0) && $0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value)
            }))
        var result = String(cleaned.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max(maxLength, 0)))
        while let last = result.last, last == "." || last.isWhitespace { result.removeLast() }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Le chemin d'un morceau : `Music/<Artiste>/<Album>/<NN> <Titre>.<ext>` (`root` remplace `Music`, et peut être vide).
    /// `taken` (chemins en minuscules) évite les doublons : un nom déjà pris reçoit « (2) », « (3) »…
    static func path(for track: Track, fileExtension: String, root: String = musicFolder, taken: inout Set<String>) -> String {
        func nonBlank(_ text: String?) -> String? {
            let name = safe(text ?? "")
            return name.isEmpty ? nil : name
        }
        let artist = nonBlank(track.albumArtist) ?? nonBlank(track.artist) ?? "Artiste inconnu"
        let album = nonBlank(track.album) ?? "Album inconnu"
        let title = nonBlank(track.title) ?? "Sans titre"
        let number = (track.trackNumber ?? 0) > 0 ? String(format: "%02d ", track.trackNumber ?? 0) : ""
        return unique(folder: (root.isEmpty ? "" : root + "/") + "\(artist)/\(album)", stem: number + title,
                      fileExtension: fileExtension, taken: &taken)
    }

    /// Le nom du fichier de playlist (sans extension) : « Dossier - Playlist » pour une playlist rangée dans un dossier.
    static func playlistName(_ playlist: ExportPlaylist) -> String {
        let name = safe((playlist.folders + [playlist.name]).joined(separator: " - "), maxLength: maxComponentLength - 5)
        return name.isEmpty ? "Playlist" : name
    }

    /// `folder/stem.ext`, ou `folder/stem (2).ext`… si le nom est déjà pris ; le nom entier reste dans la limite.
    static func unique(folder: String, stem: String, fileExtension: String, taken: inout Set<String>) -> String {
        let dotExtension = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " (\(number))"
            var name = safe(stem, maxLength: maxComponentLength - dotExtension.count - suffix.count)
            if name.isEmpty { name = "Sans titre" }
            let path = (folder.isEmpty ? "" : folder + "/") + name + suffix + dotExtension
            if taken.insert(path.lowercased()).inserted { return path }
            number += 1
        }
    }

    /// Un chemin comme l'écrivent les baladeurs Shanling : absolu sur la carte, `A:\Music\…`.
    static func shanlingPath(_ path: String) -> String {
        "A:\\" + path.replacingOccurrences(of: "/", with: "\\")
    }

    /// Un chemin lu dans une playlist, ramené à la forme de Sillon (relatif à la racine, avec des `/`, en
    /// minuscules) pour le comparer : `A:\Music\X.mp3`, `/Music/X.mp3`, `../Music/X.mp3` donnent `music/x.mp3`.
    /// `folder` : le dossier de la playlist, pour les chemins relatifs à elle.
    static func normalized(_ path: String, folder: String = "") -> String {
        var text = path.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
        if text.count >= 2, text[text.index(after: text.startIndex)] == ":", text.first?.isLetter == true {
            text = String(text.dropFirst(2))
        }
        var parts: [Substring] = []
        let isAbsolute = text.hasPrefix("/")
        let base = isAbsolute || folder.isEmpty ? [] : folder.split(separator: "/")
        for part in base + text.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        return parts.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Les chemins d'un fichier `.m3u` ou `.m3u8`, dans l'ordre (UTF-8, ou Latin-1 à défaut).
    static func m3uPaths(_ data: Data) -> [String] {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Le contenu d'un fichier `.m3u8` : UTF-8, fins de ligne CRLF, chemins relatifs à la racine de l'appareil.
    /// `entries` : pour chaque morceau, dans l'ordre, son chemin sur l'appareil.
    static func m3u(entries: [(track: Track, path: String)]) -> String {
        func oneLine(_ text: String) -> String {
            text.components(separatedBy: .newlines).joined(separator: " ").precomposedStringWithCanonicalMapping
        }
        var lines = ["#EXTM3U"]
        for (track, path) in entries {
            let label = [track.artist, track.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - ")
            let seconds = track.duration.map { Int($0.rounded()) } ?? -1
            lines.append("#EXTINF:\(seconds),\(oneLine(label))")
            lines.append(path.precomposedStringWithCanonicalMapping)
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
