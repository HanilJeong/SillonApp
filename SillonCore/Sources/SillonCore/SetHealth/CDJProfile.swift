import Foundation

/// Un lecteur de la cabine et ce que le bilan de recherche (`docs/recherche/panorama-fonctionnalites.md` §3.2
/// et ses annexes) dit de ce qu'il lit. Cette table est celle du bilan de santé, pas une recette de conversion :
/// elle ne sert qu'à signaler. Là où le bilan se tait, la limite est `nil` ou hors des listes « confirmées » :
/// le constat est alors « à vérifier », jamais « illisible ».
public struct CDJProfile: Hashable, Sendable {
    public enum Model: String, CaseIterable, Identifiable, Sendable {
        /// La CDJ-2000 d'origine : la plus prudente, celle par défaut.
        case cdj2000
        case cdj2000NXS
        case cdj2000NXS2
        case cdj3000
        case cdj3000X

        public var id: String { rawValue }

        public var name: String {
            switch self {
            case .cdj2000: "CDJ-2000"
            case .cdj2000NXS: "CDJ-2000NXS"
            case .cdj2000NXS2: "CDJ-2000NXS2"
            case .cdj3000: "CDJ-3000"
            case .cdj3000X: "CDJ-3000X"
            }
        }
    }

    public var model: Model
    /// Les formats que le lecteur lit d'après le bilan.
    public var readFormats: Set<String>
    /// Le bilan donne la liste complète des formats : tout autre format est illisible. Sinon, il est « à vérifier ».
    public var formatListIsComplete: Bool
    /// Fréquences d'échantillonnage lues (Hz), et si la liste est complète.
    public var readSampleRates: Set<Double>
    public var sampleRateListIsComplete: Bool
    /// Profondeurs de bits lues, et si la liste est complète.
    public var readBitDepths: Set<Int>
    public var bitDepthListIsComplete: Bool
    /// Le nombre de hot cues du lecteur ; `nil` quand le bilan ne le dit pas.
    public var hotCueLimit: Int?
    /// Les avertissements qui valent pour tout le set avec ce lecteur.
    public var notes: [String]

    /// Ce que lit la CDJ-2000 d'origine, et que les modèles suivants lisent aussi.
    private static let baseFormats: Set<String> = ["MP3", "AAC", "WAV", "AIFF"]
    private static let baseSampleRates: Set<Double> = [44_100, 48_000]
    private static let baseBitDepths: Set<Int> = [16, 24]
    /// Les fréquences des lecteurs à convertisseur 96 kHz (NXS2, 3000).
    private static let highSampleRates: Set<Double> = [44_100, 48_000, 88_200, 96_000]

    private static func hotCuesUnknown(_ model: Model) -> String {
        String(format: localized("Nombre de hot cues de la %@ : non vérifié, le bilan ne les compte pas pour ce lecteur."), model.name)
    }

    public static func profile(for model: Model) -> CDJProfile {
        switch model {
        case .cdj2000:
            // panorama §3.2, ligne « CDJ-2000 (d'origine) » : « MP3, AAC, WAV, AIFF (pas de FLAC), en 16 ou 24 bits,
            // 44,1 ou 48 kHz ; 3 hot cues seulement (A, B, C) » ; annexe 04 l. 89 : « ne lit ni FLAC ni ALAC ».
            return CDJProfile(model: model, readFormats: baseFormats, formatListIsComplete: true,
                              readSampleRates: baseSampleRates, sampleRateListIsComplete: true,
                              readBitDepths: baseBitDepths, bitDepthListIsComplete: true,
                              hotCueLimit: 3, notes: [])
        case .cdj2000NXS:
            // Même socle que la CDJ-2000 : MP3, AAC, WAV, AIFF (page de caractéristiques de Pioneer DJ), jusqu'à
            // 48 kHz et 24 bits, ni FLAC ni ALAC (table des manuels, github.com/joeselway/Pioneer-DJ-File-Formats).
            // Le nombre de hot cues n'a pas pu être relu dans le manuel : pas de constat plutôt qu'un chiffre supposé.
            return CDJProfile(model: model, readFormats: baseFormats, formatListIsComplete: true,
                              readSampleRates: baseSampleRates, sampleRateListIsComplete: true,
                              readBitDepths: baseBitDepths, bitDepthListIsComplete: true,
                              hotCueLimit: nil, notes: [hotCuesUnknown(model)])
        case .cdj2000NXS2, .cdj3000:
            // panorama §3.2 : « Le NXS2 lit aussi FLAC et ALAC, avec 8 hot cues » ; la CDJ-3000 lit les six mêmes formats
            // (page de caractéristiques de Pioneer DJ) et a 8 hot cues. WAV, AIFF, FLAC et ALAC : 44,1 à 96 kHz,
            // 16 ou 24 bits (annonce du NXS2, table des manuels). Le 32 bits flottant n'est lu par aucun.
            return CDJProfile(model: model, readFormats: baseFormats.union(["FLAC", "ALAC"]), formatListIsComplete: true,
                              readSampleRates: highSampleRates, sampleRateListIsComplete: true,
                              readBitDepths: baseBitDepths, bitDepthListIsComplete: true,
                              hotCueLimit: 8, notes: [])
        case .cdj3000X:
            // panorama §3.2, ligne « CDJ-3000X… » : « OneLibrary seulement » ; « Avec une clé à l'ancien format seule,
            // le 3000X affiche "OneLibrary not found" » ; « Le propriétaire est en 6.7.2 : ses clés ne portent le nouveau
            // format que si l'option est activée ». Formats : la liste de la page d'AlphaTheta (MP3, AAC, WAV, AIFF, FLAC,
            // ALAC). Elle ne donne ni fréquences, ni bits, ni nombre de hot cues : ce qui sort de la CDJ-3000 est à vérifier.
            return CDJProfile(model: model, readFormats: baseFormats.union(["FLAC", "ALAC"]), formatListIsComplete: true,
                              readSampleRates: highSampleRates, sampleRateListIsComplete: false,
                              readBitDepths: baseBitDepths, bitDepthListIsComplete: false,
                              hotCueLimit: nil,
                              notes: [localized("La CDJ-3000X ne lit que OneLibrary : vérifier que rekordbox écrit ce format sur la clé (la version 6.7.2 ne l'écrit que si l'option est activée)."),
                                      hotCuesUnknown(model)])
        }
    }
}
