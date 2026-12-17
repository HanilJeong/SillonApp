import CTagLib
import Foundation

/// Les infos d'un morceau qui s'écrivent dans son fichier audio.
/// Les valeurs sont celles de l'interface C (`SILLON_TITLE`…).
public struct TagFields: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let title = TagFields(rawValue: 1 << 0)
    public static let artist = TagFields(rawValue: 1 << 1)
    public static let albumArtist = TagFields(rawValue: 1 << 2)
    public static let album = TagFields(rawValue: 1 << 3)
    public static let composer = TagFields(rawValue: 1 << 4)
    public static let genre = TagFields(rawValue: 1 << 5)
    public static let grouping = TagFields(rawValue: 1 << 6)
    public static let comments = TagFields(rawValue: 1 << 7)
    public static let year = TagFields(rawValue: 1 << 8)
    /// Le numéro de piste et son total, qui partagent un même tag.
    public static let track = TagFields(rawValue: 1 << 9)
    public static let disc = TagFields(rawValue: 1 << 10)
    public static let compilation = TagFields(rawValue: 1 << 11)
    /// Les infos de toujours. Le label et le numéro de catalogue n'en font pas partie : une copie de
    /// fichier (conversion, remplacement) les recopie déjà du fichier d'origine, et ne doit pas les effacer.
    public static let all = TagFields(rawValue: (1 << 12) - 1)
    public static let label = TagFields(rawValue: 1 << 12)
    public static let catalogNumber = TagFields(rawValue: 1 << 13)
}

/// Écrit dans un fichier audio les infos d'un morceau.
///
/// TagLib travaille sur une copie posée à côté du fichier, qui remplace l'original
/// d'un seul coup une fois enregistrée : un fichier n'est jamais laissé à moitié écrit.
public enum TagWriter {
    public enum WriteError: Error, LocalizedError {
        case unsupported, failed

        public var errorDescription: String? {
            switch self {
            case .unsupported: localized("Sillon ne sait pas écrire dans ce format de fichier.")
            // L'écriture se fait sur une copie, qui ne remplace l'original que si tout s'est bien passé.
            case .failed: localized("L'écriture dans le fichier a échoué. Le fichier est resté comme il était.")
            }
        }
    }

    /// Le format d'un fichier pour TagLib, d'après son extension ; `nil` pour un format qu'il ne sait pas écrire.
    static func format(of file: URL) -> SillonFormat? {
        switch file.pathExtension.lowercased() {
        case "mp3": SILLON_MP3
        case "aif", "aiff": SILLON_AIFF
        case "wav": SILLON_WAV
        case "m4a", "mp4", "m4v", "m4p", "m4b": SILLON_M4A
        case "flac": SILLON_FLAC
        case "ogg": SILLON_OGG
        case "opus": SILLON_OPUS
        case "wma": SILLON_WMA
        case "ape": SILLON_APE
        case "wv": SILLON_WAVPACK
        case "mpc": SILLON_MUSEPACK
        case "dsf": SILLON_DSF
        default: nil
        }
    }

    /// Écrit dans `file` les infos `fields` de `track`. Tout le reste du fichier (les autres
    /// infos, pochette, BPM, tonalité, tags inconnus…) est conservé tel quel.
    ///
    /// Un champ `nil` (ou `false` pour la compilation) retire le tag correspondant. Les notes,
    /// compteurs, dates et identifiants ne sont pas écrits : les fichiers ne les portent pas.
    public static func write(_ track: Track, fields: TagFields = .all, to file: URL) throws {
        guard !fields.isEmpty else { return }
        try onCopy(of: file) { copy, format in
            // Les textes sont copiés en C le temps de l'appel.
            func copyOf(_ text: String?) -> UnsafeMutablePointer<CChar>? { text.flatMap { strdup($0) } }
            var tags = SillonTags(
                title: copyOf(track.title), artist: copyOf(track.artist), albumArtist: copyOf(track.albumArtist),
                album: copyOf(track.album), composer: copyOf(track.composer), genre: copyOf(track.genre),
                grouping: copyOf(track.grouping), comments: copyOf(track.comments),
                label: copyOf(track.label), catalogNumber: copyOf(track.catalogNumber),
                year: Int32(clamping: track.year ?? 0),
                trackNumber: Int32(clamping: track.trackNumber ?? 0), trackCount: Int32(clamping: track.trackCount ?? 0),
                discNumber: Int32(clamping: track.discNumber ?? 0), discCount: Int32(clamping: track.discCount ?? 0),
                isCompilation: track.isCompilation ? 1 : 0,
                fields: UInt32(fields.rawValue))
            defer {
                for text in [tags.title, tags.artist, tags.albumArtist, tags.album, tags.composer,
                             tags.genre, tags.grouping, tags.comments, tags.label, tags.catalogNumber] {
                    free(UnsafeMutablePointer(mutating: text))
                }
            }
            return sillon_write_tags(copy.path, format, &tags) != 0
        }
    }

    /// Fait travailler `change` sur une copie de `file`, qui remplace l'original d'un seul coup si tout s'est bien passé.
    static func onCopy(of file: URL, _ change: (_ copy: URL, _ format: SillonFormat) -> Bool) throws {
        guard let format = format(of: file) else { throw WriteError.unsupported }
        // La copie garde l'extension : c'est elle qui dit à TagLib de quel format il s'agit.
        let copy = file.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).sillon-tmp.\(file.pathExtension)")
        // clonefile est instantané sur APFS ; ailleurs, une copie classique.
        if clonefile(file.path, copy.path, 0) != 0 {
            do { try FileManager.default.copyItem(at: file, to: copy) } catch { throw WriteError.failed }
        }
        defer { try? FileManager.default.removeItem(at: copy) }
        guard change(copy, format) else { throw WriteError.failed }
        do { _ = try FileManager.default.replaceItemAt(file, withItemAt: copy) } catch { throw WriteError.failed }
    }
}
