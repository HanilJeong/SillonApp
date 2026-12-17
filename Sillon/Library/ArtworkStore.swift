import AppKit
import SillonCore

/// Fournit les pochettes, en gardant de petites versions en cache.
///
/// Une pochette est lue une seule fois dans le fichier audio, réduite, puis
/// rangée dans le dossier de caches du Mac : elle reste visible même disque débranché.
final class ArtworkStore {
    private let memory = NSCache<NSUUID, NSImage>()
    private let folder: URL
    /// Les lectures en cours : deux demandes simultanées de la même pochette n'en font qu'une.
    private var loading: [Track.ID: Task<Data?, Never>] = [:]

    init(folder: URL) {
        self.folder = folder
        // Au plus ~150 Mo de pochettes décodées en mémoire.
        memory.totalCostLimit = 150_000_000
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// La pochette du morceau `trackID`. `file` est son fichier audio s'il est joignable.
    func image(for trackID: Track.ID, file: URL?) async -> NSImage? {
        if let cached = memory.object(forKey: trackID as NSUUID) { return cached }

        // Une cellule déjà repartie (défilement rapide) ne fait pas ouvrir le fichier pour rien.
        if Task.isCancelled { return nil }
        let load: Task<Data?, Never>
        if let running = loading[trackID] {
            load = running
        } else {
            let cacheFile = folder.appending(path: "\(trackID.uuidString).jpg")
            let pixelSize = Theme.coverPixelSize
            load = Task.detached(priority: .utility) { () -> Data? in
                if let cached = try? Data(contentsOf: cacheFile) { return cached }
                guard let file else { return nil }
                // Un fichier vide retient « pas de pochette », pour ne pas relire le fichier audio à chaque fois.
                let thumbnail = await ArtworkReader.thumbnail(of: file, maxPixelSize: pixelSize) ?? Data()
                try? thumbnail.write(to: cacheFile)
                return thumbnail
            }
            loading[trackID] = load
        }
        let data = await load.value
        loading[trackID] = nil

        guard let data, let image = NSImage(data: data) else { return nil }
        memory.setObject(image, forKey: trackID as NSUUID, cost: Theme.coverPixelSize * Theme.coverPixelSize * 4)
        return image
    }

    /// Oublie les pochettes de ces morceaux (elles viennent d'être remplacées dans leurs fichiers).
    func forget(_ trackIDs: [Track.ID]) {
        for id in trackIDs {
            memory.removeObject(forKey: id as NSUUID)
            try? FileManager.default.removeItem(at: folder.appending(path: "\(id.uuidString).jpg"))
        }
    }

    /// Oublie tout (après un nouvel import, les morceaux ont changé).
    func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}
