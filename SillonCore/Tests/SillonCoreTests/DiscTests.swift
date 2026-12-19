import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Une note pure écrite dans un vrai fichier WAV.
private func writeSine(seconds: Double, sampleRate: Double = 44_100, channels: AVAudioChannelCount = 2, amplitude: Float = 0.5, to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(seconds * sampleRate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<Int(channels) {
        for frame in 0..<Int(frames) {
            buffer.floatChannelData![channel][frame] = amplitude * Float(sin(2 * Double.pi * 440 * Double(frame) / sampleRate))
        }
    }
    try file.write(from: buffer)
}

private func makeFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SillonDiscTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func source(_ title: String, artist: String? = "Artiste", url: URL?) -> DiscSource {
    var track = Track(title: title)
    track.artist = artist
    return DiscSource(track: track, url: url)
}

@Suite("CD audio : conversion du son")
struct DiscAudioConversionTests {
    @Test("Flottant vers 16 bits : arrondi, écrêtage, valeurs folles")
    func valeurs() {
        #expect(DiscAudioPreparer.int16(from: 0) == 0)
        #expect(DiscAudioPreparer.int16(from: 0.5) == 16384)
        #expect(DiscAudioPreparer.int16(from: -0.5) == -16384)
        #expect(DiscAudioPreparer.int16(from: 1.0) == 32767)
        #expect(DiscAudioPreparer.int16(from: -1.0) == -32768)
        // Plus fort que le maximum : écrêté, sans retour de l'autre côté.
        #expect(DiscAudioPreparer.int16(from: 3.0) == 32767)
        #expect(DiscAudioPreparer.int16(from: -3.0) == -32768)
        #expect(DiscAudioPreparer.int16(from: .nan) == 0)
        #expect(DiscAudioPreparer.int16(from: .infinity) == 0)
    }

    @Test("Les octets : voie gauche puis droite, petit-boutiste")
    func octets() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2)!
        buffer.frameLength = 2
        buffer.floatChannelData![0][0] = 0.5    // 0x4000
        buffer.floatChannelData![1][0] = -0.5   // 0xC000
        buffer.floatChannelData![0][1] = 1.0    // 0x7FFF
        buffer.floatChannelData![1][1] = -1.0   // 0x8000
        #expect(DiscAudioPreparer.interleavedBytes(from: buffer) == [0x00, 0x40, 0x00, 0xC0, 0xFF, 0x7F, 0x00, 0x80])
    }

    @Test("Une seule voie est dupliquée en stéréo")
    func mono() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
        buffer.frameLength = 1
        buffer.floatChannelData![0][0] = 0.25   // 0x2000
        #expect(DiscAudioPreparer.interleavedBytes(from: buffer) == [0x00, 0x20, 0x00, 0x20])
    }

    @Test("L'en-tête WAV annonce du PCM 16 bits stéréo 44,1 kHz")
    func enTete() {
        let header = DiscAudioPreparer.wavHeader(dataBytes: 2352)
        #expect(header.count == DiscAudioPreparer.wavHeaderSize)
        #expect(Array(header[0..<4]) == Array("RIFF".utf8))
        #expect(Array(header[8..<12]) == Array("WAVE".utf8))
        #expect(header[22] == 2)                                  // deux voies
        #expect(header[24] == 0x44 && header[25] == 0xAC)         // 44 100 = 0xAC44
        #expect(header[34] == 16)                                 // 16 bits
        #expect(Array(header[40..<44]) == [0x30, 0x09, 0, 0])     // 2 352 octets de son
    }

    @Test("Un CD audio refuse plus de 99 pistes, pas un CD de MP3")
    func limiteDe99Pistes() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "j.wav")
        try writeSine(seconds: 1, to: url)
        let sources = (0..<100).map { source("J\($0)", url: url) }
        let plan = DiscPlanner.audioPlan(sources: sources, gapSeconds: 0)
        #expect(plan.exceedsTrackLimit)
        #expect(!plan.canBurn)
        let ok = DiscPlanner.audioPlan(sources: Array(sources.prefix(99)), gapSeconds: 0)
        #expect(!ok.exceedsTrackLimit)
        #expect(ok.canBurn)
    }

    @Test("Un fichier à 48 kHz passe à 44,1 kHz sans changer de durée, en secteurs entiers")
    func reechantillonnage() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.wav")
        try writeSine(seconds: 2, sampleRate: 48_000, to: url)
        let workspace = try DiscWorkspace(needed: 1_000_000, in: folder)
        let plan = DiscPlanner.audioPlan(sources: [source("A", url: url)], gapSeconds: 0)
        let disc = try DiscAudioPreparer.prepare(plan: plan, in: workspace)
        let track = try #require(disc.tracks.first)
        let size = try #require(try track.file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect((size - DiscAudioPreparer.wavHeaderSize) % DiscMath.audioSectorBytes == 0)
        #expect(size == DiscAudioPreparer.wavHeaderSize + track.sectors * DiscMath.audioSectorBytes)
        // 2 s = 150 secteurs, à un secteur près (l'arrondi du rééchantillonnage et le secteur de remplissage).
        #expect(abs(track.sectors - 150) <= 1)
        #expect(plan.entries[0].sectors == 150)
    }

    @Test("Un fichier mono sort en stéréo, deux voies identiques")
    func monoFichier() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "m.wav")
        try writeSine(seconds: 0.5, channels: 1, to: url)
        let workspace = try DiscWorkspace(needed: 1_000_000, in: folder)
        let disc = try DiscAudioPreparer.prepare(plan: DiscPlanner.audioPlan(sources: [source("M", url: url)], gapSeconds: 0), in: workspace)
        let data = try Data(contentsOf: disc.tracks[0].file).dropFirst(DiscAudioPreparer.wavHeaderSize)
        var identical = 0
        var loud = 0
        for frame in 0..<(data.count / 4) {
            let base = data.startIndex + frame * 4
            if data[base] == data[base + 2] && data[base + 1] == data[base + 3] { identical += 1 }
            if data[base + 1] != 0 { loud += 1 }
        }
        #expect(identical == data.count / 4)
        #expect(loud > 1000)
    }

    @Test("Le dernier secteur est complété de silence ; toutes les pistes sont des secteurs entiers")
    func remplissage() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // 1,003 s : 44 232 images, pas un multiple de 588.
        let urls = try [1.003, 0.4, 2.0].enumerated().map { index, seconds -> URL in
            let url = folder.appending(path: "t\(index).wav")
            try writeSine(seconds: seconds, amplitude: 0.9, to: url)
            return url
        }
        let workspace = try DiscWorkspace(needed: 10_000_000, in: folder)
        let plan = DiscPlanner.audioPlan(sources: urls.map { source($0.lastPathComponent, url: $0) }, gapSeconds: 2)
        let disc = try DiscAudioPreparer.prepare(plan: plan, in: workspace)
        #expect(disc.tracks.count == 3)
        for track in disc.tracks {
            let data = try Data(contentsOf: track.file).dropFirst(DiscAudioPreparer.wavHeaderSize)
            #expect(data.count % DiscMath.audioSectorBytes == 0)
            #expect(data.count == track.sectors * DiscMath.audioSectorBytes)
        }
        let first = try Data(contentsOf: disc.tracks[0].file).dropFirst(DiscAudioPreparer.wavHeaderSize)
        let paddedFrames = disc.tracks[0].sectors * DiscMath.framesPerSector - 44_232
        #expect(paddedFrames > 0)
        #expect(first.suffix(paddedFrames * 4).allSatisfy { $0 == 0 })
        #expect(first.dropLast(paddedFrames * 4).suffix(400).contains { $0 != 0 })
    }

    @Test("Un fichier illisible est signalé dans le plan, pas retiré en silence")
    func illisible() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = folder.appending(path: "bon.wav")
        try writeSine(seconds: 1, to: good)
        let bad = folder.appending(path: "mauvais.wav")
        try Data("pas du son".utf8).write(to: bad)
        let plan = DiscPlanner.audioPlan(sources: [source("Bon", url: good), source("Mauvais", url: bad), source("Absent", url: nil)], gapSeconds: 0)
        #expect(plan.entries.count == 3)
        #expect(plan.burnable.map(\.source.track.title) == ["Bon"])
        #expect(plan.unreadable.map(\.source.track.title) == ["Mauvais", "Absent"])
        #expect(plan.unreadable.allSatisfy { $0.problem != nil })
        #expect(plan.canBurn)
    }
}

