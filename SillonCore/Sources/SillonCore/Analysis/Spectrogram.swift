import AVFoundation
import Accelerate

/// Le spectrogramme d'un fichier, pour juger soi-même de sa qualité : le temps de gauche à droite,
/// les fréquences de 0 à la moitié de la fréquence d'échantillonnage de bas en haut, et la force du son en couleur.
/// Un MP3 déguisé en fichier sans perte s'y voit : tout s'arrête net à 16 ou 19 kHz.
public struct Spectrogram: Sendable {
    /// Le niveau le plus faible représenté : en dessous, c'est le noir.
    public static let floor: Float = -120
    static let fftSize = 4096

    public let columns: Int
    public let rows: Int
    public let sampleRate: Double
    public let duration: TimeInterval
    /// Le niveau de chaque case, de 0 (`floor` dB ou moins) à 255 (0 dB, le maximum d'un fichier),
    /// ligne par ligne comme une image : la première ligne est la fréquence la plus haute.
    public let levels: [UInt8]

    /// Décode tout le fichier, sans tout garder en mémoire : un mix d'une heure passe aussi.
    public init(file: URL, columns: Int = 1024, rows: Int = 512) throws {
        let audio: SoundFile
        do { audio = try SoundFile(forReading: file) } catch { throw TrackAnalyzer.AnalysisError.unreadable }
        let format = audio.processingFormat
        let size = Self.fftSize
        let total = Int(audio.length)
        guard total > 0, format.sampleRate > 0, columns > 0, rows > 0 else { throw TrackAnalyzer.AnalysisError.unreadable }
        let bins = size / 2
        let rows = min(rows, bins)
        // Les fréquences couvertes par chaque ligne, de 0 jusqu'en haut du spectre.
        let rowBins = (0..<rows).map { ($0 * bins / rows)..<(($0 + 1) * bins / rows) }
        // Un passage tous les `hop` échantillons, sans chevauchement sauf pour les fichiers trop courts.
        let hop = max(1, min(size, (total - size) / columns))
        let passes = max(1, (total - size) / hop + 1)

        let spectrum = Spectrum(size: size)
        var power = [Double](repeating: 0, count: columns * rows)
        var counts = [Int](repeating: 0, count: columns)
        var magnitudes = [Float](repeating: 0, count: size / 2)
        // Le son en mono qui attend d'être analysé ; `start` est le début du prochain passage.
        var pending: [Float] = []
        var start = 0
        var pass = 0

        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw TrackAnalyzer.AnalysisError.unreadable }
        let channels = Int(format.channelCount)
        var gain = 1 / Float(channels)
        while audio.framePosition < audio.length {
            do { try audio.read(into: buffer, frameCount: chunk) } catch { break }
            let count = Int(buffer.frameLength)
            guard count > 0, let data = buffer.floatChannelData else { break }
            let offset = pending.count
            pending.append(contentsOf: repeatElement(0, count: count))
            pending.withUnsafeMutableBufferPointer { mono in
                for channel in 0..<channels {
                    vDSP_vsma(data[channel], 1, &gain, mono.baseAddress! + offset, 1, mono.baseAddress! + offset, 1, vDSP_Length(count))
                }
            }
            while start + size <= pending.count {
                let column = min(pass * columns / passes, columns - 1)
                pending.withUnsafeBufferPointer { spectrum.magnitudes(of: $0.baseAddress! + start, into: &magnitudes) }
                // Le plus fort de chaque ligne : une note pure garde tout son niveau.
                for row in 0..<rows {
                    var peak: Float = 0
                    for bin in rowBins[row] { peak = max(peak, magnitudes[bin]) }
                    power[column * rows + row] += Double(peak * peak)
                }
                counts[column] += 1
                pass += 1
                start += hop
            }
            pending.removeFirst(start)
            start = 0
        }

        // Une sinusoïde au maximum donne une amplitude de 0,5 (FFT de vDSP, fenêtre de Hann) : c'est le 0 dB.
        let reference = 0.25
        var levels = [UInt8](repeating: 0, count: columns * rows)
        for column in 0..<columns where counts[column] > 0 {
            for row in 0..<rows {
                let mean = power[column * rows + row] / Double(counts[column])
                let decibels = Float(10 * log10(mean / reference + 1e-30))
                let level = min(max((decibels - Self.floor) / -Self.floor, 0), 1)
                // Un fichier en virgule flottante peut porter des valeurs impossibles (NaN) : elles valent le silence.
                levels[(rows - 1 - row) * columns + column] = level.isFinite ? UInt8((level * 255).rounded()) : 0
            }
        }
        self.columns = columns
        self.rows = rows
        sampleRate = format.sampleRate
        duration = Double(total) / format.sampleRate
        self.levels = levels
    }

    /// Le niveau moyen (0 à 1) des fréquences entre `low` et `high` Hz, sur tout le morceau.
    func meanLevel(from low: Double, to high: Double) -> Float {
        let nyquist = sampleRate / 2
        let top = rows - 1 - min(rows - 1, Int(high / nyquist * Double(rows)))
        let bottom = rows - 1 - min(rows - 1, Int(low / nyquist * Double(rows)))
        guard top <= bottom else { return 0 }
        var sum = 0
        for row in top...bottom { for column in 0..<columns { sum += Int(levels[row * columns + column]) } }
        return Float(sum) / Float((bottom - top + 1) * columns * 255)
    }
}
