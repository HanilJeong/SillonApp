import AVFoundation
import Foundation

/// Analyse le son d'un morceau : forme d'onde sur toute sa durée, tempo et tonalité.
public enum TrackAnalyzer {
    /// Monte quand l'analyse change : les morceaux analysés par une version plus ancienne le seront à nouveau.
    public static let version = 4

    /// La fréquence à laquelle le son est ramené avant l'analyse : assez pour le tempo et la
    /// tonalité (jusqu'à 5,5 kHz), et quatre fois moins de calcul qu'en qualité CD.
    static let sampleRate = 11_025.0
    /// Le tempo et la tonalité sont cherchés sur 6 minutes au plus, prises au milieu du morceau :
    /// un long mix ne remplit pas la mémoire.
    static let analysedDuration = 6 * 60.0
    /// Le nombre de tranches de la forme d'onde, quelle que soit la durée du morceau.
    static let waveformLength = 1_000

    public enum AnalysisError: Error, LocalizedError {
        case unreadable

        public var errorDescription: String? { localized("Ce fichier audio ne se lit pas : il est peut-être endommagé.") }
    }

    public static func analyze(_ file: URL) throws -> TrackAnalysis {
        let decoded = try decode(file)
        let tempo = TempoDetector.analyze(decoded.samples, sampleRate: sampleRate)
        // La grille a été trouvée sur le passage analysé : on la ramène au début du morceau.
        let grid = tempo.map { tempo in
            let beat = 60 / tempo.bpm
            let start = decoded.start + tempo.firstBeat
            let beatsBefore = Int(start / beat)
            return BeatGrid(firstBeat: start - Double(beatsBefore) * beat, downbeat: tempo.downbeat + beatsBefore)
        }
        return TrackAnalysis(waveform: decoded.waveform, bpm: tempo?.bpm,
                             key: KeyDetector.key(of: decoded.samples, sampleRate: sampleRate),
                             quality: decoded.quality, bpmConfidence: tempo?.confidence, grid: grid)
    }

    /// Décode le fichier en mono à `sampleRate`, par morceaux : la forme d'onde est calculée
    /// au fil de la lecture, et seul le passage à analyser est gardé en mémoire. Le contrôle qualité
    /// se fait en même temps, sur le son à sa fréquence d'origine (`nil` pour un format inconnu).
    /// `start` : l'instant du morceau (en secondes) où commencent les échantillons gardés.
    static func decode(_ file: URL) throws -> (waveform: Waveform, samples: [Float], start: Double, quality: QualityReport?) {
        let audio: SoundFile
        do { audio = try SoundFile(forReading: file) } catch { throw AnalysisError.unreadable }
        let input = audio.processingFormat
        var format = try? AudioQuality(audio, file: file)
        if let bitRate = audioBitRate(of: file, seconds: Double(audio.length) / input.sampleRate) {
            format?.bitRate = bitRate
        }
        guard audio.length > 0, input.sampleRate > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output)
        else { throw AnalysisError.unreadable }
        converter.downmix = true
        // La conversion la plus simple suffit à l'analyse, et coûte bien moins cher.
        converter.sampleRateConverterQuality = AVAudioQuality.min.rawValue

        let expected = Int(Double(audio.length) * sampleRate / input.sampleRate)
        let kept = Int(analysedDuration * sampleRate)
        let keptStart = max(0, (expected - kept) / 2)
        var samples: [Float] = []
        samples.reserveCapacity(min(expected, kept))
        var energy = [Double](repeating: 0, count: waveformLength)
        var counts = [Int](repeating: 0, count: waveformLength)
        var position = 0

