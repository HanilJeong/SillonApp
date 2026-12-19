import SwiftUI
import SillonCore

/// Un morceau dont la fenêtre « Spectrogramme » est ouverte.
struct SpectrogramRequest: Identifiable {
    let id = UUID()
    let file: URL
    let title: String
    let report: QualityReport?
}

extension LibraryModel {
    func showSpectrogram(of row: Int64) {
        guard let stored = try? catalog.tracks(rows: [row])[row] else { return }
        guard let file = url(for: stored.file) else {
            notice = Notice(title: String(localized: "Fichier introuvable"),
                            message: String(localized: "Le fichier de ce morceau n'est pas joignable : son disque est peut-être débranché."))
            return
        }
        spectrogramRequest = SpectrogramRequest(file: file, title: Self.displayName(of: stored.track),
                                                report: try? catalog.qualityReport(row: row))
    }
}

/// La fenêtre « Spectrogramme » : tout le morceau, le temps de gauche à droite et les fréquences de bas en haut.
/// Un fichier sans perte fabriqué depuis un MP3 s'y voit d'un coup d'œil : tout s'arrête net à la même hauteur.
struct SpectrogramSheet: View {
    let request: SpectrogramRequest
    let close: () -> Void
    @State private var picture: (spectrogram: Spectrogram, image: CGImage)?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.title).font(.title3).lineLimit(1)
                    // Coupé au milieu : avec un artiste très long, le titre (à la fin) reste lisible.
                    .truncationMode(.middle)
                if let report = request.report {
                    Text(QualityText.formatLine(report)).foregroundStyle(.secondary)
                }
            }
            Group {
                if let picture {
                    SpectrogramChart(spectrogram: picture.spectrogram, image: picture.image, cutoff: request.report?.cutoff)
                } else if failed {
                    Text("Impossible de lire ce fichier.").foregroundStyle(.secondary)
                } else {
                    ProgressView("Calcul du spectrogramme…")
                }
            }
            .frame(width: 860, height: 440)
            HStack {
                SpectrogramLegend()
                Spacer()
                Button("Fermer", action: close).keyboardShortcut(.defaultAction).prominentButton()
            }
        }
        .padding(20)
        .task {
            let file = request.file
            let made = await Task.detached(priority: .userInitiated) { () -> (Spectrogram, CGImage)? in
                guard let spectrogram = try? Spectrogram(file: file),
                      let image = SpectrogramPalette.image(of: spectrogram) else { return nil }
                return (spectrogram, image)
            }.value
            if let made { picture = made } else { failed = true }
        }
    }
}

/// L'image avec ses repères : les kHz à gauche, le temps en bas, et la coupure trouvée par le contrôle qualité.
private struct SpectrogramChart: View {
    let spectrogram: Spectrogram
    let image: CGImage
    let cutoff: Double?

    private static let axisWidth: CGFloat = 52
    private static let axisHeight: CGFloat = 20

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: Self.axisWidth, y: 0, width: size.width - Self.axisWidth, height: size.height - Self.axisHeight)
            context.draw(Image(decorative: image, scale: 1).interpolation(.medium).resizable(), in: plot)
            let nyquist = spectrogram.sampleRate / 2
            let label = Color.secondary

            // Les fréquences, avec une ligne fine à chaque repère.
            let step: Double = nyquist <= 25_000 ? 2_000 : nyquist <= 50_000 ? 5_000 : 10_000
            for hertz in stride(from: 0, through: nyquist, by: step) {
                let y = plot.maxY - plot.height * hertz / nyquist
                context.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) },
                               with: .color(.white.opacity(0.12)), lineWidth: 0.5)
                context.draw(Text("\(Int(hertz / 1000)) kHz").font(.caption2).foregroundStyle(label),
                             at: CGPoint(x: plot.minX - 6, y: min(max(y, 6), plot.maxY - 6)), anchor: .trailing)
            }

            // Le temps.
            let duration = spectrogram.duration
            let tick = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600].first { duration / $0 <= 10 } ?? 7200
            for seconds in stride(from: 0, through: duration, by: tick) {
                let x = plot.minX + plot.width * seconds / max(duration, 0.001)
                context.draw(Text(Self.time(seconds)).font(.caption2).foregroundStyle(label),
                             at: CGPoint(x: min(max(x, plot.minX + 12), plot.maxX - 12), y: plot.maxY + 4), anchor: .top)
            }

            // La coupure mesurée par le contrôle qualité.
            if let cutoff, cutoff < nyquist {
                let y = plot.maxY - plot.height * cutoff / nyquist
                context.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) },
                               with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                context.draw(Text("Coupure \(QualityText.kHz(cutoff))").font(.caption.weight(.semibold)).foregroundStyle(.white),
                             at: CGPoint(x: plot.maxX - 8, y: y - 3), anchor: .bottomTrailing)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Spectrogramme")
        .accessibilityValue(cutoff.map { "Fréquences coupées au-dessus de \(QualityText.kHz($0))" } ?? "")
    }

    private static func time(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// L'échelle des couleurs, du plus faible au plus fort.
private struct SpectrogramLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("\(Int(Spectrogram.floor)) dB")
            LinearGradient(colors: SpectrogramPalette.stops.map { Color(red: $0.1, green: $0.2, blue: $0.3) },
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: 140, height: 8)
                .clipShape(Capsule())
            Text("0 dB")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// Les couleurs du spectrogramme : noir, bleu nuit, violet, rouge, orange, jaune pâle.
nonisolated enum SpectrogramPalette {
    static let stops: [(Double, Double, Double, Double)] = [
        (0, 0, 0, 0), (0.25, 0.08, 0.02, 0.4), (0.45, 0.55, 0.05, 0.6),
        (0.65, 0.95, 0.15, 0.15), (0.85, 1, 0.7, 0.05), (1, 1, 1, 0.85),
    ]

    private static let table: [(UInt8, UInt8, UInt8)] = (0...255).map { index in
        let level = Double(index) / 255
        let upper = stops.firstIndex { $0.0 >= level } ?? stops.count - 1
        let a = stops[max(upper - 1, 0)], b = stops[upper]
        let t = b.0 > a.0 ? (level - a.0) / (b.0 - a.0) : 0
        func mix(_ x: Double, _ y: Double) -> UInt8 { UInt8(((x + (y - x) * t) * 255).rounded()) }
        return (mix(a.1, b.1), mix(a.2, b.2), mix(a.3, b.3))
    }

    static func image(of spectrogram: Spectrogram) -> CGImage? {
        var pixels = [UInt8](repeating: 255, count: spectrogram.levels.count * 4)
        for (i, level) in spectrogram.levels.enumerated() {
            let color = table[Int(level)]
            pixels[i * 4] = color.0
            pixels[i * 4 + 1] = color.1
            pixels[i * 4 + 2] = color.2
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: spectrogram.columns, height: spectrogram.rows, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: spectrogram.columns * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
