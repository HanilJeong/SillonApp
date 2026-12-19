import SwiftUI
import SillonCore

/// L'entrée du menu Présentation qui ouvre la fenêtre de l'égaliseur graphique.
struct GraphicEqualizerWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Égaliseur graphique") { openWindow(id: GraphicEqualizerWindow.id) }
    }
}

/// L'égaliseur graphique à dix bandes, dans sa propre fenêtre, comme dans iTunes : marche / arrêt, les
/// préréglages, le pré-ampli et les dix curseurs. Il agit sur le lecteur seulement (pas sur la table de
/// mixage), en plus des trois potards du dépliant.
struct GraphicEqualizerWindow: View {
    static let id = "graphicEqualizer"
    @Bindable var player: PlayerModel
    /// La fenêtre où l'on nomme un préréglage : nouveau, ou renommé.
    @State private var naming: Naming?
    @State private var name = ""
    @State private var replacing: String?
    @State private var deleting: String?

    private enum Naming { case save, rename(String) }

    /// Un préréglage choisi est retenu par son nom, précédé de sa provenance (livré avec Sillon ou enregistré).
    private static let builtInPrefix = "builtIn:", userPrefix = "user:"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Toggle("Activé", isOn: $player.graphicEQ.isOn)
                Spacer()
                presetMenu
            }
            HStack(alignment: .top, spacing: 8) {
                Fader(label: String(localized: "Pré-ampli"), value: preampBinding, range: GraphicEQSettings.preampRange)
                Divider().frame(height: Fader.height + 40)
                ForEach(GraphicEQSettings.frequencies.indices, id: \.self) { index in
                    Fader(label: Self.frequencyText(GraphicEQSettings.frequencies[index]), value: bandBinding(index),
                          range: GraphicEQSettings.gainRange)
                }
            }
            .opacity(player.graphicEQ.isOn ? 1 : 0.55)
            Text(preampNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Nom", text: $name)
            Button("Annuler", role: .cancel) { naming = nil }
            Button("OK") { finishNaming() }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Remplacer le préréglage « \(replacing ?? "") » ?", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })) {
            Button("Annuler", role: .cancel) { replacing = nil }
            Button("Remplacer") { if let replacing { save(as: replacing) } }
        } message: {
            Text("Ses réglages sont remplacés par ceux affichés.")
        }
        .alert("Supprimer le préréglage « \(deleting ?? "") » ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Annuler", role: .cancel) { deleting = nil }
            Button("Supprimer", role: .destructive) { if let deleting { delete(deleting) } }
        }
    }

    // MARK: Curseurs

    private var preampBinding: Binding<Float> {
        Binding(get: { player.graphicEQ.preamp }, set: { value in
            // Toucher un curseur allume l'égaliseur, comme choisir un préréglage : on règle pour entendre.
            var settings = player.graphicEQ
            settings.preamp = value
            settings.isOn = true
            player.graphicEQ = settings
            player.graphicEQPreset = nil
        })
    }

    private func bandBinding(_ index: Int) -> Binding<Float> {
        Binding(get: { player.graphicEQ.gains[index] }, set: { value in
            var settings = player.graphicEQ
            settings.gains[index] = value
            settings.isOn = true
            player.graphicEQ = settings
            player.graphicEQPreset = nil
        })
    }

    private var preampNote: String {
        guard player.graphicEQ.isOn else { return String(localized: "Égaliseur éteint : le son n'est pas modifié.") }
        let applied = player.effectiveGraphicPreamp
        let text = Fader.decibelText(applied)
        return applied < player.graphicEQ.preamp - 0.05
            ? String(localized: "Pré-ampli appliqué : \(text). Il baisse tout seul de la plus forte hausse de la courbe (des bandes voisines poussées ensemble s'additionnent), pour qu'un son fort ne sature jamais.")
            : String(localized: "Pré-ampli appliqué : \(text).")
    }

    static func frequencyText(_ hertz: Double) -> String {
        hertz >= 1000 ? "\(Int(hertz / 1000))k" : "\(Int(hertz))"
    }

    // MARK: Préréglages

    private var presetMenu: some View {
        Menu(currentPresetTitle) {
            ForEach(GraphicEQPreset.builtIn, id: \.name) { preset in
                Button(Self.title(of: preset)) { apply(preset, key: Self.builtInPrefix + preset.name) }
            }
            if !player.graphicEQPresets.presets.isEmpty {
                Divider()
                ForEach(player.graphicEQPresets.presets, id: \.name) { preset in
                    Button(preset.name) { apply(preset, key: Self.userPrefix + preset.name) }
                }
            }
            Divider()
            Button("Enregistrer le préréglage…") {
                name = selectedUserPreset ?? ""
                naming = .save
            }
            if let selected = selectedUserPreset {
                Button("Renommer « \(selected) »…") {
                    name = selected
                    naming = .rename(selected)
                }
                Button("Supprimer « \(selected) »…") { deleting = selected }
            }
            Divider()
            Button("Réinitialiser") { apply(GraphicEQPreset.builtIn[0], key: Self.builtInPrefix + GraphicEQPreset.builtIn[0].name) }
        }
        .fixedSize()
    }

    /// Le préréglage enregistré choisi, s'il n'a pas été retouché depuis.
    private var selectedUserPreset: String? {
        guard let key = player.graphicEQPreset, key.hasPrefix(Self.userPrefix) else { return nil }
        let name = String(key.dropFirst(Self.userPrefix.count))
        return player.graphicEQPresets.contains(name) ? name : nil
    }

    private var currentPresetTitle: String {
        guard let key = player.graphicEQPreset else { return String(localized: "Manuel") }
        if key.hasPrefix(Self.userPrefix) { return selectedUserPreset ?? String(localized: "Manuel") }
        let name = key.dropFirst(Self.builtInPrefix.count)
        return GraphicEQPreset.builtIn.first { $0.name == name }.map(Self.title) ?? String(localized: "Manuel")
    }

    private func apply(_ preset: GraphicEQPreset, key: String) {
        player.graphicEQ = GraphicEQSettings(isOn: true, gains: preset.gains, preamp: preset.preamp)
        player.graphicEQPreset = key
    }

    private var namingTitle: String {
        switch naming {
        case .rename: String(localized: "Renommer le préréglage")
        default: String(localized: "Enregistrer le préréglage")
        }
    }

    private func finishNaming() {
        let chosen = name.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard !chosen.isEmpty else { return NSSound.beep() }
        switch naming {
        case .rename(let old):
            // Un nom déjà pris par un autre préréglage : rien ne change.
            guard player.graphicEQPresets.rename(old, to: chosen) else { return NSSound.beep() }
            player.graphicEQPreset = Self.userPrefix + chosen
        default:
            // Un préréglage du même nom serait écrasé : on demande d'abord.
            if player.graphicEQPresets.contains(chosen), selectedUserPreset != chosen {
                replacing = chosen
            } else {
                save(as: chosen)
            }
        }
    }

    private func save(as name: String) {
        guard player.graphicEQPresets.save(player.graphicEQ, as: name) else { return }
        player.graphicEQPreset = Self.userPrefix + name.trimmingCharacters(in: .whitespacesAndNewlines)
        replacing = nil
    }

    private func delete(_ name: String) {
        player.graphicEQPresets.delete(name)
        if selectedUserPreset == nil { player.graphicEQPreset = nil }
        deleting = nil
    }

    /// Le nom affiché d'un préréglage livré (les noms du moteur sont en français).
    static func title(of preset: GraphicEQPreset) -> String {
        switch preset.name {
        case "À plat": String(localized: "À plat")
        case "Plus de graves": String(localized: "Plus de graves")
        case "Moins de graves": String(localized: "Moins de graves")
        case "Plus d'aigus": String(localized: "Plus d'aigus")
        case "Moins d'aigus": String(localized: "Moins d'aigus")
        case "Dance": String(localized: "Dance")
        case "Électronique": String(localized: "Électronique")
        case "Hip-hop": String(localized: "Hip-hop")
        case "Rock": String(localized: "Rock")
        case "Jazz": String(localized: "Jazz")
        case "Classique": String(localized: "Classique")
        case "Voix": String(localized: "Voix")
        case "Petits haut-parleurs": String(localized: "Petits haut-parleurs")
        case "Écoute tardive": String(localized: "Écoute tardive")
        default: preset.name
        }
    }
}

