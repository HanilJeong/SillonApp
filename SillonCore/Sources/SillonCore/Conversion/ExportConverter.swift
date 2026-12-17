import AVFoundation
import CLAME
import Foundation

/// Convertit un morceau en MP3 (LAME) ou en AAC (AVFoundation) pour l'export.
/// Le fichier source n'est jamais modifié : tout est écrit dans `destination`.
enum ExportConverter {
    struct ConversionError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Convertit `source` en `format` dans `destination` (dont l'extension doit être celle du format), puis y
    /// recopie les tags de `track` et la pochette `cover` (un JPEG).
    static func convert(source: URL, to destination: URL, format: ExportFormat, track: Track, cover: Data?) async throws {
        try await Task.detached {
            switch format {
            case .original: throw ConversionError(localized("Format d'origine : rien à convertir."))
            case .mp3(let kbps): try encodeMP3(source: source, to: destination, kbps: kbps, variable: false, cover: cover)
            case .aac(let kbps): try encodeAAC(source: source, to: destination, kbps: kbps)
            }
        }.value
        if case .aac = format, let cover { try? await addCover(cover, to: destination) }
        do { try TagWriter.write(track, to: destination) } catch { throw ConversionError(localized("Tags non recopiés dans le fichier converti.")) }
    }

    /// La fréquence et le nombre de canaux du fichier converti : 44,1 ou 48 kHz (la fréquence d'origine si c'est l'une des deux,
    /// sinon 44,1 kHz), mono ou stéréo.
    static func target(for input: AVAudioFormat) -> (rate: Double, channels: AVAudioChannelCount) {
        let rate = input.sampleRate == 48_000 ? 48_000.0 : 44_100.0
        return (rate, min(max(input.channelCount, 1), 2))
    }

    // MARK: MP3

    /// `variable` : débit variable, de qualité `vbrQuality` (0 = V0, la meilleure) ; `kbps` est alors ignoré.
    /// `sampleRate` : 44,1 ou 48 kHz imposés ; `nil` pour la règle de `target(for:)`.
    static func encodeMP3(source: URL, to destination: URL, kbps: Int, variable: Bool, vbrQuality: Int = 0,
                          sampleRate: Double? = nil, cover: Data?) throws {
        let input = try SoundFile(forReading: source)
        var (rate, channels) = target(for: input.processingFormat)
        if let sampleRate { rate = sampleRate }
        guard let lame = lame_init() else { throw ConversionError(localized("LAME n'a pas démarré.")) }
        defer { lame_close(lame) }
        lame_set_in_samplerate(lame, Int32(rate))
        lame_set_out_samplerate(lame, Int32(rate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
        if variable {
            lame_set_VBR(lame, vbr_mtrh)
            lame_set_VBR_q(lame, Int32(vbrQuality))
        } else {
            lame_set_VBR(lame, vbr_off)
            lame_set_brate(lame, Int32(kbps))
        }
        lame_set_quality(lame, 2)
        // Les tags sont écrits ensuite par TagLib ; la pochette est posée en tête du fichier ci-dessous.
        lame_set_write_id3tag_automatic(lame, 0)
        guard lame_init_params(lame) >= 0 else {
            let setting = variable ? "V0" : "\(kbps) kbit/s"
            throw ConversionError(localized("LAME refuse ce réglage (\(setting), \(Int(rate)) Hz)."))
        }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ConversionError(localized("Fichier impossible à créer."))
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        let header = cover.map(id3Header(cover:)) ?? Data()
        try handle.write(contentsOf: header)

        try transcode(input, rate: rate, channels: channels) { buffer in
            let count = Int(buffer.frameLength)
            guard let left = buffer.floatChannelData?[0] else { return }
            let right = channels == 2 ? buffer.floatChannelData![1] : left
            var output = [UInt8](repeating: 0, count: count * 5 / 4 + 7200)
            let written = lame_encode_buffer_ieee_float(lame, left, right, Int32(count), &output, Int32(output.count))
            guard written >= 0 else { throw ConversionError(localized("Erreur d'encodage MP3 (\(Int(written))).")) }
            try handle.write(contentsOf: output[0..<Int(written)])
        }

        var tail = [UInt8](repeating: 0, count: 7200)
        let flushed = lame_encode_flush(lame, &tail, Int32(tail.count))
        guard flushed >= 0 else { throw ConversionError(localized("Erreur d'encodage MP3 (\(Int(flushed))).")) }
        try handle.write(contentsOf: tail[0..<Int(flushed)])

        // LAME a réservé la première trame pour une étiquette « Info » (durée exacte, décalage de l'encodeur) :
        // on la remplit maintenant que tout est écrit.
        var info = [UInt8](repeating: 0, count: 4096)
        let infoSize = lame_get_lametag_frame(lame, &info, info.count)
        if infoSize > 0, infoSize <= info.count {
            try handle.seek(toOffset: UInt64(header.count))
            try handle.write(contentsOf: info[0..<infoSize])
        }
    }

    /// Un tag ID3v2.3 qui ne contient que la pochette ; TagLib y ajoute ensuite les autres infos.
    private static func id3Header(cover: Data) -> Data {
        var body = Data([0x00])                                   // texte en ISO-8859-1
        body.append(contentsOf: Array("image/jpeg".utf8) + [0])   // type MIME
        body.append(0x03)                                         // pochette de face
        body.append(0x00)                                         // pas de description
        body.append(cover)

        func bigEndian(_ value: Int) -> [UInt8] { (0..<4).reversed().map { UInt8((value >> ($0 * 8)) & 0xFF) } }
        func syncSafe(_ value: Int) -> [UInt8] { (0..<4).reversed().map { UInt8((value >> ($0 * 7)) & 0x7F) } }

        var frame = Data("APIC".utf8)
        frame.append(contentsOf: bigEndian(body.count) + [0, 0])
        frame.append(body)
        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [3, 0, 0] + syncSafe(frame.count))
        tag.append(frame)
        return tag
    }

    // MARK: AAC

    static func encodeAAC(source: URL, to destination: URL, kbps: Int, sampleRate: Double? = nil) throws {
        let input = try SoundFile(forReading: source)
        var (rate, channels) = target(for: input.processingFormat)
        if let sampleRate { rate = sampleRate }
        // Le débit demandé est celui d'un fichier stéréo ; un fichier mono en demande moitié moins.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: Int(channels),
            AVEncoderBitRateKey: kbps * 1000 * Int(channels) / 2,
        ]
        // Le fichier est fermé quand `output` disparaît, à la sortie de ce bloc.
        do {
            let output = try AVAudioFile(forWriting: destination, settings: settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            try transcode(input, rate: rate, channels: channels) { try output.write(from: $0) }
        }
    }

    /// Ajoute la pochette à un `.m4a` en recopiant le son tel quel (sans le recompresser).
    private static func addCover(_ cover: Data, to file: URL) async throws {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: AVAssetExportPresetPassthrough) else {
            throw ConversionError(localized("Pochette non ajoutée."))
        }
        let item = AVMutableMetadataItem()
        item.identifier = .iTunesMetadataCoverArt
        item.dataType = kCMMetadataBaseDataType_JPEG as String
        item.value = cover as NSData
        session.metadata = [item]
        let output = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).sillon-tmp.m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        try await session.export(to: output, as: .m4a)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: output)
    }

    // MARK: Décodage

    /// Lit `input`, le met à la fréquence et au nombre de canaux voulus, et passe le son au `sink` par blocs.
    static func transcode(_ input: SoundFile, rate: Double, channels: AVAudioChannelCount,
                                  sink: (AVAudioPCMBuffer) throws -> Void) throws {
        let inFormat = input.processingFormat
        guard input.length > 0,
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat)
        else { throw ConversionError(localized("Fichier source illisible.")) }
        if inFormat.channelCount > channels { converter.downmix = true }

        let chunk: AVAudioFrameCount = 16_384
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat,
                                               frameCapacity: AVAudioFrameCount(Double(chunk) * rate / inFormat.sampleRate) + 1024)
        else { throw ConversionError(localized("Mémoire insuffisante.")) }

        var finished = false
        var readFailed = false
        var total = 0
        while true {
            let status = converter.convert(to: outBuffer, error: nil) { _, inputStatus in
                if finished {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                // La fin du fichier peut aussi lever une erreur (la longueur annoncée d'un MP3 est une estimation).
                let read: Void? = try? input.read(into: inBuffer, frameCount: chunk)
                if read == nil || inBuffer.frameLength == 0 {
                    // Une erreur loin de la fin n'est pas une fin de fichier : disque débranché, fichier abîmé.
                    if read == nil, Double(input.framePosition) < Double(input.length) * 0.9 { readFailed = true }
                    finished = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inBuffer
            }
            if status == .error { throw ConversionError(localized("Le son n'a pas pu être converti.")) }
            let count = Int(outBuffer.frameLength)
            if count > 0 {
                try sink(outBuffer)
                total += count
            }
            if status == .endOfStream || (status == .inputRanDry && finished) || (count == 0 && finished) { break }
        }
        guard total > 0 else { throw ConversionError(localized("Fichier source illisible.")) }
        if readFailed { throw ConversionError(localized("Le fichier source n'a pas pu être lu jusqu'au bout.")) }
    }
}
