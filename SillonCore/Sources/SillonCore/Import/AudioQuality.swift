import AVFoundation
import AudioToolbox
import Foundation

/// La qualité audio d'un fichier, pour choisir entre deux versions d'un même morceau.
public struct AudioQuality: Hashable, Sendable {
    /// Sans perte : AIFF, WAV, FLAC, ALAC. Avec perte : MP3, AAC, Ogg Vorbis, Opus, AC3, MP2.
    public var isLossless: Bool
    /// Débit moyen en kbit/s (poids du fichier divisé par la durée).
    public var bitRate: Int
    public var sampleRate: Double
    /// Bits par échantillon ; 0 pour un format avec perte.
    public var bitDepth: Int

    public init(isLossless: Bool, bitRate: Int, sampleRate: Double, bitDepth: Int) {
        self.isLossless = isLossless
        self.bitRate = bitRate
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
    }

    /// Lit la qualité dans le format réel du fichier, pas dans son extension :
    /// un `.m4a` peut contenir de l'AAC (avec perte) ou de l'ALAC (sans perte).
    public init(file: URL) throws {
        let audio: SoundFile
        do { audio = try SoundFile(forReading: file) } catch { throw TagReader.ReadError.notAudio }
        try self.init(audio, file: file)
    }

    /// La qualité d'un fichier déjà ouvert.
    init(_ audio: SoundFile, file: URL) throws {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard let native = audio.native else {
            // Décodé par FFmpeg : c'est lui qui dit ce que le fichier contient.
            guard let foreign = audio.foreign else { throw TagReader.ReadError.notAudio }
            let seconds = Double(audio.length) / audio.processingFormat.sampleRate
            isLossless = foreign.isLossless
            bitDepth = foreign.isLossless ? foreign.bitDepth : 0
            sampleRate = audio.processingFormat.sampleRate
            bitRate = seconds > 0 ? Int((Double(size) * 8 / seconds / 1000).rounded()) : 0
            return
        }
        let format = native.fileFormat
        let description = format.streamDescription.pointee
        let seconds = Double(audio.length) / format.sampleRate

        switch description.mFormatID {
        case kAudioFormatLinearPCM:
            bitDepth = Int(description.mBitsPerChannel)
            isLossless = true
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            // La profondeur d'ALAC et de FLAC est codée dans les drapeaux du format.
            switch description.mFormatFlags {
            case 1: bitDepth = 16
            case 2: bitDepth = 20
            case 3: bitDepth = 24
            default: bitDepth = 32
            }
            isLossless = true
        case kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD,
             Self.vorbis, kAudioFormatOpus, kAudioFormatAC3, kAudioFormatEnhancedAC3, kAudioFormatMPEGLayer2:
            bitDepth = 0
            isLossless = false
        default:
            throw TagReader.ReadError.notAudio
        }
        sampleRate = format.sampleRate
        bitRate = seconds > 0 ? Int((Double(size) * 8 / seconds / 1000).rounded()) : 0
    }

    /// L'Ogg Vorbis, que macOS lit sans lui donner de nom (« vorb »).
    static let vorbis: AudioFormatID = 0x766F_7262

    /// Vrai si cette version est nettement meilleure que `other` : le seuil
    /// de 10 % sur le débit évite de remplacer un fichier pour un écart anodin.
    public func isBetter(than other: AudioQuality) -> Bool {
        switch (isLossless, other.isLossless) {
        case (true, false): true
        case (false, true): false
        case (false, false): bitRate * 10 >= other.bitRate * 11
        case (true, true): bitDepth > other.bitDepth || (bitDepth == other.bitDepth && sampleRate > other.sampleRate)
        }
    }
}