/// Un curseur vertical, dessiné comme les potards du dépliant : on le fait glisser vers le haut ou le bas,
/// un double-clic le remet à 0 dB. Les valeurs vont par demi-dB.
private struct Fader: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    /// La valeur au début du glissement.
    @State private var start: Float?
    /// Cliqué ou atteint par Tab : les flèches haut et bas le règlent.
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 150
    private static let thumbHeight: CGFloat = 10

    static func decibelText(_ value: Float) -> String {
        let rounded = (value * 2).rounded() / 2
        if rounded == 0 { return "0 dB" }
        return rounded == rounded.rounded() ? String(format: "%+.0f dB", rounded) : String(format: "%+.1f dB", rounded)
    }

    /// La hauteur (depuis le bas) d'une valeur.
    private func y(_ value: Float) -> CGFloat {
        CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound)) * (Self.height - Self.thumbHeight) + Self.thumbHeight / 2
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(Self.decibelText(value))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: 4)
                // Le zéro, et la part du curseur au-dessus ou au-dessous.
                Rectangle()
                    .fill(.secondary)
                    .frame(width: 14, height: 1)
                    .offset(y: -y(0))
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 4, height: abs(y(value) - y(0)))
                    .offset(y: -min(y(value), y(0)))
                RoundedRectangle(cornerRadius: 3)
                    .fill(.background.secondary)
                    .shadow(radius: 1)
                    .overlay { if isFocused { RoundedRectangle(cornerRadius: 3).stroke(Theme.accent, lineWidth: 1.5) } }
                    .frame(width: 22, height: Self.thumbHeight)
                    .offset(y: -y(value) + Self.thumbHeight / 2)
            }
            .frame(width: 30, height: Self.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isFocused = true
                        let from = start ?? value
                        start = from
                        let span = range.upperBound - range.lowerBound
                        let moved = from - Float(drag.translation.height / (Self.height - Self.thumbHeight)) * span
                        value = (min(max(moved, range.lowerBound), range.upperBound) * 2).rounded() / 2
                    }
                    .onEnded { _ in start = nil }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onKeyPress(.upArrow) { value = min(value + 0.5, range.upperBound); return .handled }
            .onKeyPress(.downArrow) { value = max(value - 0.5, range.lowerBound); return .handled }
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .frame(minWidth: 36)
        .help("Glisser vers le haut ou le bas (ou cliquer puis flèches), double-cliquer pour remettre à 0 dB")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Self.decibelText(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.5, range.upperBound)
            case .decrement: value = max(value - 0.5, range.lowerBound)
            @unknown default: break
            }
        }
    }
}
