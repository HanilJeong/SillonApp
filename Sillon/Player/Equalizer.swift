import SwiftUI
import SillonCore

/// La course d'un potard d'égaliseur, comme sur une table DJ : à midi rien ne change, tout à gauche la bande est coupée.
enum EQKnob {
    /// À fond à droite.
    static let maxGain: Float = 6
    /// Au bout de la course régulière ; le dernier dixième, à gauche, fond de là jusqu'au silence.
    static let minGain: Float = -26
    private static let fadeEnd: Float = 0.1

    /// Le gain en dB pour une position du potard, de 0 (à gauche) à 1 (à droite). La bande baisse sans marche
    /// jusqu'à la coupure : pas de saut entre « presque coupé » et « coupé ».
    static func gain(at position: Float) -> Float {
        if position <= 0 { return Deck.killGain }
        if position < fadeEnd { return max(minGain + 20 * log10(position / fadeEnd), Deck.killGain) }
        if position < 0.5 { return minGain * (0.5 - position) / (0.5 - fadeEnd) }
        return maxGain * (position - 0.5) / 0.5
    }

    /// Ce qu'on lit sous le potard.
    static func text(at position: Float) -> String {
        let gain = gain(at: position)
        if gain <= Deck.killGain { return String(localized: "Coupé") }
        let rounded = Int(gain.rounded())
        return rounded == 0 ? "0 dB" : String(format: "%+d dB", rounded)
    }
}