@Suite("CD audio : durées et limite")
struct DiscAudioLimitTests {
    @Test("Les secteurs : 75 par seconde, arrondis vers le haut")
    func secteurs() {
        #expect(DiscMath.sectors(forSeconds: 1) == 75)
        #expect(DiscMath.sectors(forSeconds: 1.001) == 76)
        #expect(DiscMath.sectors(forSeconds: 0) == 0)
        #expect(DiscMath.sectors(forFrames: 588) == 1)
        #expect(DiscMath.sectors(forFrames: 589) == 2)
        #expect(DiscMath.defaultAudioCapacity == 360_000)
        #expect(DiscMath.text(sectors: 75 * 245) == "4:05")
        #expect(DiscMath.text(sectors: 75 * 3723) == "1:02:03")
    }

    @Test("Le silence entre pistes compte dans le total : 0 ou 2 s")
    func total() {
        // Trois pistes de 10 s : 3 × 750 secteurs.
        #expect(DiscPlan.audioSectors(of: [750, 750, 750], gapSeconds: 0) == 150 + 2250)
        #expect(DiscPlan.audioSectors(of: [750, 750, 750], gapSeconds: 2) == 150 + 2250 + 2 * 150)
        #expect(DiscPlan.audioSectors(of: [], gapSeconds: 2) == 0)
    }

