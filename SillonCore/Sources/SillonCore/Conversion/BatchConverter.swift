import AVFoundation
import CTagLib
import Foundation

/// Les formats du convertisseur par lot.
public enum ConversionTarget: String, CaseIterable, Codable, Sendable, Identifiable {
    /// AIFF que lisent toutes les CDJ et XDJ, jusqu'à la CDJ-2000 d'origine : 44,1 ou 48 kHz, 16 ou 24 bits.
    /// Les MP3 et AAC, qu'elles lisent aussi, sont copiés tels quels.
    case cdj
    case aiff, wav, flac, alac
    /// MP3 : débit constant ou variable, selon `ConversionSettings`.
    case mp3
    case aac

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .cdj, .aiff: "aif"
        case .wav: "wav"
        case .flac: "flac"
        case .alac, .aac: "m4a"
        case .mp3: "mp3"
        }
    }

    /// Sans perte. Y convertir un fichier avec perte n'améliore pas son son (faux lossless) : c'est permis, avec un avertissement.
    public var isLossless: Bool {
        switch self {
        case .cdj, .aiff, .wav, .flac, .alac: true
        case .mp3, .aac: false
        }
    }
}

/// Le format voulu et ses réglages. `nil` : comme l'original.
public struct ConversionSettings: Codable, Equatable, Sendable {
    public var target: ConversionTarget
    /// La fréquence d'échantillonnage. Sans perte : n'importe laquelle ; MP3 et AAC : 44,1 ou 48 kHz.
    /// Ignorée par « Compatible CDJ », qui choisit lui-même 44,1 ou 48 kHz.
    public var sampleRate: Double?
    /// 16 ou 24 bits, pour les formats sans perte.
    public var bitDepth: Int?
    /// MP3 : débit constant en kbit/s, ou 0 pour le débit variable (`mp3Quality`).
    public var mp3Bitrate: Int
    /// MP3 à débit variable : 0 (V0, la meilleure, ≈ 245 kbit/s) à 4 (V4, ≈ 165 kbit/s).
    public var mp3Quality: Int
    /// AAC : débit en kbit/s (stéréo).
    public var aacBitrate: Int
    /// Réencoder aussi un fichier déjà dans ce format (sinon il est copié tel quel, sans perte de qualité).
    public var reencodeSameFormat: Bool

    public init(target: ConversionTarget, sampleRate: Double? = nil, bitDepth: Int? = nil, mp3Bitrate: Int = 320,
                mp3Quality: Int = 0, aacBitrate: Int = 256, reencodeSameFormat: Bool = false) {
        self.target = target
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.mp3Bitrate = mp3Bitrate
        self.mp3Quality = mp3Quality
        self.aacBitrate = aacBitrate
        self.reencodeSameFormat = reencodeSameFormat
    }
}

/// Le codage réel d'un fichier : un `.m4a` peut contenir de l'AAC ou de l'ALAC.
public enum AudioCodec: Sendable, Equatable {
    case mp3, aac, alac, flac, aiff, wav
    /// Les autres codages avec perte (Ogg Vorbis, Opus, AC3, MP2, WMA, Musepack) : le convertisseur les lit, sans jamais en écrire.
    case lossy
    /// Les autres codages sans perte (Monkey's Audio, WavPack, Shorten, DSD, WMA Lossless) et les musiques de jeux : lus, jamais écrits.
    case lossless

    public init?(file: URL, quality: AudioQuality) {
        switch file.pathExtension.lowercased() {
        case "mp3": self = .mp3
        case "m4a", "mp4", "aac": self = quality.isLossless ? .alac : .aac
        case "flac": self = .flac
        case "aif", "aiff": self = .aiff
        case "wav": self = .wav
        case "ogg", "opus", "ac3", "mp2", "mpc": self = .lossy
        case "ape", "wv", "shn", "dsf": self = .lossless
        // Une musique de jeu est fabriquée sur place : la convertir ne lui retire rien.
        case let game where TagReader.gameExtensions.contains(game): self = .lossless
        case "wma": self = quality.isLossless ? .lossless : .lossy
        default: return nil
        }
    }

    public var isLossless: Bool { ![.mp3, .aac, .lossy].contains(self) }
}

/// Ce que le convertisseur fait d'un fichier.
public enum ConversionDecision: Equatable, Sendable {
    /// Convertir. Sans perte : fréquence et profondeur du fichier écrit. MP3 et AAC : la fréquence imposée, ou 0 pour
    /// la règle de l'encodeur (44,1 ou 48 kHz) ; la profondeur ne compte pas.
    case convert(sampleRate: Double, bitDepth: Int)
    /// Le fichier est déjà dans le format voulu : il est copié tel quel.
    case copy
}

