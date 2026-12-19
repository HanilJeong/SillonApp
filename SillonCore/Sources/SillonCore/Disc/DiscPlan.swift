import AVFoundation
import Foundation

/// Un morceau à graver : sa fiche et son fichier (`nil` quand son disque n'est pas branché).
public struct DiscSource: Sendable {
    public var track: Track
    public var url: URL?

    public init(track: Track, url: URL?) {
        self.track = track
        self.url = url
    }
}

/// Les erreurs de la préparation d'un disque.
public enum DiscError: LocalizedError {
    case notEnoughSpace(needed: Int64, available: Int64)
    case noTrack
    case doesNotFit
    case tooManyTracks
    case deviceChanged

    public var errorDescription: String? {
        switch self {
        case .notEnoughSpace(let needed, let available):
            let format = ByteCountFormatter()
            return localized("Place insuffisante sur le disque pour préparer le CD : \(format.string(fromByteCount: needed)) nécessaires, \(format.string(fromByteCount: available)) disponibles.")
        case .noTrack: return localized("Aucun morceau à graver.")
        case .doesNotFit: return localized("Les morceaux ne tiennent pas sur le disque.")
        case .tooManyTracks: return localized("Un CD audio ne peut pas contenir plus de 99 pistes.")
        case .deviceChanged: return localized("Le graveur ou le disque a changé pendant la préparation : rien n'a été gravé.")
        }
    }
}

/// Les calculs en secteurs d'un CD : 75 secteurs par seconde, 588 images stéréo (2 352 octets) par secteur.
public enum DiscMath {
    public static let sectorsPerSecond = 75
    public static let framesPerSector = 588
    public static let bytesPerFrame = 4
    /// Un secteur de son : 588 images de 2 voies de 16 bits.
    public static let audioSectorBytes = 2352
    public static let sampleRate = 44_100.0
    /// Un secteur de données (CD de MP3).
    public static let dataSectorBytes = 2048
    /// La pause obligatoire avant la première piste : 2 s.
    public static let leadPauseSectors = 150
    /// Un CD audio (Red Book) a au plus 99 pistes.
    public static let maxAudioTracks = 99
    /// Un CD de 80 minutes, quand le disque inséré ne dit pas sa capacité.
    public static let defaultAudioCapacity = 80 * 60 * sectorsPerSecond
    /// Un CD de 700 Mo, quand le disque inséré ne dit pas sa capacité (en octets, 700 Mio : le plus prudent).
    public static let defaultDataCapacity: Int64 = 700 * 1024 * 1024
    /// De la place gardée pour les répertoires ISO 9660 et Joliet.
    public static let dataReserve: Int64 = 1024 * 1024

    /// Les secteurs qu'il faut pour `seconds` de son (arrondi vers le haut : un morceau n'est jamais coupé).
    public static func sectors(forSeconds seconds: Double) -> Int {
        guard seconds > 0 else { return 0 }
        return Int((seconds * Double(sectorsPerSecond)).rounded(.up))
    }

    /// Les secteurs qu'il faut pour `frames` images à 44,1 kHz.
    public static func sectors(forFrames frames: Int) -> Int {
        (frames + framesPerSector - 1) / framesPerSector
    }

