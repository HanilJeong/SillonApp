import AVFoundation
import Foundation

/// Lit dans un fichier audio ce que Sillon doit savoir d'un morceau.
public enum TagReader {
    /// Les extensions de fichiers acceptées, en minuscules.
    public static let supportedExtensions: Set<String> = gameExtensions.union(
        ["mp3", "m4a", "aif", "aiff", "wav", "flac", "ogg", "opus", "ac3", "mp2", "wma", "ape", "wv", "mpc", "dsf", "shn"])
    /// Les musiques de jeux, rejouées en émulant les puces des consoles : Super Nintendo, Mega Drive et Master System,
    /// NES, Game Boy, PC Engine, MSX, ZX Spectrum, Atari.
    public static let gameExtensions: Set<String> = ["spc", "vgm", "vgz", "nsf", "nsfe", "gbs", "gym", "hes", "kss", "ay", "sap"]

    public enum ReadError: Error, LocalizedError {
        case notAudio

        public var errorDescription: String? { localized("Ce n'est pas un fichier audio lisible.") }
    }

    /// Le morceau décrit par les tags de `file`. Lance `ReadError.notAudio` si ce n'est pas un fichier audio lisible.
    public static func read(_ file: URL) async throws -> Track {
        guard supportedExtensions.contains(file.pathExtension.lowercased()) else { throw ReadError.notAudio }
        let asset = AVURLAsset(url: file)
        // La durée sert de test : un fichier illisible échoue ici.
        let duration: TimeInterval
        do {
            duration = try await asset.load(.duration).seconds
        } catch {
            // macOS ne lit pas ce fichier : FFmpeg, peut-être.
            return try readWithDecoder(file)
        }
        guard duration.isFinite, duration > 0 else { return try readWithDecoder(file) }

        // Un même champ porte un nom différent selon le format de tags :
        // on les ramène à un nom unique. Le premier trouvé l'emporte.
        var fields: [Field: String] = [:]
        // Le bloc INFO d'un WAV passe en dernier : quand un fichier porte aussi des tags ID3,
        // ce sont eux que Sillon tient à jour.
        let formats = ((try? await asset.load(.availableMetadataFormats)) ?? [])
            .sorted { $0.rawValue != "public.unknown" && $1.rawValue == "public.unknown" }
        for format in formats {
            for item in (try? await asset.loadMetadata(for: format)) ?? [] {
                guard let field = await field(of: item), fields[field] == nil,
                      let text = await text(of: item, isInfoChunk: format.rawValue == "public.unknown")
                else { continue }
                fields[field] = text
            }
        }

        var track = Track(title: fields[.title] ?? file.deletingPathExtension().lastPathComponent)
        track.artist = fields[.artist]
        track.albumArtist = fields[.albumArtist]
        track.album = fields[.album]
        track.composer = fields[.composer]
        track.genre = fields[.genre]
        track.grouping = fields[.grouping]
        track.comments = fields[.comments]
        track.year = fields[.year].flatMap { Int($0.prefix(4)) }
        (track.trackNumber, track.trackCount) = numberAndTotal(fields[.track])
        (track.discNumber, track.discCount) = numberAndTotal(fields[.disc])
        // Les FLAC rangent souvent le total à part (TRACKTOTAL) au lieu de « 3/12 ».
        if track.trackNumber != nil, track.trackCount == nil { track.trackCount = numberAndTotal(fields[.trackTotal]).0 }
        if track.discNumber != nil, track.discCount == nil { track.discCount = numberAndTotal(fields[.discTotal]).0 }
        track.isCompilation = ["1", "true", "yes"].contains(fields[.compilation]?.lowercased())
        track.label = fields[.label]
        track.catalogNumber = fields[.catalogNumber]
        track.duration = duration
        track.readSillonFields(from: file)
        return track
    }

