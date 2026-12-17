import Foundation

/// L'empreinte d'un fichier : son chemin, sa taille et sa date de modification.
///
/// Un fichier remplacé par un autre au même endroit change d'empreinte : il redevient nouveau.
public struct FileStamp: Codable, Hashable, Sendable {
    public var path: String
    public var size: Int64
    /// Secondes depuis 1970, arrondies à la seconde : l'empreinte reste identique d'un lancement à l'autre.
    public var modified: Int64

    public init(path: String, size: Int64, modified: Int64) {
        self.path = path
        self.size = size
        self.modified = modified
    }

    /// L'empreinte du fichier `url`, ou `nil` s'il n'existe pas.
    public init?(of url: URL) {
        // Pas `resourceValues` : une URL garde en mémoire la taille lue la première fois.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, let date = attributes[.modificationDate] as? Date else { return nil }
        self.init(path: url.path, size: size.int64Value, modified: Int64(date.timeIntervalSince1970))
    }

    public var url: URL { URL(filePath: path) }
}

/// Les fichiers qu'un dossier surveillé (celui de Soulseek) a déjà vus : ajoutés, déjà dans la
/// bibliothèque, refusés ou illisibles. On ne les propose pas deux fois.
public struct HandledFiles: Codable, Sendable, Equatable {
    public private(set) var stamps: Set<FileStamp> = []

    public init() {}

    /// Relit la liste enregistrée ; un fichier absent ou abîmé donne une liste vide.
    public init(contentsOf file: URL) {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(HandledFiles.self, from: data) {
            self = saved
        }
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    public mutating func remember(_ new: [FileStamp]) {
        stamps.formUnion(new)
    }

    /// Les fichiers de `listing` qu'on n'a pas encore traités, dans le même ordre.
    public func newFiles(in listing: [URL]) -> [FileStamp] {
        listing.compactMap { FileStamp(of: $0) }.filter { !stamps.contains($0) }
    }
}
