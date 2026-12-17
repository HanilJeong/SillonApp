import AVFoundation
import CSillonDecode

/// Un fichier audio ouvert en lecture : par macOS quand il sait le lire, sinon par FFmpeg (WMA, Monkey's Audio,
/// WavPack, Musepack, DSD, Shorten…). Les mêmes gestes qu'`AVAudioFile`, pour que le lecteur, l'analyse et le
/// convertisseur ne voient pas la différence.
///
/// Comme `AVAudioFile`, un `SoundFile` ne sert qu'à un fil à la fois.
public final class SoundFile: @unchecked Sendable {
    /// Le son tel qu'il est livré : nombres à virgule, un tableau par canal.
    public let processingFormat: AVAudioFormat
    /// La longueur en échantillons ; pour certains formats compressés, une estimation.
    public let length: AVAudioFramePosition
    /// Le fichier de macOS ; `nil` quand c'est FFmpeg qui décode.
    let native: AVAudioFile?
    /// Ce que FFmpeg dit du fichier ; `nil` quand c'est macOS qui décode.
    let foreign: (isLossless: Bool, bitDepth: Int, codec: String)?
    private let decoder: OpaquePointer?
    /// Vrai quand macOS n'a pas su se placer dans le fichier (abîmé) : la lecture suivante échoue.
    private var isBroken = false

    /// Lance l'erreur de macOS si personne ne sait lire le fichier.
    public convenience init(forReading url: URL) throws {
        try self.init(forReading: url, tryingMacOS: true)
    }

    /// `tryingMacOS` faux : FFmpeg d'office, pour vérifier son décodage d'un format que ce macOS lit aussi.
    init(forReading url: URL, tryingMacOS: Bool) throws {
        let opened = Result { () throws -> AVAudioFile in
            guard tryingMacOS else { throw CocoaError(.fileReadUnknown) }
            return try AVAudioFile(forReading: url)
        }
        if case .success(let file) = opened, file.length > 0 {
            native = file
            foreign = nil
            decoder = nil
            processingFormat = file.processingFormat
            length = file.length
            return
        }
        guard let decoder = sillon_decoder_open(url.path) else {
            // Ni l'un ni l'autre : on garde ce que macOS en disait (une erreur, ou un fichier vide).
            let file = try opened.get()
            native = file
            foreign = nil
            self.decoder = nil
            processingFormat = file.processingFormat
            length = file.length
            return
        }
        let info = sillon_decoder_info(decoder)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: info.sampleRate, channels: AVAudioChannelCount(info.channels)) else {
            sillon_decoder_close(decoder)
            throw CocoaError(.fileReadCorruptFile)
        }
        native = nil
        self.decoder = decoder
        foreign = (info.isLossless != 0, Int(info.bitDepth), String(cString: info.codec))
        processingFormat = format
        length = info.length
    }

    /// Le nombre de musiques d'un fichier de musiques de jeux (un NSF ou un GBS en contient souvent plusieurs) ;
    /// 0 si ce n'en est pas un. Un fichier nommé « Jeu #03.nsf » joue la troisième.
    public static func gameTrackCount(of url: URL) -> Int {
        Int(sillon_game_track_count(url.path))
    }

    deinit {
        if let decoder { sillon_decoder_close(decoder) }
    }

    /// Un tag lu par FFmpeg (« title », « artist »…), sans tenir compte de la casse : le premier nom trouvé. `nil` pour un fichier de macOS.
    func tag(_ names: String...) -> String? {
        guard let decoder else { return nil }
        for name in names {
            if let text = sillon_decoder_tag(decoder, name) {
                // Les musiques de jeux portent des textes d'avant l'UTF-8 : lus alors en Latin-1.
                let decoded = String(validatingCString: text) ?? String(cString: text, encoding: .isoLatin1) ?? ""
                let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    /// Le prochain échantillon lu.
    public var framePosition: AVAudioFramePosition {
        get { native?.framePosition ?? decoder.map(sillon_decoder_position) ?? 0 }
        set {
            if let native {
                // Sur un fichier abîmé, macOS lève ici une exception au lieu d'une erreur.
                isBroken = sillon_try { native.framePosition = newValue } == 0
            } else if let decoder, newValue != sillon_decoder_position(decoder) {
                _ = sillon_decoder_seek(decoder, newValue)
            }
        }
    }

    /// Lit au plus `frameCount` échantillons dans `buffer` (dont le format est `processingFormat`). À la fin du
    /// fichier, `buffer` reste vide ; macOS lance alors aussi une erreur.
    public func read(into buffer: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws {
        if let native {
            var failure: Error? = isBroken ? CocoaError(.fileReadCorruptFile) : nil
            if failure == nil, sillon_try({ do { try native.read(into: buffer, frameCount: frameCount) } catch { failure = error } }) == 0 {
                failure = CocoaError(.fileReadCorruptFile)
            }
            if let failure { throw failure }
            return
        }
        buffer.frameLength = 0
        guard let decoder, let planes = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        let channels = Int(processingFormat.channelCount)
        let read = planes.withMemoryRebound(to: UnsafeMutablePointer<Float>?.self, capacity: channels) {
            sillon_decoder_read(decoder, $0, Int64(min(frameCount, buffer.frameCapacity)))
        }
        guard read >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        buffer.frameLength = AVAudioFrameCount(read)
    }
}
