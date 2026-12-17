import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SillonCore

@Suite("Pochettes")
struct CoverTests {
    /// Une image PNG transparente de `width` × `height`, à moitié rouge.
    static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func properties(_ image: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test func uneGrandeImageDevientUnJPEGSimpleDe1000Pixels() throws {
        let jpeg = try #require(CoverWriter.prepare(try Self.png(width: 3000, height: 2400)))
        let properties = try Self.properties(jpeg)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1000)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 800)
        let jfif = properties[kCGImagePropertyJFIFDictionary] as? [CFString: Any]
        #expect(jfif?[kCGImagePropertyJFIFIsProgressive] as? Bool != true)
        #expect(CoverWriter.pixelSize(of: jpeg)! == (1000, 800))
    }

    @Test func unePetiteImageGardeSaTaille() throws {
        let jpeg = try #require(CoverWriter.prepare(try Self.png(width: 600, height: 600)))
        #expect(CoverWriter.pixelSize(of: jpeg)! == (600, 600))
        #expect(CoverWriter.prepare(Data("pas une image".utf8)) == nil)
    }

    @Test(arguments: TagWriterTests.formats + ["pochette.mp3", "sans-tags.mp3"])
    func laPochetteSEcritDansChaqueFormat(_ name: String) async throws {
        let folder = try TagWriterTests.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try TagWriterTests.copyOfFixture(name, in: folder)
        let before = try await TagReader.read(file)
        let jpeg = try #require(CoverWriter.prepare(try Self.png(width: 1200, height: 1200)))

        try CoverWriter.write(jpeg, to: file)

        let thumbnail = try #require(await ArtworkReader.thumbnail(of: file, maxPixelSize: 2000))
        #expect(CoverWriter.pixelSize(of: thumbnail)! == (1000, 1000))
        // Le reste du fichier n'a pas bougé.
        let after = try await TagReader.read(file)
        #expect(after.title == before.title)
        #expect(after.artist == before.artist)
        #expect(after.album == before.album)
        // La durée d'un WMA est une estimation de FFmpeg, qui bouge d'un dixième de seconde avec la taille de l'en-tête.
        #expect(abs((after.duration ?? 0) - (before.duration ?? 0)) < (name.hasSuffix(".wma") ? 0.15 : 0.05))
        // Une deuxième pochette remplace la première au lieu de s'y ajouter.
        let second = try #require(CoverWriter.prepare(try Self.png(width: 500, height: 500)))
        try CoverWriter.write(second, to: file)
        let replaced = try #require(await ArtworkReader.thumbnail(of: file, maxPixelSize: 2000))
        #expect(CoverWriter.pixelSize(of: replaced)! == (500, 500))
    }

    @Test func appliquerGardeLOriginalEtSignaleLesAbsents() throws {
        let root = try TagWriterTests.scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let music = root.appending(path: "Musique/Artiste")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        let file = music.appending(path: "a.mp3")
        try FileManager.default.copyItem(at: try TagReaderTests.fixture("id3v23.mp3"), to: file)
        let original = try Data(contentsOf: file)
        let here = UUID(), elsewhere = UUID()
        let tracks = [StoredTrack(track: Track(title: "Ici"), file: FileReference(locationID: here, path: "Musique/Artiste/a.mp3")),
                      StoredTrack(track: Track(title: "Ailleurs"), file: FileReference(locationID: elsewhere, path: "Musique/b.mp3"))]
        let jpeg = try #require(CoverWriter.prepare(try Self.png(width: 400, height: 400)))

        let report = CoverWriter.apply(jpeg, to: tracks, locations: [here: root])

        #expect(report.written == 1)
        #expect(report.unreachable == ["Ailleurs"])
        #expect(report.failed.isEmpty)
        #expect(try Data(contentsOf: root.appending(path: "Archive/Originaux/Artiste/a.mp3")) == original)
        #expect(try Data(contentsOf: file) != original)
    }
}

/// Les formats que ni macOS ni TagLib ne lisent : leur pochette passe par FFmpeg.
/// Chaque fichier `pochette.*` porte la même image rouge de 64 pixels.
@Suite("Pochettes lues par FFmpeg")
struct DecoderCoverTests {
    @Test("Ogg, Opus, WMA, WavPack et DSF livrent leur pochette", arguments: ["pochette.ogg", "pochette.opus", "pochette.wma", "pochette.wv", "pochette.dsf"])
    func litLaPochette(name: String) async throws {
        let file = try TagReaderTests.fixture(name)
        #expect(ArtworkReader.hasCover(file))
        let cover = try #require(ArtworkReader.cover(of: file))
        #expect(cover.prefix(2) == Data([0xFF, 0xD8]))
        let size = try #require(CoverWriter.pixelSize(of: cover))
        #expect(size.width == 64 && size.height == 64)
        #expect(await ArtworkReader.thumbnail(of: file, maxPixelSize: 32) != nil)
        // La pochette ne gêne pas la lecture du son.
        #expect(try SoundFile(forReading: file).length > 0)
    }

    @Test("Sans pochette : rien", arguments: ["tags.ogg", "tags.wma", "tags.wv", "son.dsf"])
    func sansPochette(name: String) throws {
        let file = try TagReaderTests.fixture(name)
        #expect(!ArtworkReader.hasCover(file))
        #expect(ArtworkReader.cover(of: file) == nil)
    }

    @Test("La pochette suit le morceau converti", arguments: ["pochette.ogg", "pochette.wma"])
    func conversion(name: String) async throws {
        let sandbox = try Sandbox()
        let job = try #require(BatchConverter.plan([(try TagReaderTests.fixture(name), nil)], target: .mp3, folder: sandbox.root).first)
        let result = try await BatchConverter.run(job, target: .mp3)
        #expect(ArtworkReader.hasCover(result.file))
    }
}
