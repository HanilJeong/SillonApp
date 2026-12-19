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
    /// Le morceau confié d'avance à la platine pour suivre sans blanc (voir `prepareFollowing`), ou `nil`.
    /// `silenced` : trop tard pour le retirer quand « Arrêter après ce morceau » a été armé, son son a été rendu muet.
    @ObservationIgnored private var following: (row: Int64, url: URL, start: TimeInterval?, end: TimeInterval?, silenced: Bool)?

    private(set) var queue = PlayQueue()
    /// La playlist affichée quand la file a été lancée depuis sa liste : un morceau qu'on en retire quitte aussi la file.
    @ObservationIgnored private var queuePlaylist: Playlist.ID?
    /// Le morceau chargé dans le lecteur, `nil` si le lecteur est vide.
    private(set) var current: Track?
    private(set) var isPlaying = false
    private(set) var cover: NSImage?
    /// La forme d'onde du morceau en cours, s'il a été analysé : celle du passage joué, quand un début ou une fin sont choisis.
    private(set) var waveform: Waveform?
    /// Change quand la position saute (nouveau morceau, déplacement), pour redessiner la barre même en pause.
    private(set) var positionVersion = 0
    /// « Arrêter après ce morceau » (menu Commandes, clic droit sur le morceau en cours).
    private(set) var stopAfter = StopAfterTrack()

    // MARK: Visualiseur

    /// Le style choisi, retenu d'un lancement à l'autre.
    var visualizerStyle = VisualizerStyle(rawValue: UserDefaults.standard.string(forKey: "visualizerStyle") ?? "") ?? .plasma {
        didSet { UserDefaults.standard.set(visualizerStyle.rawValue, forKey: "visualizerStyle") }
    }
    /// La fenêtre du visualiseur est ouverte.
    var isVisualizerWindowOpen = false
    /// La fenêtre du mini lecteur est ouverte : le mini visualiseur de la colonne de gauche se cache alors.
    var isMiniPlayerOpen = false
    /// Le mini lecteur a été ouvert parce que la fenêtre principale a été fermée pendant la lecture : le fermer la rouvre.
    @ObservationIgnored var miniPlayerReplacesMain = false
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

    // MARK: Égaliseur graphique

    /// L'égaliseur graphique à dix bandes (sa fenêtre, menu Présentation), retenu d'un lancement à l'autre.
    /// Il s'ajoute aux potards du dépliant, qui ne changent pas.
    var graphicEQ = PlayerModel.stored(GraphicEQSettings.self, key: "graphicEQ") ?? GraphicEQSettings(isOn: false) {
        didSet {
            deck?.setGraphicEQ(graphicEQ)
            PlayerModel.store(graphicEQ, key: "graphicEQ")
        }
    }
    /// Le préréglage choisi, tant qu'aucun curseur n'a bougé depuis (`nil` : réglage à la main).
    var graphicEQPreset = UserDefaults.standard.string(forKey: "graphicEQPreset") {
        didSet { UserDefaults.standard.set(graphicEQPreset, forKey: "graphicEQPreset") }
    }
    /// Les préréglages enregistrés par le propriétaire.
    var graphicEQPresets = PlayerModel.stored(GraphicEQUserPresets.self, key: "graphicEQPresets") ?? GraphicEQUserPresets() {
        didSet { PlayerModel.store(graphicEQPresets, key: "graphicEQPresets") }
    }

    /// Le pré-ampli qui s'applique vraiment : celui choisi, baissé de la plus forte hausse.
    var effectiveGraphicPreamp: Float {
        deck?.effectivePreamp(of: graphicEQ) ?? graphicEQ.effectivePreamp(sampleRate: 44_100)
    }

    private static func stored<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func store(_ value: some Encodable, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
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
            prepareFollowing()
        }
    }

    /// Répétition (rien, toute la file, un morceau), retenue d'un lancement à l'autre.
    var repeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .off {
        didSet {
            queue.repeatMode = repeatMode
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
            prepareFollowing()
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

        // La barre d'espace met en pause ou relance quand on est dans une liste (lecteur vide : lance la sélection). Un tableau
        // garde les touches sans modificateur pour lui : le raccourci du menu n'y arrive pas.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.charactersIgnoringModifiers == " ",
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  NSApp.keyWindow?.firstResponder is NSTableView, !TrackTableView.isTypingTitle(event) else { return event }
            if let library { library.playOrPause() } else { togglePlayPause() }
            return nil
        }
        listenToMediaKeys()
    }

    /// Le numéro de ligne (dans le catalogue) du morceau chargé.
    var currentRow: Int64? { current == nil ? nil : queue.current }
    /// La position et la durée du passage joué : avec un début et une fin choisis (fenêtre d'infos), la barre
    /// de temps et « À l'écoute » comptent depuis le début choisi, jusqu'à la fin choisie.
    var position: TimeInterval { deck.map { $0.position - $0.playStart } ?? 0 }
    var duration: TimeInterval { deck.map { $0.playEnd - $0.playStart } ?? 0 }

    // MARK: - Commandes

    /// Lit la liste `rows` à partir de son morceau `index` : la suite de la liste devient la file d'attente.
    func play(_ rows: [Int64], at index: Int) {
        stopAfter.trackChangedByHand()
        var newQueue = makeQueue()
        newQueue.start(rows, at: index)
        // Un morceau grisé ne se lit pas, et ne coupe pas ce qui joue.
        guard let row = newQueue.current else { return NSSound.beep() }
        guard load(row) else {
            NSSound.beep()
            // Grisé, son disque est débranché et ça se voit ; un fichier présent mais abîmé, non : on le dit.
            if let stored = try? catalog.tracks(rows: [row])[row], library?.url(for: stored.file) != nil {
                library?.notice = LibraryModel.Notice(title: String(localized: "Morceau illisible"),
                                                      message: String(localized: "Ce fichier ne se lit pas."))
            }
            return
        }
        queue = newQueue
        if case .playlist(let id) = library?.selection, library?.rows == rows { queuePlaylist = id } else { queuePlaylist = nil }
        resume()
    }

    /// La playlist `id` a perdu ces morceaux (une place par élément) : si la file vient d'elle, ils la quittent aussi.
    func playlistLost(_ rows: [Int64], from id: Playlist.ID) {
        guard id == queuePlaylist, !rows.isEmpty else { return }
        queue.removeFromSource(rows)
        prepareFollowing()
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
        stopAfter.trackChangedByHand()
        // Même règle qu'iTunes : passer un morceau entre 2 et 20 secondes compte comme un saut.
        if (2...20).contains(position) {
            try? catalog.recordSkip(row: row)
        }
        playFollowing()
    }

    func previous() {
        guard current != nil else { return }
        stopAfter.trackChangedByHand()
        // Au-delà des premières secondes, « précédent » revient au début du morceau.
        if position <= 3 {
            while let row = queue.goBack() {
                if load(row) { return resume() }
            }
        }
        seek(to: 0)
    }

    /// `time` : compté depuis le début du passage joué, comme `position`.
    func seek(to time: TimeInterval) {
        deck?.seek(to: time + (deck?.playStart ?? 0))
        positionVersion += 1
        // Déplacé tout au bout en pleine lecture : la platine n'a plus rien à jouer et ne signale pas de fin.
        // Le morceau est fini : on passe à la suite comme à sa fin, sans compter d'écoute.
        if isPlaying, let deck, !deck.isPlaying {
            return playFollowing(naturalEnd: true, starts: !stopAfter.trackFinished())
        }
        updateNowPlaying()
    }

    func stop() {
        stopAfter.trackChangedByHand()
        deck?.unload()
        following = nil
        queue = makeQueue()
        queuePlaylist = nil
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
        // Une file vide repart de ces morceaux seuls : elle ne vient plus d'aucune playlist.
        if queue.current == nil { queuePlaylist = nil }
        queue.playNext(rows)
        startIfIdle()
        prepareFollowing()
    }

    func addToQueue(_ rows: [Int64]) {
        // Une file vide repart de ces morceaux seuls : elle ne vient plus d'aucune playlist.
        if queue.current == nil { queuePlaylist = nil }
        queue.append(rows)
        startIfIdle()
        prepareFollowing()
    }

    func removeUpcoming() {
        queue.removeUpcoming()
        prepareFollowing()
    }

    func moveUpcoming(from source: IndexSet, to destination: Int) {
        queue.moveUpcoming(from: source, to: destination)
        prepareFollowing()
    }

    func removeUpcoming(at offsets: IndexSet) {
        queue.removeUpcoming(at: offsets)
        prepareFollowing()
    }

    /// Passe directement au morceau placé `offset` rangs après le suivant.
    func jump(toUpcoming offset: Int) {
        stopAfter.trackChangedByHand()
        for _ in 0..<offset { queue.advance() }
        playFollowing()
    }

    /// Les prochains morceaux de la file, pour l'affichage.
    func upcoming(limit: Int) -> [Track] {
        let rows = Array(queue.upcoming.prefix(limit))
        let tracks = (try? catalog.tracks(rows: rows)) ?? [:]
        return rows.compactMap { tracks[$0]?.track }
    }

    /// Arme ou désarme « Arrêter après ce morceau ». Sans morceau chargé, il n'y a rien à arrêter.
    func toggleStopAfterCurrent() {
        guard current != nil else { return }
        stopAfter.toggle()
        // Armé, le suivant se chargera en pause : rien à enchaîner. Désarmé, il se prépare de nouveau.
        prepareFollowing()
    }

    // MARK: - Rouages

    private func resume() {
        onStartPlaying?()
        deck?.play()
        isPlaying = true
        updateNowPlaying()
        prepareFollowing()
    }

    /// Une file qui vient de naître (rien ne jouait) démarre toute seule.
    private func startIfIdle() {
        guard current == nil, let row = queue.current else { return }
        if load(row) { resume() } else { playFollowing() }
    }

    /// Avance dans la file jusqu'au prochain morceau lisible ; s'il n'y en a plus, le lecteur se vide.
    /// `naturalEnd` : le morceau vient de finir tout seul (« répéter un morceau » le rejoue).
    /// `starts` faux : le suivant est seulement chargé, en pause à son début (« Arrêter après ce morceau »).
    private func playFollowing(naturalEnd: Bool = false, starts: Bool = true) {
        // Aucun disque branché : inutile de parcourir toute la file.
        if library?.availableLocations.isEmpty == false {
            // « Tout répéter » reboucle : on s'arrête après un tour complet de morceaux illisibles.
            var attempts = queue.items.count
            var replaysSame = naturalEnd
            while attempts > 0, let row = queue.advance(naturalEnd: replaysSame) {
                if load(row) {
                    guard starts else {
                        updateNowPlaying()
                        return prepareFollowing()
                    }
                    return resume()
                }
                replaysSame = false
                attempts -= 1
            }
        }
        stop()
    }

    private func trackFinished() {
        // Le morceau préparé n'a pas pris la suite (la platine l'a oublié) : il se charge comme d'habitude.
        following = nil
        if let row = currentRow {
            try? catalog.recordPlay(row: row)
            library?.countersChanged()
        }
        // « Arrêter après ce morceau » : le suivant attend, chargé, et la file reste entière (`stop` la viderait).
        // S'il n'y a pas de suivant, le lecteur se vide comme d'habitude.
        playFollowing(naturalEnd: true, starts: !stopAfter.trackFinished())
    }

    // MARK: - Lecture sans blanc

    /// Confie d'avance à la platine le morceau qui suivra une fin naturelle (répétition, aléatoire, « lire ensuite »
    /// et bout de la file compris), pour qu'elle l'enchaîne sans blanc s'il a le même format (`GaplessJoin`).
    /// Appelé à chaque départ et à chaque changement de ce qui suit : l'ancien est alors retiré, le nouveau préparé.
    /// Si le retrait arrive trop tard (le son de l'ancien est déjà programmé), il jouera : `trackChanged` remettra
    /// la file d'accord, comme si le changement avait été fait juste après le raccord.
    /// Aussi rappelé quand les infos d'un morceau changent : son début ou sa fin choisis font partie de ce qui est préparé.
    func prepareFollowing() {
        guard let deck else { return }
        let wanted = current == nil ? nil : queue.followingOnNaturalEnd(stopAfter: stopAfter).flatMap { row in
            (try? catalog.tracks(rows: [row])[row]).flatMap { stored in
                library?.url(for: stored.file).map { (row: row, url: $0, track: stored.track) }
            }
        }
        if let following, let wanted, following.row == wanted.row, following.url == wanted.url,
           following.start == wanted.track.startTime, following.end == wanted.track.stopTime { return }
        if following != nil {
            guard deck.cancelFollowing() else {
                // Trop tard pour le retirer : armé, « Arrêter après ce morceau » le rend muet (il ne s'entendra pas).
                if wanted == nil, stopAfter.isArmed, following?.silenced == false, deck.silenceFollowing() {
                    following?.silenced = true
                }
                return
            }
            following = nil
        }
        guard let wanted, deck.prepareFollowing(wanted.url, start: wanted.track.startTime, end: wanted.track.stopTime) else { return }
        following = (wanted.row, wanted.url, wanted.track.startTime, wanted.track.stopTime, false)
    }

    /// Le morceau préparé a pris la suite sans blanc : son premier échantillon vient de sortir. La file avance
    /// comme à une fin naturelle (compteur d'écoutes et dernière écoute du morceau fini), puis tout ce qui montre
    /// le morceau en cours le suit. Le son joue déjà : ni chargement, ni relance.
    private func trackChanged() {
        guard let joined = following else { return }
        following = nil
        // « Arrêter après ce morceau » armé trop tard pour retirer le suivant : il s'arrête dès son début, chargé en pause.
        // Avant tout travail de catalogue ou d'affichage, pour que le suivant ne s'entende pas plus que nécessaire.
        let stops = stopAfter.trackFinished()
        if stops || joined.silenced, let deck {
            deck.pause()
            deck.seek(to: deck.playStart)
            // Rendu muet puis « Arrêter après » désarmé : il repart de son début, après un court blanc.
            if stops { isPlaying = false } else { deck.play() }
        }
        if let row = currentRow {
            try? catalog.recordPlay(row: row)
            library?.countersChanged()
        }
        queue.advance(toJoined: joined.row)
        if let stored = try? catalog.tracks(rows: [joined.row])[joined.row] {
            show(stored, row: joined.row, url: joined.url)
        }
        positionVersion += 1
        updateNowPlaying()
        prepareFollowing()
    }

    /// Relit les infos du morceau en cours (titre, artiste… viennent peut-être d'être modifiés), sans le recharger.
    func refreshInfo() {
        guard let row = currentRow, let track = try? catalog.tracks(rows: [row])[row]?.track, track != current else { return }
        let boundsChanged = track.startTime != current?.startTime || track.stopTime != current?.stopTime
        current = track
        if boundsChanged { reloadBounds(of: row) }
        updateNowPlaying()
    }

    /// Le début ou la fin du morceau en cours viennent de changer (⌘I) : la platine les reprend tout de suite,
    /// en lecture ou en pause comme avant, au même endroit du fichier s'il est dans le nouveau passage (sinon à son début).
    private func reloadBounds(of row: Int64) {
        guard let filePosition = deck?.position else { return }
        let wasPlaying = isPlaying
        guard load(row), let deck else { return }
        if filePosition >= deck.playStart, filePosition < deck.playEnd { deck.seek(to: filePosition) }
        positionVersion += 1
        if wasPlaying { resume() } else { prepareFollowing() }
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
            // Le début et la fin choisis : seul le lecteur les suit ; la platine ignore des bornes impossibles.
            try readyDeck().load(url, start: stored.track.startTime, end: stored.track.stopTime)
        } catch {
            return false
        }
        // La platine a oublié le morceau préparé en chargeant celui-ci.
        following = nil
        isPlaying = false
        positionVersion += 1
        show(stored, row: row, url: url)
        return true
    }

    /// Montre `stored` comme morceau en cours : pochette, forme d'onde, ligne en surbrillance.
    private func show(_ stored: StoredTrack, row: Int64, url: URL) {
        if current?.id != stored.track.id {
            cover = nil
            loadCover(of: stored.track, file: url)
        }
        current = stored.track
        // `row` plutôt que `currentRow` : quand on lance une liste, la file d'attente n'est remplacée qu'après.
        waveform = playedPart(of: try? catalog.waveform(row: row))
        // Pas encore analysé : il passe devant les autres, pour que sa forme d'onde apparaisse vite.
        if waveform == nil { library?.analyzeNow(row) }
    }

    /// Relit la forme d'onde du morceau en cours (au chargement, ou quand son analyse vient de finir).
    func loadWaveform() {
        waveform = playedPart(of: currentRow.flatMap { try? catalog.waveform(row: $0) })
    }

    /// La partie de la forme d'onde que le lecteur joue (tout le morceau, sans début ni fin choisis).
    private func playedPart(of waveform: Waveform?) -> Waveform? {
        guard let waveform, let deck, deck.playRange != nil, deck.duration > 0 else { return waveform }
        return waveform.cropped(from: deck.playStart / deck.duration, to: deck.playEnd / deck.duration)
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
        deck.onTrackChanged = { [weak self] in self?.trackChanged() }
        self.engine = engine
        self.deck = deck
        applyEqualizer()
        deck.setGraphicEQ(graphicEQ)
        // Mesuré dès la première lecture, visualiseur ouvert ou non : le spectrogramme de l'égaliseur montre
        // les dernières secondes dès qu'on l'ouvre. Le coût est infime, et nul à l'arrêt (le moteur ne tourne pas).
        engine.startMetering()
        return deck
    }
}
