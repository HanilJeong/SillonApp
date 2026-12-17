import Foundation

/// Transforme un dossier de fichiers audio en playlists : une playlist par dossier qui contient
/// de l'audio, un dossier Sillon par dossier qui contient des sous-dossiers.
public enum FolderImporter {

    public static func importFolder(at url: URL) throws -> SourceImport.Result {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SourceImport.ImportError.invalid(url, reason: localized("ce n'est pas un dossier"))
        }
        var builder = SourceLibraryBuilder()
        if let node = try tree(of: url, builder: &builder) { builder.add(node, parent: nil) }
        return builder.finish()
    }

    /// `nil` si le dossier ne contient aucun audio, ni lui ni ses sous-dossiers.
    private static func tree(of folder: URL, builder: inout SourceLibraryBuilder) throws -> PlaylistTreeNode? {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles])
        } catch {
            throw SourceImport.ImportError.unreadable(folder, underlying: error)
        }
        // Ordre du Finder (« 2 » avant « 10 »).
        let sorted = entries.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var node = PlaylistTreeNode(name: folder.lastPathComponent)
        var audio: [Track.ID] = []
        for entry in sorted {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true, values?.isPackage != true {
                if let child = try tree(of: entry, builder: &builder) { node.children.append(child) }
            } else if TagReader.supportedExtensions.contains(entry.pathExtension.lowercased()) {
                audio.append(builder.track(at: entry))
            }
        }
        if !audio.isEmpty { node.trackIDs = audio }
        return node.trackIDs == nil && node.children.isEmpty ? nil : node
    }
}
