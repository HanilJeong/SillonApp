import Foundation
import simd

/// Les visuels proposés, tous créés pour Sillon et dessinés à partir du son qui sort.
enum VisualizerStyle: String, CaseIterable, Identifiable {
    case tunnel, whirlpool, kaleidoscope, aurora, nebula, plasma
    /// Le spectre en barres de l'égaliseur : il n'est pas proposé parmi les visuels.
    case spectrum

    /// Les visuels proposés dans les menus.
    static let allCases: [VisualizerStyle] = [.tunnel, .whirlpool, .kaleidoscope, .aurora, .nebula, .plasma]

    var id: String { rawValue }

    var name: String {
        switch self {
        case .tunnel: String(localized: "Tunnel")
        case .whirlpool: String(localized: "Tourbillon")
        case .kaleidoscope: String(localized: "Kaléidoscope")
        case .aurora: String(localized: "Aurore")
        case .nebula: String(localized: "Nébuleuse")
        case .plasma: String(localized: "Plasma")
        case .spectrum: String(localized: "Spectre")
        }
    }

    /// Le style suivant (ou précédent), pour passer de l'un à l'autre avec les flèches.
    func next(_ step: Int) -> VisualizerStyle {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + step + all.count) % all.count]
    }

    /// Les règles d'un visuel à rétroaction, recalculées à chaque image d'après le son ; `nil` pour le plasma et le spectre.
    var rules: ((AudioPulse) -> FeedbackFrame)? {
        switch self {
        case .tunnel: FeedbackPresets.tunnel
        case .whirlpool: FeedbackPresets.whirlpool
        case .kaleidoscope: FeedbackPresets.kaleidoscope
        case .aurora: FeedbackPresets.aurora
        case .nebula: FeedbackPresets.nebula
        case .plasma, .spectrum: nil
        }
    }
}

/// Le son, tel que les visuels à rétroaction le lisent. Graves, médiums et aigus valent 1 quand ils sont
/// à leur niveau habituel dans le morceau, 2 quand ils sont deux fois plus forts ; les versions lentes sont lissées.
struct AudioPulse {
    var bass: Float = 1
    var mid: Float = 1
    var treble: Float = 1
    var slowBass: Float = 1
    var slowMid: Float = 1
    var slowTreble: Float = 1
    /// Saute à 1 sur un coup de grosse caisse, puis retombe à 0 en un quart de seconde.
    var beat: Float = 0
    /// Les secondes écoulées (seulement pendant la lecture).
    var time: Double = 0
}

/// Ce que fait une image d'un visuel à rétroaction : comment l'image précédente bouge, ce qu'on trace par-dessus,
/// et les effets de l'image finale. Les mouvements sont donnés pour 60 images par seconde.
struct FeedbackFrame {
    // Le mouvement de l'image précédente.
    /// Plus de 1 : l'image avance vers nous ; moins de 1 : elle s'éloigne.
    var zoom: Float = 1
    /// Le zoom plus fort vers les bords (de -1 à 1) : une impression de profondeur.
    var zoomRadial: Float = 0
    /// En radians par image.
    var rotation: Float = 0
    /// Une rotation en plus, forte au centre et nulle aux coins : un tourbillon.
    var swirl: Float = 0
    /// Le centre du zoom et de la rotation, de 0 à 1.
    var center = SIMD2<Float>(0.5, 0.5)
    /// Le glissement par image, de 0 à 1 (y vers le bas).
    var shift = SIMD2<Float>(0, 0)
    var stretch = SIMD2<Float>(1, 1)
    /// L'ondulation, et la taille de ses vagues (plus grand : plus serrées).
    var warp: Float = 0
    var warpScale: Float = 3
    /// Ce qui reste de l'image précédente : 0,98 = les traînées durent un peu moins d'une seconde.
    var decay: Float = 0.98
    /// La couleur qui reste à chaque image : un peu moins de vert et de bleu, et ce qui vieillit rougit.
    var tint = SIMD3<Float>(1, 1, 1)
    /// Ce qui sort d'un bord revient par l'autre ; sinon, du noir entre.
    var wraps = true

