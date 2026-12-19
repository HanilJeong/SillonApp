import Foundation

/// Le bilan de santé d'un set : ce qui, dans une playlist, pourrait mal se passer sur un lecteur de la cabine.
/// Il signale seulement : il ne modifie, ne convertit et ne répare rien. Il ne dit jamais « prêt » : sans essai
/// sur le matériel, le mieux qu'il puisse dire est « aucun problème connu ».
public enum SetHealth {
    public enum Severity: Int, Comparable, Sendable {
        /// Le morceau ne passera pas, ou pas en entier.
        case blocking
        /// Le bilan ne peut pas trancher, ou le défaut gêne sans empêcher de jouer.
        case toCheck
        case information

        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    /// Les sortes de constats, dans l'ordre où le résumé les énumère.
    public enum Kind: Int, CaseIterable, Comparable, Sendable {
        case missingFile, unpluggedDisk, notAnalyzed, format, quality, bpm, hotCues, duplicate

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Finding: Hashable, Sendable {
        public var row: Int64
        /// Place du morceau dans la playlist, à partir de 1.
        public var position: Int
        public var title: String
        public var artist: String?
        public var kind: Kind
        public var severity: Severity
        /// La phrase du constat, dans la langue de l'app.
        public var message: String
    }

    public struct Report: Sendable {
        public var player: CDJProfile
        public var trackCount: Int
        /// Les constats, dans l'ordre de la playlist.
        public var findings: [Finding]
        /// Taille des fichiers présents (octets), comptés une fois même si le morceau est en double.
        public var sizeOnStick: Int64
        /// Les morceaux dont la taille manque dans la somme (fichier absent ou disque débranché).
        public var tracksWithoutSize: Int

        /// Les morceaux concernés, dans l'ordre de la playlist, sans répétition.
        public var affectedRows: [Int64] {
            var seen: Set<Int64> = []
            return findings.map(\.row).filter { seen.insert($0).inserted }
        }

        public func rows(of kind: Kind) -> [Int64] {
            var seen: Set<Int64> = []
            return findings.filter { $0.kind == kind }.map(\.row).filter { seen.insert($0).inserted }
        }

        /// Le nombre de morceaux touchés par chaque sorte de constat.
        public var counts: [Kind: Int] {
            Dictionary(uniqueKeysWithValues: Kind.allCases.compactMap { kind in
                let count = rows(of: kind).count
                return count > 0 ? (kind, count) : nil
            })
        }

        /// Rien à signaler, pas même une information.
        public var isClean: Bool { findings.isEmpty }

        /// « 124 morceaux, 3 problèmes de format, 1 fichier absent ».
        public var summary: String {
            var parts = [String(format: trackCount == 1 ? localized("%lld morceau") : localized("%lld morceaux"), trackCount)]
            let counts = self.counts
            for kind in Kind.allCases {
                guard let count = counts[kind] else { continue }
                parts.append(String(format: kind.summaryFormat(count), count))
            }
            return parts.joined(separator: ", ")
        }

        /// Le résumé de ces sortes de constat seulement (« 2 avec un défaut de qualité, 1 doublon »), ou `nil`
        /// quand aucune n'est trouvée.
        public func summary(of kinds: [Kind]) -> String? {
            let counts = self.counts
            let parts = kinds.compactMap { kind in counts[kind].map { String(format: kind.summaryFormat($0), $0) } }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }

        /// La phrase quand rien n'est trouvé : jamais une garantie.
        public static var nothingFoundText: String {
            localized("Aucun problème connu. Cela ne remplace pas un essai sur le matériel.")
        }
    }

