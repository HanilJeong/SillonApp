import Foundation

/// Le contenu d'un CD de MP3 : des fichiers numérotés dans l'ordre de la playlist et une playlist M3U.
public enum DiscMP3Preparer {
    public struct PreparedFile: Sendable {
        public var source: DiscSource
        /// Le fichier à graver : l'original quand c'est déjà un MP3 (aucune copie, aucune modification),
        /// sinon l'encodage fait dans le dossier temporaire.
        public var file: URL
        /// Le nom long, vu par Joliet (Mac, Windows, la plupart des autoradios).
        public var jolietName: String
        /// Le nom court, vu par ISO 9660 : majuscules, chiffres et « _ », 8 caractères et « .MP3 ».
        public var isoName: String
        public var bytes: Int64
    }

    public struct PreparedDisc: Sendable {
        public var files: [PreparedFile]
        public var failures: [(source: DiscSource, reason: String)]
        /// La playlist M3U, écrite dans le dossier temporaire.
        public var playlist: URL
        public var playlistJolietName: String
        public var playlistISOName: String

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
        public func fits(capacity: Int64) -> Bool { totalBytes <= capacity }
    }

    static let jolietLimit = 64

    /// Le nom Joliet d'un fichier : « 01 Artiste - Titre.mp3 », sans caractère interdit, 64 caractères au plus.
    static func jolietName(index: Int, track: Track) -> String {
        let number = String(format: "%02d ", index)
        let label = PlaylistExport.label(of: track).replacingOccurrences(of: "–", with: "-")
        // Joliet n'admet qu'un seul point (celui de l'extension) et pas de « ; ».
        let plain = String(label.filter { $0 != "." && $0 != ";" })
        let stem = DeviceNaming.safe(plain.isEmpty ? "Sans titre" : plain, maxLength: jolietLimit - number.count - 4)
        return number + (stem.isEmpty ? "Sans titre" : stem) + ".mp3"
    }

    /// Le nom ISO 9660 : « 01_TITRE.MP3 » (le numéro garde l'ordre, le reste aide à s'y retrouver).
    static func isoName(index: Int, track: Track) -> String {
        let folded = track.title.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
        let letters = String(String.UnicodeScalarView(folded.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0)) }))
        return String(format: "%02d", index) + "_" + String(letters.prefix(5)) + ".MP3"
    }

    /// Le contenu du fichier M3U : les noms longs, dans l'ordre.
    static func m3u(files: [PreparedFile]) -> String {
        DeviceNaming.m3u(entries: files.map { (track: $0.source.track, path: $0.jolietName) })
    }

    /// Prépare les morceaux gravables de `plan` dans `workspace` : un MP3 reste tel quel, les autres formats sont
    /// encodés en MP3 320 kbit/s à 44,1 kHz (tags recopiés). Un morceau qui échoue est noté dans `failures`.
    public static func prepare(plan: DiscPlan, in workspace: DiscWorkspace,
                               progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> PreparedDisc {
        let items = plan.burnable.filter(\.fits)
        guard !items.isEmpty else { throw DiscError.noTrack }
        var files: [PreparedFile] = []
        var failures: [(source: DiscSource, reason: String)] = []
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            guard let url = item.source.url else { continue }
            let number = files.count + 1
            var file = url
            do {
                if url.pathExtension.lowercased() != "mp3" {
                    file = workspace.folder.appending(path: String(format: "piste-%02d.mp3", number))
                    try ExportConverter.encodeMP3(source: url, to: file, kbps: 320, variable: false,
                                                  sampleRate: DiscMath.sampleRate, cover: nil)
                    try? TagWriter.write(item.source.track, to: file)
                }
                let size = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                files.append(PreparedFile(source: item.source, file: file,
                                          jolietName: jolietName(index: number, track: item.source.track),
                                          isoName: isoName(index: number, track: item.source.track), bytes: Int64(size)))
            } catch {
                if file != url { try? FileManager.default.removeItem(at: file) }
                failures.append((item.source, error.localizedDescription))
            }
            progress(index + 1, items.count)
        }
        guard !files.isEmpty else { throw DiscError.noTrack }
        let playlist = workspace.folder.appending(path: "playlist.m3u")
        try Data(m3u(files: files).utf8).write(to: playlist)
        return PreparedDisc(files: files, failures: failures, playlist: playlist,
                            playlistJolietName: "Playlist.m3u", playlistISOName: "PLAYLIST.M3U")
    }
}