    // Ce qu'on trace par-dessus.
    var waves: [Wave] = []
    var shapes: [Shape] = []

    // Les effets de l'image finale.
    /// Plus de 1 : les traînées pâles ressortent, le blanc reste blanc.
    var gamma: Float = 1.5
    /// Un reflet de l'image par-dessus elle-même : sa force (0 : aucun), sa taille, et s'il est retourné
    /// (1 : de gauche à droite, 2 : de haut en bas, 3 : les deux).
    var echo: Float = 0
    var echoZoom: Float = 1
    var echoFlip: Int32 = 0
    /// Kaléidoscope : le nombre de pans (0 : aucun).
    var mirror: Int32 = 0
    /// Les couleurs tournent sur le cercle des teintes, en tours.
    var hue: Float = 0
}

/// Une onde du son. Positions et tailles en hauteurs d'image, depuis le milieu (x vers la droite, y vers le bas).
struct Wave {
    enum Kind {
        /// L'onde enroulée en cercle.
        case circle
        /// L'onde en ligne, comme un oscilloscope.
        case line
        /// Le son contre lui-même un peu plus tard : des boucles.
        case loop
        /// Les bandes de fréquences en rayons.
        case spectrum
    }

    var kind: Kind
    var position = SIMD2<Float>(0, 0)
    /// Le rayon (cercle, spectre), la longueur (ligne) ou la taille (boucle).
    var size: Float
    /// L'écart que le son donne au tracé.
    var amplitude: Float = 0.1
    var angle: Float = 0
    var color: SIMD3<Float>
    /// L'épaisseur, en pixels sur une image de 1080 de haut.
    var thickness: Float = 2
    var alpha: Float = 1
}

/// Un polygone tracé par-dessus.
struct Shape {
    var sides: Int
    var position = SIMD2<Float>(0, 0)
    var radius: Float
    var angle: Float = 0
    var color: SIMD3<Float>
    var thickness: Float = 2
    var alpha: Float = 1
}

/// Teinte (en tours), saturation et luminosité vers rouge, vert et bleu : la même formule que dans les dessins.
func hsb(_ hue: Float, _ saturation: Float = 0.8, _ brightness: Float = 1) -> SIMD3<Float> {
    let h = (hue - hue.rounded(.down)) * 6
    let rgb = SIMD3(abs(fmodf(h, 6) - 3) - 1, abs(fmodf(h + 4, 6) - 3) - 1, abs(fmodf(h + 2, 6) - 3) - 1)
    let pure = simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
    return brightness * simd_mix(SIMD3(repeating: 1), pure, SIMD3(repeating: saturation))
}

/// Les cinq visuels à rétroaction, à la manière de MilkDrop, créés pour Sillon.
/// Chacun reçoit le son de l'instant et dit ce que fait l'image ; `t` est le temps en secondes.
enum FeedbackPresets {
    /// Tunnel : des anneaux qui foncent vers nous ; le point de fuite dérive, la grosse caisse accélère.
    static func tunnel(_ a: AudioPulse) -> FeedbackFrame {
        let t = Float(a.time)
        var f = FeedbackFrame()
        f.zoom = 1.018 + 0.02 * (a.slowBass - 1) + 0.035 * a.beat
        f.zoomRadial = 0.4
        f.rotation = 0.006 * sin(t * 0.21)
        f.center = SIMD2(0.5 + 0.06 * sin(t * 0.37), 0.5 + 0.05 * cos(t * 0.29))
        f.warp = 0.25
        f.warpScale = 2.5
        f.decay = 0.97
        f.waves = [Wave(kind: .circle, size: 0.13 + 0.03 * a.bass, amplitude: 0.12, angle: t * 0.4,
                        color: hsb(t * 0.04), thickness: 2.5)]
        f.gamma = 2
        return f
    }

