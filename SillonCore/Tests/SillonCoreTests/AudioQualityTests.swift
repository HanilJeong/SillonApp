import Foundation
import Testing
@testable import SillonCore

@Suite("Qualité audio")
struct AudioQualityTests {
    /// Sans perte ou avec perte, selon le format réel du fichier.
    @Test("Sans perte ou avec perte selon le format", arguments: [
        ("id3.aiff", true), ("id3.wav", true), ("tags.flac", true), ("alac.m4a", true),
        ("id3v23.mp3", false), ("aac.m4a", false),
    ])
    func distingueSansPerteEtAvecPerte(name: String, lossless: Bool) throws {
        let quality = try AudioQuality(file: TagReaderTests.fixture(name))
        #expect(quality.isLossless == lossless)
        #expect(quality.sampleRate == 44100)
        #expect(quality.bitRate > 0)
        #expect((quality.bitDepth == 0) == !lossless)
    }

    /// Les formats que macOS lit en plus : tous avec perte. L'Opus se décode toujours à 48 kHz.
    @Test("Ogg Vorbis, Opus, AC3 et MP2 sont lus, avec perte", arguments: ["tags.ogg", "tags.opus", "son.ac3", "son.mp2"])
    func litLesAutresFormatsAvecPerte(name: String) throws {
        let quality = try AudioQuality(file: TagReaderTests.fixture(name))
        #expect(!quality.isLossless)
        #expect(quality.bitDepth == 0)
        #expect(quality.sampleRate == (name == "tags.opus" ? 48_000 : 44_100))
    }

    /// Les formats que macOS ne lit pas, décodés par FFmpeg. Le DSD est livré à 88,2 kHz et compte pour 24 bits.
    @Test func litLesFormatsDeFFmpeg() throws {
        let wma = try AudioQuality(file: TagReaderTests.fixture("tags.wma"))
        #expect(!wma.isLossless && wma.bitDepth == 0 && wma.sampleRate == 44_100 && wma.bitRate > 0)
        let wavPack = try AudioQuality(file: TagReaderTests.fixture("tags.wv"))
        #expect(wavPack.isLossless && wavPack.bitDepth == 16 && wavPack.sampleRate == 44_100)
        let dsd = try AudioQuality(file: TagReaderTests.fixture("son.dsf"))
        #expect(dsd.isLossless && dsd.bitDepth == 24 && dsd.sampleRate == 88_200)
    }

    @Test func litLaProfondeurDesFormatsSansPerte() throws {
        for name in ["id3.aiff", "id3.wav", "tags.flac", "alac.m4a"] {
            #expect(try AudioQuality(file: TagReaderTests.fixture(name)).bitDepth == 16, "\(name)")
        }
    }

    /// Les deux fichiers ont la même extension : seul le format réel les distingue.
    @Test func distingueALACetAAC() throws {
        let alac = try AudioQuality(file: TagReaderTests.fixture("alac.m4a"))
        let aac = try AudioQuality(file: TagReaderTests.fixture("aac.m4a"))
        #expect(alac.isLossless && !aac.isLossless)
        #expect(alac.isBetter(than: aac))
        #expect(!aac.isBetter(than: alac))
    }

    @Test func refuseUnFichierQuiNEstPasDuSon() throws {
        let file = try TagReaderTests.fixture("faux.mp3")
        #expect(throws: TagReader.ReadError.self) { try AudioQuality(file: file) }
    }

    @Test func leSansPerteBatToujoursLAvecPerte() {
        let lossless = AudioQuality(isLossless: true, bitRate: 500, sampleRate: 44100, bitDepth: 16)
        let lossy = AudioQuality(isLossless: false, bitRate: 320, sampleRate: 48000, bitDepth: 0)
        #expect(lossless.isBetter(than: lossy))
        #expect(!lossy.isBetter(than: lossless))
    }

    @Test func avecPerteExigeDixPourCentDeDebitEnPlus() {
        func mp3(_ bitRate: Int) -> AudioQuality {
            AudioQuality(isLossless: false, bitRate: bitRate, sampleRate: 44100, bitDepth: 0)
        }
        #expect(mp3(320).isBetter(than: mp3(256)))
        #expect(mp3(220).isBetter(than: mp3(200)))
        #expect(!mp3(219).isBetter(than: mp3(200)))
        #expect(!mp3(200).isBetter(than: mp3(200)))
        #expect(!mp3(128).isBetter(than: mp3(320)))
    }

    @Test func sansPerteCompteLesBitsPuisLaFrequence() {
        func pcm(_ depth: Int, _ rate: Double) -> AudioQuality {
            AudioQuality(isLossless: true, bitRate: 1000, sampleRate: rate, bitDepth: depth)
        }
        #expect(pcm(24, 44100).isBetter(than: pcm(16, 96000)))
        #expect(!pcm(16, 96000).isBetter(than: pcm(24, 44100)))
        #expect(pcm(16, 96000).isBetter(than: pcm(16, 44100)))
        #expect(!pcm(16, 44100).isBetter(than: pcm(16, 44100)))
    }
}
