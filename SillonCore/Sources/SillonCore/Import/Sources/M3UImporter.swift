import Foundation

/// Lit une playlist M3U / M3U8 : une playlist du nom du fichier.
public enum M3UImporter {

    public static func importPlaylist(at url: URL) throws -> SourceImport.Result {
        var builder = SourceLibraryBuilder()
        try read(url, into: &builder)
        return builder.finish()
    }

    /// Plusieurs playlists d'un coup : des fichiers, ou des dossiers dont on prend toutes les playlists
    /// (sous-dossiers compris). Une playlist illisible est notée, les autres arrivent quand même.
    public static func importPlaylists(at urls: [URL]) throws -> SourceImport.Result {
        var files: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?
                    .compactMap { $0 as? URL } ?? []
                files += all.filter { ["m3u", "m3u8"].contains($0.pathExtension.lowercased()) }
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else {
                files.append(url)
            }
        }
        guard let first = files.first else {
            throw SourceImport.ImportError.invalid(urls.first ?? URL(fileURLWithPath: "/"), reason: localized("aucune playlist M3U"))
        }
        if files.count == 1 { return try importPlaylist(at: first) }
        var builder = SourceLibraryBuilder()
        for file in files {
            do {
                try read(file, into: &builder)
            } catch {
                builder.skipped.append(localized("M3U : « \(file.lastPathComponent) » illisible (\(error.localizedDescription))"))
            }
        }
        return builder.finish()
    }

    private static func read(_ url: URL, into builder: inout SourceLibraryBuilder) throws {
        let data = try readFile(url)
        let text: String
        // Les .m3u8 sont en UTF-8 par définition ; les vieux .m3u sont souvent en Windows-1252.
        if var utf8 = String(data: data, encoding: .utf8) {
            if utf8.hasPrefix("\u{FEFF}") { utf8.removeFirst() }
            text = utf8
        } else if url.pathExtension.lowercased() != "m3u8", let ansi = String(data: data, encoding: .windowsCP1252) {
            text = ansi
        } else {
            throw SourceImport.ImportError.invalid(url, reason: localized("encodage illisible"))
        }

        let folder = url.deletingLastPathComponent()
        var ids: [Track.ID] = []
        var info: (title: String, artist: String?, duration: TimeInterval?)?

        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.uppercased().hasPrefix("#EXTINF:") { info = parseInfo(String(line.dropFirst(8))) }
                continue
            }
            let current = info
            info = nil
            guard let file = resolve(line, relativeTo: folder) else {
                builder.skipped.append(localized("M3U : chemin non utilisable « \(line) »"))
                continue
            }
            ids.append(builder.track(at: file, title: current?.title, artist: current?.artist, duration: current?.duration))
        }
        builder.addList(url.deletingPathExtension().lastPathComponent, parent: nil, trackIDs: ids)
    }

    /// `123,Artiste - Titre` : durée, puis texte. Sans « - », tout le texte est le titre.
    private static func parseInfo(_ s: String) -> (title: String, artist: String?, duration: TimeInterval?)? {
        let parts = s.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let duration = Double(parts[0].trimmingCharacters(in: .whitespaces))
        let text = parts[1].trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: " - ") {
            return (String(text[range.upperBound...]), String(text[..<range.lowerBound]), duration)
        }
        return (text, nil, duration)
    }

    private static func resolve(_ line: String, relativeTo folder: URL) -> URL? {
        if line.lowercased().hasPrefix("file:") { return SourceImport.fileURL(fromURLString: line) }
        let path = line.replacingOccurrences(of: "\\", with: "/")
        // Un chemin Windows (« C:/… », « //serveur/… ») n'a pas de sens sur ce Mac.
        if path.hasPrefix("//") || (path.count > 1 && path[path.index(after: path.startIndex)] == ":") { return nil }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return folder.appendingPathComponent(path).standardizedFileURL
    }
}