    /// Tourbillon : une onde en travers de l'image, que le centre aspire et enroule en bras de galaxie.
    static func whirlpool(_ a: AudioPulse) -> FeedbackFrame {
        let t = Float(a.time)
        var f = FeedbackFrame()
        f.zoom = 0.985 - 0.01 * a.beat
        f.swirl = 0.12 + 0.05 * (a.slowMid - 1)
        f.rotation = 0.002
        f.warp = 0.2
        f.decay = 0.99
        f.wraps = false
        let hue = 0.55 + 0.15 * sin(t * 0.08)
        f.waves = [
            Wave(kind: .line, size: 1.8, amplitude: 0.12, angle: t * 0.05, color: hsb(hue), thickness: 2.5),
            Wave(kind: .line, size: 1.8, amplitude: 0.08, angle: t * 0.05 + .pi / 2, color: hsb(hue + 0.4, 0.6), thickness: 1.5,
                 alpha: 0.3 + 0.7 * a.beat),
        ]
        f.gamma = 1.8
        return f
    }

    /// Kaléidoscope : des boucles et un hexagone qui pulse, repliés en six pans.
    static func kaleidoscope(_ a: AudioPulse) -> FeedbackFrame {
        let t = Float(a.time)
        var f = FeedbackFrame()
        f.zoom = 1.008 + 0.02 * a.beat
        f.rotation = 0.012 * sin(t * 0.13)
        f.warp = 0.6
        f.warpScale = 4
        f.decay = 0.96
        let hue = t * 0.07
        f.waves = [Wave(kind: .loop, position: SIMD2(0.2, 0.06), size: 0.35, angle: t * 0.2, color: hsb(hue), thickness: 1.8)]
        f.shapes = [Shape(sides: 6, position: SIMD2(0.22, 0.08), radius: 0.06 + 0.06 * a.slowBass, angle: t * 0.5,
                          color: hsb(hue + 0.5, 0.6), thickness: 2, alpha: 0.7)]
        f.mirror = 6
        f.gamma = 1.8
        return f
    }

    /// Aurore : une onde au ras du bas dont les traînées montent en ondulant, du vert au violet, comme une aurore boréale.
    static func aurora(_ a: AudioPulse) -> FeedbackFrame {
        let t = Float(a.time)
        var f = FeedbackFrame()
        f.shift = SIMD2(0, -0.004 - 0.003 * a.slowTreble)
        f.stretch = SIMD2(1.002, 1)
        f.warp = 1
        f.warpScale = 5
        f.decay = 0.985
        // Le vert s'éteint plus vite que le rouge et le bleu : en montant, la lumière vire au violet.
        f.tint = SIMD3(0.995, 0.968, 1)
        f.wraps = false
        f.waves = [Wave(kind: .line, position: SIMD2(0, 0.4), size: 1.9, amplitude: 0.1,
                        color: hsb(0.38 + 0.07 * sin(t * 0.17) + 0.03 * a.treble, 0.65), thickness: 3)]
        f.echo = 0.6
        f.echoFlip = 1
        f.gamma = 1.7
        return f
    }

    /// Nébuleuse : deux fleurs de fréquences, larges et pâles, qui s'étirent en nuages ondulants aux couleurs changeantes.
    static func nebula(_ a: AudioPulse) -> FeedbackFrame {
        let t = Float(a.time)
        var f = FeedbackFrame()
        f.zoom = 0.995
        f.zoomRadial = -0.3
        f.rotation = 0.004 + 0.008 * (a.slowMid - 1)
        f.warp = 2.5
        f.warpScale = 2.2
        f.decay = 0.99
        let hue = t * 0.03
        f.waves = [
            Wave(kind: .spectrum, size: 0.2, amplitude: 0.25, angle: t * 0.15, color: hsb(hue), thickness: 6, alpha: 0.35),
            Wave(kind: .spectrum, size: 0.1, amplitude: 0.15, angle: -t * 0.2, color: hsb(hue + 0.33), thickness: 3, alpha: 0.2 + 0.4 * a.beat),
        ]
        f.hue = t * 0.02
        f.gamma = 1.6
        return f
    }
}
