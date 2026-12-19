import Foundation

/// Ce qui empêche une mise à jour. Dans tous les cas, l'app installée reste telle quelle.
public enum UpdateError: Error, LocalizedError, Equatable {
    // Avant de commencer : l'app ne peut pas être remplacée là où elle est.
    case translocated
    case runningFromDiskImage
    case readOnlyVolume
    case folderNotWritable
    // Le téléchargement.
    case notEnoughSpace
    case downloadInterrupted
    case tooLarge
    // Les contrôles.
    case signatureRefused
    case imageUnreadable
    case noApp
    case severalApps
    case wrongIdentifier
    case notNewer
    case codeSignatureInvalid
    // La mise en place.
    case installFailed
    /// L'app installée ou la copie préparée n'est plus celle qui a été vérifiée : rien n'est remplacé.
    case changedMeanwhile
    /// L'échange a échoué et l'ancienne version n'a pas pu être remise : elle reste à côté, sous un nom caché.
    case rollbackFailed

    public var errorDescription: String? {
        switch self {
        case .translocated:
            localized("Sillon est ouvert depuis un emplacement provisoire de macOS : la mise à jour passe par la page de téléchargement. Ranger Sillon dans le dossier Applications l'évite.")
        case .runningFromDiskImage:
            localized("Sillon est ouvert depuis son image disque : la mise à jour passe par la page de téléchargement.")
        case .readOnlyVolume:
            localized("Le disque où se trouve Sillon est en lecture seule : la mise à jour passe par la page de téléchargement.")
        case .folderNotWritable:
            localized("Le dossier où se trouve Sillon n'est pas modifiable : la mise à jour passe par la page de téléchargement.")
        case .notEnoughSpace:
            localized("Il n'y a pas assez de place sur le disque pour la mise à jour. Rien n'a été installé.")
        case .downloadInterrupted:
            localized("Le téléchargement de la mise à jour s'est interrompu. Rien n'a été installé.")
        case .tooLarge:
            localized("Le fichier de la mise à jour est plus gros que prévu. Rien n'a été installé.")
        case .signatureRefused:
            localized("La signature de la mise à jour ne correspond pas : le fichier ne vient pas de Sillon ou il est abîmé. Rien n'a été installé.")
        case .imageUnreadable:
            localized("L'image disque de la mise à jour n'a pas pu être ouverte. Rien n'a été installé.")
        case .noApp:
            localized("L'image disque de la mise à jour ne contient pas Sillon. Rien n'a été installé.")
        case .severalApps:
            localized("L'image disque de la mise à jour contient plusieurs apps. Rien n'a été installé.")
        case .wrongIdentifier:
            localized("L'app de l'image disque n'est pas Sillon. Rien n'a été installé.")
        case .notNewer:
            localized("L'app de l'image disque n'est pas plus récente que celle installée. Rien n'a été installé.")
        case .codeSignatureInvalid:
            localized("La signature de code de la nouvelle version est abîmée. Rien n'a été installé.")
        case .installFailed:
            localized("La nouvelle version n'a pas pu être mise en place : la version installée a été remise, rien n'est perdu.")
        case .changedMeanwhile:
            localized("L'app installée ou la copie de la mise à jour a changé pendant l'opération. Rien n'a été remplacé : relancer la mise à jour.")
        case .rollbackFailed:
            localized("La nouvelle version n'a pas pu être mise en place, et l'ancienne n'a pas pu revenir à sa place : elle est gardée à côté, sous un nom caché. Réinstaller Sillon depuis la page de téléchargement.")
        }
    }
}
