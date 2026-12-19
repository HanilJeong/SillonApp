import AppKit
import SwiftUI
import SillonCore

/// Les dernières secondes du spectre, en colonnes de pixels : le plus récent à droite, les graves en bas.
/// Tampon de taille fixe ; il ne grandit jamais. Ce n'est pas un objet observé : la vue le redessine à son rythme.
final class SpectrogramFeed {
    /// Le compteur sort environ 65 colonnes par seconde (3 par paquet de son) : 192 colonnes font environ 3 secondes.
    static let columns = 192
    private static let rows = AudioSpectrum.detailCount
    /// Les paliers de couleur, du fond au plus fort.
    static let steps = 7

    /// L'intensité (0…255) de chaque cellule, colonne après colonne ; `head` est la prochaine colonne à écrire.
    private var cells = [UInt8](repeating: 0, count: columns * rows)
    private var head = 0
    private var lastCount: Int?
    private var palette = [UInt32](repeating: 0, count: 256)
    private var paletteScheme: ColorScheme?

    /// Ajoute les colonnes que le spectre a produites depuis la dernière image. À l'arrêt, rien ne s'ajoute.
    func advance(with spectrum: AudioSpectrum, isPlaying: Bool) {
        defer { lastCount = spectrum.columnCount }
        // À l'ouverture, tout ce que le compteur a gardé : l'image est déjà pleine, même en pause.
        guard isPlaying || lastCount == nil, spectrum.columnCount > lastCount ?? 0 else { return }
        for column in spectrum.columns.suffix(spectrum.columnCount - (lastCount ?? 0)) {
            for row in 0..<Self.rows {
                cells[head * Self.rows + row] = UInt8(min(max(column[row], 0), 1) * 255)
            }
            head = (head + 1) % Self.columns
        }
    }

    /// L'image du moment : des paliers plats, sans dégradé entre les cellules.
    func image(scheme: ColorScheme) -> CGImage? {
        if paletteScheme != scheme { buildPalette(); paletteScheme = scheme }
        var pixels = [UInt32](repeating: 0, count: Self.columns * Self.rows)
        for x in 0..<Self.columns {
            let column = (head + x) % Self.columns
            for row in 0..<Self.rows {
                pixels[(Self.rows - 1 - row) * Self.columns + x] = palette[Int(cells[column * Self.rows + row])]
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: Self.columns, height: Self.rows, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Self.columns * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static var background: NSColor { Theme.isCustom ? Theme.surface : .textBackgroundColor }

    /// Sept paliers : le fond, l'accent du thème à 25, 50, 75 %, l'accent, puis l'accent éclairci pour les crêtes.
    private func buildPalette() {
        var from = (r: CGFloat(0), g: CGFloat(0), b: CGFloat(0)), to = from
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let c = Self.background.usingColorSpace(.sRGB) { from = (c.redComponent, c.greenComponent, c.blueComponent) }
            if let c = Theme.accentNS.usingColorSpace(.sRGB) { to = (c.redComponent, c.greenComponent, c.blueComponent) }
        }
        let mixes: [(towards: Int, amount: CGFloat)] = [(0, 0), (1, 0.25), (1, 0.5), (1, 0.75), (1, 1), (2, 0.4), (2, 0.8)]
        for level in 0..<256 {
            let (target, amount) = mixes[min(level * Self.steps / 256, Self.steps - 1)]
            func channel(_ a: CGFloat, _ b: CGFloat) -> UInt32 {
                let base = target == 0 ? a : b
                return UInt32((target == 2 ? base + (1 - base) * amount : a + (b - a) * amount) * 255)
            }
            palette[level] = 0xFF00_0000 | channel(from.r, to.r) << 16 | channel(from.g, to.g) << 8 | channel(from.b, to.b)
        }
    }
}

/// Le spectrogramme du dépliant de l'égaliseur. Il ne dessine que pendant la lecture : à l'arrêt, l'image reste figée.
struct LiveSpectrogram: View {
    let player: PlayerModel
    @State private var feed = SpectrogramFeed()
    @Environment(\.colorScheme) private var scheme

    /// En dessous, il laisse la place aux infos.
    static let minWidth: CGFloat = 160
    /// La largeur de l'échelle des fréquences, à droite de l'image.
    private static let scaleWidth: CGFloat = 26
    private static let labels: [(text: String, frequency: Double)] = [("50", 50), ("200", 200), ("1 k", 1000), ("5 k", 5000), ("15 k", 15_000)]

    /// La hauteur, de 0 (en haut, 16 kHz) à 1 (en bas, 40 Hz), d'une fréquence sur l'échelle logarithmique.
    private static func position(of frequency: Double) -> CGFloat {
        1 - CGFloat(log(frequency / AudioSpectrum.lowFrequency) / log(AudioSpectrum.highFrequency / AudioSpectrum.lowFrequency))
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= Self.minWidth {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: !player.isPlaying)) { timeline in
                    // L'image doit dépendre de l'heure : sans cela, elle n'est dessinée qu'une fois et ne défile pas.
                    let date = timeline.date
                    let _: Void = feed.advance(with: player.spectrum(), isPlaying: player.isPlaying)
                    Canvas { context, size in
                        _ = date
                        let plot = CGRect(x: 0, y: 0, width: size.width - Self.scaleWidth, height: size.height)
                        if let image = feed.image(scheme: scheme) {
                            context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: plot)
                        }
                        let ink = Color(nsColor: Theme.secondaryText)
                        for crossover in AudioSpectrum.crossovers {
                            let y = (Self.position(of: crossover) * size.height).rounded() + 0.5
                            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) },
                                           with: .color(ink.opacity(0.6)), lineWidth: 1)
                        }
                        for label in Self.labels {
                            let y = min(max(Self.position(of: label.frequency) * size.height, 5), size.height - 5)
                            context.draw(context.resolve(Text(verbatim: label.text).font(.system(size: 8)).foregroundStyle(ink)),
                                         at: CGPoint(x: plot.maxX + 3, y: y), anchor: .leading)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(nsColor: Theme.line), lineWidth: 1))
                .accessibilityHidden(true)
                .help("Spectrogramme : les 3 dernières secondes, les graves en bas (40 Hz à 16 kHz) ; les traits marquent les coupures de l'égaliseur")
            }
        }
    }
}