    @Test("La limite : les mêmes pistes tiennent sans silence et pas avec 2 s")
    func limite() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try (0..<3).map { index -> URL in
            let url = folder.appending(path: "t\(index).wav")
            try writeSine(seconds: 10, to: url)
            return url
        }
        let sources = urls.map { source($0.lastPathComponent, url: $0) }
        // Capacité : 2 500 secteurs. Sans silence 2 400 tiennent ; avec 2 s il en faut 2 700.
        let tight = DiscPlanner.audioPlan(sources: sources, gapSeconds: 0, capacitySectors: 2500)
        #expect(tight.canBurn)
        #expect(tight.remaining == 100)
        #expect(tight.capacityIsReal)
        let gaps = DiscPlanner.audioPlan(sources: sources, gapSeconds: 2, capacitySectors: 2500)
        #expect(!gaps.canBurn)
        #expect(gaps.doesNotFit.map(\.source.track.title) == ["t2.wav"])
        #expect(gaps.usedSectors == 150 + 1500 + 150)
        #expect(gaps.remaining < 0)
        // La capacité du disque inséré l'emporte sur les 80 minutes.
        let defaults = DiscPlanner.audioPlan(sources: sources, gapSeconds: 2)
        #expect(defaults.capacity == 360_000 && !defaults.capacityIsReal && defaults.canBurn)
    }

    @Test("Quatre-vingts minutes : 20 pistes de 4 minutes ne tiennent pas, 19 oui")
    func quatreVingtsMinutes() {
        #expect(DiscPlan.audioSectors(of: Array(repeating: 4 * 60 * 75, count: 19), gapSeconds: 2) <= DiscMath.defaultAudioCapacity)
        #expect(DiscPlan.audioSectors(of: Array(repeating: 4 * 60 * 75, count: 20), gapSeconds: 0) > DiscMath.defaultAudioCapacity)
    }
}

