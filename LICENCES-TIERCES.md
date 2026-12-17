# Licences des composants tiers

Les sources de TagLib, de LAME et de Game_Music_Emu sont copiées dans `SillonCore/Sources/CTagLib/`, `SillonCore/Sources/CLAME/` et `SillonCore/Sources/CGme/` et compilées avec le paquet. FFmpeg est le seul composant livré déjà compilé : voir sa rubrique.

## TagLib 2.3.2

- Rôle : écrire les tags dans les fichiers audio (`TagWriter`).
- Sources : archive de la version `v2.3.2`, https://github.com/taglib/taglib/releases/tag/v2.3.2 (site : https://taglib.org/).
- Licence : double, au choix, **GNU Lesser General Public License version 2.1** (`COPYING.LGPL`) ou **Mozilla Public License version 1.1** (`COPYING.MPL`). Les deux textes sont dans `SillonCore/Sources/CTagLib/`. Sillon retient la LGPL 2.1.
- Seuls les formats nécessaires sont copiés (MP3, AIFF/WAV, M4A, FLAC, et depuis le 2026-12-17 Ogg Vorbis, Opus, WMA, Monkey's Audio, WavPack, Musepack, DSF ; empreinte SHA-256 de l'archive `v2.3.2.tar.gz` : `cda2d6dac7f12a84e46fbb0907bb1a1ec0679e4722b5237576be5563e295244e`). Les fichiers de code de TagLib sont inchangés (les documents de spécification ID3 et APE de l'archive ne sont pas repris) ; `config/config.h` et `config/taglib_config.h` sont écrits à la main à la place de ceux que cmake génère.

## utfcpp 4.2.0

- Rôle : conversions de texte UTF-8/UTF-16 (en-têtes seulement), exigée par TagLib 2.
- Sources : https://github.com/nemtrif/utfcpp, au commit `2d8e20b22dcb3e9b3c4f52103182ebda949c6089`, celui que le sous-module `3rdparty/utfcpp` de TagLib v2.3.2 désigne (le projet annonce la version 4.2.0).
- Licence : **Boost Software License 1.0** (`SillonCore/Sources/CTagLib/utfcpp/LICENSE_1_0.txt`).

## LAME 3.100

- Rôle : encoder en MP3 les morceaux convertis à l'export vers un baladeur (`ExportConverter`).
- Sources : archive officielle `lame-3.100.tar.gz`, https://sourceforge.net/projects/lame/files/lame/3.100/ (site : https://lame.sourceforge.io/). Empreinte SHA-256 de l'archive : `ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e`.
- Licence : **GNU Lesser General Public License** (version 2 ou ultérieure ; texte dans `SillonCore/Sources/CLAME/COPYING`).
- Seul l'encodeur est copié (`libmp3lame/`, sans le décodeur mpglib ni le code assembleur, et `include/lame.h`). Les fichiers de LAME sont inchangés ; `config/config.h` est écrit à la main à la place de celui que « ./configure » génère.

## FFmpeg 9.1

- Rôle : décoder les formats audio que macOS ne lit pas (WMA, Monkey's Audio, WavPack, Musepack, DSD en `.dsf`, Shorten, et l'Ogg sur un macOS qui ne le lirait pas), par `SoundFile` et le module `CSillonDecode`.
- Sources : archive officielle `ffmpeg-9.1.tar.xz`, https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz (site : https://ffmpeg.org/). Empreinte SHA-256 de l'archive : `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`. Les sources ne sont pas modifiées.
- Licence : **GNU Lesser General Public License version 2.1 ou ultérieure**. FFmpeg est configuré sans `--enable-gpl` ni `--enable-nonfree` ; le texte est dans `SillonCore/Frameworks/FFmpeg.xcframework/COPYING.LGPLv2.1` et dans l'app (`Sillon/Licenses/FFmpeg-LGPL-2.1.txt`).
- Livré compilé : `SillonCore/Frameworks/FFmpeg.xcframework` (bibliothèque statique, Mac Apple et Mac Intel, 7 Mo). Le script `outils/ffmpeg/construire.sh` la refabrique à l'identique depuis l'archive officielle, avec les options exactes : seulement les lecteurs de fichiers et les décodeurs audio nommés dans le script, ni réseau, ni vidéo, ni encodeur.

## Game_Music_Emu 0.6.4

- Rôle : rejouer les musiques de jeux (SPC, VGM, VGZ, GYM, NSF, NSFE, GBS, HES, KSS, AY, SAP) en émulant les puces des consoles, par `SoundFile` et le module `CSillonDecode`.
- Sources : archive de la version `0.6.4`, https://github.com/libgme/game-music-emu/archive/refs/tags/0.6.4.tar.gz. Empreinte SHA-256 de l'archive : `f2360feb5a32ace226c583df4faf6eff74145c81264aaea11e17a1af2f6f101a`.
- Licence : **GNU Lesser General Public License version 2.1 ou ultérieure** (`SillonCore/Sources/CGme/COPYING.LGPL`), sauf deux parties :
  - l'émulateur de la puce YM2612 de la Mega Drive retenu, celui de MAME (`gme/Ym2612_MAME.cpp`) : **GNU General Public License version 2 ou ultérieure** (`COPYING.GPL2`). Avec lui, la bibliothèque entière se distribue sous GPL 2 ou ultérieure, ce que la GPL 3 de Sillon permet. Il est retenu pour sa vitesse : l'émulateur Nuked (LGPL), mesuré, est une dizaine de fois plus lent : un saut dans un morceau prenait 3 secondes, contre 0,2 ;
  - emu2413 (`gme/ext/`, puces YM2413 et VRC7) : **MIT** (`gme/ext/LICENSE`).
- Seul le dossier `gme/` de l'archive est copié, sans les deux autres émulateurs YM2612 (`Ym2612_Nuked`, `Ym2612_GENS`) ; `gme.h` est rangé dans `include/`. Les fichiers sont inchangés ; les réglages que cmake aurait posés (`VGM_YM2612_MAME`, `HAVE_ZLIB_H`, `BLARGG_LITTLE_ENDIAN`) sont dans `SillonCore/Package.swift`. Les trois textes de licence sont livrés dans l'app (`Sillon/Licenses/GameMusicEmu-LGPL-GPL.txt`).

## GRDB.swift 7.12.1

- Rôle : base de données SQLite du catalogue.
- Sources : https://github.com/groue/GRDB.swift (dépendance du paquet `SillonCore`, version fixée dans `SillonCore/Package.resolved`).
- Licence : **MIT** (copyright 2015-2025 Gwendal Roué). Le texte est livré dans l'app (`Sillon/Licenses/GRDB-MIT.txt`).

## VT323

- Rôle : police des thèmes rétro (`Sillon/Fonts/VT323-Regular.ttf`).
- Sources : https://github.com/phoikoi/VT323 (aussi sur Google Fonts).
- Licence : **SIL Open Font License 1.1**, texte dans `Sillon/Fonts/VT323-OFL.txt`.

## Licence de Sillon et compatibilité

Sillon est distribué sous la **GNU General Public License version 3** (`LICENSE` à la racine, et dans l'app : `Sillon/Licenses/Sillon-GPL-3.0.txt`). L'app est gratuite, son code est public.

Les textes des licences sont livrés dans l'app (`Sillon/Licenses/` et `Sillon/Fonts/`) et affichés dans la fenêtre « Licences » (menu Sillon), avec un lien vers chaque source officielle.

- TagLib est utilisé sous la **LGPL 2.1** (la MPL 1.1 ne se combine pas avec la GPL) ; ses sources sont inchangées. `sillon_tags.cpp`, dans le même dossier, est un fichier de Sillon.
- LAME (LGPL), Game_Music_Emu (LGPL, avec une partie sous GPL 2 ou ultérieure et une sous MIT), GRDB (MIT), utfcpp (Boost) et VT323 (OFL) se combinent avec la GPL 3.
- Le code public permet à chacun de recompiler l'app avec une autre version de LAME ou de TagLib : c'est ce que la LGPL demande.
