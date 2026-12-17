import AVFoundation
import Foundation
import Testing
@testable import SillonCore

/// Chaque test travaille sur une copie d'une fixture, dans un dossier temporaire.
@Suite("Écriture des tags")
struct TagWriterTests {
    static let formats = ["id3v23.mp3", "id3v24.mp3", "aac.m4a", "alac.m4a", "id3.aiff", "id3.wav", "info.wav", "tags.flac",
                          "tags.ogg", "tags.opus", "tags.wma", "tags.wv", "son.dsf"]

    /// Un dossier neuf, supprimé à la fin du test par l'appelant.
    static func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TagWriterTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func copyOfFixture(_ name: String, in folder: URL) throws -> URL {
        let copy = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: TagReaderTests.fixture(name), to: copy)
        return copy
    }

    /// Tous les champs changés, avec des accents, un « & » et des idéogrammes.
    static var changedTrack: Track {
        var track = Track(title: "Café & Crème 日本語の曲")
        track.artist = "Édith & Les Ñandús 渋谷"
        track.albumArtist = "Divers & Associés"
        track.album = "Álbum « spécial » 夜"
        track.composer = "Ø. Compositeur"
        track.genre = "Deep House"
        track.grouping = "Soirée 夏"
        track.comments = "Ça marche très bien 👍"
        track.year = 2024
        track.trackNumber = 7
        track.trackCount = 9
        track.discNumber = 2
        track.discCount = 3
        track.isCompilation = true
        return track
    }

    /// Les octets décodés du fichier, pour savoir si le son a changé.
    static func samples(of file: URL) throws -> [Float] {
        let audio = try SoundFile(forReading: file)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer, frameCount: buffer.frameCapacity)
        let channels = Int(buffer.format.channelCount)
        return (0..<channels).flatMap { Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: Int(buffer.frameLength))) }
    }

    /// La version de l'ID3v2 d'un fichier (3 pour 2.3, 4 pour 2.4) ; `nil` s'il n'y en a pas.
    /// MP3 : l'en-tête « ID3 » est au début ; AIFF et WAV : dans le bloc « ID3 ».
    static func id3Version(of file: URL) throws -> UInt8? {
        let data = try Data(contentsOf: file)
        let start: Int
        if file.pathExtension == "mp3" {
            start = 0
        } else {
            guard let range = data.range(of: Data("ID3 ".utf8)) else { return nil }
            start = range.upperBound + 4
        }
        guard data.count > start + 3, data[start..<start + 3] == Data("ID3".utf8) else { return nil }
        return data[start + 3]
    }

    @Test("Le label et le numéro de catalogue s'écrivent sans toucher au reste", arguments: formats)
    func ecritLabelEtCatalogue(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)
        let before = try await TagReader.read(file)

        var track = before
        track.title = "Ce titre ne doit pas être écrit"
        track.label = "Neon Discs & Frères 夜"
        track.catalogNumber = "GOCA-2001"
        try TagWriter.write(track, fields: [.label, .catalogNumber], to: file)

        var after = try await TagReader.read(file)
        #expect(after.label == "Neon Discs & Frères 夜")
        #expect(after.catalogNumber == "GOCA-2001")
        // Un WAV qui n'avait qu'un bloc INFO reçoit un bloc ID3, et le lecteur d'Apple ne montre alors plus le bloc INFO.
        if name != "info.wav" {
            after.label = before.label
            after.catalogNumber = before.catalogNumber
            #expect(after.tagFields(differingFrom: before).isEmpty)
        }

        // Écrire les infos de toujours (`.all`) n'efface pas le label : une conversion le garde.
        try TagWriter.write(before, to: file)
        #expect(try await TagReader.read(file).label == "Neon Discs & Frères 夜")

        // Un label vide retire le tag.
        track.label = nil
        track.catalogNumber = nil
        try TagWriter.write(track, fields: [.label, .catalogNumber], to: file)
        let emptied = try await TagReader.read(file)
        #expect(emptied.label == nil && emptied.catalogNumber == nil)
    }

    @Test("Chaque format relit ce qu'on y a écrit", arguments: formats)
    func ecritTousLesChamps(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)

        let expected = Self.changedTrack
        try TagWriter.write(expected, to: file)

        let track = try await TagReader.read(file)
        #expect(track.title == expected.title)
        #expect(track.artist == expected.artist)
        #expect(track.albumArtist == expected.albumArtist)
        #expect(track.album == expected.album)
        #expect(track.composer == expected.composer)
        #expect(track.genre == expected.genre)
        #expect(track.grouping == expected.grouping)
        #expect(track.comments == expected.comments)
        #expect(track.year == 2024)
        #expect(track.trackNumber == 7)
        #expect(track.discNumber == 2)
        #expect(track.isCompilation)
        #expect(track.trackCount == 9)
        #expect(track.discCount == 3)
        if file.pathExtension == "flac" {
            // En FLAC, le total s'écrit à part.
            let raw = try Data(contentsOf: file)
            #expect(raw.range(of: Data("TRACKTOTAL=9".utf8)) != nil)
            #expect(raw.range(of: Data("DISCTOTAL=3".utf8)) != nil)
        }
    }

    @Test("Un numéro sans total s'écrit sans total", arguments: ["id3v23.mp3", "aac.m4a", "id3.aiff"])
    func ecritUnNumeroSansTotal(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)

        var track = Self.changedTrack
        track.trackCount = nil
        track.discCount = nil
        try TagWriter.write(track, to: file)

        let read = try await TagReader.read(file)
        #expect(read.trackNumber == 7)
        #expect(read.trackCount == nil)
        #expect(read.discNumber == 2)
        #expect(read.discCount == nil)
    }

    @Test("Un champ vide retire son tag", arguments: formats)
    func retireLesChampsVides(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)

        try TagWriter.write(Track(title: "Seul"), to: file)

        let track = try await TagReader.read(file)
        #expect(track.title == "Seul")
        #expect(track.artist == nil)
        #expect(track.albumArtist == nil)
        #expect(track.album == nil)
        #expect(track.composer == nil)
        #expect(track.genre == nil)
        #expect(track.grouping == nil)
        #expect(track.comments == nil)
        #expect(track.year == nil)
        #expect(track.trackNumber == nil)
        #expect(track.trackCount == nil)
        #expect(track.discNumber == nil)
        #expect(track.discCount == nil)
        #expect(!track.isCompilation)
    }

    @Test("Le son n'est pas abîmé", arguments: formats)
    func neToucheAuSon(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)
        let before = try Self.samples(of: file)
        let durationBefore = try #require(await TagReader.read(file).duration)

        try TagWriter.write(Self.changedTrack, to: file)

        let durationAfter = try #require(await TagReader.read(file).duration)
        #expect(abs(durationAfter - durationBefore) < 0.01)
        let after = try Self.samples(of: file)
        #expect(after.count == before.count)
        // Un MP3 ou un AAC se décode toujours de la même façon : les échantillons doivent être identiques aussi.
        #expect(after == before)
    }

    @Test("Un MP3 enregistré porte un ID3v2.3, même s'il était en 2.4", arguments: ["id3v23.mp3", "id3v24.mp3", "sans-tags.mp3"])
    func ecritEnID3v23(name: String) throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)

        try TagWriter.write(Self.changedTrack, to: file)

        #expect(try Self.id3Version(of: file) == 3)
    }

    @Test("Le bloc ID3 d'un AIFF ou d'un WAV est en version 2.3", arguments: ["id3.aiff", "id3.wav", "info.wav"])
    func ecritLeBlocID3EnVersion23(name: String) throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)

        try TagWriter.write(Self.changedTrack, to: file)

        #expect(try Self.id3Version(of: file) == 3)
    }

    @Test func tientAJourLeBlocInfoDUnWAV() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("info.wav", in: folder)

        try TagWriter.write(Self.changedTrack, to: file)

        // Le bloc INFO existe toujours et porte le nouveau titre, en UTF-8.
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("INFO".utf8)) != nil)
        #expect(raw.range(of: Data(Self.changedTrack.title.utf8)) != nil)
        #expect(raw.range(of: Data("Un commentaire".utf8)) == nil)
    }

    @Test func neCreePasDeTagID3v1() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("sans-tags.mp3", in: folder)

        try TagWriter.write(Self.changedTrack, to: file)

        let raw = try Data(contentsOf: file)
        #expect(raw.suffix(128).prefix(3) != Data("TAG".utf8))
    }

    @Test func tientAJourUnTagID3v1Existant() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("sans-tags.mp3", in: folder)
        // Un tag ID3v1 vide : « TAG » puis 125 octets nuls (le genre 0 est « Blues »).
        var data = try Data(contentsOf: file)
        data.append(Data("TAG".utf8))
        data.append(Data(count: 125))
        try data.write(to: file)

        var track = Track(title: "Titre court")
        track.artist = "Artiste"
        try TagWriter.write(track, to: file)

        let raw = try Data(contentsOf: file)
        let v1 = raw.suffix(128)
        #expect(v1.prefix(3) == Data("TAG".utf8))
        #expect(v1.dropFirst(3).prefix(11) == Data("Titre court".utf8))
        #expect(v1.dropFirst(33).prefix(7) == Data("Artiste".utf8))
    }

    @Test func gardeLaPochetteLeBPMEtLaTonalite() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("pochette.mp3", in: folder)
        let before = try #require(await ArtworkReader.thumbnail(of: file, maxPixelSize: 64))
        #expect(!before.isEmpty)
        let rawBefore = try Data(contentsOf: file)
        #expect(rawBefore.range(of: Data("TBPM".utf8)) != nil)
        #expect(rawBefore.range(of: Data("TKEY".utf8)) != nil)

        try TagWriter.write(Self.changedTrack, to: file)

        let after = await ArtworkReader.thumbnail(of: file, maxPixelSize: 64)
        #expect(after != nil)
        // Les cadres inconnus de nous sont recopiés tels quels, avec leur contenu.
        let raw = try Data(contentsOf: file)
        #expect(raw.range(of: Data("TBPM".utf8)) != nil)
        #expect(raw.range(of: Data("TKEY".utf8)) != nil)
        #expect(raw.range(of: Data([0x31, 0x32, 0x38])) != nil)
        // Et l'ancien titre a bien été remplacé.
        #expect(try await TagReader.read(file).title == Self.changedTrack.title)
    }

    @Test func ecritDansUnFichierSansTag() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("sans-tags.mp3", in: folder)
        // La fixture porte encore un en-tête ID3 (l'encodeur) : on l'ôte pour n'avoir que du son.
        let header = try Data(contentsOf: file).prefix(10)
        let size = header.suffix(4).reduce(0) { $0 << 7 | Int($1) }
        try Data(contentsOf: file).dropFirst(10 + size).write(to: file)
        #expect(try Self.id3Version(of: file) == nil)

        try TagWriter.write(Self.changedTrack, to: file)

        let track = try await TagReader.read(file)
        #expect(track.title == Self.changedTrack.title)
        #expect(track.artist == Self.changedTrack.artist)
    }

    @Test func refuseUneExtensionInconnue() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try Data("texte".utf8).write(to: file)

        #expect(throws: TagWriter.WriteError.unsupported) { try TagWriter.write(Track(title: "x"), to: file) }
        #expect(try Data(contentsOf: file) == Data("texte".utf8))
    }

    @Test func refuseUnFauxFichierSansLeToucherNiLaisserDeTraces() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("faux.mp3", in: folder)
        let before = try Data(contentsOf: file)

        #expect(throws: TagWriter.WriteError.failed) { try TagWriter.write(Self.changedTrack, to: file) }

        #expect(try Data(contentsOf: file) == before)
        // Ni copie de travail oubliée, même cachée.
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["faux.mp3"])
    }

    @Test func laisseLeDossierPropreApresUneEcriture() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("id3v23.mp3", in: folder)

        try TagWriter.write(Self.changedTrack, to: file)

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["id3v23.mp3"])
    }

    @Test func refuseUnFichierQuiNExistePas() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("absent.mp3")

        #expect(throws: TagWriter.WriteError.failed) { try TagWriter.write(Track(title: "x"), to: file) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test("Une date complète reste dans le fichier tant que l'année ne change pas")
    func laDateCompleteEstGardee() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("date.m4a", in: folder)
        let date = Data("2016-05-03T07:00:00Z".utf8)

        var track = try await TagReader.read(file)
        #expect(track.year == 2016)
        track.title = "Autre titre"
        try TagWriter.write(track, to: file)
        #expect(try Data(contentsOf: file).range(of: date) != nil)
        #expect(try await TagReader.read(file).title == "Autre titre")

        track.year = 2017
        try TagWriter.write(track, to: file)
        #expect(try Data(contentsOf: file).range(of: date) == nil)
        #expect(try await TagReader.read(file).year == 2017)
    }

    @Test("Seuls les champs demandés sont écrits : le reste du fichier ne bouge pas",
          arguments: ["id3v23.mp3", "aac.m4a", "id3.aiff", "id3.wav", "tags.flac"])
    func nEcritQueLesChampsDemandes(name: String) async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture(name, in: folder)
        let before = try await TagReader.read(file)

        // Un morceau presque vide : écrit en entier, il effacerait tout le reste.
        var track = Track(title: "Autre titre")
        track.genre = "Ambient"
        try TagWriter.write(track, fields: .genre, to: file)

        let read = try await TagReader.read(file)
        #expect(read.genre == "Ambient")
        #expect(read.tagFields(differingFrom: before) == .genre)
    }

    @Test func sansChampAEcrireLeFichierNEstPasTouche() throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("id3v24.mp3", in: folder)
        let before = try Data(contentsOf: file)
        try TagWriter.write(Self.changedTrack, fields: [], to: file)
        #expect(try Data(contentsOf: file) == before)
    }

    /// `traktor.wav` : un bloc INFO qui porte, en plus du texte, un champ binaire comme ceux de Traktor.
    @Test func lesDonneesDeTraktorDUnWAVSontGardees() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("traktor.wav", in: folder)
        let original = try Data(contentsOf: file)
        let info = try #require(original.range(of: Data("LIST".utf8))).lowerBound
        let size = Int(original[info + 4]) | Int(original[info + 5]) << 8 | Int(original[info + 6]) << 16
        let block = original[info..<(info + 8 + size)]

        try TagWriter.write(Self.changedTrack, to: file)

        // Le bloc INFO est resté tel quel, à l'octet près ; les nouvelles infos sont dans le bloc ID3.
        #expect(try Data(contentsOf: file).range(of: block) != nil)
        let track = try await TagReader.read(file)
        #expect(track.title == Self.changedTrack.title)
        #expect(track.artist == Self.changedTrack.artist)
    }

    /// `traktor.m4a` : des atomes que TagLib ne sait pas relire (les données de Traktor, un doublon).
    @Test func lesAtomesInconnusDUnM4ASontGardes() async throws {
        let folder = try Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Self.copyOfFixture("traktor.m4a", in: folder)
        let kept = ["NTKB\u{0}\u{1}", "premier", "second"].map { Data($0.utf8) }
        #expect(try kept.allSatisfy { try Data(contentsOf: file).range(of: $0) != nil })

        try TagWriter.write(Self.changedTrack, to: file)

        let raw = try Data(contentsOf: file)
        #expect(kept.allSatisfy { raw.range(of: $0) != nil })
        let track = try await TagReader.read(file)
        #expect(track.title == Self.changedTrack.title)
        #expect(track.genre == Self.changedTrack.genre)
    }
}
