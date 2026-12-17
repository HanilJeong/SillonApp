import Foundation
import Testing
@testable import SillonCore

@Suite struct AudioPeakTests {
    @Test func peakAndRMSOfASine() {
        let samples = (0..<2048).map { 0.5 * sin(2 * Float.pi * 440 * Float($0) / 44_100) }
        let result = AudioMeter.spectrum(of: samples, sampleRate: 44_100, fft: Spectrum(size: 2048))
        #expect(abs(result.peak - 0.5) < 0.01)
        #expect(abs(result.rms - Float(0.5 / 2.0.squareRoot())) < 0.01)
    }

    @Test func silenceHasNoPeak() {
        let result = AudioMeter.spectrum(of: [Float](repeating: 0, count: 2048), sampleRate: 44_100, fft: Spectrum(size: 2048))
        #expect(result.peak == 0)
    }

    /// La rangée de `detail` qui contient `frequency`.
    private func row(of frequency: Double) -> Int {
        Int(log(frequency / 40) / log(16_000.0 / 40) * Double(AudioSpectrum.detailCount))
    }

    private func loudestRow(ofSineAt frequency: Float) -> Int {
        let samples = (0..<2048).map { 0.5 * sin(2 * Float.pi * frequency * Float($0) / 44_100) }
        let detail = AudioMeter.spectrum(of: samples, sampleRate: 44_100, fft: Spectrum(size: 2048)).detail
        #expect(detail.count == AudioSpectrum.detailCount)
        return detail.firstIndex(of: detail.max()!)!
    }

    @Test func detailLightsTheRowOfA1kHzSine() {
        #expect(abs(loudestRow(ofSineAt: 1000) - row(of: 1000)) <= 1)
    }

    @Test func detailInterpolatesTheBass() {
        #expect(abs(loudestRow(ofSineAt: 60) - row(of: 60)) <= 2)
    }
}
