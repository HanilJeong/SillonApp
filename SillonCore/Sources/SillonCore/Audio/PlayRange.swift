import Foundation

/// Le passage d'un morceau que joue le lecteur : son début et sa fin choisis dans la fenêtre d'infos
/// (secondes du fichier), comme dans iTunes. Seul le lecteur les suit : le mixeur, les exports, les
/// conversions et la synchronisation d'un appareil gardent le fichier entier.
public struct PlayRange: Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval

    public var length: TimeInterval { end - start }

    /// Le plus court passage accepté : en deçà, les bornes sont sans doute une erreur de saisie.
    public static let minimumLength: TimeInterval = 0.5

    /// Les bornes d'un morceau de `duration` secondes, une fois vérifiées ; `nil` : le fichier entier.
    /// Une borne impossible (négative, pas un nombre, au-delà de la fin) est ignorée. Un début placé après
    /// la fin, ou trop près d'elle, ne laisserait rien à jouer et bloquerait la lecture : les deux sont alors
    /// ignorés, le morceau se joue en entier.
    public static func validated(start: TimeInterval?, end: TimeInterval?, duration: TimeInterval) -> PlayRange? {
        guard duration.isFinite, duration > 0 else { return nil }
        let start = start.flatMap { $0.isFinite && $0 > 0 && $0 < duration ? $0 : nil }
        let end = end.flatMap { $0.isFinite && $0 > 0 && $0 < duration ? $0 : nil }
        guard start != nil || end != nil else { return nil }
        let range = PlayRange(start: start ?? 0, end: end ?? duration)
        return range.length >= minimumLength ? range : nil
    }

    /// `time` ramené dans le passage.
    public func clamp(_ time: TimeInterval) -> TimeInterval {
        min(max(time, start), end)
    }
}

/// Un temps de début ou de fin tel qu'on l'écrit dans la fenêtre d'infos : « 1:23 », « 1:23,5 », « 83 »
/// ou « 1:02:03 ». Les minutes et secondes comme dans le reste de l'app, avec les dixièmes ou millièmes
/// seulement s'il y en a.
public enum TrackTimeText {
    /// Le plus long temps accepté : un jour. Au-delà, c'est une erreur de saisie (et la conversion en entier plantait).
    public static let maximum: TimeInterval = 86_400

    /// Le texte d'un temps, en secondes.
    public static func text(_ time: TimeInterval) -> String {
        let millis = Int((min(max(time.isFinite ? time : 0, 0), maximum) * 1000).rounded())
        let seconds = millis / 1000, fraction = millis % 1000
        var text = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        if fraction > 0 {
            var digits = String(format: "%03d", fraction)
            while digits.hasSuffix("0") { digits.removeLast() }
            text += (Locale.current.decimalSeparator ?? ".") + digits
        }
        return text
    }

    /// Le temps écrit dans `text`, en secondes ; `nil` s'il ne se lit pas. Virgule ou point pour les décimales.
    public static func time(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total: TimeInterval = 0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            // Seul le dernier nombre (les secondes) porte des décimales ; les minutes et secondes après un « : » restent sous 60.
            guard !part.isEmpty, part.allSatisfy({ $0.isNumber || (isLast && $0 == ".") }),
                  let value = Double(part), value.isFinite else { return nil }
            if index > 0, value >= 60 { return nil }
            total = total * 60 + value
        }
        return total <= maximum ? total : nil
    }
}
