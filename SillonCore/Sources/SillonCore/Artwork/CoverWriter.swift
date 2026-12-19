import CTagLib
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pose une pochette dans les fichiers audio.
public enum CoverWriter {
    /// Le plus grand côté d'une pochette écrite : au-delà, les fichiers grossissent pour rien
    /// et certains lecteurs DJ n'affichent plus l'image.
    public static let maxPixelSize = 1000

    public struct Report: Sendable, Equatable {
        public var written = 0
        /// Les morceaux dont le fichier a reçu la pochette (pour le registre).
        public var writtenTracks: [Track.ID] = []
        /// Les morceaux dont le disque n'est pas branché.
        public var unreachable: [String] = []
        /// Les morceaux dont le fichier n'a pas pu être modifié.
        public var failed: [String] = []
    }

    /// Une image (JPEG, PNG, WebP…) prête à intégrer : JPEG classique (pas progressif, que des lecteurs
    /// matériels ne savent pas lire), en sRGB, réduite à `maxPixelSize` pixels de côté. `nil` si ce n'est pas une image.
    public static func prepare(_ image: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maxPixelSize),
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: decoded.width, height: decoded.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        // Un fond blanc sous les images transparentes (PNG) : le JPEG n'a pas de transparence.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        guard let flattened = context.makeImage() else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let settings: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: false],
        ]
        CGImageDestinationAddImage(destination, flattened, settings as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// La taille en pixels d'une image, sans la décoder.
    public static func pixelSize(of image: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// Remplace la pochette de `file` par `jpeg` (déjà passé par `prepare`). Le reste du fichier ne change pas.
    public static func write(_ jpeg: Data, to file: URL) throws {
        try TagWriter.onCopy(of: file) { copy, format in
            jpeg.withUnsafeBytes { bytes in
                sillon_set_cover(copy.path, format, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count)) != 0
            }
        }
    }

    /// Pose la pochette dans les fichiers de ces morceaux, en gardant d'abord l'original de chacun dans l'archive.
    /// `catalog` : l'empreinte des fichiers écrits y est mise à jour (`FileFingerprint`), pour que Sillon ne les signale pas comme modifiés ailleurs.
    public static func apply(_ jpeg: Data, to tracks: [StoredTrack], locations: [MusicLocation.ID: URL], catalog: Catalog? = nil) -> Report {
        var report = Report()
        for stored in tracks {
            guard let file = stored.file, let folder = locations[file.locationID] else {
                report.unreachable.append(stored.track.title)
                continue
            }
            let url = folder.appending(path: file.path)
            // Un fichier déjà modifié ailleurs garde son empreinte d'avant : la pochette ne doit pas cacher cette modification.
            let wasUnchanged = (try? catalog?.isFileUnchanged(trackID: stored.track.id, at: url)) ?? false
            do {
                try TagSync.keepOriginal(file, in: folder)
                try write(jpeg, to: url)
                report.written += 1
                report.writtenTracks.append(stored.track.id)
                if wasUnchanged { try? catalog?.stampFiles(tracks: [stored.track.id], folders: [file.locationID: folder]) }
            } catch {
                report.failed.append(stored.track.title)
            }
        }
        return report
    }
}

/// Compléter un album dont seuls certains morceaux ont une pochette.
public enum CoverCompletion {
    /// La pochette à poser sur les morceaux qui n'en ont pas : celle des autres morceaux, à condition qu'ils
    /// portent tous exactement la même image. Sinon (pochettes différentes d'un morceau à l'autre, fichier
    /// illisible), `nil` : mieux vaut ne rien deviner. `files` : les fichiers des morceaux qui ont une pochette.
    public static func commonCover(of files: [URL]) -> Data? {
        guard !files.isEmpty else { return nil }
        var common: Data?
        for file in files {
            guard let cover = ArtworkReader.cover(of: file) else { return nil }
            if let common, common != cover { return nil }
            common = cover
        }
        return common
    }
}
