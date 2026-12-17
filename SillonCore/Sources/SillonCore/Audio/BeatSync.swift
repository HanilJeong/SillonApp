import Foundation

/// Le correcteur du calage : de combien accélérer ou freiner la platine qui suit pour qu'elle reste sur les temps.
/// Une part suit l'écart du moment, l'autre s'installe peu à peu pour tenir un tempo légèrement faux sans retard.
public struct PhaseLock: Sendable {
    /// Jamais plus de 2 % : la hauteur ne bouge pas à l'oreille.
    public static let maxNudge = 0.02
    private var steady = 0.0

    public init() {}

    /// `lag` : le retard de la platine qui suit, en secondes (négatif : en avance) ; `interval` : le temps depuis
    /// la mesure d'avant. Renvoie la correction de vitesse, en fraction (0,01 : +1 %).
    public mutating func update(lag: Double, interval: Double) -> Double {
        // La part installée ne se nourrit que des petits écarts : un gros écart se rattrape, il ne s'apprend pas.
        if abs(lag) < 0.02 { steady = min(max(steady + lag * 0.5 * interval, -0.01), 0.01) }
        return min(max(lag * 2 + steady, -Self.maxNudge), Self.maxNudge)
    }

    public mutating func reset() { steady = 0 }
}

/// Tient deux platines sur les mêmes temps. Le calage se fait sur la place des temps de chaque morceau
/// (`BeatTrack`), jamais sur un saut pendant le suivi : un saut ne se produit qu'à la demande (Sync, départ,
/// déplacement), et il est posé à l'échantillon près.
@MainActor
public final class BeatSync {
    /// Le délai d'un saut programmé : le temps de décoder le début du morceau et de laisser passer deux paquets de son.
    public static let lead = 0.08

    /// Une platine et la place de ses temps.
    public struct Side {
        public let deck: Deck
        public let beats: BeatTrack
        public init(deck: Deck, beats: BeatTrack) {
            self.deck = deck
            self.beats = beats
        }
    }

    private let engine: AudioEngine
    private var lock = PhaseLock()
    /// L'heure du moteur au dernier pas du suivi.
    private var lastTime: Int64?
    /// L'écart voulu entre les deux platines, en fraction de temps : 0, les temps tombent ensemble ; autre chose
    /// après un recalage à la main (coup de pouce), que le suivi respecte ensuite.
    public private(set) var offset = 0.0

    public init(engine: AudioEngine) {
        self.engine = engine
    }

    /// Repart d'un calage neuf : les temps ensemble.
    public func reset() {
        offset = 0
        lock.reset()
        lastTime = nil
    }

    /// Le compte des temps « fins » des deux platines. `factor` : 1 si elles battent au même tempo, 2 si un temps
    /// de la platine qui suit en vaut deux du maître (87 contre 174), 0,5 pour l'inverse. On compte dans le
    /// plus rapide des deux.
    private static func scales(_ factor: Double) -> (master: Double, follower: Double) {
        factor >= 1 ? (1, factor.rounded()) : ((1 / factor).rounded(), 1)
    }

    /// Le retard de `follower` sur `master`, en secondes entendues (négatif : en avance), à leurs positions
    /// `followerTime` et `masterTime` ; `masterRate` est la vitesse de lecture du maître.
    static func lag(master: BeatTrack, masterTime: Double, masterRate: Double,
                    follower: BeatTrack, followerTime: Double, factor: Double, offset: Double) -> Double {
        let scale = scales(factor)
        var lag = master.beats(at: masterTime) * scale.master - follower.beats(at: followerTime) * scale.follower - offset
        lag -= lag.rounded()
        return lag * master.beat / scale.master / masterRate
    }

    /// L'instant de `track` le plus proche de `time` où son compte fin (`scale` fois le compte des temps)
    /// a pour partie fractionnaire `phase`.
    static func time(on track: BeatTrack, near time: Double, scale: Double, phase: Double) -> Double {
        let phase = phase - phase.rounded(.down)
        return (0..<max(1, Int(scale))).map { track.time(near: time, phase: (phase + Double($0)) / scale) }
            .min { abs($0 - time) < abs($1 - time) }!
    }

    /// Les deux platines lues au même instant du moteur : chacune est lue entre deux paquets de son, et la plus
    /// ancienne des deux lectures est avancée de l'écart, à la vitesse de sa platine. `ahead` : ce dont chaque
    /// lecture a été avancée, en secondes. `nil` si le moteur n'a pas encore tourné.
    private func read(_ first: Deck, _ second: Deck)
        -> (first: Deck.SyncPoint, second: Deck.SyncPoint, time: Int64, ahead: (first: Double, second: Double))? {
        guard let a = first.syncPoint, let b = second.syncPoint else { return nil }
        let time = max(a.engineTime, b.engineTime)
        return (a, b, time, (Double(time - a.engineTime) / engine.sampleRate, Double(time - b.engineTime) / engine.sampleRate))
    }

