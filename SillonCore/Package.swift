// swift-tools-version: 6.0
// Le moteur de Sillon : tout ce qui ne dépend pas de l'interface
// (import iTunes, playlists, fichiers audio…). Testable seul avec `swift test`.
import PackageDescription

let package = Package(
    name: "SillonCore",
    defaultLocalization: "fr",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SillonCore", targets: ["SillonCore"]),
    ],
    dependencies: [
        // Accès à SQLite pour le catalogue.
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        // TagLib 2.3.2 (écriture des tags), compilée depuis ses sources : voir LICENCES-TIERCES.md.
        // Ce que cmake aurait généré (config.h, taglib_config.h) est écrit à la main dans `config/`.
        .target(
            name: "CTagLib",
            exclude: ["COPYING.LGPL", "COPYING.MPL", "utfcpp/LICENSE_1_0.txt"],
            cxxSettings: [
                .headerSearchPath("config"),
                .headerSearchPath("utfcpp"),
                .headerSearchPath("taglib"),
                .headerSearchPath("taglib/toolkit"),
                .headerSearchPath("taglib/ape"),
                .headerSearchPath("taglib/flac"),
                .headerSearchPath("taglib/mp4"),
                .headerSearchPath("taglib/mpeg"),
                .headerSearchPath("taglib/mpeg/id3v1"),
                .headerSearchPath("taglib/mpeg/id3v2"),
                .headerSearchPath("taglib/mpeg/id3v2/frames"),
                .headerSearchPath("taglib/ogg"),
                .headerSearchPath("taglib/ogg/vorbis"),
                .headerSearchPath("taglib/ogg/opus"),
                .headerSearchPath("taglib/asf"),
                .headerSearchPath("taglib/wavpack"),
                .headerSearchPath("taglib/mpc"),
                .headerSearchPath("taglib/dsf"),
                .headerSearchPath("taglib/riff"),
                .headerSearchPath("taglib/riff/aiff"),
                .headerSearchPath("taglib/riff/wav"),
                .define("HAVE_CONFIG_H"),
                .define("TAGLIB_STATIC"),
            ]
        ),
        // LAME 3.100 (encodeur MP3 de l'export), compilée depuis les sources de `libmp3lame` : voir LICENCES-TIERCES.md.
        // Le `config.h` que « ./configure » aurait généré est écrit à la main dans `config/`.
        .target(
            name: "CLAME",
            exclude: ["COPYING"],
            cSettings: [
                .headerSearchPath("config"),
                .headerSearchPath("libmp3lame"),
                .define("HAVE_CONFIG_H"),
                // Code d'origine de LAME, gardé tel quel : ses avertissements ne nous concernent pas.
                .unsafeFlags(["-w"]),
            ]
        ),
        // Les décodeurs audio de FFmpeg 9.1 (LGPL), pour les formats que macOS ne lit pas : une bibliothèque
        // compilée d'avance par `outils/ffmpeg/construire.sh`, depuis les sources officielles. Voir LICENCES-TIERCES.md.
        .binaryTarget(name: "FFmpeg", path: "Frameworks/FFmpeg.xcframework"),
        // Game_Music_Emu 0.6.4, compilée depuis ses sources : elle rejoue les musiques de jeux (SPC, VGM, NSF, GBS…)
        // en émulant les puces des consoles. LGPL, sauf l'émulateur de la puce de la Mega Drive retenu (celui de MAME,
        // une dizaine de fois plus rapide que l'autre) : GPL 2 ou ultérieure. Voir LICENCES-TIERCES.md.
        .target(
            name: "CGme",
            exclude: ["COPYING.LGPL", "COPYING.GPL2", "gme/ext/LICENSE"],
            cSettings: [
                .headerSearchPath("gme"),
                .define("VGM_YM2612_MAME"),
                .define("HAVE_ZLIB_H"),
                .define("BLARGG_LITTLE_ENDIAN", to: "1"),
                // Code d'origine, gardé tel quel : ses avertissements ne nous concernent pas. Toujours optimisé, même
                // lancé depuis Xcode : émuler une puce sans optimisation est plusieurs fois plus lent.
                .unsafeFlags(["-w", "-O2"]),
            ],
            cxxSettings: [
                .headerSearchPath("gme"),
                .define("VGM_YM2612_MAME"),
                .define("HAVE_ZLIB_H"),
                .define("BLARGG_LITTLE_ENDIAN", to: "1"),
                .unsafeFlags(["-w", "-O2"]),
            ],
            linkerSettings: [.linkedLibrary("z")]
        ),
        // Le peu de C qui parle à FFmpeg et à Game_Music_Emu : ouvrir un fichier, se placer, lire le son, lire les tags.
        .target(name: "CSillonDecode", dependencies: ["FFmpeg", "CGme"]),
        .target(
            name: "SillonCore",
            dependencies: ["CTagLib", "CLAME", "CSillonDecode", .product(name: "GRDB", package: "GRDB.swift")],
            // Les messages montrés à l'utilisateur, en français et en anglais.
            resources: [.process("Resources")],
            // Toujours optimisé, même lancé depuis Xcode : l'analyse du son parcourt chaque échantillon,
            // et sans optimisation elle serait 10 à 50 fois plus lente.
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
        ),
        .testTarget(name: "SillonCoreTests", dependencies: ["SillonCore"], resources: [.copy("Fixtures")]),
    ],
    cxxLanguageStandard: .cxx17
)
