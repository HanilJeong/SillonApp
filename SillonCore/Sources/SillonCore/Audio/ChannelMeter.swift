import Accelerate
import AVFoundation

/// Mesure le niveau d'une voie, sur le fil du son ; lu par l'affichage quelques dizaines de fois par seconde.
final class ChannelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0
    private var sumSquares: Float = 0
    private var count = 0
    private var clipped = false

    func process(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        var bufferPeak: Float = 0, squares: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            var channelPeak: Float = 0, channelSquares: Float = 0
            vDSP_maxmgv(channels[channel], 1, &channelPeak, vDSP_Length(frames))
            vDSP_svesq(channels[channel], 1, &channelSquares, vDSP_Length(frames))
            bufferPeak = max(bufferPeak, channelPeak)
            squares += channelSquares
        }
        lock.lock()
        peak = max(peak, bufferPeak)
        sumSquares += squares
        count += frames * Int(buffer.format.channelCount)
        // 0 dBFS : au-delà, le son est écrêté à la sortie.
        if bufferPeak >= 0.999 { clipped = true }
        lock.unlock()
    }

    func read() -> (peak: Float, rms: Float, clipped: Bool) {
        lock.lock()
        defer {
            peak = 0; sumSquares = 0; count = 0; clipped = false
            lock.unlock()
        }
        return (peak, count > 0 ? (sumSquares / Float(count)).squareRoot() : 0, clipped)
    }
}