@Suite("CD audio : CD-Text")
struct DiscCDTextTests {
    @Test("Titres et artistes, dans l'ordre, avec le titre du disque")
    func simple() {
        var a = Track(title: "Premier"); a.artist = "Moi"
        let b = Track(title: "Second")
        let text = DiscCDText.make(discTitle: "Mon set", tracks: [a, b])
        #expect(text.disc == .init(title: "Mon set", performer: ""))
        #expect(text.tracks == [.init(title: "Premier", performer: "Moi"), .init(title: "Second", performer: "")])
        #expect(!text.wasShortened && !text.mayBeCut)
    }

    @Test("Les accents du Latin-1 restent, le reste est ramené au plus proche ou en « ? »")
    func nonAscii() {
        #expect(DiscCDText.latin1("Café déjà vu") == "Café déjà vu")
        #expect(DiscCDText.latin1("Ōsaka – Tōkyō") == "Osaka - Tokyo")
        #expect(DiscCDText.latin1("“Hello” … ‘x’") == "\"Hello\" ... 'x'")
        #expect(DiscCDText.latin1("東京 😀") == "?? ?")
        #expect(DiscCDText.latin1("Ligne\nDeux") == "Ligne Deux")
    }

    @Test("Un titre de plus de 160 caractères est raccourci et signalé")
    func long() {
        let text = DiscCDText.make(discTitle: "D", tracks: [Track(title: String(repeating: "é", count: 200))])
        #expect(text.tracks[0].title.count == 160)
        #expect(text.wasShortened)
    }

    @Test("Trop de texte pour un bloc (environ 3 Ko) est signalé")
    func trop() {
        let tracks = (0..<30).map { Track(title: String(repeating: "x", count: 150) + "\($0)") }
        #expect(DiscCDText.make(discTitle: "D", tracks: tracks).mayBeCut)
    }
}

@Suite("CD de MP3")
struct DiscMP3Tests {
    @Test("La taille : un MP3 vaut sa taille, un autre format est estimé à 320 kbit/s ; la limite s'applique")
    func limite() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mp3 = folder.appending(path: "a.mp3")
        try Data(count: 3_000_000).write(to: mp3)
        let wav = folder.appending(path: "b.wav")
        try writeSine(seconds: 10, to: wav)
        let sources = [source("A", url: mp3), source("B", url: wav), source("C", url: mp3)]
        // 3 Mo + 10 s à 40 000 octets/s (400 000) + 3 Mo = 6 400 000 octets.
        let plan = DiscPlanner.mp3Plan(sources: sources, capacityBytes: DiscMath.dataReserve + 6_400_000)
        #expect(plan.entries.map(\.bytes) == [3_000_000, 400_000, 3_000_000])
        #expect(plan.canBurn && plan.remaining == 0)
        let small = DiscPlanner.mp3Plan(sources: sources, capacityBytes: DiscMath.dataReserve + 6_399_999)
        #expect(!small.canBurn)
        #expect(small.doesNotFit.map(\.source.track.title) == ["C"])
        #expect(DiscPlanner.mp3Plan(sources: sources).capacity == DiscMath.defaultDataCapacity - DiscMath.dataReserve)
    }

    @Test("Les noms : numérotés, sûrs pour Joliet (64 caractères, un seul point) et ISO 9660 (8.3)")
    func noms() {
        var track = Track(title: "Mr. X; Y / Z : « le » titre très très très très très très très long")
        track.artist = "Artiste Ōsaka"
        let joliet = DiscMP3Preparer.jolietName(index: 7, track: track)
        #expect(joliet.hasPrefix("07 "))
        #expect(joliet.count <= 64)
        #expect(joliet.hasSuffix(".mp3"))
        #expect(joliet.filter { $0 == "." }.count == 1)
        #expect(!joliet.contains(";") && !joliet.contains("/") && !joliet.contains(":"))
        let iso = DiscMP3Preparer.isoName(index: 7, track: track)
        #expect(iso == "07_MRXYZ.MP3")
        #expect(iso.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_" || $0 == ".") })
        #expect(DiscMP3Preparer.isoName(index: 1, track: Track(title: "日本語")) == "01_.MP3")
    }

    @Test("La préparation : un MP3 reste en place, un autre format est encodé ; la playlist M3U suit l'ordre")
    func preparation() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mp3 = folder.appending(path: "deja.mp3")
        try Data(count: 5000).write(to: mp3)
        let wav = folder.appending(path: "b.wav")
        try writeSine(seconds: 1, to: wav)
        let sources = [source("Un", artist: "Moi", url: wav), source("Deux", artist: nil, url: mp3)]
        let plan = DiscPlanner.mp3Plan(sources: sources)
        let workspace = try DiscWorkspace(needed: plan.workspaceBytes, in: folder)
        let disc = try DiscMP3Preparer.prepare(plan: plan, in: workspace)
        #expect(disc.files.count == 2 && disc.failures.isEmpty)
        #expect(disc.files[0].file.pathExtension == "mp3" && disc.files[0].file.path.hasPrefix(workspace.folder.path))
        #expect(disc.files[0].bytes > 10_000)
        #expect(disc.files[1].file == mp3)
        let m3u = try String(contentsOf: disc.playlist, encoding: .utf8)
        #expect(m3u == "#EXTM3U\r\n#EXTINF:-1,Moi - Un\r\n01 Moi - Un.mp3\r\n#EXTINF:-1,Deux\r\n02 Deux.mp3\r\n")
        #expect(disc.fits(capacity: DiscMath.defaultDataCapacity))
        // Le MP3 d'origine n'a pas bougé.
        #expect(try Data(contentsOf: mp3).count == 5000)
        // Le dossier temporaire part, l'original reste.
        workspace.remove()
        #expect(!FileManager.default.fileExists(atPath: workspace.folder.path))
        #expect(FileManager.default.fileExists(atPath: mp3.path))
    }
}

