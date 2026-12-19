import Foundation
import SillonCore

/// Le registre de provenance en phrases, pour la partie « Historique » de la fenêtre d'infos.
extension TrackEvent {

    /// Ce qui a changé : « Genre : Acid → House », « Pochette écrite »…
    var summary: String {
        if kind == .added { return String(localized: "Ajouté à la bibliothèque") }
        if kind == .cover { return String(localized: "Pochette écrite dans le fichier") }
        if kind == .merged { return String(localized: "Doublons fusionnés dans ce morceau") }
        if kind == .sourceCues {
            return String(localized: "Cues de \(detail["software"] ?? "rekordbox") repris : \(detail["cues"] ?? "0") cues (dont \(detail["hotCues"] ?? "0") hot cues), \(detail["anchors"] ?? "0") ancres de grille")
        }
        if kind == .soundChanged {
            let seconds = { (text: String?) in text.flatMap(Double.init).map { Duration.seconds($0.rounded()).formatted(.time(pattern: .minuteSecond)) } ?? "—" }
            return String(localized: "Le son du fichier a changé : durée \(seconds(old)) → \(seconds(new))")
        }
        guard let field else { return kind.rawValue }
        return "\(Self.fieldName(field)) : \(Self.value(old, of: field)) → \(Self.value(new, of: field))"
    }

    /// D'où cela vient : le logiciel, la fiche du disque, l'emplacement de l'ancien fichier…
    var origin: String {
        switch kind {
        case .added:
            if let source = detail["sourceLocation"] {
                return String(localized: "Emplacement d'origine : \(URL(string: source)?.lastPathComponent ?? source)")
            }
            return detail["reconstitue"] != nil ? String(localized: "Reconstitué à la date d'ajout") : ""
        case .edited:
            return field == "bpm" || field == "grid" ? String(localized: "Correction à la main") : String(localized: "Modification")
        case .undone: return String(localized: "Annulation ou rétablissement")
        case .file: return String(localized: "Autre fichier relié")
        case .replaced:
            return detail["archive"].map { String(localized: "Fichier remplacé, l'ancien est dans \($0)") } ?? String(localized: "Fichier remplacé")
        case .sourceImport:
            return detail["software"].map { String(localized: "Import \($0)") } ?? String(localized: "Import")
        case .release:
            return String(localized: "Fiche \(detail["source"] ?? "") n° \(detail["id"] ?? "")")
        case .sourceCues:
            return detail["software"].map { String(localized: "Import \($0)") } ?? String(localized: "Import")
        case .fileRead: return String(localized: "Relu dans le fichier, modifié dans un autre logiciel")
        case .soundChanged:
            return detail["format"] != nil ? String(localized: "Durée et format différents : analyse et pochette refaites")
                                           : String(localized: "Analyse et pochette refaites")
        case .merged:
            return detail["removed"].map { String(localized: "Fusion de doublons : \($0)") } ?? String(localized: "Fusion de doublons")
        default: return ""
        }
    }

    /// Le nom d'une info tel que la fenêtre d'infos l'affiche.
    private static func fieldName(_ key: String) -> String {
        switch key {
        case "title": InfoSheet.Field.title.label
        case "artist": InfoSheet.Field.artist.label
        case "albumArtist": InfoSheet.Field.albumArtist.label
        case "album": InfoSheet.Field.album.label
        case "genre": InfoSheet.Field.genre.label
        case "year": InfoSheet.Field.year.label
        case "trackNumber": InfoSheet.Field.trackNumber.label
        case "trackCount": String(localized: "Nombre de pistes")
        case "discNumber": InfoSheet.Field.discNumber.label
        case "discCount": String(localized: "Nombre de disques")
        case "composer": InfoSheet.Field.composer.label
        case "grouping": InfoSheet.Field.grouping.label
        case "comments": InfoSheet.Field.comments.label
        case "label": InfoSheet.Field.recordLabel.label
        case "catalogNumber": InfoSheet.Field.catalogNumber.label
        case "country": InfoSheet.Field.country.label
        case "isCompilation": String(localized: "Compilation")
        case "rating": String(localized: "Note")
        case "isLoved": String(localized: "Aimé")
        case "dateAdded": String(localized: "Date d'ajout")
        case "startTime": String(localized: "Début")
        case "stopTime": String(localized: "Fin")
        case "bpm": String(localized: "BPM")
        case "grid": String(localized: "Grille rythmique")
        case "file": String(localized: "Fichier")
        case "remixer": String(localized: "Remixeur")
        case "featuring": String(localized: "Invités")
        case "mixName": String(localized: "Version")
        case "lyrics": String(localized: "Paroles")
        case "customFields": String(localized: "Champs à soi")
        default: key
        }
    }

    private static func value(_ text: String?, of field: String) -> String {
        guard let text else { return "—" }
        switch field {
        case "isCompilation", "isLoved": return text == "1" ? String(localized: "oui") : String(localized: "non")
        case "rating": return Int(text).map { $0 > 0 ? String(repeating: "★", count: $0) : String(localized: "aucune") } ?? text
        case "startTime", "stopTime": return Double(text).map { TrackTimeText.text($0) } ?? text
        case "bpm": return Double(text).map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? text
        case "grid":
            let parts = text.split(separator: "|")
            guard parts.count == 2, let first = Double(parts[0]), let beat = Int(parts[1]) else { return text }
            return String(localized: "premier temps à \(first.formatted(.number.precision(.fractionLength(0...3)))) s, temps \(beat + 1) de la mesure")
        case "dateAdded":
            return ISO8601DateFormatter().date(from: text).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? text
        default: return text.isEmpty ? "—" : text
        }
    }
}