/// Le panneau de l'égaliseur, au-dessus du lecteur : le spectre en direct à côté des trois potards.
/// Le spectre est mesuré après l'égaliseur : on y voit une bande baisser quand on tourne son potard.
/// Il reste ouvert pendant qu'on travaille ; son bouton dans la barre du lecteur l'ouvre et le ferme.
struct EqualizerPanel: View {
    @Bindable var player: PlayerModel

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VisualizerView(player: player, style: .spectrum, frameRate: 30)
                .overlay { SpectrumScale(positions: player.eqPositions) }
                .frame(minWidth: 180, maxWidth: 520, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 18) {
                ForEach(EQBand.allCases, id: \.self) { band in
                    Knob(label: band.label, position: $player.eqPositions[band.rawValue])
                }
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 8) {
                Button("Réinitialiser") { player.resetEqualizer() }
                    .disabled(player.isEqualizerFlat)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            LiveSoundInfo(player: player)
            LiveSpectrogram(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack {
                Button {
                    player.isEqualizerShown = false
                } label: {
                    Label("Fermer l'égaliseur", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(height: 120)
        .background(Theme.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Les repères posés sur le spectre du dépliant : les trois bandes de l'égaliseur avec leur réglage, les
/// fréquences sous les barres, le niveau à gauche. La géométrie est celle du dessin des barres (`spectrum`,
/// dans `VisualizerShaders.swift`) : 48 barres de 40 Hz à 16 kHz, le sol à 78 % de la hauteur.
private struct SpectrumScale: View {
    let positions: [Float]

    private static let frequencies: [(text: String, value: Double)] =
        [("50", 50), ("100", 100), ("200", 200), ("500", 500), ("1 k", 1000), ("2 k", 2000), ("5 k", 5000), ("10 kHz", 10_000)]
    private static let narrowFrequencies = frequencies.filter { [50, 200, 1000, 10_000].contains($0.value) }
    /// Une barre pleine vaut 0 dB (une note au maximum), une barre vide −60 dB. Le trait du haut n'a pas de texte :
    /// il tomberait sous le réglage de la bande HI.
    private static let levels: [(text: String, height: CGFloat)] = [("", 1), ("−20 dB", 2.0 / 3), ("−40 dB", 1.0 / 3)]

    var body: some View {
        Canvas { context, size in
            let ink = Color.white
            let gap: CGFloat = size.width > 300 ? 3 : 1
            let slot = (size.width - gap) / CGFloat(AudioSpectrum.bandCount)
            let floorY = size.height * 0.78
            func x(_ frequency: Double) -> CGFloat {
                gap + slot * CGFloat(AudioSpectrum.bandCount) * CGFloat(log(frequency / AudioSpectrum.lowFrequency) / log(AudioSpectrum.highFrequency / AudioSpectrum.lowFrequency))
            }
            func text(_ string: String, opacity: Double = 0.6, bold: Bool = false) -> GraphicsContext.ResolvedText {
                context.resolve(Text(verbatim: string).font(.system(size: 9, weight: bold ? .semibold : .regular)).foregroundStyle(ink.opacity(opacity)))
            }
            for level in Self.levels {
                let y = (floorY - level.height * floorY * 0.95).rounded() + 0.5
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(ink.opacity(0.12)), lineWidth: 1)
                context.draw(text(level.text, opacity: 0.45), at: CGPoint(x: size.width - 4, y: y + 2), anchor: .topTrailing)
            }
            // Les trois bandes : un trait à chaque coupure, le nom et le réglage de la bande au-dessus.
            let edges = [gap] + AudioSpectrum.crossovers.map(x) + [size.width - gap]
            for crossover in edges[1...2] {
                let line = crossover.rounded() + 0.5
                context.stroke(Path { $0.move(to: CGPoint(x: line, y: 0)); $0.addLine(to: CGPoint(x: line, y: floorY)) },
                               with: .color(ink.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            for band in EQBand.allCases where positions.indices.contains(band.rawValue) {
                let middle = (edges[band.rawValue] + edges[band.rawValue + 1]) / 2
                let label = band.label + "  " + EQKnob.text(at: positions[band.rawValue])
                let changed = abs(positions[band.rawValue] - 0.5) > 0.001
                context.draw(text(label, opacity: changed ? 1 : 0.6, bold: true), at: CGPoint(x: middle, y: 4), anchor: .top)
            }
            // Étroit (fenêtre au minimum), une graduation sur deux : sinon « 5 k » et « 10 kHz » se touchent.
            for frequency in size.width < 260 ? Self.narrowFrequencies : Self.frequencies {
                context.draw(text(frequency.text), at: CGPoint(x: x(frequency.value), y: floorY + 5), anchor: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EQBand {
    var label: String {
        switch self {
        case .low: "LOW"
        case .mid: "MID"
        case .high: "HI"
        }
    }
}

/// Un potard rond. On le tourne en glissant vers le haut ou le bas ; un double-clic le remet à midi.
struct Knob: View {
    /// Un potard d'égaliseur (à midi rien ne change, à gauche la bande est coupée), un dosage d'effet (à gauche coupé),
    /// ou un gain de voie (à midi 0 dB, de −12 à +12 dB).
    enum Kind { case equalizer, amount, trim }

    let label: String
    @Binding var position: Float
    var kind: Kind = .equalizer
    /// La position au début du glissement.
    @State private var start: Float?

    private var isKilled: Bool { kind == .equalizer && position <= 0 }

    private var valueText: String {
        switch kind {
        case .equalizer: return EQKnob.text(at: position)
        case .amount: return position <= 0.001 ? String(localized: "Coupé") : "\(Int((position * 100).rounded())) %"
        case .trim:
            let decibels = Int((Knob.trimDecibels(at: position)).rounded())
            return decibels == 0 ? "0 dB" : String(format: "%+d dB", decibels)
        }
    }

    /// Le gain d'un potard de voie : −12 dB tout à gauche, 0 à midi, +12 tout à droite.
    static func trimDecibels(at position: Float) -> Float { (position - 0.5) * 24 }

    /// Les 270° de course d'un potard, de 7 h 30 à 4 h 30.
    private static let sweep = 270.0
    private static let size: CGFloat = 46
    /// Les points à faire glisser pour aller d'un bout à l'autre.
    private static let travel: Float = 180

    var body: some View {
        VStack(spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ZStack {
                Circle()
                    .trim(from: 0, to: Self.sweep / 360)
                    .stroke(.quaternary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(90 + (360 - Self.sweep) / 2))
                Circle()
                    .fill(.background.secondary)
                    .shadow(radius: 1)
                    .padding(6)
                Capsule()
                    .fill(isKilled ? Color.red : Color.primary)
                    .frame(width: 3, height: 12)
                    .offset(y: -Self.size / 2 + 14)
                    .rotationEffect(.degrees(Double(position) * Self.sweep - Self.sweep / 2))
            }
            .frame(width: Self.size, height: Self.size)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let from = start ?? position
                        start = from
                        position = min(max(from - Float(drag.translation.height) / Self.travel, 0), 1)
                    }
                    .onEnded { _ in start = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { position = kind == .amount ? 0 : 0.5 })
            Text(valueText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isKilled ? .red : .secondary)
        }
        .help(kind != .amount ? "Glisser vers le haut ou le bas pour tourner, double-cliquer pour remettre à 0 dB"
                                 : "Glisser vers le haut ou le bas pour doser l'effet, double-cliquer pour le couper")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: position = min(position + 0.05, 1)
            case .decrement: position = max(position - 0.05, 0)
            @unknown default: break
            }
        }
    }
}
