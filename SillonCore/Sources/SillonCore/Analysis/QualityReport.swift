import Foundation

/// Le contrôle qualité d'un fichier : ce qui ne va pas, et les mesures qui permettent de l'expliquer.
/// Sillon ne répare rien tout seul : il dit ce qu'il a trouvé et propose une solution.
public struct QualityReport: Codable, Hashable, Sendable {
    /// Un défaut, du plus grave au moins grave (l'ordre des cas compte).
    public enum Issue: String, Codable, CaseIterable, Sendable, Comparable {
        /// Le fichier s'arrête avant sa fin annoncée, ou sa lecture échoue en route.
        case damaged
        /// Un fichier sans perte (AIFF, WAV, FLAC, ALAC) fabriqué à partir d'un MP3 ou d'un AAC.
        case fakeLossless
        /// Un fichier compressé réencodé à un débit plus haut que celui de sa source.
        case transcoded
        /// Un fichier compressé à débit trop faible pour un système de club.
        case lowBitRate
        /// Un fichier à 88,2 ou 96 kHz qui ne contient que ce qu'un fichier à 44,1 ou 48 kHz contiendrait.
        case fakeHighResolution
        /// Un fichier 24 bits dont seuls 16 bits contiennent du son.
        case fakeBitDepth
        /// Le son est écrêté (saturé) de nombreuses fois.
        case clipping
        /// Les deux canaux sont identiques : du mono déguisé en stéréo.
        case fakeStereo

        /// Le bit de ce défaut dans `QualityReport.mask`.
        public var bit: Int { 1 << Self.allCases.firstIndex(of: self)! }

        public static func < (a: Issue, b: Issue) -> Bool {
            allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
        }

        /// Les défauts d'un masque, du plus grave au moins grave.
        public static func issues(in mask: Int) -> [Issue] {
            allCases.filter { mask & $0.bit != 0 }
        }
    }

    /// Les défauts trouvés, du plus grave au moins grave ; vide si tout va bien.
    public var issues: [Issue]
    public var isLossless: Bool
    /// Débit du son seul, en kbit/s (sans la pochette ni les tags).
    public var bitRate: Int
    public var sampleRate: Double
    /// Bits par échantillon ; 0 pour un format compressé.
    public var bitDepth: Int
    public var channels: Int
    /// La fréquence (Hz) où le son s'arrête net ; `nil` s'il va jusqu'au bout du spectre.
    public var cutoff: Double?
    /// Le débit probable du fichier compressé d'origine, d'après la coupure (kbit/s).
    public var sourceBitRate: Int?
    /// Le nombre de passages écrêtés par minute.
    public var clipsPerMinute: Double
    /// La durée lue, et la durée annoncée par le fichier (secondes).
    public var decodedSeconds: Double
    public var expectedSeconds: Double

    /// Le masque des défauts, rangé dans le catalogue pour trier et filtrer vite.
    public var mask: Int { issues.reduce(0) { $0 | $1.bit } }

    // MARK: - Seuils

    /// Sous cette coupure, un fichier sans perte vient d'un fichier compressé (un MP3 à 320 kbit/s coupe vers 20 kHz ;
    /// un vrai fichier à 44,1 kHz va jusqu'à 21–22 kHz).
    static let losslessCutoff = 21_000.0
    /// Au-dessus de 48 kHz, un fichier dont le son s'arrête sous cette fréquence a été suréchantillonné.
    static let highResolutionCutoff = 24_500.0
    /// Sous ce débit, la compression s'entend sur un système de club.
    static let minimumMP3BitRate = 192
    static let minimumAACBitRate = 160
    /// Opus garde un son propre à des débits bien plus bas que le MP3.
    static let minimumOpusBitRate = 96
    /// Au-delà de ce nombre de passages écrêtés par minute, le son est saturé. Mesuré sur 287 fichiers de la
    /// bibliothèque (2026-12-10) : la moitié n'en a aucun, 5 % dépassent 600 (masters très forts, souvent voulus) ;
    /// seuls les cas extrêmes sont signalés.
    static let clipsPerMinuteLimit = 1_500.0

