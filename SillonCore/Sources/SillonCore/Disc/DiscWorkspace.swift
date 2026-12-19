import Foundation

/// Le dossier temporaire où le son d'un disque est préparé avant la gravure. Il est supprimé après la gravure
/// et à l'annulation ; les fichiers de la bibliothèque n'y sont jamais écrits ni supprimés.
public final class DiscWorkspace: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private var isRemoved = false

    /// Crée le dossier dans `parent` (le dossier temporaire du Mac par défaut), après avoir vérifié qu'il y a
    /// `needed` octets de libre, avec une marge de 5 %. `availableSpace` : la place libre, pour les tests.
    public init(needed: Int64, in parent: URL = FileManager.default.temporaryDirectory,
                availableSpace: ((URL) -> Int64?)? = nil) throws {
        let available = (availableSpace ?? Self.freeSpace)(parent)
        if let available, available < needed + needed / 20 {
            throw DiscError.notEnoughSpace(needed: needed, available: available)
        }
        folder = parent.appending(path: "SillonDisque-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Supprime le dossier et tout ce qu'il contient. Sans effet la deuxième fois.
    public func remove() {
        lock.lock()
        defer { lock.unlock() }
        guard !isRemoved else { return }
        isRemoved = true
        try? FileManager.default.removeItem(at: folder)
    }

    deinit { remove() }

    static func freeSpace(at url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
}
