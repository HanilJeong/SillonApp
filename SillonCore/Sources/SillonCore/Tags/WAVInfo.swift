import Foundation

/// Le bloc INFO d'un WAV (`LIST`/`INFO`), le seul que lit rekordbox (essai du 2026-12-19).
///
/// Sillon l'écrit lui-même, sans TagLib : celui-ci réécrirait tout le bloc et abîmerait ce que Traktor y range
/// (« NITR », qui n'est pas du texte). Ici, seuls les sous-blocs de texte que Sillon tient changent ; tous les
/// autres, et le reste du fichier, sont recopiés à l'octet près.
enum WAVInfo {
    /// Les infos que porte le bloc INFO, avec leur identifiant.
    private static let ids: [(id: String, field: TagFields, value: @Sendable (Track) -> String?)] = [
        ("INAM", .title, { $0.title }),
        ("IART", .artist, { $0.artist }),
        ("IPRD", .album, { $0.album }),
        ("IGNR", .genre, { $0.genre }),
        ("ICMT", .comments, { $0.comments }),
        ("ICRD", .year, { $0.year.map(String.init) }),
        ("ITRK", .track, { $0.trackNumber.map(String.init) }),
    ]

    /// Met à jour le bloc INFO du WAV `file` avec les `fields` de `track`. Un WAV sans bloc INFO en reçoit un, avec
    /// toutes les infos de base du morceau. Faux si le fichier n'a pas pu être lu ou écrit ; un fichier qui n'est pas
    /// un WAV ordinaire (RF64, abîmé) est laissé tel quel.
    static func update(_ file: URL, with track: Track, fields: TagFields) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return false }
        guard let chunks = chunks(of: data) else { return true }
        let infoIndex = chunks.firstIndex { $0.id == "LIST" && $0.body.prefix(4) == Data("INFO".utf8) }
        var subchunks: [(id: String, body: Data)]
        var wanted: [(id: String, field: TagFields, value: @Sendable (Track) -> String?)]
        if let infoIndex {
            guard let parsed = Self.chunks(in: chunks[infoIndex].body.dropFirst(4)) else { return true }
            subchunks = parsed
            wanted = ids.filter { fields.contains($0.field) }
        } else {
            subchunks = []
            wanted = ids
        }
        guard !wanted.isEmpty else { return true }
        var changed = false
        for entry in wanted {
            let text = entry.value(track)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = text.isEmpty ? nil : encoded(text)
            if let index = subchunks.firstIndex(where: { $0.id == entry.id }) {
                if let body {
                    if subchunks[index].body != body { subchunks[index].body = body; changed = true }
                } else {
                    subchunks.remove(at: index)
                    changed = true
                }
            } else if let body {
                subchunks.append((entry.id, body))
                changed = true
            }
        }
        guard changed else { return true }

        var info = Data("INFO".utf8)
        for chunk in subchunks { info.append(rendered(chunk.id, chunk.body)) }
        var body = Data()
        for (index, chunk) in chunks.enumerated() {
            if index == infoIndex {
                body.append(rendered("LIST", info))
            } else {
                body.append(rendered(chunk.id, chunk.body))
            }
        }
        if infoIndex == nil, !subchunks.isEmpty { body.append(rendered("LIST", info)) }
        var output = Data("RIFF".utf8)
        output.append(littleEndian(UInt32(body.count + 4)))
        output.append(Data("WAVE".utf8))
        output.append(body)
        return (try? output.write(to: file, options: .atomic)) != nil
    }

    /// Les blocs d'un WAV, dans l'ordre ; nil si ce n'est pas un WAV RIFF ordinaire.
    private static func chunks(of data: Data) -> [(id: String, body: Data)]? {
        guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8), data[data.startIndex + 8 ..< data.startIndex + 12] == Data("WAVE".utf8)
        else { return nil }
        return chunks(in: data.dropFirst(12))
    }

    /// Une suite de blocs (identifiant, taille, contenu, octet de bourrage) ; nil si elle est abîmée.
    private static func chunks(in data: Data) -> [(id: String, body: Data)]? {
        var result: [(id: String, body: Data)] = []
        var offset = data.startIndex
        while offset + 8 <= data.endIndex {
            guard let id = String(data: data[offset ..< offset + 4], encoding: .isoLatin1) else { return nil }
            let size = Int(data[offset + 4 ..< offset + 8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            let start = offset + 8
            // Un dernier bloc un peu court (fichier coupé) est gardé tel qu'il est.
            let end = min(start + size, data.endIndex)
            result.append((id, Data(data[start ..< end])))
            offset = end + (size & 1)
        }
        // Quelques octets en trop à la fin : on ne sait pas les recopier à l'identique, le fichier reste tel quel.
        return offset >= data.endIndex ? result : nil
    }

    private static func rendered(_ id: String, _ body: Data) -> Data {
        var data = Data(id.utf8)
        data.append(littleEndian(UInt32(body.count)))
        data.append(body)
        if body.count & 1 == 1 { data.append(0) }
        return data
    }

    /// Le texte terminé par un zéro, en UTF-8 : rekordbox le lit ainsi (essai du 2026-12-19 : un titre accentué en
    /// Latin-1 n'était pas lu du tout), comme TagLib et FFmpeg.
    private static func encoded(_ text: String) -> Data {
        var data = Data(text.utf8)
        data.append(0)
        return data
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
