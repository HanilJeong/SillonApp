import AVFoundation
import Foundation

/// Une feuille cue : la liste des morceaux d'un gros fichier audio (un album ou un mix d'un seul tenant).
///
/// Sillon ne garde pas le gros fichier : à l'import, il le découpe en un fichier par morceau, que rekordbox et
/// les CDJ savent lire. Le fichier d'origine n'est jamais modifié.
public struct CueSheet: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Le nom du fichier audio, tel qu'écrit dans la feuille.
        public var file: String
        public var number: Int
        public var title: String?
        public var performer: String?
        /// Le début du morceau, en soixante-quinzièmes de seconde (l'unité des CD).
        public var start: Int
    }

    public var title: String?
    public var performer: String?
    public var genre: String?
    public var year: Int?
    public var entries: [Entry] = []

    public enum SplitError: Error, LocalizedError {
        case unreadable
        case missingAudio(String)
        /// Un morceau commence après la fin du fichier audio, ou avant le précédent : la feuille ne va pas avec ce fichier.
        case outOfRange

        public var errorDescription: String? {
            switch self {
            case .unreadable: localized("Cette feuille cue est illisible.")
            case .outOfRange: localized("Aucun morceau de la feuille cue ne tombe dans le fichier audio.")
            case .missingAudio(let name): String(format: localized("Le fichier audio de la feuille cue est introuvable : %@"), name)
            }
        }
    }

    /// Lit une feuille cue ; `nil` si elle ne décrit aucun morceau.
    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var text = String(data: data, encoding: .utf8)
        if text == nil {
            // Les vieilles feuilles sont dans l'encodage du pays d'origine : macOS le devine.
            var guessed: NSString?
            NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &guessed, usedLossyConversion: nil)
            text = guessed as String?
        }
        guard let text else { return nil }
        self.init(text: text)
        if entries.isEmpty { return nil }
    }

    init(text: String) {
        var file: String?
        // Le morceau en cours, tant que son INDEX 01 n'est pas lu.
        var pending: (number: Int, title: String?, performer: String?)?
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: CharacterSet.whitespaces.union(["\u{FEFF}"]))
            guard let space = line.firstIndex(of: " ") else { continue }
            let command = line[..<space].uppercased()
            let rest = line[space...].trimmingCharacters(in: .whitespaces)
            switch command {
            case "FILE":
                file = Self.unquoted(rest, droppingLastWord: true)
            case "TRACK":
                pending = (Int(rest.split(separator: " ").first ?? "") ?? entries.count + 1, nil, nil)
            case "TITLE":
                if pending != nil { pending?.title = Self.unquoted(rest) } else if entries.isEmpty { title = Self.unquoted(rest) }
            case "PERFORMER":
                if pending != nil { pending?.performer = Self.unquoted(rest) } else if entries.isEmpty { performer = Self.unquoted(rest) }
            case "INDEX":
                let parts = rest.split(separator: " ")
                guard parts.count == 2, Int(parts[0]) == 1, let track = pending, let file else { continue }
                let time = parts[1].split(separator: ":").compactMap { Int($0) }
                // Des temps plausibles seulement : une feuille abîmée ne doit rien faire déborder.
                guard time.count == 3, time.allSatisfy({ (0..<1_000_000).contains($0) }) else { continue }
                entries.append(Entry(file: file, number: track.number, title: track.title, performer: track.performer,
                                     start: (time[0] * 60 + time[1]) * 75 + time[2]))
                pending = nil
            case "REM":
                let words = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard words.count == 2 else { continue }
                if words[0].uppercased() == "DATE" { year = Int(Self.unquoted(words[1]).prefix(4)) }
                if words[0].uppercased() == "GENRE" { genre = Self.unquoted(words[1]) }
            default:
                continue
            }
        }
    }

    /// Le texte sans ses guillemets ; pour FILE, sans le type qui le suit (« WAVE », « MP3 »…).
    private static func unquoted(_ text: String, droppingLastWord: Bool = false) -> String {
        if text.hasPrefix("\""), let end = text.dropFirst().lastIndex(of: "\"") {
            return String(text[text.index(after: text.startIndex)..<end])
        }
        guard droppingLastWord, let space = text.lastIndex(of: " ") else { return text }
        return String(text[..<space])
    }

    /// Les fichiers audio que la feuille `cue` découpe, là où ils sont sur le disque. Une feuille dit souvent
    /// « .wav » alors que le fichier a été converti en FLAC ou en APE : on cherche alors le même nom sous une
    /// autre extension.
    public func audioFiles(besides cue: URL) -> [String: URL] {
        let folder = cue.deletingLastPathComponent()
        var found: [String: URL] = [:]
        for name in Set(entries.map(\.file)) {
            // Les feuilles venues de Windows séparent les dossiers par « \ ».
            let exact = folder.appending(path: name.replacingOccurrences(of: "\\", with: "/"))
            if FileManager.default.fileExists(atPath: exact.path) {
                found[name] = exact
                continue
            }
            let stem = exact.deletingPathExtension()
            found[name] = TagReader.supportedExtensions.sorted().lazy.map { stem.appendingPathExtension($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        return found
    }

    /// Découpe les fichiers de la feuille `cue` : un fichier AIFF par morceau, écrit dans `folder` avec ses infos et
    /// la pochette du gros fichier. Un fichier qui ne porte qu'un morceau entier est rendu tel quel, sans copie.
    /// Renvoie les morceaux dans l'ordre de la feuille, et les fichiers lus.
    public static func split(_ cue: URL, into folder: URL) throws -> (pieces: [URL], sources: [URL]) {
        guard let sheet = CueSheet(contentsOf: cue) else { throw SplitError.unreadable }
        let files = sheet.audioFiles(besides: cue)
        var pieces: [URL] = []
        for (index, entry) in sheet.entries.enumerated() {
            guard let source = files[entry.file] else { throw SplitError.missingAudio(entry.file) }
            let next = sheet.entries.dropFirst(index + 1).first { $0.file == entry.file }
            // Le seul morceau de son fichier : le fichier entier, même si la feuille fait commencer le morceau après un silence.
            if sheet.entries.filter({ $0.file == entry.file }).count == 1 {
                pieces.append(source)
                continue
            }
            let audio: SoundFile, quality: AudioQuality
            do {
                audio = try SoundFile(forReading: source)
                quality = try AudioQuality(audio, file: source)
            } catch { throw SplitError.missingAudio(entry.file) }
            let rate = audio.processingFormat.sampleRate
            func frame(_ start: Int) -> AVAudioFramePosition { min(audio.length, AVAudioFramePosition((Double(start) * rate / 75).rounded())) }
            let start = frame(entry.start), end = next.map { frame($0.start) } ?? audio.length
            // Un morceau sans son : la feuille ne va pas avec ce fichier. Rien n'est découpé à moitié.
            guard end > start else { throw SplitError.outOfRange }

            let title = entry.title ?? String(format: "%02d", entry.number)
            let name = String(format: "%02d ", entry.number) + FileAdoption.folderName(title, fallback: "Piste")
            // Deux morceaux de même numéro et de même titre (feuille mal faite) ne s'écrasent pas.
            var piece = folder.appending(path: name + ".aif"), copy = 2
            while FileManager.default.fileExists(atPath: piece.path) {
                piece = folder.appending(path: "\(name) \(copy).aif")
                copy += 1
            }
            try write(audio, from: start, to: end, bitDepth: quality.isLossless && quality.bitDepth > 16 ? 24 : 16, into: piece)

            var track = Track(title: title)
            track.artist = entry.performer ?? sheet.performer
            track.albumArtist = sheet.performer
            track.album = sheet.title
            track.genre = sheet.genre
            track.year = sheet.year
            track.trackNumber = entry.number
            track.trackCount = sheet.entries.count
            try TagWriter.write(track, to: piece)
            if let cover = ArtworkReader.cover(of: source).flatMap(CoverWriter.prepare) { try? CoverWriter.write(cover, to: piece) }
            pieces.append(piece)
        }
        return (pieces, Array(Set(files.values)))
    }

    /// Écrit les échantillons `start..<end` de `audio` dans un AIFF, à la même fréquence.
    private static func write(_ audio: SoundFile, from start: AVAudioFramePosition, to end: AVAudioFramePosition,
                              bitDepth: Int, into file: URL) throws {
        let format = audio.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: bitDepth, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true,
        ]
        let chunk: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw SplitError.unreadable }
        // Le fichier est fermé quand `output` disparaît, à la sortie de cette fonction.
        let output = try AVAudioFile(forWriting: file, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        audio.framePosition = start
        var left = end - start
        while left > 0 {
            try audio.read(into: buffer, frameCount: AVAudioFrameCount(min(AVAudioFramePosition(chunk), left)))
            // Le fichier est plus court qu'annoncé : le dernier morceau s'arrête là.
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
            left -= AVAudioFramePosition(buffer.frameLength)
        }
    }
}
