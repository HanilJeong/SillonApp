import Foundation
import Testing
@testable import SillonCore

/// Les fichiers de `Fixtures` sont des sons synthétiques d'une demi-seconde,
/// tous étiquetés « Été indien » des « Les Tests » (sauf indication contraire).
@Suite("Lecture des tags")
struct TagReaderTests {
    static func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    /// Un fichier par format, tous porteurs de tous les tags.
    @Test("Chaque format livre tous ses tags", arguments: [
        "id3v23.mp3", "id3v24.mp3", "aac.m4a", "alac.m4a", "id3.aiff", "id3.wav", "tags.flac", "tags.ogg", "tags.opus",
    ])
    func litLesTagsDeChaqueFormat(name: String) async throws {
        let track = try await TagReader.read(Self.fixture(name))
        #expect(track.title == "Été indien")
        #expect(track.artist == "Les Tests")
        #expect(track.albumArtist == "Divers")
        #expect(track.album == "Façade")
        #expect(track.composer == "Compositeur Ñ")
        #expect(track.genre == "Techno")
        #expect(track.grouping == "Groupe")
        #expect(track.comments == "Un commentaire é")
        #expect(track.year == 2019)
        #expect(track.trackNumber == 3)
        #expect(track.trackCount == 12)
        #expect(track.discNumber == 1)
        #expect(track.discCount == 2)
        #expect(track.isCompilation)
        let duration = try #require(track.duration)
        #expect(abs(duration - 0.5) < 0.1)
    }

    /// WMA et WavPack : macOS ne les lit pas, leurs tags passent par FFmpeg.
    @Test("Les formats décodés par FFmpeg livrent leurs tags", arguments: ["tags.wma", "tags.wv"])
    func litLesTagsParFFmpeg(name: String) async throws {
        let track = try await TagReader.read(Self.fixture(name))
        #expect(track.title == "Été indien")
        #expect(track.artist == "Les Tests")
        #expect(track.albumArtist == "Divers")
        #expect(track.album == "Façade")
        #expect(track.composer == "Compositeur Ñ")
        #expect(track.genre == "Techno")
        #expect(track.comments == "Un commentaire é")
        #expect(track.year == 2019)
        #expect(track.trackNumber == 3)
        #expect(track.trackCount == 12)
        #expect(track.discNumber == 1)
        #expect(track.discCount == 2)
        let duration = try #require(track.duration)
        #expect(abs(duration - 0.5) < 0.1)
    }

    /// Un DSF sans tags : le titre vient du nom du fichier.
    @Test func litUnDSFSansTags() async throws {
        let track = try await TagReader.read(Self.fixture("son.dsf"))
        #expect(track.title == "son")
        #expect(abs((track.duration ?? 0) - 0.1) < 0.02)
    }

    /// Le bloc INFO d'un WAV ne porte que quelques champs, et en UTF-8 mal annoncé.
    @Test func litLeBlocInfoDUnWAV() async throws {
        let track = try await TagReader.read(Self.fixture("info.wav"))
        #expect(track.title == "Été indien")
        #expect(track.artist == "Les Tests")
        #expect(track.genre == "Techno")
        #expect(track.comments == "Un commentaire é")
        #expect(track.album == nil)
        #expect(track.trackNumber == nil)
    }

    @Test func prendLeNomDuFichierSansTitre() async throws {
        let track = try await TagReader.read(Self.fixture("sans-tags.mp3"))
        #expect(track.title == "sans-tags")
        #expect(track.artist == nil)
        #expect(track.year == nil)
        #expect(track.trackNumber == nil)
        #expect(!track.isCompilation)
        #expect(track.duration != nil)
    }

    @Test func refuseUnFichierQuiNEstPasDuSon() async throws {
        let file = try Self.fixture("faux.mp3")
        await #expect(throws: TagReader.ReadError.self) { try await TagReader.read(file) }
    }

    @Test func refuseUneExtensionInconnue() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).txt")
        try Data("texte".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: TagReader.ReadError.self) { try await TagReader.read(file) }
    }

    @Test func separeNumeroEtTotal() {
        #expect(TagReader.numberAndTotal("3/12") == (3, 12))
        #expect(TagReader.numberAndTotal(" 3 / 12 ") == (3, 12))
        #expect(TagReader.numberAndTotal("3") == (3, nil))
        #expect(TagReader.numberAndTotal("abc") == (nil, nil))
        #expect(TagReader.numberAndTotal(nil) == (nil, nil))
        #expect(TagReader.numberAndTotal("2/0") == (2, nil))
    }

    @Test func traduitUnGenreDonneParSonNumero() {
        #expect(TagReader.standardGenre(17) == "Rock")
        #expect(TagReader.standardGenre(18) == "Techno")
        #expect(TagReader.standardGenre(52) == "Electronic")
        #expect(TagReader.standardGenre(200) == nil)
    }
}
