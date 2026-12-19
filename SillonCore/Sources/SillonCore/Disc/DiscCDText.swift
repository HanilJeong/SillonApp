import Foundation

/// Le CD-Text d'un disque : un titre et un interprète pour le disque (la playlist) et pour chaque piste.
///
/// Le format ne connaît qu'un jeu de caractères sur un octet (ISO 8859-1 ici) : au plus 160 caractères par texte
/// (limite conseillée pour que les lecteurs l'affichent), environ 3 Ko de texte pour tout le disque.
/// Ce qui ne s'écrit pas en Latin-1 est ramené au plus proche (« ō » en « o », « – » en « - ») ou, à défaut, en « ? ».
public struct DiscCDText: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var title: String
        public var performer: String
    }

    public static let maxLength = 160
    /// La taille approximative qu'un bloc de CD-Text peut contenir ; au-delà, DiscRecording coupe.
    public static let approximateBlockLimit = 3000

    public var disc: Entry
    public var tracks: [Entry]
    /// Vrai si un texte a été raccourci à 160 caractères.
    public var wasShortened: Bool
    /// Vrai si le total dépasse ce qu'un bloc contient : le graveur coupera la fin.
    public var mayBeCut: Bool

    /// Le CD-Text de `title` (le disque) et de `tracks`, dans l'ordre.
    public static func make(discTitle: String, tracks: [Track]) -> DiscCDText {
        var shortened = false
        func clean(_ text: String?) -> String {
            let latin = latin1(text ?? "")
            if latin.count > maxLength { shortened = true }
            return String(latin.prefix(maxLength))
        }
        let entries = tracks.map { Entry(title: clean($0.title), performer: clean($0.artist)) }
        let disc = Entry(title: clean(discTitle), performer: "")
        let size = (entries + [disc]).reduce(0) { $0 + $1.title.count + $1.performer.count + 2 }
        return DiscCDText(disc: disc, tracks: entries, wasShortened: shortened, mayBeCut: size > approximateBlockLimit)
    }

    /// `text` écrit avec les seuls caractères de l'ISO 8859-1 (sans retour à la ligne).
    static func latin1(_ text: String) -> String {
        let punctuation: [Character: String] = ["–": "-", "—": "-", "‘": "'", "’": "'", "“": "\"", "”": "\"", "…": "...",
                                                "•": "-", "€": "EUR", "™": "(TM)", "œ": "oe", "Œ": "OE"]
        var result = ""
        for character in text.precomposedStringWithCanonicalMapping {
            if let replacement = punctuation[character] { result += replacement; continue }
            let scalars = Array(character.unicodeScalars)
            if scalars.allSatisfy({ $0.value < 0x100 }) {
                // Les caractères de contrôle (retours à la ligne compris) deviennent des espaces.
                result += scalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) } ? " " : String(character)
                continue
            }
            // Un accent que le Latin-1 n'a pas : on garde la lettre (ō → o).
            let base = String(character).folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            result += base.unicodeScalars.allSatisfy { $0.value < 0x100 && $0.value >= 0x20 } && !base.isEmpty ? base : "?"
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}
