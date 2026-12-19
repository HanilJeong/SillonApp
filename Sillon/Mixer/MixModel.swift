import AppKit
import SwiftUI
import SillonCore

/// La course du réglage de tempo, comme sur une CDJ.
enum TempoRange: Double, CaseIterable, Identifiable {
    case six = 0.06, ten = 0.10, sixteen = 0.16, wide = 0.5
    var id: Double { rawValue }
    var label: String { "±\(Int((rawValue * 100).rounded())) %" }
}

/// Une platine du mini mix : un morceau, son tempo, son égaliseur et son volume.
@Observable
final class MixDeck: Identifiable {
    enum Side: Int { case a, b }

    let side: Side
    var id: Side { side }
    var label: String { side == .a ? "A" : "B" }

    @ObservationIgnored var deck: Deck?
    var row: Int64?
    var track: Track?
    var cover: NSImage?
    var waveform: Waveform?
    /// La forme d'onde fine et les grosses caisses, mesurées au chargement (quelques dixièmes de seconde).
    var detail: DeckDetail?
    /// La grille régulière du catalogue : celle de l'analyse, ou celle recalée à la main (`gridEdited`).
    @ObservationIgnored var grid: BeatGrid?
    @ObservationIgnored var gridEdited = false
    /// La place des temps du morceau : ce que montre la forme d'onde zoomée, et ce que Sync aligne.
    var beats: BeatTrack?
    /// Le BPM trouvé par l'analyse, à vitesse normale.
    var bpm: Double?
    var isPlaying = false
    /// La main est sur le disque : on fait glisser la forme d'onde zoomée (scratch).
    var isScratching = false
    /// Le réglage de tempo, en fraction : 0,05 pour +5 %.
    var tempo: Double = 0
    var range: TempoRange = .ten
    /// Le tempo suit celui de l'autre platine.
    var isSynced = false
    /// Le BPM est calé sur le double ou la moitié de celui de l'autre platine (87 contre 174, par exemple).
    var syncFactor: Double = 1
    /// Le petit coup de pouce tenu pour recaler les temps à l'oreille : ±4 % le temps d'un appui.
    var bend: Double = 0
    /// La petite correction de vitesse du suivi des temps (Sync) : 2 % au plus.
    @ObservationIgnored var phaseNudge: Double = 0
    /// L'écho et la réverbération, de 0 (coupés) à 1.
    var delayAmount: Float = 0 {
        didSet { applyEffects() }
    }
    var reverbAmount: Float = 0 {
        didSet { applyEffects() }
    }
    /// Le point de cue : là où revient « Cue ».
    var cuePoint: TimeInterval = 0
    /// « Cue » est tenu à l'arrêt : la platine joue depuis le point de cue jusqu'au relâchement.
    var isCuePreviewing = false
    /// Change quand la position saute, pour redessiner la forme d'onde même à l'arrêt.
    var positionVersion = 0
    /// La boucle en cours (celle de la platine, recopiée ici pour l'affichage) et sa longueur en temps.
    var loop: DeckLoop?
    var loopBeats: Double?

    /// LOW, MID et HI, de 0 (coupé) à 1 ; 0,5 ne change rien.
    var eqPositions: [Float] = Array(repeating: 0.5, count: EQBand.allCases.count) {
        didSet { applyEqualizer() }
    }
    /// Le gain de la voie (position du potard GAIN) : 0,5 = 0 dB.
    var trim: Float = 0.5 {
        didSet { applyTrim() }
    }
    /// Le volume de la voie, de 0 à 1.
    var fader: Float = 1 {
        didSet { applyVolume() }
    }
    /// Ce que laisse passer le crossfader pour cette platine.
    var crossfaderGain: Float = 1 {
        didSet { applyVolume() }
    }

    init(side: Side) { self.side = side }

    var position: TimeInterval { deck?.position ?? 0 }
    var duration: TimeInterval { deck?.duration ?? 0 }
    /// Le BPM qu'on entend, tempo compris.
    var currentBPM: Double? { bpm.map { $0 * (1 + tempo) } }

