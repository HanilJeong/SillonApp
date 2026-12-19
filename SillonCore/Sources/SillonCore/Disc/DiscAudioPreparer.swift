import AVFoundation
import Foundation

/// Le son d'un CD audio : de l'audio flottant 32 bits à du PCM 16 bits entrelacé, stéréo, 44,1 kHz,
/// livré par secteurs de 2 352 octets.
///
/// Octets : chaque échantillon est un entier 16 bits signé en petit-boutiste (little-endian), voie gauche puis
/// voie droite, comme sur un CD (Red Book) et dans un fichier WAV. Pas de bruit de dithering : Sillon n'en a pas,
/// l'arrondi est simple, avec écrêtage.
public enum DiscAudioPreparer {
    /// Un morceau préparé : un fichier WAV (PCM 16 bits, 44,1 kHz, stéréo) dont la taille est un multiple de secteur.
    public struct PreparedTrack: Sendable {
        public var source: DiscSource
        public var file: URL
        /// Le nombre exact de secteurs, silence de remplissage compris.
        public var sectors: Int
    }

    /// Le disque préparé.
    public struct PreparedDisc: Sendable {
        public var tracks: [PreparedTrack]
        /// Ceux que personne n'a su décoder : signalés, pas gravés.
        public var failures: [(source: DiscSource, reason: String)]
        public var gapSeconds: Int

        public var totalSectors: Int { DiscPlan.audioSectors(of: tracks.map(\.sectors), gapSeconds: gapSeconds) }
    }

    /// Un échantillon flottant en entier 16 bits : arrondi, écrêté à ±1 (sans dépassement, sans tour de roue).
    static func int16(from value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        let scaled = (value * 32768).rounded()
        return Int16(max(-32768, min(32767, scaled)))
    }

    /// Les octets d'un bloc audio : voies entrelacées, petit-boutiste. Une seule voie est dupliquée en stéréo.
    static func interleavedBytes(from buffer: AVAudioPCMBuffer) -> [UInt8] {
        let count = Int(buffer.frameLength)
        guard count > 0, let channels = buffer.floatChannelData else { return [] }
        let left = channels[0]
        let right = buffer.format.channelCount >= 2 ? channels[1] : channels[0]
        var bytes = [UInt8](repeating: 0, count: count * DiscMath.bytesPerFrame)
        for frame in 0..<count {
            let l = UInt16(bitPattern: int16(from: left[frame])), r = UInt16(bitPattern: int16(from: right[frame]))
            bytes[frame * 4] = UInt8(l & 0xFF)
            bytes[frame * 4 + 1] = UInt8(l >> 8)
            bytes[frame * 4 + 2] = UInt8(r & 0xFF)
            bytes[frame * 4 + 3] = UInt8(r >> 8)
        }
        return bytes
    }

    /// L'en-tête d'un fichier WAV PCM 16 bits stéréo 44,1 kHz pour `dataBytes` octets de son.
    static func wavHeader(dataBytes: Int) -> [UInt8] {
        func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
        func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
        var header = Array("RIFF".utf8) + le32(36 + dataBytes) + Array("WAVE".utf8)
        header += Array("fmt ".utf8) + le32(16) + le16(1) + le16(2) + le32(44_100) + le32(44_100 * 4) + le16(4) + le16(16)
        header += Array("data".utf8) + le32(dataBytes)
        return header
    }

    static let wavHeaderSize = 44

    /// Écrit `source` dans `destination` : un WAV de secteurs entiers, le dernier complété de silence.
    /// Renvoie le nombre de secteurs. L'annulation de la tâche interrompt l'écriture.
    static func write(_ source: URL, to destination: URL) throws -> Int {
        let input = try SoundFile(forReading: source)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ExportConverter.ConversionError(localized("Fichier impossible à créer."))
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(wavHeader(dataBytes: 0)))

        var written = 0
        try ExportConverter.transcode(input, rate: DiscMath.sampleRate, channels: 2) { buffer in
            try Task.checkCancellation()
            let bytes = interleavedBytes(from: buffer)
            try handle.write(contentsOf: Data(bytes))
            written += bytes.count
        }
        // Le dernier secteur est complété de silence.
        let remainder = written % DiscMath.audioSectorBytes
        if remainder != 0 {
            let padding = DiscMath.audioSectorBytes - remainder
            try handle.write(contentsOf: Data(count: padding))
            written += padding
        }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(wavHeader(dataBytes: written)))
        return written / DiscMath.audioSectorBytes
    }

    /// Prépare les morceaux gravables de `plan` dans `workspace`. Un morceau qui ne se décode pas est noté dans
    /// `failures` ; les autres suivent. Les fichiers sources ne sont jamais modifiés.
    /// `progress` : le nombre de morceaux faits, sur le total.
    public static func prepare(plan: DiscPlan, in workspace: DiscWorkspace,
                               progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> PreparedDisc {
        let items = plan.burnable.filter(\.fits)
        guard !items.isEmpty else { throw DiscError.noTrack }
        var tracks: [PreparedTrack] = []
        var failures: [(source: DiscSource, reason: String)] = []
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            guard let url = item.source.url else { continue }
            let destination = workspace.folder.appending(path: String(format: "piste-%02d.wav", index + 1))
            do {
                let sectors = try write(url, to: destination)
                tracks.append(PreparedTrack(source: item.source, file: destination, sectors: sectors))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try? FileManager.default.removeItem(at: destination)
                failures.append((item.source, error.localizedDescription))
            }
            progress(index + 1, items.count)
        }
        guard !tracks.isEmpty else { throw DiscError.noTrack }
        return PreparedDisc(tracks: tracks, failures: failures, gapSeconds: plan.gapSeconds)
    }
}

extension DiscAudioPreparer.PreparedDisc {
    /// Vrai quand le disque préparé tient dans `capacity` secteurs (la durée exacte n'est connue qu'ici).
    public func fits(capacity: Int) -> Bool { totalSectors <= capacity }
}
