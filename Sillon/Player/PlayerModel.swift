import AppKit
import MediaPlayer
import Observation
import SillonCore

/// Le lecteur : ce qui joue, la file d'attente et les commandes de lecture.
@Observable
final class PlayerModel {
    private let catalog: Catalog
    private let artwork: ArtworkStore
    /// La bibliothèque : elle sait où sont les fichiers, et doit apprendre qu'un compteur a changé.
    @ObservationIgnored weak var library: LibraryModel?

    /// Appelé quand le lecteur se met à jouer : le mini mix s'arrête, il n'y a qu'une sortie.
    @ObservationIgnored var onStartPlaying: (() -> Void)?

    /// Le moteur audio n'est créé qu'à la première lecture : rien à payer tant qu'on n'écoute pas.
    @ObservationIgnored private var engine: AudioEngine?
    @ObservationIgnored private var deck: Deck?

    private(set) var queue = PlayQueue()
    /// Le morceau chargé dans le lecteur, `nil` si le lecteur est vide.
    private(set) var current: Track?
    private(set) var isPlaying = false
    private(set) var cover: NSImage?
    /// La forme d'onde du morceau en cours, s'il a été analysé.
    private(set) var waveform: Waveform?
    /// Change quand la position saute (nouveau morceau, déplacement), pour redessiner la barre même en pause.
    private(set) var positionVersion = 0

    // MARK: Visualiseur