    /// Le tempo a changé : la vitesse, et l'écho qui tombe sur les temps.
    func applyRate() {
        applySpeed()
        if delayAmount > 0 { applyEffects() }
    }
    /// La vitesse seule (coup de pouce, correction du suivi) : l'écho ne dépend que du tempo réglé.
    func applySpeed() {
        deck?.rate = Float((1 + tempo) * (1 + bend) * (1 + phaseNudge))
    }
    /// L'écho tombe sur les temps du tempo qu'on entend.
    func applyEffects() {
        deck?.setDelay(delayAmount, beat: 60 / (currentBPM ?? 120))
        deck?.setReverb(reverbAmount)
    }
    func applyEqualizer() {
        guard let deck else { return }
        for band in EQBand.allCases { deck.setGain(EQKnob.gain(at: eqPositions[band.rawValue]), for: band) }
    }
    func applyVolume() { deck?.volume = fader * crossfaderGain }
    func applyTrim() { deck?.trim = Knob.trimDecibels(at: trim) }
}

/// Le mini mix : deux platines sur la même sortie que le lecteur, pour essayer une transition.
/// Pas de pré-écoute au casque ni de contrôleur.
@Observable
final class MixModel {
    let decks = [MixDeck(side: .a), MixDeck(side: .b)]
    /// De −1 (tout A) à 1 (tout B). Au milieu, les deux passent en entier.
    var crossfader: Float = 0 {
        didSet { applyCrossfader() }
    }
    /// Le panneau est affiché au-dessus du lecteur.
    var isShown = false
    /// Le nombre de mesures montrées par la forme d'onde zoomée.
    var zoomBars = UserDefaults.standard.object(forKey: "mixZoomBars") as? Int ?? 16 {
        didSet { UserDefaults.standard.set(zoomBars, forKey: "mixZoomBars") }
    }
    static let zoomChoices = [4, 8, 16, 32]
    /// Le suivi des temps, quatre fois par seconde, tant que les deux platines jouent et que l'une suit l'autre.
    @ObservationIgnored private var trackingTimer: Timer?
    /// Le calage des deux platines (Sync).
    @ObservationIgnored private lazy var sync = BeatSync(engine: player.sharedEngine())

    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private let artwork: ArtworkStore
    @ObservationIgnored private let player: PlayerModel
    @ObservationIgnored weak var library: LibraryModel?

    init(catalog: Catalog, artwork: ArtworkStore, player: PlayerModel) {
        self.catalog = catalog
        self.artwork = artwork
        self.player = player
    }

    func deck(_ side: MixDeck.Side) -> MixDeck { decks[side.rawValue] }
    func other(_ deck: MixDeck) -> MixDeck { decks[1 - deck.side.rawValue] }

    // MARK: - Charger

    /// Charge un morceau sur une platine, à l'arrêt, au début ; le tempo réglé reste, comme sur une CDJ.
    func load(_ row: Int64, on side: MixDeck.Side) {
        endScratch(deck(side))
        guard let library, let stored = try? catalog.tracks(rows: [row])[row] else { return }
        guard let url = library.url(for: stored.file) else {
            library.notice = LibraryModel.Notice(title: String(localized: "Fichier introuvable"),
                                                 message: String(localized: "Le fichier de ce morceau n'est pas joignable : son disque est peut-être débranché."))
            return
        }
        let mixDeck = deck(side)
        let deck = mixDeck.deck ?? makeDeck(for: mixDeck)
        do {
            try deck.load(url)
        } catch {
            library.notice = LibraryModel.Notice(title: String(localized: "Morceau illisible"),
                                                 message: String(localized: "Ce fichier ne se lit pas."))
            return
        }
        isShown = true
        mixDeck.row = row
        mixDeck.track = stored.track
        mixDeck.bpm = stored.bpm
        mixDeck.waveform = try? catalog.waveform(row: row)
        mixDeck.grid = try? catalog.grid(row: row)
        mixDeck.gridEdited = (try? catalog.isGridEdited(row: row)) ?? false
        mixDeck.detail = nil
        updateBeats(mixDeck)
        mixDeck.phaseNudge = 0
        mixDeck.isPlaying = false
        mixDeck.cuePoint = 0
        mixDeck.isCuePreviewing = false
        mixDeck.bend = 0
        mixDeck.loop = nil
        mixDeck.loopBeats = nil
        mixDeck.cover = nil
        mixDeck.positionVersion += 1
        // Un nouveau morceau : le calage repart de zéro (les temps ensemble).
        sync.reset()
        let partner = other(mixDeck)
        if partner.isSynced, partner.isPlaying {
            // Le maître vient de changer sous une platine qui joue : elle garde son tempo et reprend sa liberté,
            // plutôt que de changer de vitesse en plein morceau. Sync sur le nouveau morceau le calera sur elle.
            partner.isSynced = false
        }
        followMaster()
        mixDeck.applyRate()
        // Pas encore analysé : il passe devant les autres, pour avoir vite son BPM et sa forme d'onde.
        if mixDeck.waveform == nil { library.analyzeNow(row) }
        let trackID = stored.track.id
        Task {
            let image = await artwork.image(for: trackID, file: url)
            if mixDeck.track?.id == trackID { mixDeck.cover = image }
        }
        Task {
            let detail = await Task.detached(priority: .userInitiated) { try? DeckDetail.measure(url) }.value
            if mixDeck.track?.id == trackID {
                mixDeck.detail = detail
                updateBeats(mixDeck)
            }
        }
        updateTracking()
    }

