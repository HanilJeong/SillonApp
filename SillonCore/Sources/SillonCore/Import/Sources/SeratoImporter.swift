import Foundation

/// Lit les « crates » de Serato : `<volume>/_Serato_/Subcrates/<nom>.crate`.
///
/// Un fichier `.crate` est une suite de blocs `tag (4 octets) + longueur (UInt32 big-endian) + données`.
/// Chaque morceau est un bloc `otrk` qui contient un bloc `ptrk` : le chemin du fichier en UTF-16BE,
/// relatif à la racine du volume. Les sous-crates s'écrivent « Parent%%Enfant.crate ».
///
/// Toute la collection est dans `_Serato_/database V2`, au même format : un bloc `otrk` par morceau, avec son
/// chemin (`pfil`), son commentaire (`tcom`) et sa date d'ajout (`uadd`, secondes depuis 1970).
public enum SeratoImporter {

    private final class CrateNode {
        var name: String
        var file: URL?
        var children: [CrateNode] = []
        init(name: String) { self.name = name }
    }

    /// - Parameters:
    ///   - url: le dossier `_Serato_`, ou la racine du volume qui le contient.
    ///   - volumeRoot: la racine à laquelle les chemins des crates sont relatifs. Par défaut la racine
    ///     du disque qui contient `_Serato_` (`/` pour celui du dossier Musique du Mac).
    public static func importLibrary(at url: URL, volumeRoot: URL? = nil) throws -> SourceImport.Result {
        let seratoFolder = url.lastPathComponent == "_Serato_" ? url : url.appendingPathComponent("_Serato_")
        let root = volumeRoot
            ?? (try? seratoFolder.resourceValues(forKeys: [.volumeURLKey]).volume)
            ?? seratoFolder.deletingLastPathComponent()
        let subcrates = seratoFolder.appendingPathComponent("Subcrates")

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: subcrates, includingPropertiesForKeys: nil)
        } catch {
            throw SourceImport.ImportError.unreadable(subcrates, underlying: error)
        }

        // Arbre des crates d'après les « %% » de leurs noms.
        let top = CrateNode(name: "")
        for file in files where file.pathExtension.lowercased() == "crate" {
            var node = top
            for part in file.deletingPathExtension().lastPathComponent.components(separatedBy: "%%") {
                if let existing = node.children.first(where: { $0.name == part }) {
                    node = existing
                } else {
                    let child = CrateNode(name: part)
                    node.children.append(child)
                    node = child
                }
            }
            node.file = file
        }

        var builder = SourceLibraryBuilder()

        func sorted(_ nodes: [CrateNode]) -> [CrateNode] {
            nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        func convert(_ node: CrateNode) -> PlaylistTreeNode? {
            var result = PlaylistTreeNode(name: node.name)
            if let file = node.file {
                do {
                    let paths = try cratePaths(in: readFile(file), url: file)
                    result.trackIDs = paths.map { builder.track(at: root.appendingPathComponent($0)) }
                } catch {
                    builder.skipped.append(localized("Serato : crate « \(node.name) » illisible (\(error.localizedDescription))"))
                }
            }
            result.children = sorted(node.children).compactMap(convert)
            // Une crate illisible sans enfants disparaît (déjà signalée dans `skipped`).
            return result.trackIDs == nil && result.children.isEmpty ? nil : result
        }

        for child in sorted(top.children) {
            // Une crate parente qui a aussi ses propres morceaux devient un dossier + une playlist du même
            // nom dedans (voir `SourceLibraryBuilder.add`) : un dossier Sillon ne contient pas de morceaux.
            if let node = convert(child) { builder.add(node, parent: nil) }
        }
        // Le reste de la collection, avec ce que Serato en sait. Les morceaux déjà vus dans une crate
        // gardent leur place : on lit donc la base d'abord dans un second assembleur, pour ses infos.
        let database = seratoFolder.appendingPathComponent("database V2")
        if FileManager.default.fileExists(atPath: database.path) {
            do {
                var full = SourceLibraryBuilder()
                for entry in try databaseEntries(in: readFile(database), url: database) {
                    full.track(at: root.appendingPathComponent(entry.path), dateAdded: entry.dateAdded, comments: entry.comments)
                }
                builder.merge(collection: full.tracks)
            } catch {
                builder.skipped.append(localized("Serato : collection illisible (\(error.localizedDescription)), seules les crates sont reprises"))
            }
        }
        return builder.finish()
    }

    /// Les chemins (`ptrk`) des morceaux d'une crate, dans l'ordre.
    static func cratePaths(in data: Data, url: URL) throws -> [String] {
        var paths: [String] = []
        for block in try blocks(in: data, url: url) where block.tag == "otrk" {
            for inner in try blocks(in: block.data, url: url) where inner.tag == "ptrk" {
                guard let path = String(data: inner.data, encoding: .utf16BigEndian) else {
                    throw SourceImport.ImportError.invalid(url, reason: localized("chemin illisible"))
                }
                paths.append(String(path.drop(while: { $0 == "/" })))
            }
        }
        return paths
    }

    /// Les morceaux de `database V2`, dans l'ordre.
    static func databaseEntries(in data: Data, url: URL) throws -> [(path: String, comments: String?, dateAdded: Date?)] {
        var entries: [(path: String, comments: String?, dateAdded: Date?)] = []
        for block in try blocks(in: data, url: url) where block.tag == "otrk" {
            var path: String?, comments: String?, dateAdded: Date?
            for inner in try blocks(in: block.data, url: url) {
                switch inner.tag {
                case "pfil": path = String(data: inner.data, encoding: .utf16BigEndian)
                case "tcom": comments = String(data: inner.data, encoding: .utf16BigEndian)
                case "uadd" where inner.data.count == 4:
                    let seconds = inner.data.reduce(0) { $0 << 8 | Int($1) }
                    if seconds > 0 { dateAdded = Date(timeIntervalSince1970: TimeInterval(seconds)) }
                default: break
                }
            }
            if let path { entries.append((String(path.drop(while: { $0 == "/" })), comments, dateAdded)) }
        }
        return entries
    }

    private static func blocks(in data: Data, url: URL) throws -> [(tag: String, data: Data)] {
        var result: [(tag: String, data: Data)] = []
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            guard i + 8 <= bytes.count else { throw SourceImport.ImportError.invalid(url, reason: localized("bloc tronqué")) }
            let tag = String(decoding: bytes[i..<i + 4], as: UTF8.self)
            let length = bytes[i + 4..<i + 8].reduce(0) { $0 << 8 | Int($1) }
            i += 8
            guard i + length <= bytes.count else { throw SourceImport.ImportError.invalid(url, reason: localized("bloc « \(tag) » tronqué")) }
            result.append((tag, Data(bytes[i..<i + length])))
            i += length
        }
        return result
    }
}