    /// Le style choisi, retenu d'un lancement à l'autre.
    var visualizerStyle = VisualizerStyle(rawValue: UserDefaults.standard.string(forKey: "visualizerStyle") ?? "") ?? .plasma {
        didSet { UserDefaults.standard.set(visualizerStyle.rawValue, forKey: "visualizerStyle") }
    }
    /// La fenêtre du visualiseur est ouverte.
    var isVisualizerWindowOpen = false
    /// Une platine du mixeur joue : le visualiseur s'anime aussi pour elle (même sortie, même mesure du son).
    var isMixPlaying = false
    /// La fenêtre du visualiseur doit passer en plein écran dès qu'elle s'ouvre (bouton du mini visualiseur).
    @ObservationIgnored var opensVisualizerFullScreen = false
    /// Le petit visualiseur en bas de la colonne de gauche.
    var showsMiniVisualizer = UserDefaults.standard.object(forKey: "miniVisualizer") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsMiniVisualizer, forKey: "miniVisualizer") }
    }
    /// Le son qui sort à l'instant, pour le visualiseur.
    func spectrum() -> AudioSpectrum {
        engine?.spectrum ?? .silent
    }

    /// Le morceau en cours tel que le catalogue le connaît (format, BPM, tonalité), pour le panneau de l'égaliseur.
    func currentStoredTrack() -> StoredTrack? {
        currentRow.flatMap { try? catalog.tracks(rows: [$0])[$0] }
    }

    // MARK: Égaliseur

    /// La position des potards LOW, MID et HI, de 0 (coupé) à 1 ; 0,5 ne change rien.
    /// Comme sur une table, on repart à plat à chaque lancement.
    var eqPositions: [Float] = Array(repeating: 0.5, count: EQBand.allCases.count) {
        didSet { applyEqualizer() }
    }

    var isEqualizerFlat: Bool { eqPositions.allSatisfy { $0 == 0.5 } }

    /// Le panneau de l'égaliseur est ouvert au-dessus du lecteur ; il reste ouvert jusqu'à ce qu'on le ferme.
    var isEqualizerShown = UserDefaults.standard.bool(forKey: "equalizerShown") {
        didSet { UserDefaults.standard.set(isEqualizerShown, forKey: "equalizerShown") }
    }

    func resetEqualizer() {
        eqPositions = Array(repeating: 0.5, count: EQBand.allCases.count)
    }

    private func applyEqualizer() {
        guard let deck else { return }
        for band in EQBand.allCases { deck.setGain(EQKnob.gain(at: eqPositions[band.rawValue]), for: band) }
    }

    /// Volume de 0 à 1, retenu d'un lancement à l'autre.
    var volume: Float = UserDefaults.standard.object(forKey: "volume") == nil ? 1 : UserDefaults.standard.float(forKey: "volume") {
        didSet {
            engine?.volume = volume
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }

    /// Lecture aléatoire, retenue d'un lancement à l'autre.
    var isShuffled = UserDefaults.standard.bool(forKey: "shuffle") {
        didSet {
            queue.setShuffled(isShuffled)
            UserDefaults.standard.set(isShuffled, forKey: "shuffle")
        }
    }

    /// Répétition (rien, toute la file, un morceau), retenue d'un lancement à l'autre.
    var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .off {
        didSet {
            queue.repeatMode = repeatMode
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
        }
    }

    /// Passe à la répétition suivante : rien, toute la file, un morceau.
    func cycleRepeatMode() {
        repeatMode = switch repeatMode {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    /// Une file vide qui porte les réglages d'aléatoire et de répétition.
    private func makeQueue() -> PlayQueue {
        var queue = PlayQueue()
        queue.setShuffled(isShuffled)
        queue.repeatMode = repeatMode
        return queue
    }

    init(catalog: Catalog, artwork: ArtworkStore) {
        self.catalog = catalog
        self.artwork = artwork

        // La barre d'espace met en pause ou relance quand on est dans une liste. Un tableau
        // garde les touches sans modificateur pour lui : le raccourci du menu n'y arrive pas.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, current != nil, event.charactersIgnoringModifiers == " ",
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  NSApp.keyWindow?.firstResponder is NSTableView else { return event }
            togglePlayPause()
            return nil
        }
        listenToMediaKeys()
    }

    /// Le numéro de ligne (dans le catalogue) du morceau chargé.
    var currentRow: Int64? { current == nil ? nil : queue.current }
    var position: TimeInterval { deck?.position ?? 0 }
    var duration: TimeInterval { deck?.duration ?? 0 }

    // MARK: - Commandes

    /// Lit la liste `rows` à partir de son morceau `index` : la suite de la liste devient la file d'attente.
    func play(_ rows: [Int64], at index: Int) {
        var newQueue = makeQueue()
        newQueue.start(rows, at: index)
        // Un morceau grisé ne se lit pas, et ne coupe pas ce qui joue.
        guard let row = newQueue.current, load(row) else { return NSSound.beep() }
        queue = newQueue
        resume()
    }

    /// Lit la liste dans un ordre aléatoire : l'aléatoire s'allume, et le premier morceau est tiré au sort.
    func playShuffled(_ rows: [Int64]) {
        guard let index = rows.indices.randomElement() else { return }
        isShuffled = true
        play(rows, at: index)
    }

    func togglePlayPause() {
        guard current != nil else { return }
        if isPlaying {
            deck?.pause()
            isPlaying = false
            updateNowPlaying()
        } else {
            resume()
        }
    }

    func next() {
        guard let row = currentRow else { return }
        // Même règle qu'iTunes : passer un morceau entre 2 et 20 secondes compte comme un saut.
        if (2...20).contains(position) {
            try? catalog.recordSkip(row: row)
        }
        playFollowing()
    }

    func previous() {
        guard current != nil else { return }
        // Au-delà des premières secondes, « précédent » revient au début du morceau.
        if position <= 3 {
            while let row = queue.goBack() {
                if load(row) { return resume() }
            }
        }
        seek(to: 0)
    }

    func seek(to time: TimeInterval) {
        deck?.seek(to: time)
        positionVersion += 1
        updateNowPlaying()
    }

    func stop() {
        deck?.unload()
        queue = makeQueue()
        current = nil
        cover = nil
        waveform = nil
        isPlaying = false
        positionVersion += 1
        updateNowPlaying()
    }

    // MARK: - File d'attente

    /// « Lire ensuite » : ces morceaux passent juste après celui en cours.
    func playNext(_ rows: [Int64]) {
        queue.playNext(rows)
        startIfIdle()
    }

    func addToQueue(_ rows: [Int64]) {
        queue.append(rows)
        startIfIdle()
    }

    func removeUpcoming() {
        queue.removeUpcoming()
    }

    func moveUpcoming(from source: IndexSet, to destination: Int) {
        queue.moveUpcoming(from: source, to: destination)
    }

    func removeUpcoming(at offsets: IndexSet) {
        queue.removeUpcoming(at: offsets)
    }

    /// Passe directement au morceau placé `offset` rangs après le suivant.
    func jump(toUpcoming offset: Int) {
        for _ in 0..<offset { queue.advance() }
        playFollowing()
    }

    /// Les prochains morceaux de la file, pour l'affichage.
    func upcoming(limit: Int) -> [Track] {
        let rows = Array(queue.upcoming.prefix(limit))
        let tracks = (try? catalog.tracks(rows: rows)) ?? [:]
        return rows.compactMap { tracks[$0]?.track }
    }

    // MARK: - Rouages

    private func resume() {
        onStartPlaying?()
        deck?.play()
        isPlaying = true
        updateNowPlaying()
    }

    /// Une file qui vient de naître (rien ne jouait) démarre toute seule.
    private func startIfIdle() {
        guard current == nil, let row = queue.current else { return }
        if load(row) { resume() } else { playFollowing() }
    }

    /// Avance dans la file jusqu'au prochain morceau lisible ; s'il n'y en a plus, le lecteur se vide.
    /// `naturalEnd` : le morceau vient de finir tout seul (« répéter un morceau » le rejoue).
    private func playFollowing(naturalEnd: Bool = false) {
        // Aucun disque branché : inutile de parcourir toute la file.
        if library?.availableLocations.isEmpty == false {
            // « Tout répéter » reboucle : on s'arrête après un tour complet de morceaux illisibles.
            var attempts = queue.items.count
            var replaysSame = naturalEnd
            while attempts > 0, let row = queue.advance(naturalEnd: replaysSame) {
                if load(row) { return resume() }
                replaysSame = false
                attempts -= 1
            }
        }
        stop()
    }

    private func trackFinished() {
        if let row = currentRow {
            try? catalog.recordPlay(row: row)
            library?.countersChanged()
        }
        playFollowing(naturalEnd: true)
    }

    /// Relit la pochette du morceau en cours (elle vient peut-être d'être remplacée).
    func refreshCover() {
        guard let track = current, let row = currentRow, let stored = try? catalog.tracks(rows: [row])[row] else { return }
        loadCover(of: track, file: library?.url(for: stored.file))
    }

    /// Lit la pochette de `track` ; elle s'affiche si c'est encore lui qui joue quand elle arrive.
    private func loadCover(of track: Track, file url: URL?) {
        Task {
            let image = await artwork.image(for: track.id, file: url)
            if current?.id == track.id {
                cover = image
                updateNowPlaying()
            }
        }
    }

    /// Charge le morceau `row` dans la platine. Faux si son fichier est injoignable ou illisible.
    private func load(_ row: Int64) -> Bool {
        guard let stored = try? catalog.tracks(rows: [row])[row],
              let url = library?.url(for: stored.file) else { return false }
        do {
            try readyDeck().load(url)
        } catch {
            return false
        }
        isPlaying = false
        positionVersion += 1
        if current?.id != stored.track.id {
            cover = nil
            loadCover(of: stored.track, file: url)
        }
        current = stored.track
        // `row` plutôt que `currentRow` : quand on lance une liste, la file d'attente n'est remplacée qu'après.
        waveform = try? catalog.waveform(row: row)
        // Pas encore analysé : il passe devant les autres, pour que sa forme d'onde apparaisse vite.
        if waveform == nil { library?.analyzeNow(row) }
        return true
    }

    /// Relit la forme d'onde du morceau en cours (au chargement, ou quand son analyse vient de finir).
    func loadWaveform() {
        waveform = currentRow.flatMap { try? catalog.waveform(row: $0) }
    }

    // MARK: - Touches du clavier et centre de contrôle

    /// Les touches lecture / pause, suivant et précédent du clavier (et le centre de contrôle de
    /// macOS) pilotent Sillon quand c'est lui qui a joué en dernier.
    private func listenToMediaKeys() {
        let center = MPRemoteCommandCenter.shared()
        // macOS appelle ces fonctions sur un autre fil que celui de l'interface : elles ne font
        // que renvoyer la commande vers lui (`@Sendable`).
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (PlayerModel) -> Void) {
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        on(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        on(center.playCommand) { if !$0.isPlaying { $0.togglePlayPause() } }
        on(center.pauseCommand) { if $0.isPlaying { $0.togglePlayPause() } }
        on(center.nextTrackCommand) { $0.next() }
        on(center.previousTrackCommand) { $0.previous() }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: time) }
            return .success
        }
    }

    /// Dit à macOS ce qui joue : titre, artiste, pochette et position, pour le centre de contrôle.
    private func updateNowPlaying() {
        let info = MPNowPlayingInfoCenter.default()
        guard let current else {
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let artist = current.artist { values[MPMediaItemPropertyArtist] = artist }
        if let album = current.album { values[MPMediaItemPropertyAlbumTitle] = album }
        if let cover {
            // macOS demande la pochette depuis un autre fil (`@Sendable`).
            values[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { @Sendable _ in cover }
        }
        info.nowPlayingInfo = values
        info.playbackState = isPlaying ? .playing : .paused
    }

    /// Le moteur, partagé avec le mini mix : une seule sortie, un seul volume général, un seul visualiseur.
    func sharedEngine() -> AudioEngine {
        _ = readyDeck()
        return engine!
    }

    /// Une platine du mini mix se met à jouer : le lecteur se met en pause.
    func pauseForMix() {
        if isPlaying { togglePlayPause() }
    }

    private func readyDeck() -> Deck {
        if let deck { return deck }
        let engine = AudioEngine()
        engine.volume = volume
        let deck = engine.makeDeck()
        deck.onFinished = { [weak self] in self?.trackFinished() }
        self.engine = engine
        self.deck = deck
        applyEqualizer()
        // Mesuré dès la première lecture, visualiseur ouvert ou non : le spectrogramme de l'égaliseur montre
        // les dernières secondes dès qu'on l'ouvre. Le coût est infime, et nul à l'arrêt (le moteur ne tourne pas).
        engine.startMetering()
        return deck
    }
}