    /// « 4:05 » ou « 1:02:03 » pour un nombre de secteurs.
    public static func text(sectors: Int) -> String {
        let seconds = Int((Double(max(sectors, 0)) / Double(sectorsPerSecond)).rounded())
        let (hours, minutes, rest) = (seconds / 3600, seconds % 3600 / 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// Le type de disque.
public enum DiscKind: String, Sendable, CaseIterable {
    /// Un CD audio (Red Book), lisible par toutes les platines CD.
    case audio
    /// Un CD de fichiers MP3 (ISO 9660 + Joliet) et sa playlist M3U.
    case mp3
}

/// Un morceau dans le plan : ce que le moteur en a calculé.
public struct DiscPlanEntry: Sendable, Identifiable {
    public var id: UUID { source.track.id }
    public var source: DiscSource
    /// Pour un CD audio, la durée en secteurs de son ; pour un CD de MP3, 0.
    public var sectors: Int
    /// Pour un CD de MP3, la taille estimée du fichier ; pour un CD audio, 0.
    public var bytes: Int64
    public var duration: TimeInterval
    /// Pourquoi ce morceau ne sera pas gravé (fichier absent ou illisible) ; `nil` s'il est gravable.
    public var problem: String?
    /// Faux quand le disque est plein avant la fin de ce morceau.
    public var fits = true

    public var isBurnable: Bool { problem == nil }
}

/// Le plan d'un disque : tout ce que la fenêtre montre. L'app n'affiche que ce que le moteur a calculé.
public struct DiscPlan: Sendable {
    public var kind: DiscKind
    /// Dans l'ordre de la playlist ; les illisibles y sont, marqués.
    public var entries: [DiscPlanEntry]
    /// 0 ou 2 secondes (CD audio seulement).
    public var gapSeconds: Int
    /// La capacité du disque, en secteurs (CD audio) ou en octets utiles (CD de MP3).
    public var capacity: Int64
    /// Vrai quand `capacity` vient du disque inséré, faux pour la valeur par défaut (80 min, 700 Mo).
    public var capacityIsReal: Bool

    public var burnable: [DiscPlanEntry] { entries.filter(\.isBurnable) }
    public var unreadable: [DiscPlanEntry] { entries.filter { !$0.isBurnable } }
    public var doesNotFit: [DiscPlanEntry] { entries.filter { $0.isBurnable && !$0.fits } }

    /// Les secteurs que prend le disque audio : pause avant la première piste, morceaux, silences entre pistes.
    public var usedSectors: Int {
        let tracks = burnable.filter(\.fits)
        return Self.audioSectors(of: tracks.map(\.sectors), gapSeconds: gapSeconds)
    }

    /// Les octets que prend le disque de MP3.
    public var usedBytes: Int64 { burnable.filter(\.fits).reduce(0) { $0 + $1.bytes } }

    /// Le total de tout ce qui est gravable, tenir ou non (ce que la fenêtre écrit en face de la capacité).
    public var totalSectors: Int { Self.audioSectors(of: burnable.map(\.sectors), gapSeconds: gapSeconds) }
    public var totalBytes: Int64 { burnable.reduce(0) { $0 + $1.bytes } }

    /// Le temps restant (secteurs) ou la place restante (octets) ; négatif si tout ne tient pas.
    public var remaining: Int64 {
        kind == .audio ? capacity - Int64(totalSectors) : capacity - totalBytes
    }

    /// Vrai quand un CD audio aurait plus de 99 pistes (le CD de MP3 n'a pas cette limite).
    public var exceedsTrackLimit: Bool { kind == .audio && burnable.count > DiscMath.maxAudioTracks }

    /// Vrai quand quelque chose peut être gravé et que tout ce qui est gravable tient.
    public var canBurn: Bool { !burnable.isEmpty && doesNotFit.isEmpty && !exceedsTrackLimit }

    /// La place qu'il faut dans le dossier temporaire pour préparer le disque (les MP3 déjà prêts ne sont pas copiés).
    public var workspaceBytes: Int64 {
        let items = burnable.filter(\.fits)
        switch kind {
        case .audio: return items.reduce(0) { $0 + Int64($1.sectors) * Int64(DiscMath.audioSectorBytes) + 44 }
        case .mp3: return items.filter { $0.source.url?.pathExtension.lowercased() != "mp3" }.reduce(0) { $0 + $1.bytes }
        }
    }

    static func audioSectors(of tracks: [Int], gapSeconds: Int) -> Int {
        guard !tracks.isEmpty else { return 0 }
        // La première piste a toujours sa pause de 2 s ; les autres, le silence choisi.
        return DiscMath.leadPauseSectors + tracks.reduce(0, +) + (tracks.count - 1) * gapSeconds * DiscMath.sectorsPerSecond
    }
}

/// Calcule le plan d'un disque.
public enum DiscPlanner {
    /// Le plan d'un CD audio. `capacitySectors` : la capacité réelle du disque inséré, `nil` pour 80 minutes.
    /// La durée vient du fichier lui-même (celle de la fiche est une estimation) ; un fichier absent ou que
    /// personne ne sait lire est signalé, jamais passé sous silence.
    public static func audioPlan(sources: [DiscSource], gapSeconds: Int, capacitySectors: Int? = nil) -> DiscPlan {
        var entries = sources.map { source -> DiscPlanEntry in
            var entry = DiscPlanEntry(source: source, sectors: 0, bytes: 0, duration: 0)
            guard let url = source.url else {
                entry.problem = localized("Fichier introuvable : son disque n'est pas branché.")
                return entry
            }
            guard let file = try? SoundFile(forReading: url), file.length > 0, file.processingFormat.sampleRate > 0 else {
                entry.problem = localized("Fichier illisible.")
                return entry
            }
            entry.duration = Double(file.length) / file.processingFormat.sampleRate
            entry.sectors = DiscMath.sectors(forSeconds: entry.duration)
            return entry
        }
        let capacity = capacitySectors ?? DiscMath.defaultAudioCapacity
        markFitting(&entries, capacity: Int64(capacity)) { entry, running, isFirst in
            running + Int64(entry.sectors) + (isFirst ? Int64(DiscMath.leadPauseSectors) : Int64(gapSeconds * DiscMath.sectorsPerSecond))
        }
        return DiscPlan(kind: .audio, entries: entries, gapSeconds: gapSeconds, capacity: Int64(capacity), capacityIsReal: capacitySectors != nil)
    }

    /// Le plan d'un CD de MP3. `capacityBytes` : la capacité réelle du disque inséré, `nil` pour 700 Mo.
    /// La taille d'un fichier MP3 est la sienne ; celle d'un autre format est estimée à 320 kbit/s.
    public static func mp3Plan(sources: [DiscSource], capacityBytes: Int64? = nil) -> DiscPlan {
        var entries = sources.map { source -> DiscPlanEntry in
            var entry = DiscPlanEntry(source: source, sectors: 0, bytes: 0, duration: source.track.duration ?? 0)
            guard let url = source.url else {
                entry.problem = localized("Fichier introuvable : son disque n'est pas branché.")
                return entry
            }
            if url.pathExtension.lowercased() == "mp3" {
                guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                    entry.problem = localized("Fichier illisible.")
                    return entry
                }
                entry.bytes = Int64(size)
            } else {
                guard let file = try? SoundFile(forReading: url), file.length > 0, file.processingFormat.sampleRate > 0 else {
                    entry.problem = localized("Fichier illisible.")
                    return entry
                }
                entry.duration = Double(file.length) / file.processingFormat.sampleRate
                entry.bytes = mp3Bytes(forSeconds: entry.duration)
            }
            return entry
        }
        let usable = max((capacityBytes ?? DiscMath.defaultDataCapacity) - DiscMath.dataReserve, 0)
        // Les noms de fichiers et la playlist M3U sont comptés pour peu : la réserve les couvre.
        markFitting(&entries, capacity: usable) { entry, running, _ in running + entry.bytes }
        return DiscPlan(kind: .mp3, entries: entries, gapSeconds: 0, capacity: usable, capacityIsReal: capacityBytes != nil)
    }

    /// 320 kbit/s : 40 000 octets par seconde.
    public static func mp3Bytes(forSeconds seconds: Double) -> Int64 {
        Int64((seconds * 40_000).rounded(.up))
    }

    /// Marque les morceaux qui ne tiennent pas : le premier qui dépasse, et tous ceux d'après (l'ordre compte).
    private static func markFitting(_ entries: inout [DiscPlanEntry], capacity: Int64,
                                    add: (DiscPlanEntry, Int64, Bool) -> Int64) {
        var running: Int64 = 0
        var full = false
        var isFirst = true
        for index in entries.indices where entries[index].isBurnable {
            let next = add(entries[index], running, isFirst)
            isFirst = false
            if full || next > capacity {
                full = true
                entries[index].fits = false
            } else {
                running = next
            }
        }
    }
}