    /// Le débit d'origine probable d'un fichier compressé, d'après la fréquence où il coupe
    /// (filtres des encodeurs MP3 courants, LAME surtout).
    static func sourceBitRate(forCutoff cutoff: Double) -> Int {
        switch cutoff {
        case ..<15_000: 96
        case ..<17_300: 128
        case ..<18_300: 160
        case ..<19_200: 192
        case ..<19_900: 256
        default: 320
        }
    }

    /// Ce que le décodage a mesuré dans le fichier.
    public struct Measurements: Hashable, Sendable {
        public var cutoff: Double?
        public var clipEvents: Int
        /// Vrai si les échantillons d'un fichier de plus de 16 bits tombent tous sur la grille des 16 bits.
        public var isPadded16Bit: Bool
        public var isMono: Bool
        public var decodedSeconds: Double
        public var expectedSeconds: Double
        public var readFailed: Bool

        public init(cutoff: Double?, clipEvents: Int, isPadded16Bit: Bool, isMono: Bool,
                    decodedSeconds: Double, expectedSeconds: Double, readFailed: Bool) {
            self.cutoff = cutoff
            self.clipEvents = clipEvents
            self.isPadded16Bit = isPadded16Bit
            self.isMono = isMono
            self.decodedSeconds = decodedSeconds
            self.expectedSeconds = expectedSeconds
            self.readFailed = readFailed
        }
    }

    /// Le verdict, à partir du format du fichier et de ce que le décodage a mesuré.
    /// `minimumBitRate` : le débit sous lequel un fichier avec perte est signalé ; `nil` pour celui du MP3 ou de l'AAC.
    /// `isSynthesized` : une musique de jeu, fabriquée sur place. Ses aigus s'arrêtent là où s'arrêtait la console, sa
    /// durée annoncée n'est qu'un plafond, et bien des consoles jouaient en mono : rien de cela n'est un défaut.
    public init(format: AudioQuality, isAAC: Bool, minimumBitRate: Int? = nil, isSynthesized: Bool = false, channels: Int,
                measured: Measurements) {
        isLossless = format.isLossless
        bitRate = format.bitRate
        sampleRate = format.sampleRate
        bitDepth = format.bitDepth
        self.channels = channels
        cutoff = measured.cutoff
        decodedSeconds = measured.decodedSeconds
        expectedSeconds = measured.expectedSeconds
        clipsPerMinute = measured.decodedSeconds > 0 ? Double(measured.clipEvents) / (measured.decodedSeconds / 60) : 0
        sourceBitRate = measured.cutoff.map(Self.sourceBitRate(forCutoff:))

        var found: [Issue] = []
        if measured.readFailed
            || !isSynthesized && measured.decodedSeconds < measured.expectedSeconds - max(1, 0.02 * measured.expectedSeconds) {
            found.append(.damaged)
        }
        if isSynthesized {
        } else if format.isLossless {
            if let cutoff = measured.cutoff, cutoff < Self.losslessCutoff {
                found.append(.fakeLossless)
            } else if format.sampleRate > 48_000, (measured.cutoff ?? format.sampleRate / 2) < Self.highResolutionCutoff {
                found.append(.fakeHighResolution)
            }
            if format.bitDepth > 16, measured.isPadded16Bit { found.append(.fakeBitDepth) }
        } else {
            // Seulement les cas nets : une source à 160 kbit/s ou moins, réencodée à un débit bien plus haut.
            // (Un MP3 à 192 kbit/s qui coupe à 16 kHz peut venir d'un ancien encodeur : il n'est pas signalé.)
            if let source = sourceBitRate, source <= 160, Double(source) * 1.6 <= Double(format.bitRate) { found.append(.transcoded) }
            if format.bitRate < minimumBitRate ?? (isAAC ? Self.minimumAACBitRate : Self.minimumMP3BitRate) { found.append(.lowBitRate) }
        }
        if clipsPerMinute > Self.clipsPerMinuteLimit { found.append(.clipping) }
        if channels > 1, measured.isMono, !isSynthesized { found.append(.fakeStereo) }
        issues = found.sorted()
    }
}
