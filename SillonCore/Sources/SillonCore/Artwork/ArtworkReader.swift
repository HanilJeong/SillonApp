import AVFoundation
import CSillonDecode
import CTagLib
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Lit la pochette intégrée à un fichier audio.
public enum ArtworkReader {

    /// La pochette de `file`, réduite à `maxPixelSize` pixels de côté et
    /// encodée en JPEG. `nil` si le fichier n'a pas de pochette lisible.
    public static func thumbnail(of file: URL, maxPixelSize: Int) async -> Data? {
        let asset = AVURLAsset(url: file)
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
                if let data = try? await item.load(.dataValue), let thumbnail = downsample(data, maxPixelSize: maxPixelSize) {
                    return thumbnail
                }
            }
        }
        // macOS ne lit pas les pochettes des FLAC : TagLib, si. Ni celles des Ogg, Opus, WMA, WavPack… : FFmpeg, si.
        return cover(of: file).flatMap { downsample($0, maxPixelSize: maxPixelSize) }
    }

    /// Vrai si le fichier porte une pochette.
    public static func hasCover(_ file: URL) -> Bool {
        guard let format = TagWriter.format(of: file) else { return decoderCover(of: file) != nil }
        return sillon_has_cover(file.path, format) != 0
    }

    /// La pochette telle qu'elle est dans le fichier, lue par TagLib, ou par FFmpeg pour les formats que TagLib ne lit pas.
    static func cover(of file: URL) -> Data? {
        guard let format = TagWriter.format(of: file) else { return decoderCover(of: file) }
        var length: UInt32 = 0
        guard let bytes = sillon_read_cover(file.path, format, &length) else { return nil }
        defer { free(bytes) }
        return Data(bytes: bytes, count: Int(length))
    }

    /// La pochette d'un fichier que FFmpeg sait ouvrir (Ogg, Opus, WMA, Monkey's Audio, WavPack, Musepack, DSF).
    static func decoderCover(of file: URL) -> Data? {
        var length: UInt32 = 0
        guard let bytes = sillon_file_cover(file.path, &length) else { return nil }
        defer { free(bytes) }
        return Data(bytes: bytes, count: Int(length))
    }

    /// Réduit une image sans jamais la décoder en entier : une pochette de
    /// 3000 pixels ne coûte pas plus de mémoire qu'une petite.
    static func downsample(_ imageData: Data, maxPixelSize: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