    /// Les tags d'un format que macOS ne lit pas (WMA, Monkey's Audio, WavPack, Musepack, DSD, Shorten), lus par FFmpeg.
    /// Pour une musique de jeu : le jeu comme album, la console comme regroupement.
    /// Chaque format de tags a ses noms : FFmpeg en ramène la plupart à un nom commun.
    static func readWithDecoder(_ file: URL) throws -> Track {
        guard let audio = try? SoundFile(forReading: file), audio.foreign != nil, audio.length > 0 else { throw ReadError.notAudio }
        var track = Track(title: audio.tag("title") ?? file.deletingPathExtension().lastPathComponent)
        track.artist = audio.tag("artist")
        track.albumArtist = audio.tag("album_artist", "albumartist", "album artist")
        track.album = audio.tag("album")
        track.composer = audio.tag("composer")
        track.genre = audio.tag("genre")
        track.grouping = audio.tag("grouping", "WM/ContentGroupDescription")
        // FFmpeg nomme « comment-eng » le commentaire ID3 d'un DSF, d'après sa langue.
        track.comments = audio.tag("comment", "description", "comment-eng")
        track.year = audio.tag("WM/Year", "date", "year").flatMap { Int($0.prefix(4)) }
        (track.trackNumber, track.trackCount) = numberAndTotal(audio.tag("track", "tracknumber", "WM/TrackNumber"))
        (track.discNumber, track.discCount) = numberAndTotal(audio.tag("disc", "discnumber", "WM/PartOfSet"))
        if track.trackNumber != nil, track.trackCount == nil { track.trackCount = numberAndTotal(audio.tag("tracktotal", "totaltracks")).0 }
        if track.discNumber != nil, track.discCount == nil { track.discCount = numberAndTotal(audio.tag("disctotal", "totaldiscs")).0 }
        track.isCompilation = ["1", "true", "yes"].contains(audio.tag("compilation", "WM/IsCompilation")?.lowercased())
        track.label = audio.tag("publisher", "label", "organization")
        track.catalogNumber = audio.tag("catalognumber", "catalog", "WM/CatalogNo")
        track.duration = Double(audio.length) / audio.processingFormat.sampleRate
        track.readSillonFields(from: file)
        return track
    }

    enum Field { case title, artist, albumArtist, album, composer, genre, grouping, comments, year, track, disc, trackTotal, discTotal, compilation, label, catalogNumber }

    /// Le champ que désigne un élément de métadonnées : ID3 (MP3, AIFF, WAV ; les noms à trois
    /// lettres sont ceux des vieux tags ID3v2.2), atomes iTunes (M4A), commentaires Vorbis (FLAC)
    /// ou bloc INFO (WAV).
    static func field(of item: AVMetadataItem) async -> Field? {
        switch item.identifier?.rawValue {
        case "id3/TIT2", "id3/TT2", "itsk/%A9nam", "vorb/TITLE", "caaf/info-title": return .title
        case "id3/TPE1", "id3/TP1", "itsk/%A9ART", "vorb/ARTIST", "caaf/info-artist": return .artist
        case "id3/TPE2", "id3/TP2", "itsk/aART", "vorb/ALBUMARTIST": return .albumArtist
        case "id3/TALB", "id3/TAL", "itsk/%A9alb", "vorb/ALBUM", "caaf/info-album": return .album
        case "id3/TCOM", "id3/TCM", "itsk/%A9wrt", "vorb/COMPOSER": return .composer
        case "id3/TCON", "id3/TCO", "itsk/%A9gen", "itsk/gnre", "vorb/GENRE", "caaf/info-genre": return .genre
        case "id3/GRP1", "id3/TIT1", "id3/TT1", "itsk/%A9grp", "vorb/GROUPING": return .grouping
        case "id3/COMM", "id3/COM", "itsk/%A9cmt", "vorb/DESCRIPTION", "vorb/COMMENT", "caaf/info-comments": return .comments
        case "id3/TYER", "id3/TYE", "id3/TDRC", "itsk/%A9day", "vorb/DATE": return .year
        case "id3/TRCK", "id3/TRK", "itsk/trkn", "vorb/TRACKNUMBER": return .track
        case "id3/TPOS", "id3/TPA", "itsk/disk", "vorb/DISCNUMBER": return .disc
        case "vorb/TRACKTOTAL", "vorb/TOTALTRACKS": return .trackTotal
        case "vorb/DISCTOTAL", "vorb/TOTALDISCS": return .discTotal
        case "id3/TCMP", "id3/TCP", "itsk/cpil", "vorb/COMPILATION": return .compilation
        case "id3/TPUB", "id3/TPB", "vorb/LABEL", "vorb/ORGANIZATION", "vorb/PUBLISHER", "itlk/com.apple.iTunes.LABEL": return .label
        case "vorb/CATALOGNUMBER", "itlk/com.apple.iTunes.CATALOGNUMBER": return .catalogNumber
        case "id3/TXXX":
            // Les cadres ID3 « personnalisés » se distinguent par leur description.
            let extra = try? await item.load(.extraAttributes)
            switch (extra?[AVMetadataExtraAttributeKey(rawValue: "info")] as? String)?.lowercased() {
            case "compilation", "tcmp": return .compilation
            case "grouping": return .grouping
            case "catalognumber", "catalog #": return .catalogNumber
            default: return nil
            }
        default: return nil
        }
    }