        let chunk: AVAudioFrameCount = 32_768
        let probe = QualityProbe(format: input, totalFrames: audio.length, chunkFrames: Int(chunk),
                                 checksBitDepth: (format?.isLossless ?? false) && (format?.bitDepth ?? 0) > 16)
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: chunk),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(chunk) * sampleRate / input.sampleRate) + 1024)
        else { throw AnalysisError.unreadable }
        var finished = false
        // Faux tant qu'aucun son n'a été lu.
        var hasRead = false

        while true {
            var readError: Error?
            let status = converter.convert(to: outputBuffer, error: nil) { _, inputStatus in
                if finished {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try audio.read(into: inputBuffer, frameCount: chunk)
                } catch {
                    readError = error
                    // La fin du fichier renvoie aussi une erreur, et la longueur annoncée d'un MP3 est une estimation :
                    // seule une lecture arrêtée plus d'une seconde avant la fin est un défaut.
                    if audio.length - audio.framePosition > Int64(input.sampleRate) { probe.readFailed = true }
                    finished = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                if inputBuffer.frameLength == 0 {
                    finished = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                hasRead = true
                probe.consume(inputBuffer)
                inputStatus.pointee = .haveData
                return inputBuffer
            }
            // Un son de moins d'une seconde est lu en entier puis atteint la fin dans le même tour : ce n'est pas une erreur.
            if status == .error || readError != nil && !hasRead { throw AnalysisError.unreadable }

            let count = Int(outputBuffer.frameLength)
            if count > 0, let channel = outputBuffer.floatChannelData?[0] {
                for index in 0..<count {
                    let sample = channel[index]
                    let bin = min(waveformLength - 1, (position + index) * waveformLength / max(expected, 1))
                    energy[bin] += Double(sample * sample)
                    counts[bin] += 1
                }
                let start = max(keptStart, position), end = min(keptStart + kept, position + count)
                if start < end { samples.append(contentsOf: UnsafeBufferPointer(start: channel + (start - position), count: end - start)) }
                position += count
            }
            if status == .endOfStream || (status == .inputRanDry && finished) || count == 0 && finished { break }
        }
        guard position > 0 else { throw AnalysisError.unreadable }

        // Le niveau d'une tranche est son énergie moyenne (RMS), rapportée à la plus forte du morceau.
        let levels = zip(energy, counts).map { $1 > 0 ? ($0 / Double($1)).squareRoot() : 0 }
        let loudest = levels.max() ?? 0
        let waveform = Waveform(levels: levels.map { loudest > 0 ? UInt8(min(255, ($0 / loudest * 255).rounded())) : 0 })
        let codec = audio.native?.fileFormat.streamDescription.pointee.mFormatID
        let isAAC = codec.map([kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD].contains) ?? false
        // L'Ogg Vorbis se juge comme l'AAC ; AC3 et MP2, comme le MP3.
        let minimumBitRate: Int? = switch codec {
        case kAudioFormatOpus: QualityReport.minimumOpusBitRate
        case AudioQuality.vorbis: QualityReport.minimumAACBitRate
        // Le Musepack, décodé par FFmpeg, se juge aussi comme l'AAC ; le WMA, comme le MP3.
        case nil where audio.foreign?.codec.hasPrefix("mpc") == true: QualityReport.minimumAACBitRate
        default: nil
        }
        let quality = format.map {
            QualityReport(format: $0, isAAC: isAAC, minimumBitRate: minimumBitRate,
                          isSynthesized: audio.foreign?.codec == "gme", channels: Int(input.channelCount),
                          measured: probe.measurements(expectedFrames: audio.length))
        }
        return (waveform, samples, Double(keptStart) / sampleRate, quality)
    }

    /// Le débit du son seul (kbit/s), sans la pochette ni les tags qui gonflent la taille du fichier.
    static func audioBitRate(of file: URL, seconds: Double) -> Int? {
        guard seconds > 0 else { return nil }
        var id: AudioFileID?
        guard AudioFileOpenURL(file as CFURL, .readPermission, 0, &id) == noErr, let id else { return nil }
        defer { AudioFileClose(id) }
        var bytes: UInt64 = 0
        var size = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileGetProperty(id, kAudioFilePropertyAudioDataByteCount, &size, &bytes) == noErr, bytes > 0 else { return nil }
        return Int((Double(bytes) * 8 / seconds / 1000).rounded())
    }
}
