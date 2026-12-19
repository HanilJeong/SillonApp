import Foundation
import Testing
@testable import SillonCore

@Suite("Messages d'erreur du moteur")
struct ErrorTextTests {
    /// Les erreurs que l'app peut montrer telles quelles.
    static let errors: [any Error] = [
        TrackAnalyzer.AnalysisError.unreadable,
        Catalog.PlaylistError.unknownPlaylist,
        Catalog.PlaylistError.invalidParent,
        Catalog.PlaylistError.smartPlaylist,
        Catalog.PlaylistError.notSmart,
        TagWriter.WriteError.unsupported,
        TagWriter.WriteError.failed,
        FileAdoption.AdoptionError.nothingRecognized,
        ITunesImporter.ImportError.unreadable(underlying: CocoaError(.fileReadCorruptFile)),
        FileReplacement.ReplacementError.noTrack,
        TagReader.ReadError.notAudio,
        DeviceExporter.ExportError.rootMissing,
        Catalog.OpenError.newerVersion,
        CatalogRelay.RelayError.unreadable,
        LibraryBackup.RestoreError.unreadable,
        LibraryBackup.RestoreError.notABackup,
        LibraryBackup.RestoreError.readOnly,
        UpdateError.translocated,
        UpdateError.runningFromDiskImage,
        UpdateError.readOnlyVolume,
        UpdateError.folderNotWritable,
        UpdateError.notEnoughSpace,
        UpdateError.downloadInterrupted,
        UpdateError.tooLarge,
        UpdateError.signatureRefused,
        UpdateError.imageUnreadable,
        UpdateError.noApp,
        UpdateError.severalApps,
        UpdateError.wrongIdentifier,
        UpdateError.notNewer,
        UpdateError.codeSignatureInvalid,
        UpdateError.installFailed,
        UpdateError.rollbackFailed,
    ]

    @Test("Chaque erreur a une phrase à elle, pas le texte passe-partout de macOS")
    func phrases() {
        for error in Self.errors {
            let text = error.localizedDescription
            // Sans texte, macOS écrit « The operation couldn't be completed. (SillonCore.… error 0.) ».
            #expect(!text.contains("SillonCore"), "\(type(of: error)) : \(text)")
            #expect(text.hasSuffix("."), "\(type(of: error)) : \(text)")
        }
        #expect(Set(Self.errors.map(\.localizedDescription)).count == Self.errors.count)
    }

    @Test("Chaque phrase du moteur a sa version anglaise, avec les mêmes valeurs à insérer")
    func traductions() throws {
        func table(_ language: String) throws -> [String: String] {
            let url = try #require(engineBundle.url(forResource: "Localizable", withExtension: "strings",
                                                    subdirectory: nil, localization: language))
            return try #require(NSDictionary(contentsOf: url) as? [String: String])
        }
        let french = try table("fr"), english = try table("en")
        #expect(Set(french.keys) == Set(english.keys))
        #expect(french.count >= 40)
        // %@ et %lld, numérotés ou non (« %1$@ »), dans le même nombre de chaque sorte.
        func holes(_ text: String) -> [String] {
            text.matches(of: /%(?:\d\$)?(@|lld)/).map { String($0.output.1) }.sorted()
        }
        for (key, value) in english {
            #expect(holes(key) == holes(value), "\(key) → \(value)")
            #expect(french[key] == key)
        }
        #expect(english["Fichier illisible."] == "Unreadable file.")
    }
}
