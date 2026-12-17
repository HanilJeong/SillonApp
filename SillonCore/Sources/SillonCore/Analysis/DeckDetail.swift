import AVFoundation
import Foundation

/// Ce que le mixeur sait d'un morceau chargé sur une platine, calculé au chargement, sur toute sa durée :
/// une forme d'onde fine (pour la vue zoomée) et les attaques du rythme (pour trouver où tombent les temps).
public struct DeckDetail: Sendable {
    /// Le nombre de valeurs par seconde de morceau.
    public static let frameRate = sampleRate / Double(hop)
    static let sampleRate = 11_025.0
    static let hop = 128

    /// Le niveau crête de chaque trame, de 0 à 1 (1 : la trame la plus forte du morceau).
    public let peaks: [Float]
    /// Le niveau des graves (sous ≈ 150 Hz) de chaque trame, de 0 à 1.
    public let lows: [Float]
    /// La force des attaques du rythme : grosse caisse (comptée double), caisse claire et charleys ressortent en pics.
    /// Les graves seuls se trompaient de temps sur les morceaux à basse à contretemps.
    public let onsets: [Float]

    public var duration: Double { Double(peaks.count) / Self.frameRate }

    /// La valeur de `values` à l'instant `time` (en secondes de morceau), entre deux trames ; 0 hors du morceau.
    static func value(_ values: [Float], at time: Double) -> Float {
        let position = time * frameRate
        let index = Int(position.rounded(.down))
        guard index >= 0, index + 1 < values.count else { return 0 }
        let fraction = Float(position - Double(index))
        return values[index] * (1 - fraction) + values[index + 1] * fraction
    }

    /// Décode `file` en entier et le mesure. Quelques dixièmes de seconde pour un morceau de 6 minutes.
    public static func measure(_ file: URL) throws -> DeckDetail {
        let audio = try SoundFile(forReading: file)
        let input = audio.processingFormat
        guard audio.length > 0, input.sampleRate > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output)
        else { throw TrackAnalyzer.AnalysisError.unreadable }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.min.rawValue

        let chunk: AVAudioFrameCount = 32_768
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: chunk),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(chunk) * sampleRate / input.sampleRate) + 1024)
        else { throw TrackAnalyzer.AnalysisError.unreadable }

        // Trois bandes, par des filtres à deux pôles (Butterworth) : les graves sous 150 Hz (grosse caisse),
        // les médiums jusqu'à 2 kHz (caisse claire, basse), les aigus au-dessus (charleys).
        var lowPass = Filter(.lowPass, 150), aboveLow = Filter(.highPass, 150)
        var midPass = Filter(.lowPass, 2000), highPass = Filter(.highPass, 2000)

        var peaks: [Float] = [], lowEnergy: [Float] = [], midEnergy: [Float] = [], highEnergy: [Float] = []
        let expected = Int(Double(audio.length) * sampleRate / input.sampleRate) / hop + 1
        peaks.reserveCapacity(expected)
        lowEnergy.reserveCapacity(expected)
        midEnergy.reserveCapacity(expected)
        highEnergy.reserveCapacity(expected)
        var framePeak: Float = 0, frameLow: Float = 0, frameMid: Float = 0, frameHigh: Float = 0, inFrame = 0
        var finished = false

        while true {
            let status = converter.convert(to: outputBuffer, error: nil) { _, inputStatus in
                if finished || (try? audio.read(into: inputBuffer, frameCount: chunk)) == nil || inputBuffer.frameLength == 0 {
                    finished = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return inputBuffer
            }
            if status == .error { throw TrackAnalyzer.AnalysisError.unreadable }
            let count = Int(outputBuffer.frameLength)
            if count > 0, let channel = outputBuffer.floatChannelData?[0] {
                for index in 0..<count {
                    let x = channel[index]
                    let low = lowPass.process(x), mid = midPass.process(aboveLow.process(x)), high = highPass.process(x)
                    framePeak = max(framePeak, abs(x))
                    frameLow += low * low
                    frameMid += mid * mid
                    frameHigh += high * high
                    inFrame += 1
                    if inFrame == hop {
                        peaks.append(framePeak)
                        lowEnergy.append((frameLow / Float(hop)).squareRoot())
                        midEnergy.append((frameMid / Float(hop)).squareRoot())
                        highEnergy.append((frameHigh / Float(hop)).squareRoot())
                        framePeak = 0; frameLow = 0; frameMid = 0; frameHigh = 0; inFrame = 0
                    }
                }
            }
            if status == .endOfStream || finished && count == 0 { break }
        }
        guard !peaks.isEmpty else { throw TrackAnalyzer.AnalysisError.unreadable }
        return DeckDetail(rawPeaks: peaks, lowLevels: lowEnergy, midLevels: midEnergy, highLevels: highEnergy)
    }

    /// Un filtre à deux pôles (Butterworth), pour séparer les bandes pendant la mesure.
    private struct Filter {
        enum Kind { case lowPass, highPass }
        private let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
        private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

        init(_ kind: Kind, _ frequency: Double) {
            let w = tan(Double.pi * frequency / DeckDetail.sampleRate)
            let norm = 1 / (1 + 2.0.squareRoot() * w + w * w)
            switch kind {
            case .lowPass: b0 = Float(w * w * norm); b1 = 2 * b0; b2 = b0
            case .highPass: b0 = Float(norm); b1 = -2 * b0; b2 = b0
            }
            a1 = Float(2 * (w * w - 1) * norm)
            a2 = Float((1 - 2.0.squareRoot() * w + w * w) * norm)
        }

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    /// À partir des mesures brutes : niveaux ramenés à 0…1, et attaques de chaque bande (montée du niveau en
    /// échelle log, pesée par le niveau) ajoutées, les graves comptés double.
    init(rawPeaks: [Float], lowLevels: [Float], midLevels: [Float] = [], highLevels: [Float] = []) {
        let loudest = max(rawPeaks.max() ?? 0, 1e-6)
        let lowest = max(lowLevels.max() ?? 0, 1e-6)
        peaks = rawPeaks.map { $0 / loudest }
        lows = lowLevels.map { $0 / lowest }
        var onsets = [Float](repeating: 0, count: lowLevels.count)
        for (levels, weight) in [(lowLevels, Float(2)), (midLevels, 1), (highLevels, 1)] where levels.count == onsets.count {
            let top = max(levels.max() ?? 0, 1e-6)
            for index in 1..<max(levels.count, 1) {
                let rise = log(levels[index] / top + 0.01) - log(levels[index - 1] / top + 0.01)
                onsets[index] += weight * max(0, rise) * (levels[index] / top)
            }
        }
        self.onsets = onsets
    }
}
