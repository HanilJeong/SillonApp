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
    /// Le BPM et la tonalité de l'analyse (corrections à la main comprises).
    public static let bpm = TagFields(rawValue: 1 << 14)
    public static let key = TagFields(rawValue: 1 << 15)
    public static let rating = TagFields(rawValue: 1 << 16)
    public static let loved = TagFields(rawValue: 1 << 17)
    public static let remixer = TagFields(rawValue: 1 << 18)
    public static let featuring = TagFields(rawValue: 1 << 19)
    public static let mixName = TagFields(rawValue: 1 << 20)
    public static let lyrics = TagFields(rawValue: 1 << 21)
    public static let customFields = TagFields(rawValue: 1 << 22)
    /// Ce que l'analyse apporte au fichier.
    public static let analysis: TagFields = [.bpm, .key]
    /// Tout ce que Sillon sait écrire dans un fichier : « Écrire les infos dans les fichiers ».
    public static let everything = TagFields(rawValue: (1 << 23) - 1)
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
    /// Faux pour un M4A : ses paroles restent dans Sillon (voir `write`).
    static func writesLyrics(to file: URL) -> Bool { format(of: file) != SILLON_M4A }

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

    /// Les noms qu'un champ à soi ne peut pas prendre dans un fichier : ceux des tags que lisent Sillon et les
    /// autres logiciels. Comparés sans casse, accents ni espaces.
    public static func isReservedCustomName(_ name: String) -> Bool {
        let folded = String(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .uppercased().filter { $0.isLetter || $0.isNumber || $0 == "_" })
        if folded.isEmpty { return true }
        if ["REPLAYGAIN", "MUSICBRAINZ", "ITUNES", "ACOUSTID", "SERATO", "TRAKTOR", "REKORDBOX"].contains(where: folded.hasPrefix) { return true }
        return reservedCustomNames.contains(folded)
    }

    private static let reservedCustomNames: Set<String> = [
        "TITLE", "ARTIST", "ARTISTS", "ALBUM", "ALBUMARTIST", "ALBUMARTISTS", "GENRE", "DATE", "YEAR", "ORIGINALDATE",
        "COMMENT", "COMMENTS", "DESCRIPTION", "COMPOSER", "LYRICIST", "CONDUCTOR", "BPM", "TEMPO", "KEY", "INITIALKEY",
        "LYRICS", "UNSYNCEDLYRICS", "REMIXER", "MIXARTIST", "SUBTITLE", "MIXNAME", "RATING", "LOVED", "FEATURING",
        "TRACK", "TRACKNUMBER", "TRACKTOTAL", "TOTALTRACKS", "DISC", "DISCNUMBER", "DISCTOTAL", "TOTALDISCS",
        "LABEL", "PUBLISHER", "ORGANIZATION", "CATALOGNUMBER", "GROUPING", "CONTENTGROUP", "WORK", "COMPILATION",
        "ENCODER", "ENCODEDBY", "ENCODING", "ENCODERSETTINGS", "ISRC", "BARCODE", "UPC", "COPYRIGHT", "LICENSE",
        "MOOD", "ENERGY", "LANGUAGE", "MEDIA", "SCRIPT", "TITLESORT", "ARTISTSORT", "ALBUMSORT", "ALBUMARTISTSORT",
        "COMPOSERSORT", "COVERART", "METADATA_BLOCK_PICTURE", "PICTURE", "WWW", "URL", "PODCAST",
    ]

    /// Écrit dans `file` les infos `fields` de `track`. Tout le reste du fichier (les autres
    /// infos, pochette, BPM, tonalité, tags inconnus…) est conservé tel quel.
    ///
    /// Un champ `nil` (ou `false` pour la compilation) retire le tag correspondant. Les compteurs, dates et
    /// identifiants ne sont pas écrits. `bpm` et `key` viennent de l'analyse ; la tonalité s'écrit en notation
    /// classique (« Am », « C#m », « Bb »), celle que lisent les logiciels DJ. `customNames` : les noms des champs à soi
    /// à tenir à jour (un nom absent de `track.customFields` retire le champ du fichier).
    public static func write(_ track: Track, fields: TagFields = .all, bpm: Double? = nil, key: MusicalKey? = nil,
                             customNames: [String] = [], to file: URL) throws {
        var fields = fields
        // Sillon ne retire jamais d'un fichier un BPM ou une tonalité qu'il n'a pas : une analyse ratée ou
        // incomplète ne doit pas effacer ce qu'un autre logiciel y avait mis.
        if (bpm ?? 0) <= 0 { fields.remove(.bpm) }
        if key == nil { fields.remove(.key) }
        // Un nom qui est déjà celui d'un tag connu (ARTIST, BPM, REPLAYGAIN_…) n'est pas écrit : il remplacerait
        // ou effacerait la vraie info du fichier. Le champ reste dans le catalogue.
        let customNames = customNames.filter { !isReservedCustomName($0) }
        if customNames.isEmpty { fields.remove(.customFields) }
        // Les paroles d'un M4A (©lyr) s'affichent dans la colonne « Lyricist » de rekordbox : elles restent dans
        // Sillon, et celles que le fichier avait déjà n'y sont pas touchées (sa décision du 2026-12-19).
        if !writesLyrics(to: file) { fields.remove(.lyrics) }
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
                fields: UInt32(fields.rawValue),
                bpm: bpm ?? 0, key: copyOf(key?.fileNotation),
                rating: Int32(clamping: track.rating), isLoved: track.isLoved ? 1 : 0,
                remixer: copyOf(track.remixer), featuring: copyOf(track.featuring), mixName: copyOf(track.mixName),
                lyrics: copyOf(track.lyrics), customNames: nil, customValues: nil, customCount: 0)
            // Les commentaires Vorbis et les tags APE n'acceptent que des noms en caractères simples : « Énergie » y devient « Energie ».
            let simpleNames = [SILLON_FLAC, SILLON_OGG, SILLON_OPUS, SILLON_APE, SILLON_WAVPACK, SILLON_MUSEPACK].contains(format)
            let names = customNames.map { name in
                strdup(simpleNames ? String(name.folding(options: .diacriticInsensitive, locale: nil).unicodeScalars
                                                .filter { $0.isASCII && $0 != "=" && $0.value >= 0x20 }) : name)
            }
            let values = customNames.map { strdup(track.customFields[$0] ?? "") }
            defer {
                for text in [tags.title, tags.artist, tags.albumArtist, tags.album, tags.composer,
                             tags.genre, tags.grouping, tags.comments, tags.label, tags.catalogNumber,
                             tags.key, tags.remixer, tags.featuring, tags.mixName, tags.lyrics] {
                    free(UnsafeMutablePointer(mutating: text))
                }
                for text in names + values { free(text) }
            }
            return names.map { Optional(UnsafePointer($0!)) }.withUnsafeBufferPointer { namePointers in
                values.map { Optional(UnsafePointer($0!)) }.withUnsafeBufferPointer { valuePointers in
                    tags.customNames = namePointers.baseAddress
                    tags.customValues = valuePointers.baseAddress
                    tags.customCount = Int32(names.count)
                    guard sillon_write_tags(copy.path, format, &tags) != 0 else { return false }
                    // rekordbox ne lit que le bloc INFO d'un WAV : Sillon l'écrit lui-même, octet par octet, pour ne pas
                    // abîmer ce que Traktor y range.
                    if format == SILLON_WAV { return WAVInfo.update(copy, with: track, fields: fields) }
                    return true
                }
            }
        }
    }

    /// Les infos du fichier lues par TagLib : nom en majuscules (« REMIXER », « SUBTITLE », « LYRICS », « POPM »…)
    /// → première valeur. Vide si le format n'est pas pris en charge ou le fichier illisible.
    public static func properties(of file: URL) -> [String: String] {
        guard let format = format(of: file), let raw = sillon_read_properties(file.path, format) else { return [:] }
        defer { free(raw) }
        var result: [String: String] = [:]
        for record in String(cString: raw).split(separator: "\u{1E}") {
            let parts = record.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { continue }
            result[parts[0].uppercased()] = String(parts[1])
        }
        return result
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
