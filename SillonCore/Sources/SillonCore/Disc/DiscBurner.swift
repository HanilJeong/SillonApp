import DiscRecording
import Foundation
import Observation

/// Un graveur de CD branché et l'état du disque qu'il contient.
public struct BurnerInfo: Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var canWriteCD: Bool
    public var canWriteCDText: Bool
    public var hasMedia: Bool
    public var isBlank: Bool
    /// Vrai quand le disque inséré est un CD (CD-R ou CD-RW), pas un DVD.
    public var isCD: Bool
    /// La place libre du disque, en secteurs (de 2 352 octets en audio, 2 048 en données) ; `nil` si inconnue.
    public var freeSectors: Int?
    /// Les vitesses permises, en « x » (1x = 150 Ko/s), de la plus lente à la plus rapide.
    public var speeds: [Int]

    /// Vrai quand un CD vierge est prêt à recevoir la gravure.
    public var isReady: Bool { canWriteCD && hasMedia && isBlank && isCD }
}

/// Les réglages d'une gravure.
public struct BurnOptions: Sendable {
    /// La vitesse en « x » ; `nil` pour la plus rapide que permettent le graveur et le disque.
    public var speed: Int?
    public var verify: Bool
    public var ejectAtEnd: Bool
    /// Le CD-Text à écrire (CD audio) ; `nil` pour ne pas en écrire.
    public var cdText: DiscCDText?

    public init(speed: Int? = nil, verify: Bool = true, ejectAtEnd: Bool = true, cdText: DiscCDText? = nil) {
        self.speed = speed
        self.verify = verify
        self.ejectAtEnd = ejectAtEnd
        self.cdText = cdText
    }
}

/// Où en est la gravure.
public enum BurnPhase: Sendable, Equatable {
    case idle
    case preparing
    case writing(fraction: Double)
    case verifying(fraction: Double)
    case finishing
    case done
    case cancelled
    case failed(String)

    public var isRunning: Bool {
        switch self {
        case .preparing, .writing, .verifying, .finishing: true
        case .idle, .done, .cancelled, .failed: false
        }
    }
}

/// La couche DiscRecording : trouve les graveurs, lit l'état du disque, grave, suit la progression, annule.
/// Tout se passe sur le fil principal (les rappels de DiscRecording arrivent par la boucle d'exécution principale).
///
/// Cette couche n'a jamais tourné avec un vrai graveur : chaque point à essayer est marqué
/// « À vérifier avec un graveur ».
@MainActor @Observable
public final class DiscBurner: NSObject {
    public private(set) var burners: [BurnerInfo] = []
    public var selectedID: String?
    public private(set) var phase = BurnPhase.idle

    @ObservationIgnored private var devices: [String: DRDevice] = [:]
    @ObservationIgnored private var burn: DRBurn?
    @ObservationIgnored private var isCancelling = false
    @ObservationIgnored private var onFinish: (() -> Void)?
    @ObservationIgnored private var isObserving = false

    public var selected: BurnerInfo? { burners.first { $0.id == selectedID } ?? burners.first }

    public override init() {
        super.init()
    }

    // MARK: Graveurs et disque