    /// Fait le bilan de `rows` (une playlist, dans son ordre, un morceau pouvant y figurer deux fois).
    ///
    /// - Parameters:
    ///   - folders: les dossiers des emplacements joignables ; un morceau d'un autre emplacement est sur un disque débranché.
    ///   - hotCueCounts: le nombre de hot cues de chaque morceau, par numéro de ligne. Un morceau absent du dictionnaire
    ///     a un nombre inconnu : la règle des hot cues ne le signale pas.
    ///   - fileSize: la taille d'un fichier, `nil` s'il est absent. C'est tout ce que le bilan demande au disque.
    ///   - progress: le nombre de morceaux regardés, sur le total.
    public static func check(
        _ catalog: Catalog, rows: [Int64], player: CDJProfile.Model = .cdj2000, folders: [MusicLocation.ID: URL],
        hotCueCounts: [Int64: Int] = [:],
        fileSize: (URL) -> Int64? = { url in
            (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        },
        progress: (Int, Int) -> Void = { _, _ in }
    ) throws -> Report {
        var stored: [Int64: StoredTrack] = [:]
        let unique = Array(Set(rows))
        for start in stride(from: 0, to: unique.count, by: 500) {
            stored.merge(try catalog.tracks(rows: Array(unique[start..<min(start + 500, unique.count)]))) { $1 }
            progress(min(start + 500, unique.count), unique.count)
        }
        return check(rows: rows, stored: stored, player: player, folders: folders, hotCueCounts: hotCueCounts, fileSize: fileSize)
    }

    /// Le même bilan à partir de morceaux déjà lus (sans catalogue : pour les tests).
    static func check(
        rows: [Int64], stored: [Int64: StoredTrack], player: CDJProfile.Model, folders: [MusicLocation.ID: URL],
        hotCueCounts: [Int64: Int], fileSize: (URL) -> Int64?
    ) -> Report {
        let profile = CDJProfile.profile(for: player)
        var findings: [Finding] = []
        var firstPosition: [Int64: Int] = [:]
        var sizes: [Int64: Int64] = [:]
        var withoutSize: Set<Int64> = []

        for (index, row) in rows.enumerated() {
            let position = index + 1
            guard let item = stored[row] else { continue }
            func add(_ kind: Kind, _ severity: Severity, _ message: String) {
                findings.append(Finding(row: row, position: position, title: item.track.title, artist: item.track.artist,
                                        kind: kind, severity: severity, message: message))
            }
            if let first = firstPosition[row] {
                add(.duplicate, .information, String(format: localized("Déjà dans la playlist, en position %lld"), first))
                continue
            }
            firstPosition[row] = position

            // Le fichier : présent, absent, ou sur un disque qu'on ne voit pas (les deux ne se corrigent pas pareil).
            if let file = item.file {
                if let folder = folders[file.locationID] {
                    if let size = fileSize(folder.appending(path: file.path)) {
                        sizes[row] = size
                    } else {
                        withoutSize.insert(row)
                        add(.missingFile, .blocking, localized("Fichier absent du disque"))
                    }
                } else {
                    withoutSize.insert(row)
                    add(.unpluggedDisk, .blocking, localized("Disque non branché"))
                }
            } else {
                withoutSize.insert(row)
                add(.missingFile, .blocking, localized("Aucun fichier relié à ce morceau"))
            }

            // Format, fréquence et bits : connus d'après l'analyse, ou à défaut d'après l'extension du fichier.
            for (message, severity) in formatFindings(of: item, profile: profile) {
                add(.format, severity, message)
            }

            if let count = hotCueCounts[row], let limit = profile.hotCueLimit, count > limit {
                add(.hotCues, .toCheck, String(format: localized("%lld hot cues, le lecteur en a %lld"), count, limit))
            }

            guard item.isAnalyzed else {
                add(.notAnalyzed, .toCheck, localized("Pas encore analysé"))
                continue
            }
            for issue in item.qualityIssues {
                add(.quality, issue == .damaged ? .blocking : (issue == .lowBitRate || issue == .clipping ? .toCheck : .information),
                    String(format: localized("Contrôle qualité : %@"), issue.healthText))
            }
            // Un fichier illisible n'a pas de BPM : c'est déjà dit, inutile de le répéter.
            if item.isBPMDoubtful {
                add(.bpm, .toCheck, localized("BPM douteux"))
            } else if item.bpm == nil, !item.qualityIssues.contains(.damaged) {
                add(.bpm, .toCheck, localized("Pas de BPM"))
            }
        }
        return Report(player: profile, trackCount: rows.count, findings: findings,
                      sizeOnStick: sizes.values.reduce(0, +), tracksWithoutSize: withoutSize.count)
    }

    /// Les raisons pour lesquelles le lecteur ne lirait pas ce fichier, ou ne le lirait peut-être pas.
    private static func formatFindings(of item: StoredTrack, profile: CDJProfile) -> [(String, Severity)] {
        var found: [(String, Severity)] = []
        let format: String
        if let properties = item.properties {
            format = properties.format.uppercased()
        } else if let path = item.file?.path, !path.isEmpty {
            // Sans analyse, un .m4a peut être de l'AAC ou de l'ALAC : le bilan ne tranche pas.
            let ext = (path as NSString).pathExtension.lowercased()
            format = ["m4a", "m4p", "m4v", "mp4"].contains(ext) ? "M4A" : FileProperties.formatName(path: path, isLossless: false)
        } else {
            return []
        }
        if !profile.readFormats.contains(format) {
            if profile.formatListIsComplete {
                found.append((String(format: localized("Format %@ non lu par ce lecteur"), format), .blocking))
            } else {
                found.append((String(format: localized("Format %@ : lecture non confirmée, à vérifier"), format), .toCheck))
            }
        }
        guard let properties = item.properties else { return found }
        if properties.sampleRate > 0, !profile.readSampleRates.contains(where: { abs($0 - properties.sampleRate) < 1 }) {
            let text = Self.kHz(properties.sampleRate)
            found.append(profile.sampleRateListIsComplete
                         ? (String(format: localized("Fréquence %@ non lue par ce lecteur"), text), .blocking)
                         : (String(format: localized("Fréquence %@ : lecture non confirmée, à vérifier"), text), .toCheck))
        }
        // Un format compressé a 0 bit : la profondeur ne le concerne pas.
        if properties.bitDepth > 0, !profile.readBitDepths.contains(properties.bitDepth) {
            found.append(profile.bitDepthListIsComplete
                         ? (String(format: localized("%lld bits non lus par ce lecteur"), properties.bitDepth), .blocking)
                         : (String(format: localized("%lld bits : lecture non confirmée, à vérifier"), properties.bitDepth), .toCheck))
        }
        return found
    }

    private static func kHz(_ hertz: Double) -> String {
        let value = hertz / 1000
        return (value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)) + " kHz"
    }
}

extension SetHealth.Kind {
    /// La part du résumé pour cette sorte de constat (« 3 problèmes de format »).
    func summaryFormat(_ count: Int) -> String {
        let one = count == 1
        return switch self {
        case .missingFile: one ? localized("%lld fichier absent") : localized("%lld fichiers absents")
        case .unpluggedDisk: localized("%lld sur un disque non branché")
        case .notAnalyzed: one ? localized("%lld non analysé") : localized("%lld non analysés")
        case .format: one ? localized("%lld problème de format") : localized("%lld problèmes de format")
        case .quality: localized("%lld avec un défaut de qualité")
        case .bpm: one ? localized("%lld BPM douteux ou absent") : localized("%lld BPM douteux ou absents")
        case .hotCues: localized("%lld avec trop de hot cues")
        case .duplicate: one ? localized("%lld doublon") : localized("%lld doublons")
        }
    }
}

extension QualityReport.Issue {
    /// Le nom du défaut dans une phrase du bilan.
    var healthText: String {
        switch self {
        case .damaged: localized("fichier endommagé")
        case .fakeLossless: localized("faux sans perte")
        case .transcoded: localized("réencodé")
        case .lowBitRate: localized("qualité basse")
        case .fakeHighResolution: localized("fausse haute résolution")
        case .fakeBitDepth: localized("faux 24 bits")
        case .clipping: localized("écrêtage")
        case .fakeStereo: localized("mono dans un fichier stéréo")
        }
    }
}
