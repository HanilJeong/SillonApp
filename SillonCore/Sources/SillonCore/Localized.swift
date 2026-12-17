import Foundation

/// Les ressources du moteur, dont ses traductions (`Resources/<langue>.lproj/Localizable.strings`).
let engineBundle = Bundle.module

/// Une phrase du moteur montrée à l'utilisateur, dans la langue de l'app (le français sert de clé).
func localized(_ value: String.LocalizationValue) -> String {
    String(localized: value, bundle: engineBundle)
}
