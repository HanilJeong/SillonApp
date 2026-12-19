# Sillon

A music library for DJs, on the Mac. Listen, organise and prepare a collection with the information a DJ needs (BPM, key, waveform), then send it to rekordbox, Traktor, SD cards and players.

Sillon is free and open source. If it is useful to you, donations are welcome: they keep it alive. See [hanil.garden](https://hanil.garden).

*Sillon est une bibliothèque musicale pour DJ, sur Mac. Elle est gratuite et libre ; les dons sont bienvenus sur [hanil.garden](https://hanil.garden). L'app est en français et en anglais.*

## What it does

- **Library:** imports an iTunes library (playlists and playlist folders come out identical), music on an external drive, Recently Added, Artists, Albums, Genres, Labels, search, filters on any field.
- **Several Macs:** a copy of the catalogue travels on the library drive; another Mac that plugs it in can take the library over. One Mac edits at a time, the other is read-only.
- **Playlists:** folders, drag and drop, undo, smart playlists.
- **Coming from another app:** rekordbox, Traktor, Serato, Engine DJ, Swinsian, a folder or M3U files: Sillon finds the library on the Mac and brings in the collection, playlists, ratings and play counts. Either copy the music into Sillon, or leave the files where they are (one folder, shared with the other app). rekordbox cues and beat grids are imported and kept.
- **Formats:** MP3, AAC, ALAC, AIFF, WAV, FLAC, Ogg Vorbis, Opus, WMA, Monkey's Audio, WavPack, Musepack, DSD (.dsf), Shorten, AC3, MP2; game music (SPC, VGM, NSF, GBS and more), played by emulating the consoles' sound chips; cue sheets, split into one file per track when added.
- **Information:** edit one or many tracks, artwork included, written to the audio files as well (BPM, key, rating and loved too, in the tags rekordbox and Traktor read); remixer, featured artists, mix name, lyrics and your own fields; a history of every change; tag cleanup (feat., remix and mix names out of titles, capitalisation, ads, genres, find and replace) with a before/after preview; release lookup (label, year, country, genre) on MusicBrainz and Discogs.
- **Playback:** player, Up Next, gapless playback, stop after this track, start and end times per track, 10-band graphic equaliser, live spectrogram, visualisers, mini player.
- **DJ information:** BPM, key (Camelot and classic) and waveform analysis in the background.
- **Checks:** audio quality (fake lossless, fake 24-bit, low quality, clipping), duplicates, missing artwork, file replacement (MP3 to lossless), files changed by another app, a health check of a set for a chosen CDJ model.
- **Mini mix:** two decks, sync, loops, crossfader, EQ, delay and reverb.
- **Out:** bridge to rekordbox (an XML file in the iTunes format, kept up to date), batch conversion (with a CDJ preset), sync to a device or an SD card, audio or MP3 CD burning.
- **Backup:** back up and restore the whole library in one click.
- **AI access** (Claude and others) through MCP, off by default.
- **Themes:** Studio (dark), Text mode (retro), Classic (like macOS).

## Install

Requires macOS 14 (Sonoma) or later, on Apple silicon or Intel.

1. Download the disk image from this repository's Releases page (or from [hanil.garden](https://hanil.garden)) and drag Sillon into Applications.
2. Sillon is not signed with an Apple developer certificate. The first time, macOS refuses to open it: go to System Settings → Privacy & Security, scroll down and click "Open Anyway".

## Build from source

```
open Sillon.xcodeproj        # then Run in Xcode (Xcode 26 or later)
cd SillonCore && swift test  # the engine and its tests, without the interface
```

- `Sillon/`: the interface (SwiftUI and AppKit).
- `SillonCore/`: the engine, as a Swift package (catalogue, import, audio, analysis, export).

Comments in the code are in French.

## Privacy

Sillon has no account, no statistics and no tracking. It connects to the internet only for the update check and for the lookups you start yourself:

- **Update check:** once a day at launch, Sillon asks GitHub for the number of its latest version (a plain request to this repository's releases; nothing about you or your library is sent). You can turn it off in Settings. A new version installs only when you click "Install and Relaunch", unless you tick "Install updates without asking" in Settings (off by default). The disk image is checked against a signature before anything is installed.

- **Artwork search:** the artist and album names go to iTunes Search (itunes.apple.com), Deezer (api.deezer.com), MusicBrainz (musicbrainz.org, with its Cover Art Archive) and, if you add your own access key, Discogs (api.discogs.com). The images are then downloaded from the addresses these services return. The "Google Images" tab opens a Google image search for the album inside the app.
- **Release lookup:** the artist, album, catalogue number and, as a fallback, a track title go to MusicBrainz and Discogs. In a batch, the next album is looked up while you review the current one. If you paste the address of a web page (a Bandcamp release, for example), Sillon loads that page to read it.
- These requests carry the name and version of the app ("Sillon/1.2", for example) and the address of this project's site, as the services ask. Your Discogs key stays in the Mac's keychain and is sent only to Discogs.

**AI access** is off by default. When you turn it on in Settings, programs running under your user account on this Mac (an AI app you connect, for example) can read the library's information (titles, artists, playlists, play counts), edit it and control playback through Sillon. Sillon itself sends nothing; what the AI app does with it depends on that app.

## Licence

Sillon is released under the [GNU General Public License, version 3](LICENSE). © 2026 Charles Hanil Roberge.

It includes TagLib, utfcpp, LAME, FFmpeg (audio decoders only, LGPL build), Game_Music_Emu, GRDB.swift and the VT323 font. FFmpeg is the only component shipped prebuilt: `outils/ffmpeg/construire.sh` rebuilds it from the official source archive, whose exact version and checksum are in the script. Their licences are listed in [LICENCES-TIERCES.md](LICENCES-TIERCES.md) (in French) and shown in the app (Sillon menu → Licences).

Sillon is not affiliated with Apple, AlphaTheta (Pioneer DJ, rekordbox), Native Instruments (Traktor) or Serato; these names are used to describe compatibility.

## Contact

Charles Hanil Roberge · [hanil.garden](https://hanil.garden) · hanil@vtms.ch
