import Accelerate
import AVFoundation

/// Ce que le visualiseur sait du son qui sort à l'instant.
public struct AudioSpectrum: Sendable, Equatable {
    public static let bandCount = 48
    public static let waveformCount = 256
    public static let detailCount = 96
    /// L'étendue des bandes en Hz, et les fréquences où l'égaliseur sépare graves, médiums et aigus.
    public static let lowFrequency = 40.0
    public static let highFrequency = 16_000.0
    public static let crossovers = [Isolator.lowCrossover, Isolator.highCrossover]

    /// Les fréquences de 40 Hz à 16 kHz en `bandCount` bandes (espacées comme l'oreille les entend), de 0 à 1.
    public var bands: [Float]
    /// Le même intervalle en `detailCount` bandes, deux fois plus fines (les graves sont interpolés), de 0 à 1 : pour le spectrogramme.
    public var detail: [Float]
    /// Le signal lui-même (gauche + droite), de -1 à 1.
    public var waveform: [Float]
    /// Le niveau général, de 0 à 1.
    public var level: Float
    /// L'énergie des graves (sous 150 Hz), de 0 à 1 : la grosse caisse.
    public var bass: Float
    /// La crête (valeur absolue la plus haute) et la valeur efficace des derniers échantillons, de 0 à 1 : pour les niveaux en dB.
    public var peak: Float = 0
    public var rms: Float = 0
    /// La plus haute valeur absolue du dernier paquet de son, voie par voie : au-dessus de 1, le son dépasse le maximum.
    public var overshoot: Float = 0
    /// Les dernières colonnes de `detail` (la plus récente en dernier), plusieurs par paquet de son, et combien il en est sorti en tout :
    /// la vue lit celles qu'elle n'a pas encore vues.
    public var columns: [[Float]] = []
    public var columnCount = 0

    public static let silent = AudioSpectrum(bands: Array(repeating: 0, count: bandCount),
                                             detail: Array(repeating: 0, count: detailCount),
                                             waveform: Array(repeating: 0, count: waveformCount), level: 0, bass: 0)
}

