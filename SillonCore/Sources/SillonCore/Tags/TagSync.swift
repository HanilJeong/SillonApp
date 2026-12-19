import Foundation

/// Reporte dans les fichiers audio les modifications faites dans le catalogue.
///
/// Le catalogue est modifié tout de suite ; le fichier suit dès que son disque est branché.
public enum TagSync {

    public struct Report: Sendable, Equatable {
        public var written = 0
        /// Titres des morceaux dont le fichier n'a pas pu être modifié.
        public var failed: [String] = []
        /// Titres des morceaux dont le fichier a été modifié ailleurs depuis la dernière empreinte : l'écriture attend que
        /// la différence soit vue (`FileChanges`), sans quoi elle écraserait ce qui a été changé dans l'autre logiciel.
        public var changedElsewhere: [String] = []
    }

    /// Écrit les infos en attente dans les fichiers des emplacements joignables.
    /// Les autres attendent le retour de leur disque. Retenues après une restauration (`arePendingWritesHeld`),
    /// elles attendent la décision de l'utilisateur : d'anciennes valeurs ne partent pas dans les fichiers toutes seules.
    public static func flush(_ catalog: Catalog, locations: [MusicLocation.ID: URL]) throws -> Report {
        var report = Report()
        for (row, (stored, fields, generation)) in try catalog.pendingWrites().sorted(by: { $0.key < $1.key }) {
            // Revu à chaque morceau : une restauration a pu arriver pendant le passage.
            if catalog.arePendingWritesHeld { break }
            if let file = stored.file {
                guard let folder = locations[file.locationID] else { continue }
                let url = folder.appending(path: file.path)
                // Un fichier changé ailleurs ne reçoit rien tant que sa différence n'a pas été vue : l'écriture reste en attente.
                if let known = try catalog.stamp(row: row), let current = FileFingerprint(of: url), !known.matches(current) {
                    report.changedElsewhere.append(stored.track.title)
                    continue
                }
                do {
                    try keepOriginal(file, in: folder)
                    let customNames = fields.contains(.customFields) ? try catalog.customFieldNamesToWrite(row: row, track: stored.track) : []
                    try TagWriter.write(stored.track, fields: fields, bpm: stored.bpm, key: stored.key,
                                        customNames: customNames, to: url)
                    try catalog.forgetCustomFieldRemovals(row: row, names: customNames)
                    // L'empreinte est prise une fois l'écriture finie : Sillon ne doit pas se signaler lui-même.
                    try? catalog.stampFiles(rows: [row], folders: [file.locationID: folder])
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
            try catalog.clearPendingWrite(row: row, written: stored.track, fields: fields, generation: generation)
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
