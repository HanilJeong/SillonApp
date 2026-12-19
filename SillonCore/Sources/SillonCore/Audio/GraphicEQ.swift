import Foundation

/// L'égaliseur graphique du lecteur, à dix bandes, comme celui d'iTunes : ses réglages et ses calculs.
/// Le son passe par un `AVAudioUnitEQ` de la platine du lecteur (voir `Deck.setGraphicEQ`).
public struct GraphicEQSettings: Codable, Equatable, Sendable {
    /// Le centre de chaque bande, en Hz : une par octave.
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000]
    /// La largeur de chaque bande, en octaves : chacune rejoint ses voisines sans trou.
    public static let bandwidth = 1.0
    public static let gainRange: ClosedRange<Float> = -12...12
    /// Le pré-ampli ne fait que baisser : sans limiteur dans la chaîne, monter le son ferait saturer un morceau déjà fort.
    public static let preampRange: ClosedRange<Float> = -12...0

    public var isOn: Bool
    /// Le gain de chaque bande, en dB.
    public var gains: [Float]
    /// Le pré-ampli choisi, en dB ; celui qui s'applique baisse en plus de la plus forte hausse (`effectivePreamp`).
    public var preamp: Float

    public init(isOn: Bool = true, gains: [Float] = Array(repeating: 0, count: GraphicEQSettings.frequencies.count), preamp: Float = 0) {
        self.isOn = isOn
        self.gains = (0..<Self.frequencies.count).map { min(max(gains.indices.contains($0) ? gains[$0] : 0, Self.gainRange.lowerBound), Self.gainRange.upperBound) }
        self.preamp = min(max(preamp, Self.preampRange.lowerBound), Self.preampRange.upperBound)
    }

    /// Des réglages relus (ceux gardés d'un lancement à l'autre) sont ramenés dans les bornes, avec dix bandes.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isOn: try container.decode(Bool.self, forKey: .isOn), gains: try container.decode([Float].self, forKey: .gains),
                  preamp: try container.decode(Float.self, forKey: .preamp))
    }

    /// Toutes les bandes et le pré-ampli à zéro : l'égaliseur ne change rien, il est contourné.
    public var isFlat: Bool { gains.allSatisfy { $0 == 0 } && preamp == 0 }

    /// Le pré-ampli qui s'applique : celui choisi, baissé de la plus forte hausse de la courbe (`headroom`),
    /// pour qu'un son au maximum ne sature jamais.
    public func effectivePreamp(sampleRate: Double) -> Float {
        preamp - Self.headroom(for: gains, sampleRate: sampleRate)
    }

    /// Ce que le moteur applique : le gain de chaque bande puis le pré-ampli, en dB. `nil` : rien, l'égaliseur
    /// est contourné (éteint, ou à plat).
    public func applied(sampleRate: Double) -> [Float]? {
        guard isOn, !isFlat else { return nil }
        return gains + [effectivePreamp(sampleRate: sampleRate)]
    }

    /// La marge prise en plus de la plus forte hausse calculée : le départ d'une note dépasse un instant
    /// son niveau établi, et la courbe réelle de macOS peut s'écarter un peu du calcul.
    static let safetyMargin: Float = 0.5

    /// De combien baisser le son (dB, 0 ou plus) pour qu'aucune fréquence ne ressorte plus forte qu'elle n'est
    /// entrée. Ce n'est pas la plus forte bande : deux bandes voisines montées s'additionnent entre elles.
    public static func headroom(for gains: [Float], sampleRate: Double) -> Float {
        guard gains.contains(where: { $0 > 0 }) else { return 0 }
        let top = min(20_000, sampleRate * 0.45)
        // Une fréquence tous les 1/48 d'octave, plus le centre de chaque bande.
        var probes = frequencies.filter { $0 < top }
        var frequency = 20.0
        while frequency < top {
            probes.append(frequency)
            frequency *= pow(2, 1.0 / 48)
        }
        let highest = probes.map { response(at: $0, gains: gains, sampleRate: sampleRate) }.max() ?? 0
        return max(Float(highest), 0) + safetyMargin
    }

    /// Le gain de la courbe à `frequency` (dB) : la somme des filtres « en cloche » de chaque bande, calculés
    /// comme le fait macOS (formules de R. Bristow-Johnson, largeur en octaves).
    static func response(at frequency: Double, gains: [Float], sampleRate: Double) -> Double {
        var total = 0.0
        for (index, gain) in gains.enumerated() where gain != 0 && frequencies.indices.contains(index) {
            let centre = frequencies[index]
            guard centre < sampleRate / 2 else { continue }
            let a = pow(10, Double(gain) / 40)
            let w0 = 2 * Double.pi * centre / sampleRate
            let alpha = sin(w0) * sinh(log(2) / 2 * bandwidth * w0 / sin(w0))
            let b0 = 1 + alpha * a, b1 = -2 * cos(w0), b2 = 1 - alpha * a
            let a0 = 1 + alpha / a, a1 = -2 * cos(w0), a2 = 1 - alpha / a
            let w = 2 * Double.pi * frequency / sampleRate
            func magnitude(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
                let re = c0 + c1 * cos(w) + c2 * cos(2 * w), im = -(c1 * sin(w) + c2 * sin(2 * w))
                return (re * re + im * im).squareRoot()
            }
            total += 20 * log10(magnitude(b0, b1, b2) / magnitude(a0, a1, a2))
        }
        return total
    }
}