@Suite("Disque : dossier temporaire")
struct DiscWorkspaceTests {
    @Test("Le dossier est supprimé avec son contenu, une seule fois")
    func nettoyage() throws {
        let parent = try makeFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let workspace = try DiscWorkspace(needed: 10, in: parent)
        try Data("x".utf8).write(to: workspace.folder.appending(path: "piste-01.wav"))
        #expect(FileManager.default.fileExists(atPath: workspace.folder.path))
        workspace.remove()
        #expect(!FileManager.default.fileExists(atPath: workspace.folder.path))
        workspace.remove()
        #expect(FileManager.default.fileExists(atPath: parent.path))
    }

    @Test("Après l'annulation d'une préparation, le dossier peut être supprimé et rien ne reste")
    func annulation() async throws {
        let parent = try makeFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        let url = parent.appending(path: "long.wav")
        try writeSine(seconds: 5, to: url)
        let plan = DiscPlanner.audioPlan(sources: [source("L", url: url)], gapSeconds: 0)
        let workspace = try DiscWorkspace(needed: plan.workspaceBytes, in: parent)
        let task = Task.detached { try DiscAudioPreparer.prepare(plan: plan, in: workspace) }
        task.cancel()
        _ = try? await task.value
        workspace.remove()
        #expect(!FileManager.default.fileExists(atPath: workspace.folder.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Pas assez de place : une erreur claire, et aucun dossier créé")
    func place() throws {
        let parent = try makeFolder()
        defer { try? FileManager.default.removeItem(at: parent) }
        #expect(throws: DiscError.self) {
            try DiscWorkspace(needed: 850_000_000, in: parent, availableSpace: { _ in 100_000_000 })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        let message = DiscError.notEnoughSpace(needed: 850_000_000, available: 100_000_000).localizedDescription
        #expect(message.contains("850") && message.hasSuffix("."))
        // Un disque de la bonne taille passe.
        _ = try DiscWorkspace(needed: 850_000_000, in: parent, availableSpace: { _ in 2_000_000_000 })
    }
}