    /// Commence à suivre les graveurs (branchement, disque inséré ou retiré) et lit leur état.
    public func start() {
        if !isObserving {
            isObserving = true
            // À vérifier avec un graveur : les trois notifications arrivent bien sur le fil principal.
            let center = DRNotificationCenter.currentRunLoop()
            for name in [NSNotification.Name.DRDeviceAppeared, .DRDeviceDisappeared, .DRDeviceStatusChanged] {
                center?.addObserver(self, selector: #selector(devicesChanged(_:)), name: name.rawValue, object: nil)
            }
        }
        refresh()
    }

    /// Arrête de suivre les graveurs (à la fermeture de la fenêtre).
    public func stop() {
        guard isObserving, !phase.isRunning else { return }
        isObserving = false
        let center = DRNotificationCenter.currentRunLoop()
        for name in [NSNotification.Name.DRDeviceAppeared, .DRDeviceDisappeared, .DRDeviceStatusChanged] {
            center?.removeObserver(self, name: name.rawValue, object: nil)
        }
    }

    @objc private func devicesChanged(_ notification: Notification) {
        refresh()
    }

    /// Relit la liste des graveurs de CD et l'état de leur disque.
    public func refresh() {
        var found: [String: DRDevice] = [:]
        var infos: [BurnerInfo] = []
        for case let device as DRDevice in DRDevice.devices() ?? [] where device.isValid() {
            let info = Self.info(of: device)
            found[info.id] = device
            infos.append(info)
        }
        devices = found
        burners = infos.filter(\.canWriteCD)
        if selectedID == nil || !burners.contains(where: { $0.id == selectedID }) { selectedID = burners.first?.id }
    }

    private static func info(of device: DRDevice) -> BurnerInfo {
        let deviceInfo = device.info() as? [String: Any] ?? [:]
        let capabilities = deviceInfo[DRDeviceWriteCapabilitiesKey] as? [String: Any] ?? [:]
        let status = device.status() as? [String: Any] ?? [:]
        let media = status[DRDeviceMediaInfoKey] as? [String: Any] ?? [:]
        let hasMedia = (status[DRDeviceMediaStateKey] as? String) == DRDeviceMediaStateMediaPresent
        // Un secteur de CD : 1x = 150 Ko/s ; DiscRecording donne les vitesses en Ko/s.
        let speeds = ((status[DRDeviceBurnSpeedsKey] as? [NSNumber]) ?? []).map { Int(($0.doubleValue / Double(DRDeviceBurnSpeedCD1x)).rounded()) }
        return BurnerInfo(
            id: (deviceInfo[DRDeviceIORegistryEntryPathKey] as? String) ?? device.displayName() ?? "graveur",
            name: device.displayName() ?? String(localized: "Graveur", bundle: engineBundle),
            canWriteCD: device.writesCD(),
            canWriteCDText: (capabilities[DRDeviceCanWriteCDTextKey] as? Bool) ?? false,
            hasMedia: hasMedia,
            isBlank: (media[DRDeviceMediaIsBlankKey] as? Bool) ?? false,
            isCD: (media[DRDeviceMediaClassKey] as? String) == DRDeviceMediaClassCD,
            freeSectors: (media[DRDeviceMediaBlocksFreeKey] as? NSNumber)?.intValue,
            speeds: Array(Set(speeds)).sorted())
    }

    // MARK: Gravure

    /// Grave un CD audio : une piste par morceau préparé. `onFinish` est appelé une seule fois, quoi qu'il arrive
    /// (sert à supprimer le dossier temporaire).
    public func burnAudio(_ disc: DiscAudioPreparer.PreparedDisc, options: BurnOptions, onFinish: @escaping () -> Void) {
        // Dernière vérification : un CD audio a au plus 99 pistes.
        guard disc.tracks.count <= DiscMath.maxAudioTracks else { return refuse(onFinish) }
        let tracks = disc.tracks.enumerated().compactMap { index, prepared -> DRTrack? in
            // DiscRecording lit le WAV (16 bits, 44,1 kHz, stéréo, petit-boutiste) et le met au format Red Book.
            // À vérifier avec un graveur : la piste produite pour un WAV de secteurs entiers n'a ni trou ni clic.
            guard let track = DRTrack(forAudioFile: prepared.file.path) else { return nil }
            var properties = track.properties() as? [String: Any] ?? [:]
            // La première piste a toujours sa pause de 2 s ; les autres, le silence choisi (0 ou 2 s).
            let gap = index == 0 ? DiscMath.leadPauseSectors : disc.gapSeconds * DiscMath.sectorsPerSecond
            properties[DRPreGapLengthKey] = NSNumber(value: gap)
            // À vérifier avec un graveur : un graveur qui refuse une pause de 0 en prendrait une autre, sans le dire
            // (DRPreGapIsRequiredKey à true ferait échouer la gravure à la place).
            track.setProperties(properties)
            return track
        }
        // Une piste que DiscRecording refuse : mieux vaut ne rien graver qu'un CD incomplet.
        guard tracks.count == disc.tracks.count else { return refuse(onFinish) }
        var extra: [String: Any] = [:]
        if let text = options.cdText, selected?.canWriteCDText == true, let block = Self.cdTextBlock(from: text) {
            extra[DRCDTextKey] = block
            // Le CD-Text s'écrit en « disc-at-once » : le mode piste par piste ne sait pas le faire.
            // À vérifier avec un graveur : le CD-Text s'affiche sur une platine ou une chaîne qui le lit.
            extra[DRBurnStrategyKey] = [DRBurnStrategyCDSAO]
            extra[DRBurnStrategyIsRequiredKey] = true
        }
        start(layout: tracks, options: options, extra: extra, onFinish: onFinish)
    }

    /// Grave un CD de MP3 : un volume ISO 9660 + Joliet avec les fichiers numérotés et la playlist.
    public func burnMP3(_ disc: DiscMP3Preparer.PreparedDisc, volumeName: String, options: BurnOptions, onFinish: @escaping () -> Void) {
        guard let root = DRFolder(name: volumeName) else { return refuse(onFinish) }
        func add(_ file: URL, joliet: String, iso: String) {
            guard let item = DRFile(path: file.path) else { return }
            item.setBaseName(joliet)
            item.setSpecificName(iso, forFilesystem: DRISO9660)
            item.setSpecificName(joliet, forFilesystem: DRJoliet)
            root.addChild(item)
        }
        for file in disc.files { add(file.file, joliet: file.jolietName, iso: file.isoName) }
        add(disc.playlist, joliet: disc.playlistJolietName, iso: disc.playlistISOName)
        // ISO 9660 (noms courts) et Joliet (noms longs), sans HFS+ ni UDF : ce que lisent les autoradios.
        // À vérifier avec un graveur : le disque se lit sur un Mac, un PC, un autoradio.
        root.setExplicitFilesystemMask(DRFilesystemInclusionMask(DRFilesystemInclusionMaskISO9660 | DRFilesystemInclusionMaskJoliet))
        guard let track = DRTrack(forRootFolder: root) else { return refuse(onFinish) }
        start(layout: track, options: options, extra: [:], onFinish: onFinish)
    }

    /// DiscRecording n'a pas voulu d'une piste ou du volume : rien n'est gravé, et la fenêtre le dit.
    private func refuse(_ onFinish: () -> Void) {
        phase = .failed(String(localized: "La gravure a échoué.", bundle: engineBundle))
        onFinish()
    }

    /// Le bloc de CD-Text de DiscRecording : l'indice 0 est le disque, puis une entrée par piste.
    static func cdTextBlock(from text: DiscCDText) -> DRCDTextBlock? {
        // Langue inconnue (chaîne vide), jeu de caractères ISO 8859-1 : celui qu'a préparé `DiscCDText`.
        guard let block = DRCDTextBlock(language: "", encoding: String.Encoding.isoLatin1.rawValue) else { return nil }
        func dictionary(_ entry: DiscCDText.Entry) -> [String: Any] {
            var result: [String: Any] = [DRCDTextTitleKey: entry.title]
            if !entry.performer.isEmpty { result[DRCDTextPerformerKey] = entry.performer }
            return result
        }
        block.setTrackDictionaries(([text.disc] + text.tracks).map(dictionary))
        return block
    }

    private func start(layout: Any, options: BurnOptions, extra: [String: Any], onFinish: @escaping () -> Void) {
        guard !phase.isRunning, let burner = selected, let device = devices[burner.id] else {
            onFinish()
            return
        }
        // À vérifier avec un graveur : le nom des vitesses (« x ») et le choix de la plus rapide.
        let requested = options.speed.map { Float($0) * DRDeviceBurnSpeedCD1x } ?? DRDeviceBurnSpeedMax
        var properties: [String: Any] = [
            DRBurnRequestedSpeedKey: requested,
            DRBurnVerifyDiscKey: options.verify,
            DRBurnCompletionActionKey: options.ejectAtEnd ? DRBurnCompletionActionEject : DRBurnCompletionActionMount,
            DRBurnUnderrunProtectionKey: true,
            // Disque fermé : un CD audio non finalisé ne se lit pas sur une platine.
            DRBurnAppendableKey: false,
        ]
        properties.merge(extra) { _, new in new }

        guard let burn = DRBurn(device: device) else {
            onFinish()
            return
        }
        burn.setProperties(properties)
        self.burn = burn
        self.onFinish = onFinish
        isCancelling = false
        phase = .preparing
        DRNotificationCenter.currentRunLoop()?.addObserver(self, selector: #selector(burnChanged(_:)),
                                                                 name: NSNotification.Name.DRBurnStatusChanged.rawValue, object: burn)
        burn.writeLayout(layout)
    }

    /// Interrompt la gravure en cours. Le disque est perdu, mais il n'y a rien d'autre à défaire.
    public func cancel() {
        guard phase.isRunning, let burn else { return }
        isCancelling = true
        burn.abort()
    }

    @objc private func burnChanged(_ notification: Notification) {
        guard let burn, let status = burn.status() as? [String: Any] else { return }
        let state = status[DRStatusStateKey] as? String
        let fraction = (status[DRStatusPercentCompleteKey] as? NSNumber)?.doubleValue ?? 0
        switch state {
        case DRStatusStateNone, DRStatusStatePreparing, DRStatusStateSessionOpen, DRStatusStateTrackOpen:
            phase = .preparing
        case DRStatusStateTrackWrite:
            phase = .writing(fraction: fraction)
        case DRStatusStateVerifying:
            phase = .verifying(fraction: fraction)
        case DRStatusStateTrackClose, DRStatusStateSessionClose, DRStatusStateFinishing:
            phase = .finishing
        case DRStatusStateDone:
            finish(.done)
        case DRStatusStateFailed:
            let error = status[DRErrorStatusKey] as? [String: Any]
            let text = (error?[DRErrorStatusErrorStringKey] as? String) ?? String(localized: "La gravure a échoué.", bundle: engineBundle)
            finish(isCancelling ? .cancelled : .failed(text))
        default:
            break
        }
    }

    private func finish(_ result: BurnPhase) {
        phase = result
        if let burn {
            DRNotificationCenter.currentRunLoop()?.removeObserver(self, name: NSNotification.Name.DRBurnStatusChanged.rawValue, object: burn)
        }
        burn = nil
        let callback = onFinish
        onFinish = nil
        callback?()
        refresh()
    }

    /// Remet la fenêtre à zéro après une gravure terminée, annulée ou échouée.
    public func resetPhase() {
        if !phase.isRunning { phase = .idle }
    }
}