/// Un préréglage de l'égaliseur graphique : ceux livrés avec Sillon, et ceux qu'on enregistre.
public struct GraphicEQPreset: Codable, Equatable, Sendable {
    public var name: String
    public var gains: [Float]
    public var preamp: Float

    public init(name: String, gains: [Float], preamp: Float = 0) {
        self.name = name
        self.gains = gains
        self.preamp = preamp
    }

    /// Les préréglages livrés, dans l'esprit de ceux d'iTunes. Les noms sont traduits par l'app.
    public static let builtIn: [GraphicEQPreset] = [
        GraphicEQPreset(name: "À plat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        GraphicEQPreset(name: "Plus de graves", gains: [5, 4.5, 4, 2.5, 1, 0, 0, 0, 0, 0]),
        GraphicEQPreset(name: "Moins de graves", gains: [-5, -4.5, -4, -2.5, -1, 0, 0, 0, 0, 0]),
        GraphicEQPreset(name: "Plus d'aigus", gains: [0, 0, 0, 0, 0, 0, 1, 2.5, 4, 5]),
        GraphicEQPreset(name: "Moins d'aigus", gains: [0, 0, 0, 0, 0, 0, -1, -2.5, -4, -5]),
        GraphicEQPreset(name: "Dance", gains: [4, 6, 4.5, 0, 1.5, 3, 4.5, 4, 3.5, 0]),
        GraphicEQPreset(name: "Électronique", gains: [4, 3.5, 1, 0, -2, 2, 1, 1, 4, 5]),
        GraphicEQPreset(name: "Hip-hop", gains: [5, 4, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]),
        GraphicEQPreset(name: "Rock", gains: [5, 4, 3, 1.5, -0.5, -1, 0.5, 2.5, 3.5, 4.5]),
        GraphicEQPreset(name: "Jazz", gains: [4, 3, 1.5, 2, -1.5, -1.5, 0, 1.5, 3, 3.5]),
        GraphicEQPreset(name: "Classique", gains: [4.5, 4, 3, 2.5, -1.5, -1.5, 0, 2, 3, 4]),
        GraphicEQPreset(name: "Voix", gains: [-1.5, -3, -3, 1.5, 3.5, 3.5, 3, 1.5, 0, -1.5]),
        GraphicEQPreset(name: "Petits haut-parleurs", gains: [5.5, 4, 3.5, 2.5, 1, -1, -2.5, -3.5, -4, -4.5]),
        GraphicEQPreset(name: "Écoute tardive", gains: [4.5, 3.5, 2, 0, 0, 0, 0, 0, 1.5, 2.5]),
    ]
}

/// Les préréglages enregistrés par le propriétaire : des noms uniques, qu'on renomme ou supprime.
public struct GraphicEQUserPresets: Codable, Equatable, Sendable {
    public private(set) var presets: [GraphicEQPreset] = []

    public init(presets: [GraphicEQPreset] = []) {
        self.presets = presets
    }

    /// Un nom tel qu'il sera gardé : sans espaces autour ; `nil` s'il est vide.
    private static func cleaned(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Enregistre `settings` sous `name`. Un préréglage du même nom est remplacé (on l'a choisi en connaissance
    /// de cause : l'app demande avant). Faux si le nom est vide.
    @discardableResult
    public mutating func save(_ settings: GraphicEQSettings, as name: String) -> Bool {
        guard let name = Self.cleaned(name) else { return false }
        let preset = GraphicEQPreset(name: name, gains: settings.gains, preamp: settings.preamp)
        if let index = presets.firstIndex(where: { $0.name == name }) { presets[index] = preset } else { presets.append(preset) }
        return true
    }

    public func contains(_ name: String) -> Bool {
        Self.cleaned(name).map { name in presets.contains { $0.name == name } } ?? false
    }

    /// Renomme un préréglage. Faux (rien ne change) si le nouveau nom est vide ou déjà pris par un autre.
    @discardableResult
    public mutating func rename(_ name: String, to newName: String) -> Bool {
        guard let newName = Self.cleaned(newName), let index = presets.firstIndex(where: { $0.name == name }) else { return false }
        if newName == name { return true }
        guard !presets.contains(where: { $0.name == newName }) else { return false }
        presets[index].name = newName
        return true
    }

    public mutating func delete(_ name: String) {
        presets.removeAll { $0.name == name }
    }
}
