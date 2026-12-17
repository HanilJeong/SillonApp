import Foundation
import SillonCore
import SwiftUI

/// Les mots du contrôle qualité : le nom court d'un défaut (colonne « Qualité »), et son explication
/// avec une solution proposée. Sillon ne répare rien tout seul.
enum QualityText {
    /// Le nom court, pour la colonne.
    static func label(_ issue: QualityReport.Issue) -> String {
        switch issue {
        case .damaged: String(localized: "Fichier endommagé")
        case .fakeLossless: String(localized: "Faux sans perte")
        case .transcoded: String(localized: "Réencodé")
        case .lowBitRate: String(localized: "Qualité basse")
        case .fakeHighResolution: String(localized: "Fausse haute résolution")
        case .fakeBitDepth: String(localized: "Faux 24 bits")
        case .clipping: String(localized: "Écrêtage")
        case .fakeStereo: String(localized: "Mono")
        }
    }

    /// « Réencodé », ou « Réencodé +1 » quand il y a d'autres défauts.
    static func columnText(_ issues: [QualityReport.Issue]) -> String {
        guard let first = issues.first else { return "" }
        return issues.count > 1 ? "\(label(first)) +\(issues.count - 1)" : label(first)
    }

    /// Le format en une ligne : « MP3 320 kbit/s · 44,1 kHz · coupe à 16,0 kHz ».
    static func formatLine(_ report: QualityReport) -> String {
        var parts: [String] = []
        parts.append(report.isLossless ? String(localized: "Sans perte \(report.bitDepth) bits")
                                       : String(localized: "Compressé \(report.bitRate) kbit/s"))
        parts.append(kHz(report.sampleRate))
        if let cutoff = report.cutoff { parts.append(String(localized: "fréquences coupées au-dessus de \(kHz(cutoff))")) }
        return parts.joined(separator: " · ")
    }

    /// Ce qui ne va pas, puis ce qu'on peut faire.
    static func explanation(_ issue: QualityReport.Issue, report: QualityReport?) -> (problem: String, fix: String) {
        let source = report?.sourceBitRate.map { String($0) } ?? "?"
        let cutoff = report?.cutoff.map(kHz) ?? "?"
        switch issue {
        case .damaged:
            guard let report else {
                return (String(localized: "Sillon n'arrive pas à lire ce fichier : il est endommagé, protégé (ancien achat iTunes) ou dans un format inconnu."),
                        String(localized: "Le retrouver ou le retélécharger."))
            }
            return (String(localized: "La lecture s'arrête à \(duration(report.decodedSeconds)) sur \(duration(report.expectedSeconds)) annoncées : le fichier est endommagé ou incomplet."),
                    String(localized: "Le retrouver ou le retélécharger."))
        case .fakeLossless:
            return (String(localized: "Ce fichier sans perte a été fabriqué à partir d'un fichier compressé, d'environ \(source) kbit/s (fréquences coupées net au-dessus de \(cutoff)). Il n'est pas meilleur que ce fichier d'origine, et il pèse bien plus lourd."),
                    String(localized: "Chercher une vraie version sans perte (Bandcamp, Beatport, Qobuz, CD), ou le convertir en MP3 320 pour gagner de la place sans rien perdre de plus."))
        case .transcoded:
            return (String(localized: "Ce fichier a été réencodé depuis une version d'environ \(source) kbit/s (fréquences coupées net au-dessus de \(cutoff)) : sa qualité réelle est celle de cette version, pas celle de son débit binaire."),
                    String(localized: "Chercher une meilleure source, en 320 kbit/s ou sans perte."))
        case .lowBitRate:
            return (String(localized: "Débit binaire de \(report?.bitRate ?? 0) kbit/s : la compression s'entend sur un système de club."),
                    String(localized: "Chercher une version en 320 kbit/s ou sans perte."))
        case .fakeHighResolution:
            return (String(localized: "Fichier en \(report.map { kHz($0.sampleRate) } ?? "?"), mais les fréquences sont coupées au-dessus de \(cutoff) : c'est un fichier en 44,1 ou 48 kHz suréchantillonné."),
                    String(localized: "Le convertir en 44,1 kHz : aucune perte, un fichier deux fois plus léger, lu par tous les lecteurs."))
        case .fakeBitDepth:
            return (String(localized: "Fichier en \(report?.bitDepth ?? 24) bits, mais seuls 16 bits contiennent du son : c'est un fichier 16 bits gonflé."),
                    String(localized: "Le convertir en 16 bits : aucune perte, un fichier plus léger."))
        case .clipping:
            return (String(localized: "Le son est écrêté très souvent (\(Int(report?.clipsPerMinute ?? 0)) fois par minute). C'est parfois voulu (son très compressé), parfois un défaut du master ou de la conversion."),
                    String(localized: "Si ça s'entend, chercher une autre source ; baisser le volume ne répare pas un son écrêté."))
        case .fakeStereo:
            return (String(localized: "Les deux canaux sont identiques : c'est du mono."),
                    String(localized: "Rien à corriger, sauf si une version stéréo existe."))
        }
    }

    /// La fenêtre qui explique le contrôle qualité d'un morceau.
    static func notice(for stored: StoredTrack, report: QualityReport?) -> LibraryModel.Notice {
        let title = stored.track.title
        guard stored.isAnalyzed else {
            return .init(title: title, message: String(localized: "Ce morceau n'a pas encore été analysé : sa qualité audio sera vérifiée avec l'analyse du son."))
        }
        var lines: [String] = []
        if let report { lines.append(formatLine(report)) }
        if stored.qualityIssues.isEmpty {
            lines.append(String(localized: "Aucun défaut trouvé."))
        }
        for issue in stored.qualityIssues {
            let text = explanation(issue, report: report)
            lines.append("\(label(issue)) — \(text.problem)\n\(String(localized: "Solution :")) \(text.fix)")
        }
        return .init(title: title, message: lines.joined(separator: "\n\n"))
    }

    static func kHz(_ hertz: Double) -> String {
        (hertz / 1000).formatted(.number.precision(.fractionLength(1))) + " kHz"
    }

    private static func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// La bulle ouverte par un clic dans la colonne Qualité : ce qui ne va pas, et ce qu'on peut faire.
struct QualityPopover: View {
    let stored: StoredTrack
    let report: QualityReport?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(stored.track.title).font(.headline)
            if let report {
                Text(QualityText.formatLine(report)).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(stored.qualityIssues, id: \.self) { issue in
                let text = QualityText.explanation(issue, report: report)
                VStack(alignment: .leading, spacing: 3) {
                    Text(QualityText.label(issue)).fontWeight(.semibold)
                    Text(text.problem)
                    Text("Solution : \(text.fix)").foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }
}