/// Un fichier à convertir et l'endroit où le ranger.
public struct ConversionJob: Sendable, Equatable {
    public let source: URL
    /// Les infos du catalogue, pour un morceau de la bibliothèque : elles passent avant celles du fichier.
    public let track: Track?
    public let destination: URL
}

public enum ConversionOutcome: Sendable, Equatable {
    case converted
    case copied
}

public struct ConversionResult: Sendable, Equatable {
    public let outcome: ConversionOutcome
    /// Le fichier créé : une copie garde l'extension de sa source.
    public let file: URL
}

/// Le convertisseur par lot, dans l'esprit de XLD. Il ne touche jamais aux fichiers sources :
/// tout est écrit dans un dossier choisi, à côté de la bibliothèque.
public enum BatchConverter {
    public struct ConversionError: LocalizedError {
        public let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Les extensions que le convertisseur sait lire.
    public static let readableExtensions: Set<String> = TagReader.gameExtensions.union(
        ["mp3", "m4a", "mp4", "aac", "flac", "aif", "aiff", "wav", "ogg", "opus", "ac3", "mp2", "wma", "ape", "wv", "mpc", "dsf", "shn"])

    /// Que faire d'un fichier de ce codage et de cette qualité, pour ce format.
    public static func decision(codec: AudioCodec, quality: AudioQuality, target: ConversionTarget) -> ConversionDecision {
        decision(codec: codec, quality: quality, settings: ConversionSettings(target: target))
    }

    /// Que faire d'un fichier de ce codage et de cette qualité, avec ces réglages.
    public static func decision(codec: AudioCodec, quality: AudioQuality, settings: ConversionSettings) -> ConversionDecision {
        let target = settings.target
        // Profondeur gardée, ramenée à 16 ou 24 bits : ce que lisent les lecteurs et ce que sait écrire l'encodeur FLAC.
        let bitDepth = settings.bitDepth ?? (quality.bitDepth <= 16 ? 16 : 24)
        switch target {
        case .mp3, .aac:
            // Déjà dans ce codage : le réencoder ne ferait que perdre en qualité.
            let same = target == .aac ? codec == .aac : codec == .mp3
            return same && !settings.reencodeSameFormat && settings.sampleRate == nil
                ? .copy : .convert(sampleRate: settings.sampleRate ?? 0, bitDepth: 0)
        case .cdj:
            // Les CDJ lisent le MP3 et l'AAC ; les autres codages avec perte passent en AIFF, sans perte de plus.
            if codec == .mp3 || codec == .aac { return .copy }
            let rate: Double = switch quality.sampleRate {
            case 44_100, 48_000: quality.sampleRate
            // 96 et 192 kHz se ramènent à 48 kHz, les multiples de 44,1 kHz à 44,1 kHz.
            case let rate where rate.truncatingRemainder(dividingBy: 48_000) == 0: 48_000
            default: 44_100
            }
            if codec == .aiff, rate == quality.sampleRate, bitDepth == quality.bitDepth { return .copy }
            return .convert(sampleRate: rate, bitDepth: bitDepth)
        case .aiff, .wav, .flac, .alac:
            // Un fichier avec perte passe en sans perte si on le demande : le son n'y gagne rien (l'écran le dit),
            // mais un logiciel peut exiger ce format.
            let rate = settings.sampleRate ?? quality.sampleRate
            let same: Bool = switch target {
            case .aiff: codec == .aiff
            case .wav: codec == .wav
            case .flac: codec == .flac
            default: codec == .alac
            }
            if same, bitDepth == quality.bitDepth, rate == quality.sampleRate, !settings.reencodeSameFormat { return .copy }
            return .convert(sampleRate: rate, bitDepth: codec.isLossless ? bitDepth : (settings.bitDepth ?? 16))
        }
    }

    /// Vrai si convertir ce codage dans ce format donne du faux lossless : un fichier avec perte déguisé en sans perte.
    public static func isFakeLossless(codec: AudioCodec, target: ConversionTarget) -> Bool {
        !codec.isLossless && target.isLossless && target != .cdj
    }

    /// Où ranger chaque fichier dans `folder` : `<Artiste>/<Album>/<NN> <Titre>` pour un morceau de la bibliothèque,
    /// le nom d'origine pour un fichier pris dans le Finder. Un nom déjà pris, dans le lot ou sur le disque, reçoit « (2) »…
    public static func plan(_ items: [(file: URL, track: Track?)], target: ConversionTarget, folder: URL) -> [ConversionJob] {
        var taken = Set<String>()
        return items.map { item in
            var path: String
            repeat {
                if let track = item.track {
                    path = DeviceNaming.path(for: track, fileExtension: target.fileExtension, root: "", taken: &taken)
                } else {
                    path = DeviceNaming.unique(folder: "", stem: item.file.deletingPathExtension().lastPathComponent,
                                               fileExtension: target.fileExtension, taken: &taken)
                }
            } while FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
            return ConversionJob(source: item.file, track: item.track, destination: folder.appendingPathComponent(path))
        }
    }