/// Mesure le son au passage, pour le visualiseur. `process` est appelé hors du fil principal,
/// `spectrum` se lit depuis n'importe quel fil.
final class AudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = AudioSpectrum.silent
    private let fft = Spectrum(size: 2048)
    /// Les derniers échantillons, pour que chaque colonne du spectrogramme ait sa fenêtre de 2048, qui chevauche la précédente.
    private var history = [Float](repeating: 0, count: 2048)
    private var recent: [[Float]] = []
    private var produced = 0
    private static let columnsPerBuffer = 3
    /// Environ 3 secondes : de quoi remplir le spectrogramme dès qu'on l'ouvre.
    private static let recentCount = 192

    var spectrum: AudioSpectrum {
        lock.withLock { latest }
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
        var mono = [Float](repeating: 0, count: count)
        for channel in 0..<channelCount {
            vDSP_vadd(mono, 1, channels[channel], 1, &mono, 1, vDSP_Length(count))
        }
        var scale = 1 / Float(max(channelCount, 1))
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(count))
        let sampleRate = buffer.format.sampleRate
        var result = Self.spectrum(of: mono, sampleRate: sampleRate, fft: fft)
        for channel in 0..<channelCount {
            var highest: Float = 0
            vDSP_maxmgv(channels[channel], 1, &highest, vDSP_Length(count))
            result.overshoot = max(result.overshoot, highest)
        }
        // Le paquet fait ~46 ms : trois fenêtres qui le recouvrent donnent une colonne tous les ~15 ms. La dernière est `result.detail`.
        let samples = history + mono
        for step in (1..<Self.columnsPerBuffer).reversed() {
            let end = samples.count - step * (count / Self.columnsPerBuffer)
            recent.append(Self.detail(of: samples[(end - fft.size)..<end], sampleRate: sampleRate, fft: fft))
        }
        recent.append(result.detail)
        history = Array(samples.suffix(fft.size))
        produced += Self.columnsPerBuffer
        recent.removeFirst(max(0, recent.count - Self.recentCount))
        result.columns = recent
        result.columnCount = produced
        lock.withLock { latest = result }
    }

    /// Le spectre des derniers échantillons de `samples` (les 2048 derniers au plus).
    static func spectrum(of samples: [Float], sampleRate: Double, fft: Spectrum) -> AudioSpectrum {
        let size = fft.size
        var frame = [Float](repeating: 0, count: size)
        let tail = samples.suffix(size)
        frame.replaceSubrange((size - tail.count)..<size, with: tail)
        var magnitudes = [Float](repeating: 0, count: fft.bins)
        frame.withUnsafeBufferPointer { input in
            magnitudes.withUnsafeMutableBufferPointer { fft.magnitudes(of: input.baseAddress!, into: $0.baseAddress!) }
        }

        let binWidth = sampleRate / Double(size)
        let low = 40.0, high = min(16_000, sampleRate / 2)
        var bands = [Float](repeating: 0, count: AudioSpectrum.bandCount)
        for band in 0..<bands.count {
            let from = low * pow(high / low, Double(band) / Double(bands.count))
            let to = low * pow(high / low, Double(band + 1) / Double(bands.count))
            let first = max(1, Int(from / binWidth)), last = min(fft.bins - 1, max(first, Int(to / binWidth)))
            bands[band] = loudness(magnitudes[first...last].max() ?? 0)
        }
        let detail = detailBands(of: magnitudes, binWidth: binWidth, sampleRate: sampleRate)
        let bassBins = 1...max(1, Int(150 / binWidth))
        let bass = loudness(magnitudes[bassBins].max() ?? 0)

        var rms: Float = 0
        vDSP_rmsqv(frame, 1, &rms, vDSP_Length(size))
        let step = max(1, tail.count / AudioSpectrum.waveformCount)
        let start = size - tail.count
        let waveform = (0..<AudioSpectrum.waveformCount).map { index in
            let position = start + index * step
            return position < size ? min(max(frame[position], -1), 1) : 0
        }
        var peak: Float = 0
        vDSP_maxmgv(frame, 1, &peak, vDSP_Length(size))
        return AudioSpectrum(bands: bands, detail: detail, waveform: waveform, level: min(rms * 2.5, 1), bass: bass, peak: peak, rms: rms)
    }

    /// Une sinusoïde à pleine échelle donne environ -12 dB : l'échelle va de -72 à -12 dB.
    private static func loudness(_ magnitude: Float) -> Float {
        min(max((20 * log10(max(magnitude, 1e-9)) + 72) / 60, 0), 1)
    }

    /// Les bandes fines des 2048 échantillons de `window`.
    static func detail(of window: ArraySlice<Float>, sampleRate: Double, fft: Spectrum) -> [Float] {
        var magnitudes = [Float](repeating: 0, count: fft.bins)
        window.withUnsafeBufferPointer { input in
            magnitudes.withUnsafeMutableBufferPointer { fft.magnitudes(of: input.baseAddress!, into: $0.baseAddress!) }
        }
        return detailBands(of: magnitudes, binWidth: sampleRate / Double(fft.size), sampleRate: sampleRate)
    }

    /// Les bandes fines : là où une bande couvre plusieurs raies de la FFT, la plus forte ; dans les graves, où plusieurs bandes
    /// tiennent dans une raie, une interpolation entre les raies voisines, pour que les rangées du bas restent lisses.
    private static func detailBands(of magnitudes: [Float], binWidth: Double, sampleRate: Double) -> [Float] {
        let low = AudioSpectrum.lowFrequency, high = min(AudioSpectrum.highFrequency, sampleRate / 2)
        let count = AudioSpectrum.detailCount
        return (0..<count).map { band in
            let from = low * pow(high / low, Double(band) / Double(count))
            let to = low * pow(high / low, Double(band + 1) / Double(count))
            let first = max(1, Int(from / binWidth)), last = min(magnitudes.count - 1, max(first, Int(to / binWidth)))
            if last > first { return loudness(magnitudes[first...last].max() ?? 0) }
            let position = (from * to).squareRoot() / binWidth
            let lower = min(max(Int(position), 1), magnitudes.count - 2)
            let fraction = Float(min(max(position - Double(lower), 0), 1))
            return loudness(magnitudes[lower] + (magnitudes[lower + 1] - magnitudes[lower]) * fraction)
        }
    }
}
