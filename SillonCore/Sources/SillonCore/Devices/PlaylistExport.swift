import Foundation

/// Écrire une playlist dans un fichier à part : M3U8 pour un autre logiciel, texte pour la lire ou la partager.
public enum PlaylistExport {
    /// « Artiste – Titre », ou le titre seul quand il n'y a pas d'artiste.
    public static func label(of track: Track) -> String {
        [track.artist, track.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " – ")
    }

    /// Un fichier `.m3u8` : chemins absolus, mêmes lignes `#EXTM3U` / `#EXTINF` que pour un appareil.
    public static func m3u8(entries: [(track: Track, path: String)]) -> String {
        DeviceNaming.m3u(entries: entries)
    }

    /// Une ligne par morceau : « 01. Artiste – Titre ».
    public static func textList(_ tracks: [Track]) -> String {
        let width = max(2, String(tracks.count).count)
        return tracks.enumerated().map { index, track in
            let number = String(index + 1)
            return String(repeating: "0", count: width - number.count) + number + ". " + label(of: track) + "\n"
        }.joined()
    }
}