/// Niveaux et propriétés du son en cours, à côté du spectrogramme.
struct LiveSoundInfo: View {
    let player: PlayerModel
    @State private var meter = OutputLevels()
    @State private var stored: StoredTrack?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TimelineView(.animation(minimumInterval: 0.1, paused: !player.isPlaying)) { timeline in
                let levels = meter.update(player.spectrum(), at: timeline.date, isPlaying: player.isPlaying)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text("Crête \(Self.decibels(levels.peak))")
                        if levels.isClipping {
                            Text("SATURE").font(.caption2.weight(.bold)).foregroundStyle(.red)
                                .help("Le son dépasse le maximum : il est écrêté. Baisser le gain ou l'égaliseur.")
                        }
                    }
                    Text("Moyen \(Self.decibels(levels.average))")
                }
            }
            if let properties = stored?.properties {
                Divider().padding(.vertical, 2)
                Text([properties.format, FileText.bitRate(properties.bitRate), FileText.sampleRate(properties.sampleRate),
                      properties.isLossless && properties.bitDepth > 0 ? String(localized: "\(properties.bitDepth) bits") : nil]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if let stored, stored.bpm != nil || stored.key != nil {
                Text([stored.bpm.map { TrackTable.Coordinator.bpmText($0) + (stored.isBPMDoubtful ? " ?" : "") + " BPM" },
                      stored.key.map { "\($0.camelot) · \($0.classic)" }]
                    .compactMap { $0 }.joined(separator: " · "))
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        // Une largeur qui ne suit pas le format du morceau (« WAV · 1'411 kbps… » ou « MP3 · 320 kbps… ») : sinon les
        // potards de l'égaliseur, à gauche, bougent à chaque changement de morceau. Elle se réduit dans une fenêtre étroite.
        .frame(minWidth: 0, idealWidth: 200, maxWidth: 200, alignment: .leading)
        .task(id: Identity(track: player.current?.id, isAnalyzed: player.waveform != nil)) {
            stored = player.currentStoredTrack()
        }
    }

    private struct Identity: Equatable { var track: UUID?, isAnalyzed: Bool }

    /// « −3,2 dB », ou un tiret quand rien ne joue.
    private static func decibels(_ value: Float?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f dB", value).replacingOccurrences(of: "-", with: "−")
    }
}

/// Les niveaux lissés pour la lecture : la crête retombe doucement, le niveau moyen est adouci.
final class OutputLevels {
    struct Levels {
        var peak: Float?
        var average: Float?
        var isClipping: Bool
    }

    private var peak: Float = 0
    private var average: Float = 0
    private var clippingUntil = Date.distantPast
    private var lastDate: Date?
    private var levels = Levels(peak: nil, average: nil, isClipping: false)

    func update(_ spectrum: AudioSpectrum, at date: Date, isPlaying: Bool) -> Levels {
        guard isPlaying, date != lastDate else { return levels }
        lastDate = date
        peak = max(spectrum.peak, peak * 0.9)
        average += (spectrum.rms - average) * 0.3
        // Saturé pour de bon : le son dépasse le maximum (0 dB) de plus de 0,3 dB sur une voie, et sera écrêté.
        // Un morceau qui touche juste 0 dB (la plupart des masters) ne sature pas.
        if spectrum.overshoot > 1.035 { clippingUntil = date.addingTimeInterval(2) }
        func decibels(_ value: Float) -> Float? { value > 0.00003 ? 20 * log10(value) : nil }
        levels = Levels(peak: decibels(peak), average: decibels(average), isClipping: date < clippingUntil)
        return levels
    }
}