    /// Le texte de l'élément, sans espaces autour ; `nil` s'il est vide.
    static func text(of item: AVMetadataItem, isInfoChunk: Bool) async -> String? {
        var value = try? await item.load(.stringValue)
        if value == nil, let data = try? await item.load(.dataValue) {
            if data.count >= 6 {
                // Numéro de piste ou de disque iTunes : 2 octets vides, le numéro, puis le total.
                value = "\(Int(data[2]) << 8 | Int(data[3]))/\(Int(data[4]) << 8 | Int(data[5]))"
            } else if data.count == 2 {
                // Genre des achats iTunes : son numéro dans la liste ci-dessous, plus un.
                value = standardGenre(Int(data[0]) << 8 | Int(data[1]) - 1)
            }
        }
        if value == nil { value = (try? await item.load(.numberValue)).map { "\($0)" } }
        guard var text = value else { return nil }
        // Le bloc INFO des WAV est lu en Windows-1252 alors que les logiciels
        // récents y écrivent de l'UTF-8 : on rétablit les accents.
        if isInfoChunk, let bytes = text.data(using: .windowsCP1252), let fixed = String(data: bytes, encoding: .utf8) {
            text = fixed
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un genre écrit comme un simple numéro, à l'ancienne.
        if item.identifier?.rawValue.hasSuffix("TCON") == true || item.identifier?.rawValue.hasSuffix("TCO") == true,
           let number = Int(text) {
            return standardGenre(number)
        }
        return text.isEmpty ? nil : text
    }

    /// Le nom d'un genre désigné par son numéro : la liste figée des vieux tags ID3, que les
    /// achats iTunes utilisent encore.
    static func standardGenre(_ number: Int) -> String? {
        standardGenres.indices.contains(number) ? standardGenres[number] : nil
    }

    private static let standardGenres = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk",
        "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
        "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes",
        "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
    ]

    /// « 3/12 » donne (3, 12) ; « 3 » donne (3, nil).
    static func numberAndTotal(_ text: String?) -> (Int?, Int?) {
        guard let text else { return (nil, nil) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        // Un zéro veut dire « non renseigné ».
        func positive(_ part: Substring) -> Int? { Int(part.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
        return (positive(parts[0]), parts.count > 1 ? positive(parts[1]) : nil)
    }
}

extension Track {
    /// Les champs que Sillon écrit depuis la 1.2 (remixeur, invités, version, paroles, note, cœur), relus par TagLib.
    /// Un champ absent du fichier ne change rien.
    mutating func readSillonFields(from file: URL) {
        let found = TagWriter.properties(of: file)
        guard !found.isEmpty else { return }
        func text(_ key: String) -> String? {
            found[key].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        remixer = text("REMIXER") ?? remixer
        featuring = text("FEATURING") ?? featuring
        mixName = text("SUBTITLE") ?? mixName
        lyrics = text("LYRICS") ?? lyrics
        if let loved = text("LOVED") { isLoved = ["1", "true", "yes"].contains(loved.lowercased()) }
        // La note : POPM de 0 à 255 (ID3), sinon RATING de 0 à 100 (ou déjà de 0 à 5).
        if let popm = text("POPM").flatMap(Int.init), popm > 0 {
            rating = min(5, max(1, Int((Double(popm) / 51).rounded())))
        } else if let value = text("RATING").flatMap(Int.init), value > 0 {
            rating = min(5, value <= 5 ? value : Int((Double(value) / 20).rounded()))
        }
    }
}
