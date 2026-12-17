import Accelerate

/// FFT réelle d'une trame fenêtrée (Hann) : renvoie les amplitudes des `size / 2` premiers bins.
/// Partagée par la détection du tempo et celle de la tonalité. Un objet par analyse, non partagé entre threads.
final class Spectrum {
    let size: Int
    let bins: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>

    /// `size` doit être une puissance de 2.
    init(size: Int) {
        self.size = size
        bins = size / 2
        log2n = vDSP_Length(size.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = .allocate(capacity: size)
        windowed = .allocate(capacity: size)
        real = .allocate(capacity: size / 2)
        imag = .allocate(capacity: size / 2)
        vDSP_hann_window(window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        window.deallocate()
        windowed.deallocate()
        real.deallocate()
        imag.deallocate()
    }

    /// La plus petite puissance de 2 supérieure ou égale à `value`.
    static func powerOfTwo(atLeast value: Double) -> Int {
        var size = 64
        while Double(size) < value { size *= 2 }
        return size
    }

    /// Amplitudes (divisées par `size`) de la trame qui commence à `frame` ; le bin 0 est à ignorer.
    func magnitudes(of frame: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        vDSP_vmul(frame, 1, window, 1, windowed, 1, vDSP_Length(size))
        var split = DSPSplitComplex(realp: real, imagp: imag)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: bins) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(bins))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
        vDSP_zvabs(&split, 1, out, 1, vDSP_Length(bins))
        var scale = 1 / Float(size)
        vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(bins))
    }
}
