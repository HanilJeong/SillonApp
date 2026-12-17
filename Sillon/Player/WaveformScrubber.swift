import SwiftUI
import SillonCore

/// La forme d'onde du morceau en cours, en barres : la partie déjà jouée en couleur.
/// Un clic ou un glisser déplace la lecture.
struct WaveformScrubber: View {
    let waveform: Waveform
    /// La position, de 0 (début) à 1 (fin).
    let progress: Double
    /// Appelé avec la position choisie (de 0 à 1), puis une dernière fois quand on lâche.
    let onSeek: (_ fraction: Double, _ isDone: Bool) -> Void

    var body: some View {
        Canvas { context, size in
            let step = Theme.waveformBarWidth + Theme.waveformBarSpacing
            let count = max(1, Int(size.width / step))
            let bars = Self.bars(waveform.levels, count: count)
            let played = Int(progress * Double(count))
            for (index, level) in bars.enumerated() {
                // Une barre garde toujours un peu de hauteur : le silence reste visible.
                let height = max(2, size.height * level)
                let bar = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                 width: Theme.waveformBarWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: Theme.waveformBarWidth / 2),
                             with: .color(index < played ? Theme.waveformPlayed : Theme.waveformRemaining))
            }
        }
        .frame(height: Theme.waveformHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { onSeek(fraction(of: $0.location.x), false) }
                .onEnded { onSeek(fraction(of: $0.location.x), true) }
        )
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(progress * 100)) %")
    }

    @State private var width: CGFloat = 1

    private func fraction(of x: CGFloat) -> Double {
        min(max(Double(x / max(width, 1)), 0), 1)
    }

    /// Ramène les niveaux à `count` barres (la plus forte de chaque groupe), de 0 à 1.
    static func bars(_ levels: [UInt8], count: Int) -> [CGFloat] {
        guard !levels.isEmpty else { return [] }
        return (0..<count).map { bar in
            let start = bar * levels.count / count
            let end = max(start + 1, (bar + 1) * levels.count / count)
            return CGFloat(levels[start..<min(end, levels.count)].max() ?? 0) / 255
        }
    }
}