    /// Convertit (ou copie) un fichier, avec toutes ses infos et ses pochettes, puis les infos du catalogue par-dessus.
    /// Le fichier n'apparaît à sa place qu'une fois complet.
    public static func run(_ job: ConversionJob, target: ConversionTarget) async throws -> ConversionResult {
        try await run(job, settings: ConversionSettings(target: target))
    }

    public static func run(_ job: ConversionJob, settings: ConversionSettings) async throws -> ConversionResult {
        let source = job.source
        let target = settings.target
        let quality: AudioQuality
        do { quality = try AudioQuality(file: source) } catch { throw ConversionError(localized("Fichier illisible.")) }
        guard let codec = AudioCodec(file: source, quality: quality) else { throw ConversionError(localized("Format non pris en charge.")) }
        let decision = decision(codec: codec, quality: quality, settings: settings)

        let folder = job.destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileExtension = decision == .copy ? source.pathExtension.lowercased() : target.fileExtension
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).sillon-tmp.\(fileExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }

        switch decision {
        case .copy:
            try FileManager.default.copyItem(at: source, to: temporary)
        case .convert(let rate, let depth):
            try await Task.detached {
                try encode(source, to: temporary, settings: settings, sampleRate: rate, bitDepth: depth)
            }.value
            if TagWriter.format(of: source) != nil {
                copyTags(from: source, to: temporary)
            } else if let tags = try? await TagReader.read(source) {
                // Un format que TagLib ne lit pas (Ogg, Opus…) : ses infos passent par le lecteur de macOS.
                try? TagWriter.write(tags, to: temporary)
                if let cover = ArtworkReader.cover(of: source).flatMap(CoverWriter.prepare) { try? CoverWriter.write(cover, to: temporary) }
            }
        }
        if let track = job.track { try? TagWriter.write(track, to: temporary) }

        // Une copie garde son extension d'origine (un MP3 copié pour la CDJ reste un .mp3).
        let destination = job.destination.deletingPathExtension().appendingPathExtension(fileExtension)
        if FileManager.default.fileExists(atPath: destination.path) { throw ConversionError(localized("Un fichier porte déjà ce nom.")) }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return ConversionResult(outcome: decision == .copy ? .copied : .converted, file: destination)
    }

    private static func encode(_ source: URL, to destination: URL, settings: ConversionSettings, sampleRate: Double, bitDepth: Int) throws {
        let target = settings.target
        let lossyRate = sampleRate > 0 ? sampleRate : nil
        switch target {
        case .mp3:
            try ExportConverter.encodeMP3(source: source, to: destination, kbps: settings.mp3Bitrate, variable: settings.mp3Bitrate == 0,
                                          vbrQuality: settings.mp3Quality, sampleRate: lossyRate, cover: nil)
        case .aac: try ExportConverter.encodeAAC(source: source, to: destination, kbps: settings.aacBitrate, sampleRate: lossyRate)
        case .cdj, .aiff, .wav, .flac, .alac:
            let input = try SoundFile(forReading: source)
            var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: Int(input.processingFormat.channelCount)]
            switch target {
            case .flac:
                settings[AVFormatIDKey] = kAudioFormatFLAC
                settings[AVEncoderBitDepthHintKey] = bitDepth
            case .alac:
                settings[AVFormatIDKey] = kAudioFormatAppleLossless
                settings[AVEncoderBitDepthHintKey] = bitDepth
            default:
                settings[AVFormatIDKey] = kAudioFormatLinearPCM
                settings[AVLinearPCMBitDepthKey] = bitDepth
                settings[AVLinearPCMIsFloatKey] = false
                settings[AVLinearPCMIsBigEndianKey] = target != .wav
            }
            // Le fichier est fermé quand `output` disparaît, à la sortie de ce bloc.
            do {
                let output = try AVAudioFile(forWriting: destination, settings: settings,
                                             commonFormat: .pcmFormatFloat32, interleaved: false)
                try ExportConverter.transcode(input, rate: sampleRate, channels: input.processingFormat.channelCount) {
                    try output.write(from: $0)
                }
            }
        }
    }

    /// Recopie les infos et les pochettes ; un format que TagLib ne sait pas lire garde le fichier sans infos.
    private static func copyTags(from source: URL, to destination: URL) {
        guard let from = TagWriter.format(of: source), let to = TagWriter.format(of: destination) else { return }
        _ = sillon_copy_tags(source.path, from, destination.path, to)
    }
}
