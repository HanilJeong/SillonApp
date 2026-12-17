import Foundation

/// Reporte dans les fichiers audio les modifications faites dans le catalogue.
///
/// Le catalogue est modifié tout de suite ; le fichier suit dès que son disque est branché.
public enum TagSync {

    public struct Report: Sendable, Equatable {
        public var written = 0
        /// Titres des morceaux dont le fichier n'a pas pu être modifié.
        public var failed: [String] = []
    }

    /// Écrit les infos en attente dans les fichiers des emplacements joignables.
    /// Les autres attendent le retour de leur disque.
    public static func flush(_ catalog: Catalog, locations: [MusicLocation.ID: URL]) throws -> Report {
        var report = Report()
        for (row, (stored, fields)) in try catalog.pendingWrites().sorted(by: { $0.key < $1.key }) {
            if let file = stored.file {
                guard let folder = locations[file.locationID] else { continue }
                do {
                    try keepOriginal(file, in: folder)
                    try TagWriter.write(stored.track, fields: fields, to: folder.appending(path: file.path))
                    report.written += 1
                } catch TagWriter.WriteError.unsupported {
                    // Un format où Sillon n'écrit pas : inutile de réessayer.
                    report.failed.append(stored.track.title)
                } catch {
                    report.failed.append(stored.track.title)
                    // Le fichier est toujours là (disque plein ou protégé, débranché en cours de route) :
                    // l'écriture reste en attente, pour la prochaine fois. Un fichier disparu, lui, n'attend plus rien.
                    if FileManager.default.fileExists(atPath: folder.appending(path: file.path).path) { continue }
                }
            }
            try catalog.clearPendingWrite(row: row)
        }
        return report
    }

    /// Avant la toute première écriture dans un fichier, on en garde l'original dans l'archive.
    /// Sur un disque APFS, cette copie est un clone : elle ne prend pas de place.
    static func keepOriginal(_ file: FileReference, in folder: URL) throws {
        let relative = file.path.hasPrefix(LocationFolder.music + "/") ? String(file.path.dropFirst(LocationFolder.music.count + 1)) : file.path
        try FileAdoption.clone(folder.appending(path: file.path),
                               to: folder.appending(path: "\(LocationFolder.archive)/\(originals)/\(relative)"))
    }

    static let originals = "Originaux"
}
