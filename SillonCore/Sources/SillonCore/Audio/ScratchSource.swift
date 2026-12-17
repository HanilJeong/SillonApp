import AVFoundation
import os

/// Le son sous la main : lit le morceau décodé autour de la position, à la vitesse (et dans le sens) de la main.
/// La tête de lecture rattrape la main en douceur, comme un disque qu'on pousse : le son monte et descend
/// avec la vitesse, et se tait quand la main s'arrête.
final class ScratchSource: @unchecked Sendable {
    private struct State {
        var active = false
        var channels: [[Float]] = []
        var windowStart: Double = 0
        var fileRate: Double = 44_100
        /// Position de lecture et position de la main, en échantillons du fichier.
        var head: Double = 0
        var target: Double = 0
        var limit: Double = 0
        /// Échantillons du fichier par échantillon de sortie.
        var velocity: Double = 0
        /// Le disque tourne sous la main (échantillons du fichier par échantillon de sortie), ou 0.
        var motor: Double = 0
        var gain: Float = 0
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let outputRate: Double

    init(outputRate: Double) { self.outputRate = outputRate }

    var head: Double { lock.withLock { $0.head } }

    func begin(at frame: Double, fileRate: Double, motor: Double) {
        let ratio = fileRate / outputRate
        lock.withLock { state in
            state = State(active: true, fileRate: fileRate, head: frame, target: frame, limit: .infinity,
                          velocity: motor * ratio, motor: motor * ratio, gain: motor > 0 ? 1 : 0)
        }
    }

    func provide(_ buffer: AVAudioPCMBuffer, startFrame: Double) {
        guard let data = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        let channels = (0..<Int(buffer.format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: count)) }
        lock.withLock { state in
            guard state.active else { return }
            state.channels = channels
            state.windowStart = startFrame
            // Le son arrive, peut-être en plein milieu d'une onde : il monte depuis zéro.
            state.gain = 0
        }
    }

    func move(by frames: Double, limit: Double) {
        lock.withLock { state in
            state.limit = limit
            state.target = min(max(state.target + frames, 0), limit)
        }
    }

    /// Arrête le scratch et rend la position de la tête.
    func end() -> Double {
        lock.withLock { state in
            state.active = false
            state.channels = []
            return state.head
        }
    }

    func render(frames: Int, into buffers: UnsafeMutableAudioBufferListPointer) {
        let rendered: Bool? = lock.withLockIfAvailableUnchecked { state in
            guard state.active else { return false }
            let ratio = state.fileRate / outputRate
            let count = state.channels.first?.count ?? 0
            for frame in 0..<frames {
                state.target = min(state.target + state.motor, state.limit)
                // La tête rattrape la main en ~40 ms, sans à-coups ; ±8 fois la vitesse normale au plus.
                let wanted = min(max((state.target - state.head) / (0.04 * outputRate), -8 * ratio), 8 * ratio)
                state.velocity += (wanted - state.velocity) / (0.006 * outputRate)
                state.head += state.velocity
                // Le volume suit la vitesse : silence quand la main tient le disque immobile.
                let loudness = Float(min(abs(state.velocity) / ratio * 3, 1))
                state.gain += (loudness - state.gain) * 0.004
                let index = state.head - state.windowStart
                for (channelIndex, buffer) in buffers.enumerated() {
                    guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    var sample: Float = 0
                    if count > 1, index >= 0, index < Double(count - 1) {
                        let samples = state.channels[min(channelIndex, state.channels.count - 1)]
                        let i = Int(index), t = Float(index - Double(i))
                        sample = samples[i] + (samples[i + 1] - samples[i]) * t
                    }
                    out[frame] = sample * state.gain
                }
            }
            return true
        }
        if rendered != true {
            for buffer in buffers { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
        }
    }
}