    /// Les infos des morceaux ont peut-être été modifiées : les platines qui les ont chargés montrent les nouvelles.
    func refreshInfo() {
        for mixDeck in decks {
            guard let row = mixDeck.row, let track = try? catalog.tracks(rows: [row])[row]?.track,
                  track != mixDeck.track else { continue }
            mixDeck.track = track
        }
    }

    /// L'analyse d'un morceau vient de finir : une platine qui l'a chargé reçoit son BPM et sa forme d'onde.
    func analysisFinished(_ row: Int64) {
        for mixDeck in decks where mixDeck.row == row {
            mixDeck.waveform = try? catalog.waveform(row: row)
            mixDeck.bpm = (try? catalog.tracks(rows: [row])[row])?.bpm
            mixDeck.grid = try? catalog.grid(row: row)
            mixDeck.gridEdited = (try? catalog.isGridEdited(row: row)) ?? false
            updateBeats(mixDeck)
            refitLoop(mixDeck)
            // L'écho tombe sur les temps du nouveau BPM.
            mixDeck.applyRate()
            mixDeck.positionVersion += 1
            // Que ce soit le maître ou la platine qui suit, le tempo de celle qui suit se recale.
            followMaster()
        }
    }

    /// La place des temps d'une platine : la grille recalée à la main si elle l'a été ; sinon les temps trouvés
    /// dans le son, avec les débuts de mesure de l'analyse ; à défaut (pas de rythme net), la grille de l'analyse.
    private func updateBeats(_ mixDeck: MixDeck) {
        guard let bpm = mixDeck.bpm else {
            mixDeck.beats = nil
            return
        }
        let found = mixDeck.detail.flatMap { BeatTrack(onsets: $0.onsets, bpm: bpm) }
        if !mixDeck.gridEdited, let found {
            mixDeck.beats = mixDeck.grid.map { found.withDownbeats(of: $0, bpm: bpm, around: mixDeck.duration / 2) } ?? found
        } else {
            // Une grille corrigée à la main est régulière, au tempo mesuré dans le son quand le rythme est net :
            // le BPM de l'analyse peut être faux de quelques millièmes, et la grille filerait le long du morceau.
            mixDeck.beats = mixDeck.grid.flatMap { BeatTrack(grid: $0, bpm: found.map { 60 / $0.beat } ?? bpm) }
        }
    }

    private func makeDeck(for mixDeck: MixDeck) -> Deck {
        let deck = player.sharedEngine().makeDeck(variableSpeed: true)
        deck.onFinished = { [weak self, weak mixDeck] in
            mixDeck?.isPlaying = false
            mixDeck?.isCuePreviewing = false
            self?.updateTracking()
        }
        mixDeck.deck = deck
        mixDeck.applyEqualizer()
        mixDeck.applyTrim()
        mixDeck.applyEffects()
        applyCrossfader()
        return deck
    }

    // MARK: - Transport