    /// Pose `mover` sur les temps de `reference`, qui joue : `mover` repart `lead` secondes plus tard, au plus
    /// près de `position` (par défaut, là où il serait arrivé), décalé d'un demi-temps au plus. Renvoie `false`
    /// si `reference` ne joue pas (rien à suivre). Si le départ ne peut pas être programmé (platine arrêtée à
    /// l'instant), elle part tout de suite et le suivi rattrape le petit écart.
    /// - `moverIsFollower` : `mover` est la platine qui suit ; `factor` est toujours celui de la platine qui suit.
    @discardableResult
    public func snap(_ mover: Side, to reference: Side, moverIsFollower: Bool, factor: Double, near position: TimeInterval? = nil) -> Bool {
        guard let read = read(mover.deck, reference.deck), read.second.isRunning else { return false }
        let scale = Self.scales(factor)
        let (moverScale, referenceScale) = moverIsFollower ? (scale.follower, scale.master) : (scale.master, scale.follower)
        // Le départ est compté depuis l'horloge de `mover`, lue au même instant que la position de `reference` :
        // décoder le début du morceau peut ensuite prendre son temps.
        let lead = read.first.scheduleClock == nil ? 0 : Self.lead
        let referenceTime = read.second.position + (read.ahead.second + lead) * Double(reference.deck.rate)
        let wanted = position ?? (read.first.isRunning ? read.first.position + (read.ahead.first + lead) * Double(mover.deck.rate) : read.first.position)
        let referenceCount = reference.beats.beats(at: referenceTime) * referenceScale
        // maître − suiveur = offset.
        let phase = moverIsFollower ? referenceCount - offset : referenceCount + offset
        var target = Self.time(on: mover.beats, near: wanted, scale: moverScale, phase: phase)
        // Tombé avant le début du morceau, ou après sa fin : le temps d'après, ou celui d'avant.
        if target < 0 { target += mover.beats.beat / moverScale }
        if target >= mover.deck.duration { target -= mover.beats.beat / moverScale }
        mover.deck.play(from: target, in: read.ahead.first + lead, since: read.first.scheduleClock)
        lock.reset()
        lastTime = nil
        return true
    }

    /// Un pas du suivi : la correction de vitesse à donner à `follower` (en fraction), d'après son retard sur
    /// `master`. À appeler quelques fois par seconde tant que les deux jouent. 0 tant que l'une des deux ne
    /// sort pas encore de son.
    public func track(follower: Side, master: Side, factor: Double) -> Double {
        guard let (lag, time) = measure(follower: follower, master: master, factor: factor) else { return 0 }
        // Le temps écoulé se compte en son calculé, pas à la montre : le suivi ne dépend pas de l'horloge de l'app.
        let interval = lastTime.map { Double(time - $0) / engine.sampleRate } ?? 0
        lastTime = time
        // Après une pause du suivi (coup de pouce, scratch), le temps passé ne compte pas.
        return lock.update(lag: lag, interval: interval > 0 && interval < 0.6 ? interval : 0)
    }

    /// Le retard de `follower` sur `master`, en secondes entendues ; `nil` si l'une des deux ne sort pas de son.
    public func lag(follower: Side, master: Side, factor: Double) -> Double? {
        measure(follower: follower, master: master, factor: factor)?.lag
    }

    private func measure(follower: Side, master: Side, factor: Double) -> (lag: Double, time: Int64)? {
        guard let read = read(follower.deck, master.deck), read.first.isRunning, read.second.isRunning else { return nil }
        let masterRate = Double(master.deck.rate)
        let lag = Self.lag(master: master.beats, masterTime: read.second.position + read.ahead.second * masterRate, masterRate: masterRate,
                           follower: follower.beats, followerTime: read.first.position + read.ahead.first * Double(follower.deck.rate),
                           factor: factor, offset: offset)
        return (lag, read.time)
    }

    /// Garde l'écart du moment comme écart voulu : après un recalage à la main, le suivi tient ce que l'oreille a choisi.
    public func hold(follower: Side, master: Side, factor: Double) {
        guard let lag = lag(follower: follower, master: master, factor: factor) else { return }
        let scale = Self.scales(factor)
        offset += lag * Double(master.deck.rate) * scale.master / master.beats.beat
        offset -= offset.rounded()
        lock.reset()
    }
}