    func togglePlay(_ mixDeck: MixDeck) {
        guard let deck = mixDeck.deck, mixDeck.track != nil else { return }
        if mixDeck.isCuePreviewing {
            // Lecture pendant qu'on tient « Cue » : la platine continue quand on relâche, comme sur une CDJ.
            // Si elle est synchronisée, elle se pose alors sur les temps de l'autre.
            mixDeck.isCuePreviewing = false
            land(mixDeck)
        } else if mixDeck.isScratching {
            // Sous la main : la lecture reprendra, ou non, au relâchement.
            mixDeck.isPlaying ? deck.pause() : deck.play()
            mixDeck.isPlaying.toggle()
        } else if mixDeck.isPlaying {
            deck.pause()
            mixDeck.isPlaying = false
        } else {
            // Une seule sortie : le lecteur principal se tait pendant le mix.
            player.pauseForMix()
            // Avec Sync, une platine qui démarre pendant que l'autre joue part pile sur ses temps.
            // Au bout du morceau, Lecture repart du début.
            if !land(mixDeck, near: deck.position >= deck.duration ? 0 : nil) { deck.play() }
            mixDeck.isPlaying = deck.isPlaying
        }
        updateTracking()
    }

    /// « Cue » enfoncé, comme sur une CDJ : en lecture, retour au point de cue et arrêt. À l'arrêt, le point
    /// de cue se pose ici (s'il n'y est pas déjà) et la platine joue tant qu'on tient le bouton.
    func cuePressed(_ mixDeck: MixDeck) {
        guard let deck = mixDeck.deck, mixDeck.track != nil else { return }
        // Un disque lancé qui glisse encore : on le lâche d'abord, sinon le retour au cue serait perdu.
        let wasPlaying = dropScratch(mixDeck)
        if wasPlaying {
            deck.pause()
            deck.seek(to: mixDeck.cuePoint)
            mixDeck.isPlaying = false
        } else {
            if abs(deck.position - mixDeck.cuePoint) > 0.05 { mixDeck.cuePoint = deck.position }
            player.pauseForMix()
            deck.play()
            mixDeck.isPlaying = deck.isPlaying
            mixDeck.isCuePreviewing = deck.isPlaying
        }
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// « Cue » relâché : si la platine jouait seulement parce qu'on le tenait, elle revient au point de cue.
    func cueReleased(_ mixDeck: MixDeck) {
        guard mixDeck.isCuePreviewing, let deck = mixDeck.deck else { return }
        mixDeck.isCuePreviewing = false
        deck.pause()
        deck.seek(to: mixDeck.cuePoint)
        mixDeck.isPlaying = false
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// Va à `time`. En lecture avec Sync, la platine atterrit sur le temps le plus proche de l'endroit visé :
    /// les deux platines restent calées, sans second saut.
    func seek(_ mixDeck: MixDeck, to time: TimeInterval) {
        guard let deck = mixDeck.deck else { return }
        if mixDeck.isScratching {
            // Sous la main (ou disque lancé), le saut serait perdu au relâchement : on lâche d'abord.
            let wasPlaying = dropScratch(mixDeck)
            deck.seek(to: time)
            if wasPlaying, !land(mixDeck) { deck.play() }
            mixDeck.isPlaying = deck.isPlaying
        } else if !(mixDeck.isPlaying && !mixDeck.isCuePreviewing && land(mixDeck, near: time)) {
            deck.seek(to: time)
        }
        // Un saut tout au bout du morceau : il n'y a plus rien à jouer.
        if mixDeck.isPlaying, !deck.isPlaying {
            mixDeck.isPlaying = false
            mixDeck.isCuePreviewing = false
        }
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// Le lecteur principal se met à jouer : les platines s'arrêtent.
    func pauseAll() {
        for mixDeck in decks where mixDeck.isPlaying {
            mixDeck.deck?.pause()
            mixDeck.isPlaying = false
            mixDeck.isCuePreviewing = false
        }
        updateTracking()
    }

    /// Le catalogue est remplacé : les platines lâchent leur morceau et ses numéros de ligne, qui ne désignent plus rien de sûr.
    func unloadAll() {
        pauseAll()
        for mixDeck in decks {
            endScratch(mixDeck)
            mixDeck.row = nil
            mixDeck.track = nil
            mixDeck.cover = nil
            mixDeck.waveform = nil
            mixDeck.detail = nil
            mixDeck.grid = nil
            mixDeck.gridEdited = false
            mixDeck.beats = nil
            mixDeck.bpm = nil
            mixDeck.loop = nil
            mixDeck.loopBeats = nil
            mixDeck.isSynced = false
            mixDeck.positionVersion += 1
        }
        updateTracking()
    }

    // MARK: - Tempo

    /// Le réglage de tempo bouge à la main : une platine synchronisée reprend sa liberté.
    func setTempo(_ value: Double, of mixDeck: MixDeck) {
        mixDeck.isSynced = false
        mixDeck.tempo = min(max(value, -mixDeck.range.rawValue), mixDeck.range.rawValue)
        mixDeck.applyRate()
        followMaster()
        updateTracking()
    }

    func setRange(_ range: TempoRange, of mixDeck: MixDeck) {
        mixDeck.range = range
        if abs(mixDeck.tempo) > range.rawValue { setTempo(mixDeck.tempo, of: mixDeck) }
    }

    /// « Sync » : le tempo de cette platine prend celui de l'autre, et le suit ensuite. Un second appui la libère.
    func toggleSync(_ mixDeck: MixDeck) {
        if mixDeck.isSynced {
            mixDeck.isSynced = false
            updateTracking()
            return
        }
        let master = other(mixDeck)
        guard master.track != nil else {
            library?.notice = LibraryModel.Notice(
                title: String(localized: "Platine \(master.label) vide"),
                message: String(localized: "Charger un morceau sur la platine \(master.label) pour caler celle-ci dessus."))
            return
        }
        guard mixDeck.bpm != nil, master.currentBPM != nil else {
            library?.notice = LibraryModel.Notice(
                title: String(localized: "BPM inconnu"),
                message: String(localized: "Le BPM des deux morceaux est nécessaire pour les synchroniser : l'analyse n'a peut-être pas encore eu lieu."))
            return
        }
        guard MixMath.syncedTempo(bpm: mixDeck.bpm!, target: master.currentBPM!) != nil else {
            library?.notice = LibraryModel.Notice(
                title: String(localized: "Tempos trop éloignés"),
                message: String(localized: "Il faudrait changer la vitesse de plus de 50 % pour caler ces deux morceaux."))
            return
        }
        mixDeck.isSynced = true
        master.isSynced = false
        followMaster()
        // Comme Traktor : le tempo, puis les temps eux-mêmes. Un nouveau Sync repart les temps ensemble,
        // en oubliant un écart choisi plus tôt au coup de pouce.
        sync.reset()
        if mixDeck.isPlaying, !mixDeck.isCuePreviewing { land(mixDeck) }
        updateTracking()
    }

    /// La platine synchronisée prend le tempo de son maître (qui vient de changer de tempo ou de morceau).
    private func followMaster() {
        guard let follower = decks.first(where: \.isSynced), let bpm = follower.bpm, let target = other(follower).currentBPM
        else { return }
        guard let (tempo, factor) = MixMath.syncedTempo(bpm: bpm, target: target) else {
            // Le maître est parti hors de portée (plus de 50 %) : la platine garde son tempo et reprend sa liberté,
            // plutôt que d'afficher un Sync qui ne suit plus (manche 5, tour 968).
            follower.isSynced = false
            updateTracking()
            library?.notice = LibraryModel.Notice(
                title: String(localized: "Sync relâché sur la platine \(follower.label)"),
                message: String(localized: "Il faudrait changer la vitesse de plus de 50 % pour caler ces deux morceaux."))
            return
        }
        follower.syncFactor = factor
        if let range = TempoRange.allCases.first(where: { abs(tempo) <= $0.rawValue }), range.rawValue > follower.range.rawValue {
            follower.range = range
        }
        follower.tempo = tempo
        follower.applyRate()
    }

    /// Le coup de pouce : `direction` −1 freine, 1 accélère, 0 relâche. Avec Sync, le suivi s'efface pendant
    /// l'appui, puis garde l'écart qu'on a choisi à l'oreille.
    func bend(_ mixDeck: MixDeck, _ direction: Double) {
        let wasBending = mixDeck.bend != 0
        mixDeck.bend = direction * 0.04
        mixDeck.applySpeed()
        if direction != 0 {
            if let follower = decks.first(where: \.isSynced), follower.phaseNudge != 0 {
                follower.phaseNudge = 0
                follower.applySpeed()
            }
        } else if wasBending, !decks.contains(where: { $0.bend != 0 }),
                  let follower = decks.first(where: \.isSynced), let followerSide = side(follower), let masterSide = side(other(follower)) {
            sync.hold(follower: followerSide, master: masterSide, factor: follower.syncFactor)
        }
    }

    // MARK: - Scratch

    /// La main se pose sur la forme d'onde zoomée. `motor` : le disque continue de tourner sous la main
    /// (balayage du trackpad pendant la lecture) ; sinon il s'arrête tant que la main ne bouge pas.
    func beginScratch(_ mixDeck: MixDeck, motor: Bool) {
        guard let deck = mixDeck.deck, mixDeck.track != nil, !mixDeck.isScratching else { return }
        player.pauseForMix()
        // La vitesse rendue au relâchement est celle du tempo réglé, sans la correction du suivi.
        if mixDeck.phaseNudge != 0 {
            mixDeck.phaseNudge = 0
            mixDeck.applySpeed()
        }
        // « Cue » tenu puis la main sur le disque : la platine ne reviendra pas au cue toute seule.
        mixDeck.isCuePreviewing = false
        deck.beginScratch(motor: motor)
        mixDeck.isScratching = true
        updateTracking()
    }

    /// La main a glissé de `seconds` dans le morceau (négatif : en arrière).
    func scratch(_ mixDeck: MixDeck, by seconds: TimeInterval) {
        guard mixDeck.isScratching else { return }
        mixDeck.deck?.scratch(by: seconds)
    }

    /// La main lâche : la platine repart d'où est le disque. Avec Sync, pendant que l'autre joue, elle repart
    /// posée sur ses temps (un instant plus tard, au temps le plus proche).
    func endScratch(_ mixDeck: MixDeck) {
        guard mixDeck.isScratching, let deck = mixDeck.deck else { return }
        if mixDeck.isPlaying, canLand(mixDeck) {
            // Elle ne repart pas tout de suite : c'est le calage qui la relance, pile en mesure.
            dropScratch(mixDeck)
            if !land(mixDeck) { deck.play() }
        } else {
            deck.endScratch()
            mixDeck.isScratching = false
        }
        // Lâché tout au bout du morceau : il n'y a plus rien à jouer.
        mixDeck.isPlaying = deck.isPlaying
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// Lâche le disque sans relancer la lecture : avant un saut, qui serait perdu au relâchement normal.
    /// La platine est alors à l'arrêt ; renvoie `true` si elle jouait.
    @discardableResult
    private func dropScratch(_ mixDeck: MixDeck) -> Bool {
        let wasPlaying = mixDeck.isPlaying
        guard mixDeck.isScratching, let deck = mixDeck.deck else { return wasPlaying }
        deck.pause()
        deck.endScratch()
        mixDeck.isScratching = false
        mixDeck.isPlaying = false
        return wasPlaying
    }

    // MARK: - Boucles

    /// Les longueurs des boutons, en temps ; ÷2 et ×2 s'arrêtent à ces bornes.
    static let loopChoices = [1, 2, 4, 8, 16]
    private static let loopLengths = 0.5...32.0

    /// Lance une boucle de `length` temps : elle commence sur le temps de la grille le plus proche, et si une
    /// boucle est déjà en cours, elle garde son début. Rappuyer sur la longueur active sort de la boucle.
    func setLoop(_ mixDeck: MixDeck, beats length: Double) {
        guard let deck = mixDeck.deck, let beats = mixDeck.beats, mixDeck.track != nil, !mixDeck.isScratching else { return }
        if mixDeck.loop != nil, mixDeck.loopBeats == length {
            exitLoop(mixDeck)
            return
        }
        let range: (start: TimeInterval, end: TimeInterval)?
        if let current = mixDeck.loop {
            range = MixMath.loopEnd(on: beats, start: current.start, length: length, duration: deck.duration).map { (current.start, $0) }
        } else {
            range = MixMath.loopRange(on: beats, at: deck.position, length: length, duration: deck.duration)
        }
        // Une boucle qui dépasserait la fin du morceau n'est pas posée : on le fait entendre.
        guard let range else { return NSSound.beep() }
        deck.setLoop(start: range.start, end: range.end)
        mixDeck.loopBeats = deck.loop == nil ? nil : length
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// Les temps de la platine ont changé (BPM corrigé) : la boucle en cours garde son début et son nombre de temps,
    /// sur la nouvelle grille. Si elle ne tient plus avant la fin du morceau, on en sort.
    private func refitLoop(_ mixDeck: MixDeck) {
        guard let deck = mixDeck.deck, let current = mixDeck.loop, let length = mixDeck.loopBeats else { return }
        if let beats = mixDeck.beats, let end = MixMath.loopEnd(on: beats, start: current.start, length: length, duration: deck.duration) {
            deck.setLoop(start: current.start, end: end)
        } else {
            deck.clearLoop()
        }
        syncLoop(mixDeck)
        mixDeck.positionVersion += 1
    }

    /// ÷2 (`factor` 0,5) ou ×2 (2) : la boucle en cours, avec le même début.
    func scaleLoop(_ mixDeck: MixDeck, by factor: Double) {
        guard let length = mixDeck.loopBeats else { return }
        guard Self.loopLengths.contains(length * factor) else { return NSSound.beep() }
        setLoop(mixDeck, beats: length * factor)
    }

    /// Sort de la boucle : la lecture continue au-delà de sa fin.
    func exitLoop(_ mixDeck: MixDeck) {
        mixDeck.deck?.clearLoop()
        mixDeck.positionVersion += 1
        updateTracking()
    }

    /// La platine a quitté sa boucle toute seule (saut, scratch, nouveau morceau) : l'affichage la quitte aussi.
    private func syncLoop(_ mixDeck: MixDeck) {
        let loop = mixDeck.deck?.loop
        guard mixDeck.loop != loop else { return }
        mixDeck.loop = loop
        if loop == nil { mixDeck.loopBeats = nil }
        mixDeck.positionVersion += 1
    }

    // MARK: - Calage des temps (Sync)

    private func side(_ mixDeck: MixDeck) -> BeatSync.Side? {
        guard let deck = mixDeck.deck, let beats = mixDeck.beats else { return nil }
        return BeatSync.Side(deck: deck, beats: beats)
    }

    /// Vrai si `mover` peut être posée sur les temps de l'autre platine : Sync est en service, l'autre joue,
    /// et on connaît la place des temps des deux morceaux.
    private func canLand(_ mover: MixDeck) -> Bool {
        let reference = other(mover)
        return decks.contains(where: \.isSynced) && reference.isPlaying && !reference.isScratching
            && mover.beats != nil && reference.beats != nil
    }

    /// Pose `mover` sur les temps de l'autre platine : elle repart un instant plus tard (80 ms), pile en mesure,
    /// au plus près de `position` (par défaut, là où elle est). C'est le seul saut du calage, et il n'a lieu
    /// qu'à la demande : Sync, départ, déplacement, relâchement du disque. Renvoie `false` s'il n'y a rien à
    /// suivre : à l'appelant de lancer ou de déplacer la platine lui-même.
    @discardableResult
    private func land(_ mover: MixDeck, near position: TimeInterval? = nil) -> Bool {
        guard canLand(mover), !mover.isScratching, let follower = decks.first(where: \.isSynced),
              let followerSide = side(follower), let masterSide = side(other(follower)) else { return false }
        // Le saut se calcule à la vitesse réglée, sans la correction du suivi.
        if follower.phaseNudge != 0 {
            follower.phaseNudge = 0
            follower.applySpeed()
        }
        // Déjà presque en place (moins de 30 ms) : pas de saut, le suivi rattrape sans trou dans le son.
        if position == nil, let lag = sync.lag(follower: followerSide, master: masterSide, factor: follower.syncFactor), abs(lag) < 0.03 {
            return true
        }
        let isFollower = mover === follower
        guard sync.snap(isFollower ? followerSide : masterSide, to: isFollower ? masterSide : followerSide,
                        moverIsFollower: isFollower, factor: follower.syncFactor, near: position) else { return false }
        trace("saut de \(mover.label)")
        return true
    }

    /// Lance ou arrête le suivi : il tourne tant que les deux platines jouent et que l'une suit l'autre.
    private func updateTracking() {
        // Un saut, un scratch ou un calage a pu faire sortir une platine de sa boucle.
        decks.forEach(syncLoop)
        // Appelé à chaque changement de lecture des platines : le visualiseur suit aussi le mixeur.
        let mixPlaying = decks.contains { $0.isPlaying || $0.isScratching }
        if player.isMixPlaying != mixPlaying { player.isMixPlaying = mixPlaying }
        let active = decks.contains(where: \.isSynced) && decks.allSatisfy(\.isPlaying)
        if active, trackingTimer == nil {
            trackingTimer = Timer.common(every: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.track() }
            }
        } else if !active {
            trackingTimer?.invalidate()
            trackingTimer = nil
        }
        // La correction du suivi n'appartient qu'à la platine qui suit, et seulement pendant le suivi.
        for mixDeck in decks where mixDeck.phaseNudge != 0 && !(active && mixDeck.isSynced) {
            mixDeck.phaseNudge = 0
            mixDeck.applySpeed()
        }
    }

    /// Un pas du suivi, quatre fois par seconde : la platine qui suit accélère ou freine à peine (2 % au plus,
    /// la hauteur ne bouge pas à l'oreille) pour rester sur les temps du maître. Elle ne saute jamais.
    /// Le suivi s'efface sous la main, pendant un coup de pouce ou une écoute au cue.
    private func track() {
        guard let follower = decks.first(where: \.isSynced) else { return }
        var nudge = 0.0
        if !decks.contains(where: { $0.isScratching || $0.bend != 0 || $0.isCuePreviewing }),
           let followerSide = side(follower), let masterSide = side(other(follower)) {
            nudge = sync.track(follower: followerSide, master: masterSide, factor: follower.syncFactor)
            if Self.traces, let lag = sync.lag(follower: followerSide, master: masterSide, factor: follower.syncFactor) {
                trace(String(format: "écart %+.1f ms, correction %+.2f %%, décalage gardé %+.3f temps", lag * 1000, nudge * 100, sync.offset))
            }
        }
        if nudge != follower.phaseNudge {
            follower.phaseNudge = nudge
            follower.applySpeed()
        }
    }

    /// Pour vérifier le calage sur de vrais morceaux : lancée avec `-mixSyncTrace YES`, l'app écrit l'écart
    /// entre les deux platines à chaque pas du suivi (sortie d'erreur).
    private static let traces = UserDefaults.standard.bool(forKey: "mixSyncTrace")

    private func trace(_ message: @autoclosure () -> String) {
        if Self.traces { FileHandle.standardError.write(Data("Sync : \(message())\n".utf8)) }
    }

    // MARK: - Grille

    /// Décale la grille d'une platine de `seconds`, pour la caler à l'oreille. La grille devient régulière,
    /// posée sur le début de mesure le plus proche de la tête de lecture ; elle est gardée dans le catalogue,
    /// et c'est elle que Sync aligne ensuite.
    func shiftGrid(_ mixDeck: MixDeck, by seconds: Double) {
        guard let beats = mixDeck.beats else { return }
        saveGrid(BeatGrid.downbeat(at: beats.downbeatTime(near: mixDeck.position) + seconds, bpm: 60 / beats.beat), of: mixDeck)
    }

    /// Le premier temps d'une mesure est là où joue la platine. À moins d'un huitième de temps d'un temps déjà
    /// trouvé, c'est ce temps qui devient le premier : la grille ne bouge pas pour quelques millisecondes d'écart.
    func setDownbeatHere(_ mixDeck: MixDeck) {
        guard let bpm = mixDeck.bpm else { return }
        var time = mixDeck.position
        if let beats = mixDeck.beats {
            let nearest = beats.time(near: time, phase: 0)
            if abs(nearest - time) < beats.beat / 8 { time = nearest }
        }
        // Au tempo des temps affichés (celui mesuré dans le son quand il y en a un), pas à celui du catalogue.
        saveGrid(BeatGrid.downbeat(at: time, bpm: mixDeck.beats.map { 60 / $0.beat } ?? bpm), of: mixDeck)
    }

    private func saveGrid(_ grid: BeatGrid, of mixDeck: MixDeck) {
        mixDeck.grid = grid
        mixDeck.gridEdited = true
        updateBeats(mixDeck)
        mixDeck.positionVersion += 1
        if let row = mixDeck.row { try? catalog.setGrid(grid, row: row) }
    }

    // MARK: - Volumes

    private func applyCrossfader() {
        let gains = MixMath.crossfaderGains(crossfader)
        decks[0].crossfaderGain = gains.a
        decks[1].crossfaderGain = gains.b
    }
}

extension Timer {
    /// Une horloge qui tourne aussi pendant qu'on tient un curseur ou un bouton : les minuteries ordinaires
    /// s'arrêtent tant que la souris glisse (mode « suivi des événements » de macOS), et tout l'affichage se figeait.
    static func common(every interval: TimeInterval, repeats: Bool, block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
