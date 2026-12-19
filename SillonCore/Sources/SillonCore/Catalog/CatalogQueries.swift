import Foundation
import GRDB

/// Une playlist telle que la colonne de gauche en a besoin : sans la liste de ses morceaux.
public struct PlaylistSummary: Identifiable, Hashable, Sendable {
    public let id: Playlist.ID
    public var name: String
    public var parentID: Playlist.ID?
    public var isFolder: Bool
    /// Une playlist intelligente : son contenu se calcule d'après ses règles.
    public var isSmart = false
    public var trackCount: Int
}

/// Un morceau tel qu'il est rangé dans le catalogue, avec l'endroit où se trouve son fichier.
public struct StoredTrack: Hashable, Sendable {
    public var track: Track
    /// `nil` tant que le morceau n'est relié à aucun fichier.
    public var file: FileReference?
    /// Trouvés par l'analyse du son ; `nil` tant que le morceau n'est pas analysé.
    public var bpm: Double?
    /// L'analyse n'est pas sûre de ce BPM (il peut être aux 4/3, au double…) et il n'a pas été corrigé à la main.
    public var isBPMDoubtful = false
    public var key: MusicalKey?
    /// Vrai une fois le morceau analysé par la version actuelle de l'analyse (même sans résultat).
    public var isAnalyzed = false
    /// Les défauts trouvés par le contrôle qualité, du plus grave au moins grave.
    public var qualityIssues: [QualityReport.Issue] = []
    /// Format, débit, fréquence… connus une fois le morceau analysé.
    public var properties: FileProperties?
}

/// Les propriétés d'un fichier audio, à afficher en clair.
public struct FileProperties: Hashable, Sendable {
    /// « MP3 », « AAC », « ALAC », « AIFF », « WAV » ou « FLAC ».
    public var format: String
    public var isLossless: Bool
    /// Débit du son seul, en kbit/s.
    public var bitRate: Int
    public var sampleRate: Double
    /// Bits par échantillon ; 0 pour un format compressé.
    public var bitDepth: Int
    public var channels: Int

    public init(format: String, isLossless: Bool, bitRate: Int, sampleRate: Double, bitDepth: Int, channels: Int) {
        self.format = format
        self.isLossless = isLossless
        self.bitRate = bitRate
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.channels = channels
    }

    /// Le nom du format d'après l'extension : un `.m4a` contient de l'AAC, ou de l'ALAC s'il est sans perte.
    public static func formatName(path: String, isLossless: Bool) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "m4a", "m4p", "m4v", "mp4": isLossless ? "ALAC" : "AAC"
        case "aif", "aiff", "aifc": "AIFF"
        case "": "?"
        case let other: other.uppercased()
        }
    }
}

/// Une façon de regrouper les morceaux pour parcourir la bibliothèque.
public enum TrackGrouping: Hashable, Sendable {
    case artist, genre, label

    /// Le nom du groupe d'un morceau, en SQL. Un nom fait d'espaces compte comme vide.
    var key: String {
        switch self {
        case .artist: "TRIM(COALESCE(track.artist, ''))"
        case .genre: "TRIM(COALESCE(track.genre, ''))"
        case .label: "TRIM(COALESCE(track.label, ''))"
        }
    }
}

/// Un artiste ou un genre, avec son nombre de morceaux.
public struct TrackGroup: Identifiable, Hashable, Sendable {
    public var id: String { name }
    /// Vide pour les morceaux sans artiste (ou sans genre).
    public var name: String
    public var trackCount: Int
}

/// Un album, déduit des morceaux qui portent le même nom d'album et le même artiste.
public struct AlbumSummary: Identifiable, Hashable, Sendable {
    public var id: String { artist + "\u{1F}" + title }
    /// Vide pour les morceaux sans album.
    public var title: String
    /// Vide pour une compilation.
    public var artist: String
    public var isCompilation: Bool
    public var trackCount: Int
    /// Date d'ajout du morceau le plus récent de l'album.
    public var dateAdded: Date?
    public var year: Int?
    /// Un morceau de l'album, pour en lire la pochette.
    public var coverTrackID: Track.ID
    public var coverFile: FileReference?
}

/// Ce que la liste de morceaux doit afficher : où chercher, quoi filtrer, comment trier.
public struct TrackQuery: Hashable, Sendable {
    public enum Scope: Hashable, Sendable {
        case allTracks
        case playlist(Playlist.ID)
        case album(title: String, artist: String)
        /// Les morceaux d'un artiste ou d'un genre ; un nom vide désigne ceux qui n'en ont pas.
        case artist(String)
        case genre(String)
        case label(String)
        /// Les morceaux à qui le contrôle qualité a trouvé un défaut.
        case qualityIssues
        /// Les morceaux présents plusieurs fois, groupe par groupe.
        case duplicates
        /// Les morceaux qui remplissent des règles, sans playlist : « tous les morceaux de 1999 ».
        case rules(SmartRules)
    }

    public enum SortKey: String, Hashable, Sendable, CaseIterable {
        case title, artist, album, genre, year, duration, rating, playCount, dateAdded, bpm, key, quality
        case format, bitRate, sampleRate, bitDepth
        case lastPlayed, composer, comments, grouping
        case label, catalogNumber, country
        case remixer, featuring, mixName
        case loved
    }

    public var scope: Scope
    /// Texte tapé dans la recherche ; vide = pas de filtre.
    public var search = ""
    /// Des filtres en plus, sur n'importe quelle vue : un morceau doit les remplir tous
    /// (chacun peut dire « au moins une de ces conditions » : House ou Techno).
    public var filters: [SmartRules] = []
    /// `nil` = ordre naturel : celui de la playlist, ou artiste puis album pour toute la bibliothèque.
    public var sortKey: SortKey?
    public var ascending = true

    public init(scope: Scope = .allTracks) {
        self.scope = scope
    }
}

extension Catalog {

    // MARK: - Écrire

    /// Remplace tout le contenu du catalogue par `library`.
    ///
    /// `backups` : où déposer une copie du catalogue juste avant. Les cues rekordbox des morceaux remplacés sont mis
    /// de côté (`cueStash`), pas effacés.
    public func replaceContents(with library: Library, backups: URL? = nil) throws {
        if let backups { try backUp(into: backups, force: true) }
        try db.write { db in
            try Self.stashCues(db, rows: nil, reason: .iTunesReimport)
            try PlaylistEntryRecord.deleteAll(db)
            try PlaylistRecord.deleteAll(db)
            try TrackRecord.deleteAll(db)

            var trackRows: [Track.ID: Int64] = [:]
            for track in library.tracks {
                var record = TrackRecord(track: track)
                try record.insert(db)
                trackRows[track.id] = record.rowID
                // Le catalogue vient d'être vidé, l'historique d'avant est parti avec les morceaux : chacun repart de sa première ligne.
                try Self.record(db, row: record.rowID!, kind: .added,
                                detail: track.sourceLocation.map { ["sourceLocation": $0.absoluteString] },
                                date: track.dateAdded ?? Date())
            }

            // Les playlists d'abord, leurs parents ensuite : un dossier peut
            // apparaître après ses enfants dans la liste.
            var playlistRows: [Playlist.ID: Int64] = [:]
            for (position, playlist) in library.playlists.enumerated() {
                var record = PlaylistRecord(
                    id: playlist.id, name: playlist.name, parentRowID: nil,
                    isFolder: playlist.kind == .folder, position: position,
                    externalIDs: playlist.externalIDs)
                try record.insert(db)
                playlistRows[playlist.id] = record.rowID
            }
            for playlist in library.playlists {
                guard let row = playlistRows[playlist.id] else { continue }
                if let parentID = playlist.parentID, let parentRow = playlistRows[parentID] {
                    try db.execute(sql: "UPDATE playlist SET parentRowID = ? WHERE rowID = ?", arguments: [parentRow, row])
                }
                for (position, trackID) in playlist.trackIDs.enumerated() {
                    guard let trackRow = trackRows[trackID] else { continue }
                    try PlaylistEntryRecord(playlistRowID: row, position: position, trackRowID: trackRow).insert(db)
                }
            }
        }
        // Un gros import gonfle le journal de SQLite : on le vide pour que le
        // catalogue ne pèse pas plus que nécessaire sur le disque.
        _ = try db.writeWithoutTransaction { try $0.checkpoint(.truncate) }
    }

    // MARK: - Lire

    public func trackCount() throws -> Int {
        try db.read { try TrackRecord.fetchCount($0) }
    }

    /// Les playlists et dossiers, dans l'ordre d'affichage : comme iTunes, les dossiers
    /// d'abord, puis par nom (« Set 9 » avant « Set 10 »).
    ///
    /// Avec `countingSmart: false`, une playlist intelligente n'est pas comptée (son nombre est 0) :
    /// c'est le coût d'un `COUNT(*)` chacune, que `smartPlaylistCounts()` fait à part.
    public func playlistSummaries(countingSmart: Bool = true) throws -> [PlaylistSummary] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT playlist.id, playlist.name, parent.id AS parentID, playlist.isFolder, playlist.smartRules,
                       (SELECT COUNT(*) FROM playlistEntry WHERE playlistRowID = playlist.rowID) AS trackCount
                FROM playlist
                LEFT JOIN playlist AS parent ON parent.rowID = playlist.parentRowID
                ORDER BY playlist.isFolder DESC, playlist.name \(Self.textOrder), playlist.position
                """).map { row in
                var count: Int = row["trackCount"]
                let rules = (row["smartRules"] as Data?).flatMap { try? JSONDecoder().decode(SmartRules.self, from: $0) }
                if let rules, countingSmart {
                    let (filter, arguments) = rules.trackFilter()
                    count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track WHERE \(filter)", arguments: arguments) ?? 0
                }
                return PlaylistSummary(id: row["id"], name: row["name"], parentID: row["parentID"],
                                       isFolder: row["isFolder"], isSmart: rules != nil, trackCount: count)
            }
        }
    }

    /// Le nombre de morceaux de chaque playlist intelligente.
    public func smartPlaylistCounts() throws -> [Playlist.ID: Int] {
        try db.read { db in
            var counts: [Playlist.ID: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, smartRules FROM playlist WHERE smartRules IS NOT NULL") {
                guard let rules = (row["smartRules"] as Data?).flatMap({ try? JSONDecoder().decode(SmartRules.self, from: $0) }) else { continue }
                let (filter, arguments) = rules.trackFilter()
                counts[row["id"]] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track WHERE \(filter)", arguments: arguments) ?? 0
            }
            return counts
        }
    }

    /// Les numéros de ligne des morceaux à afficher, dans l'ordre.
    ///
    /// C'est une liste de simples nombres, légère même pour toute la
    /// bibliothèque ; le détail de chaque morceau se demande ensuite par
    /// petits paquets avec `tracks(rows:)`.
    public func trackRows(matching query: TrackQuery) throws -> [Int64] {
        var (sql, arguments, naturalOrder) = try rowsSQL(query)
        if let key = query.sortKey {
            // À égalité complète (un morceau deux fois dans une playlist), l'ordre de la vue départage :
            // ses places restent dans l'ordre de la playlist, d'un tri à l'autre.
            naturalOrder = Self.order(by: key, ascending: query.ascending) + ", " + naturalOrder
        } else if !query.ascending {
            naturalOrder += " DESC"
        }
        sql += " ORDER BY " + naturalOrder
        return try db.read { try Int64.fetchAll($0, sql: sql, arguments: arguments) }
    }

    /// Les valeurs de ce champ parmi les morceaux de la vue, sans tenir compte de ses filtres : de quoi les proposer
    /// à cocher. Les genres d'un morceau qui en a plusieurs sont comptés un par un. Sans les valeurs vides.
    public func values(of field: SmartCondition.Field, in query: TrackQuery) throws -> [String] {
        var unfiltered = query
        unfiltered.filters = []
        let (sql, arguments, _) = try rowsSQL(unfiltered)
        let column = SmartCondition(field, .is).column
        let found = try db.read { db in
            try Optional<String>.fetchAll(db, sql: "SELECT DISTINCT CAST(\(column) AS TEXT) FROM track WHERE track.rowID IN (\(sql))",
                                          arguments: arguments).compactMap(\.self)
        }
        let values = field == .genre ? found.flatMap { Track.genres(in: $0) } : found
        return Array(Set(values.filter { !$0.isEmpty })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// La requête SQL des morceaux d'une vue (sans leur ordre), ses arguments, et l'ordre naturel de la vue.
    private func rowsSQL(_ query: TrackQuery) throws -> (sql: String, arguments: StatementArguments, naturalOrder: String) {
        var sql: String
        var arguments: StatementArguments = []
        var naturalOrder: String

        switch query.scope {
        case .allTracks:
            sql = "SELECT track.rowID FROM track WHERE 1"
            naturalOrder = Self.order(by: .artist, ascending: true)
        case .playlist(let id) where try smartRules(of: id) != nil:
            let (filter, filterArguments) = try smartRules(of: id)!.trackFilter()
            sql = "SELECT track.rowID FROM track WHERE \(filter)"
            arguments += filterArguments
            naturalOrder = Self.order(by: .artist, ascending: true)
        case .playlist(let id):
            sql = """
                SELECT track.rowID FROM playlistEntry
                JOIN playlist ON playlist.rowID = playlistEntry.playlistRowID
                JOIN track ON track.rowID = playlistEntry.trackRowID
                WHERE playlist.id = ?
                """
            arguments += [id.uuidString]
            naturalOrder = "playlistEntry.position"
        case .album(let title, let artist):
            sql = "SELECT track.rowID FROM track WHERE \(Self.albumKey) = ? AND \(Self.albumArtistKey) = ?"
            arguments += [title, artist]
            naturalOrder = "track.discNumber, track.trackNumber, track.title \(Self.textOrder)"
        case .artist(let name):
            sql = "SELECT track.rowID FROM track WHERE \(TrackGrouping.artist.key) = ?"
            arguments += [name]
            naturalOrder = Self.order(by: .album, ascending: true)
        case .label(let name):
            sql = "SELECT track.rowID FROM track WHERE \(TrackGrouping.label.key) = ?"
            arguments += [name]
            naturalOrder = Self.order(by: .album, ascending: true)
        case .genre(let name) where name.isEmpty:
            sql = "SELECT track.rowID FROM track WHERE \(TrackGrouping.genre.key) = ''"
            naturalOrder = Self.order(by: .artist, ascending: true)
        case .genre(let name):
            // Un morceau à plusieurs genres (« Electro, Acid House ») figure sous chacun.
            sql = "SELECT track.rowID FROM track WHERE instr(\(Self.genreList), ',' || ? || ',') > 0"
            arguments += [name]
            naturalOrder = Self.order(by: .artist, ascending: true)
        case .rules(let rules):
            let (filter, filterArguments) = rules.trackFilter()
            sql = "SELECT track.rowID FROM track WHERE \(filter)"
            arguments += filterArguments
            naturalOrder = Self.order(by: .artist, ascending: true)
        case .qualityIssues:
            sql = """
                SELECT track.rowID FROM track JOIN analysis ON analysis.trackRowID = track.rowID
                WHERE analysis.qualityIssues > 0
                """
            naturalOrder = Self.order(by: .quality, ascending: true)
        case .duplicates:
            let duplicates = try duplicateGroups().flatMap { $0 }
            sql = "SELECT track.rowID FROM track WHERE track.rowID IN (\(duplicates.map(String.init).joined(separator: ",")))"
            // Les versions d'un même morceau côte à côte.
            naturalOrder = "track.artist \(Self.textOrder), track.title \(Self.textOrder), track.duration"
        }

        if let pattern = FTS5Pattern(matchingAllPrefixesIn: query.search) {
            sql += " AND track.rowID IN (SELECT rowid FROM trackSearch WHERE trackSearch MATCH ?)"
            arguments += [pattern]
        }
        let (conditions, filterArguments) = Self.filterConditions(query.filters)
        for condition in conditions { sql += " AND " + condition }
        arguments += filterArguments
        return (sql, arguments, naturalOrder)
    }

    /// Une condition SQL par groupe de règles non vide, que le morceau doit toutes remplir (listes de morceaux, albums, groupes).
    private static func filterConditions(_ filters: [SmartRules]) -> ([String], StatementArguments) {
        var conditions: [String] = []
        var arguments: StatementArguments = []
        for rules in filters where !rules.conditions.isEmpty {
            let (filter, filterArguments) = rules.trackFilter()
            conditions.append("(\(filter))")
            arguments += filterArguments
        }
        return (conditions, arguments)
    }

    /// Le détail des morceaux demandés, rangés par numéro de ligne.
    public func tracks(rows: [Int64]) throws -> [Int64: StoredTrack] {
        try db.read { db in
            var result: [Int64: StoredTrack] = [:]
            for record in try TrackRecord.fetchAll(db, keys: rows) {
                if let row = record.rowID { result[row] = StoredTrack(track: record.track, file: nil) }
            }
            let files = try Row.fetchAll(db, sql: """
                SELECT trackFile.trackRowID, location.id, trackFile.path
                FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                WHERE trackFile.trackRowID IN (\(rows.map(String.init).joined(separator: ",")))
                """)
            for file in files {
                result[file[0]]?.file = FileReference(locationID: file[1], path: file[2])
            }
            let analyses = try Row.fetchAll(db, sql: """
                SELECT trackRowID, bpm, key, version >= ?, qualityIssues,
                       \(Self.qualityField("isLossless")), \(Self.qualityField("bitRate")), \(Self.qualityField("sampleRate")),
                       \(Self.qualityField("bitDepth")), \(Self.qualityField("channels")),
                       NOT bpmEdited AND bpmConfidence < \(TempoDetector.doubtfulConfidence)
                FROM analysis
                WHERE trackRowID IN (\(rows.map(String.init).joined(separator: ",")))
                """, arguments: [TrackAnalyzer.version])
            for analysis in analyses {
                result[analysis[0]]?.bpm = analysis[1]
                result[analysis[0]]?.isBPMDoubtful = (analysis[10] as Bool?) ?? false
                result[analysis[0]]?.key = (analysis[2] as Int?).flatMap(MusicalKey.init(index:))
                result[analysis[0]]?.isAnalyzed = analysis[3]
                result[analysis[0]]?.qualityIssues = QualityReport.Issue.issues(in: analysis[4] ?? 0)
                if let isLossless: Bool = analysis[5], let path = result[analysis[0]]?.file?.path {
                    result[analysis[0]]?.properties = FileProperties(
                        format: FileProperties.formatName(path: path, isLossless: isLossless), isLossless: isLossless,
                        bitRate: analysis[6] ?? 0, sampleRate: analysis[7] ?? 0, bitDepth: analysis[8] ?? 0, channels: analysis[9] ?? 0)
                }
            }
            return result
        }
    }

    // MARK: - Albums

    static let albumKey = "COALESCE(track.album, '')"
    /// Les genres d'un morceau entre virgules, sans espace, avec une virgule à chaque bout : « ,Electro,Acid House, ».
    static let genreList = "(',' || REPLACE(TRIM(COALESCE(track.genre, '')), ', ', ',') || ',')"
    /// L'artiste d'un album : celui de l'album s'il est renseigné, sinon celui du morceau.
    /// Les compilations sont regroupées sans artiste.
    static let albumArtistKey = "(CASE WHEN track.isCompilation THEN '' ELSE COALESCE(NULLIF(track.albumArtist, ''), track.artist, '') END)"

    /// Les artistes ou les genres de la bibliothèque, par ordre alphabétique, avec leur nombre
    /// de morceaux. Les morceaux sans artiste (ou sans genre) forment un groupe au nom vide.
    /// `filters` : seuls les morceaux qui les remplissent sont comptés.
    public func groups(by grouping: TrackGrouping, filters: [SmartRules] = []) throws -> [TrackGroup] {
        let (conditions, arguments) = Self.filterConditions(filters)
        let groups = try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(grouping.key) AS name, COUNT(*) FROM track
                \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
                GROUP BY name ORDER BY name \(Self.textOrder)
                """, arguments: arguments).map { TrackGroup(name: $0[0], trackCount: $0[1]) }
        }
        guard grouping == .genre, groups.contains(where: { $0.name.contains(",") }) else { return groups }
        // Un morceau à plusieurs genres compte sous chacun d'eux.
        var counts: [String: Int] = [:]
        for group in groups {
            let names = Track.genres(in: group.name)
            for name in names.isEmpty ? [""] : names { counts[name, default: 0] += group.trackCount }
        }
        return counts.map { TrackGroup(name: $0.key, trackCount: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Les albums, du plus récemment ajouté au plus ancien ; ou, avec `byArtist`, rangés par
    /// artiste puis par titre.
    /// `withoutCover` : seulement les albums dont au moins un morceau n'a pas de pochette (`trackCount` compte alors ceux-là).
    /// `toLookUp` : seulement les albums dont la fiche de disque reste à chercher (même compte).
    /// `filters` : seulement les albums dont au moins un morceau les remplit (même compte).
    public func albums(search: String = "", byArtist: Bool = false, withoutCover: Bool = false,
                       toLookUp: Bool = false, filters: [SmartRules] = []) throws -> [AlbumSummary] {
        let order = byArtist
            ? "album.groupArtist \(Self.textOrder), album.groupTitle \(Self.textOrder)"
            : "album.dateAdded DESC, album.groupTitle \(Self.textOrder)"
        var conditions: [String] = []
        var arguments: StatementArguments = []
        if let pattern = FTS5Pattern(matchingAllPrefixesIn: search) {
            conditions.append("track.rowID IN (SELECT rowid FROM trackSearch WHERE trackSearch MATCH ?)")
            arguments += [pattern]
        }
        if withoutCover {
            conditions.append("track.rowID IN (SELECT trackRowID FROM cover WHERE NOT hasCover)")
        }
        if toLookUp {
            conditions.append("track.releaseState = \(ReleaseState.toLookUp.rawValue)")
        }
        let (filterConditions, filterArguments) = Self.filterConditions(filters)
        conditions += filterConditions
        arguments += filterArguments
        return try albums(conditions: conditions, arguments: arguments, order: order)
    }

    /// Le nombre d'albums dont la fiche de disque reste à chercher.
    public func albumsToLookUpCount() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM (SELECT 1 FROM track WHERE releaseState = \(ReleaseState.toLookUp.rawValue)
                                      GROUP BY \(Self.albumKey), \(Self.albumArtistKey))
                """) ?? 0
        }
    }

    /// L'album du morceau `row`, tel que la grille des albums le montre ; `nil` si le morceau n'existe pas.
    public func album(containing row: Int64) throws -> AlbumSummary? {
        let keys = try db.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.albumKey) AS title, \(Self.albumArtistKey) AS artist FROM track WHERE rowID = ?",
                             arguments: [row])
        }
        guard let keys else { return nil }
        let title: String = keys["title"], artist: String = keys["artist"]
        return try albums(conditions: ["\(Self.albumKey) = ?", "\(Self.albumArtistKey) = ?"], arguments: [title, artist],
                          order: "album.groupTitle").first
    }

    private func albums(conditions: [String], arguments: StatementArguments, order: String) throws -> [AlbumSummary] {
        let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT album.*, track.id AS coverTrackID, location.id AS locationID, trackFile.path
                FROM (
                    SELECT \(Self.albumKey) AS groupTitle, \(Self.albumArtistKey) AS groupArtist,
                           MAX(track.isCompilation) AS isCompilation, COUNT(*) AS trackCount,
                           MAX(track.dateAdded) AS dateAdded, MAX(track.year) AS year,
                           MIN(track.rowID) AS coverRow
                    FROM track \(filter)
                    GROUP BY groupTitle, groupArtist
                ) AS album
                JOIN track ON track.rowID = album.coverRow
                LEFT JOIN trackFile ON trackFile.trackRowID = track.rowID
                LEFT JOIN location ON location.rowID = trackFile.locationRowID
                ORDER BY \(order)
                """, arguments: arguments).map { row in
                var file: FileReference?
                if let locationID: UUID = row["locationID"], let path: String = row["path"] {
                    file = FileReference(locationID: locationID, path: path)
                }
                return AlbumSummary(title: row["groupTitle"], artist: row["groupArtist"], isCompilation: row["isCompilation"],
                                    trackCount: row["trackCount"], dateAdded: row["dateAdded"], year: row["year"],
                                    coverTrackID: row["coverTrackID"], coverFile: file)
            }
        }
    }

    // MARK: - Compteurs de lecture

    /// Un morceau a été écouté jusqu'au bout : une lecture de plus, datée.
    public func recordPlay(row: Int64, at date: Date = Date()) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET playCount = playCount + 1, lastPlayed = ? WHERE rowID = ?",
                           arguments: [date, row])
        }
    }

    /// Un morceau a été passé juste après son début.
    public func recordSkip(row: Int64) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE track SET skipCount = skipCount + 1 WHERE rowID = ?", arguments: [row])
        }
    }

    // MARK: - Emplacements et fichiers

    /// Retient un emplacement et le dossier où on vient de le voir.
    public func saveLocation(_ location: MusicLocation, folder: URL) throws {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO location (id, name, lastPath) VALUES (?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET name = excluded.name, lastPath = excluded.lastPath
                """, arguments: [location.id.uuidString, location.name, folder.path])
        }
    }

    /// Les emplacements connus du catalogue, avec le dossier où chacun a été vu pour la dernière fois.
    public func knownLocations() throws -> [MusicLocation: URL] {
        try db.read { db in
            var result: [MusicLocation: URL] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, name, lastPath FROM location WHERE lastPath IS NOT NULL") {
                result[MusicLocation(id: row["id"], name: row["name"])] = URL(filePath: row["lastPath"], directoryHint: .isDirectory)
            }
            return result
        }
    }

    /// Relie des morceaux (par numéro de ligne) à leur fichier. Le registre note le changement de fichier
    /// (`kind` et `detail` disent pourquoi : un remplacement, par exemple).
    /// `folders` : les dossiers des emplacements, pour noter l'empreinte des fichiers (`FileFingerprint`) maintenant qu'ils sont posés ;
    /// sans eux, l'empreinte est « pas encore connue » et la prochaine passe la note.
    public func setFiles(_ files: [Int64: FileReference], kind: TrackEvent.Kind = .file, detail: [String: String]? = nil,
                         stampingIn folders: [MusicLocation.ID: URL] = [:]) throws {
        try db.write { db in try Self.link(files, db, kind: kind, detail: detail, folders: folders) }
    }

    /// `kind` à `nil` : pas de ligne au registre (un morceau qu'on vient d'ajouter a déjà sa ligne « ajout »).
    private static func link(_ files: [Int64: FileReference], _ db: Database, kind: TrackEvent.Kind?, detail: [String: String]?,
                             folders: [MusicLocation.ID: URL] = [:]) throws {
        let now = Date()
        var locationRows: [MusicLocation.ID: Int64] = [:]
        for (trackRow, file) in files {
            if locationRows[file.locationID] == nil {
                locationRows[file.locationID] = try Int64.fetchOne(
                    db, sql: "SELECT rowID FROM location WHERE id = ?", arguments: [file.locationID.uuidString])
            }
            guard let locationRow = locationRows[file.locationID] else { continue }
            let previous = try Row.fetchOne(db, sql: "SELECT locationRowID, path FROM trackFile WHERE trackRowID = ?", arguments: [trackRow])
            try db.execute(sql: "INSERT OR REPLACE INTO trackFile (trackRowID, locationRowID, path) VALUES (?, ?, ?)",
                           arguments: [trackRow, locationRow, file.path])
            // L'empreinte, prise une fois le fichier en place ; le `INSERT OR REPLACE` ci-dessus l'avait remise à « inconnue ».
            if let folder = folders[file.locationID], let stamp = FileFingerprint(of: folder.appending(path: file.path)) {
                try db.execute(sql: "UPDATE trackFile SET size = ?, modified = ? WHERE trackRowID = ?",
                               arguments: [stamp.size, stamp.modified.timeIntervalSince1970, trackRow])
            }
            let isNew = previous.map { $0[0] as Int64 != locationRow || $0[1] as String != file.path } ?? true
            if let kind, isNew {
                try record(db, row: trackRow, kind: kind, field: "file", old: previous?[1], new: file.path, detail: detail, date: now)
            }
            // Un autre fichier (une meilleure version, par exemple) sera analysé à nouveau.
            if previous != nil, isNew {
                try db.execute(sql: "UPDATE analysis SET version = 0 WHERE trackRowID = ?", arguments: [trackRow])
                try db.execute(sql: "DELETE FROM cover WHERE trackRowID = ?", arguments: [trackRow])
            }
        }
    }

    /// Ajoute un morceau et son fichier ; rend son numéro de ligne.
    @discardableResult
    public func add(_ track: Track, file: FileReference, stampingIn folders: [MusicLocation.ID: URL] = [:]) throws -> Int64 {
        try db.write { db in
            var record = TrackRecord(track: track)
            try record.insert(db)
            let row = record.rowID!
            try Self.record(db, row: row, kind: .added, detail: ["file": file.path], date: track.dateAdded ?? Date())
            try Self.link([row: file], db, kind: nil, detail: nil, folders: folders)
            return row
        }
    }

    /// Les morceaux du catalogue qui sont le même enregistrement que `track` : même titre et
    /// même artiste (sans tenir compte de la casse), même durée à deux secondes près.
    /// L'intervalle sur la durée (avec une marge) passe par l'index et écarte presque tout avant la
    /// comparaison des textes ; `ABS` garde le critère exact.
    public func duplicates(of track: Track) throws -> [Int64: StoredTrack] {
        guard let duration = track.duration else { return [:] }
        let collation = "COLLATE \(DatabaseCollation.localizedCaseInsensitiveCompare.name)"
        let rows = try db.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT rowID FROM track
                WHERE duration BETWEEN ? AND ? AND ABS(duration - ?) <= 2
                  AND title \(collation) = ? AND COALESCE(artist, '') \(collation) = ?
                """, arguments: [duration - 2.001, duration + 2.001, duration, track.title, track.artist ?? ""])
        }
        return rows.isEmpty ? [:] : try tracks(rows: rows)
    }

    /// Les numéros de ligne des morceaux `ids` ; ceux qui ne sont plus dans le catalogue manquent.
    public func rows(ofTrackIDs ids: [Track.ID]) throws -> [Track.ID: Int64] {
        let wanted = Set(ids.map(\.uuidString))
        return try db.read { db in
            var result: [Track.ID: Int64] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT rowID, id FROM track") {
                let text: String = row["id"]
                if wanted.contains(text), let id = UUID(uuidString: text) { result[id] = row["rowID"] }
            }
            return result
        }
    }

    /// Vrai si au moins un morceau est encore relié à ce fichier.
    public func isUsed(_ file: FileReference) throws -> Bool {
        try db.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                               WHERE location.id = ? AND trackFile.path = ?)
                """, arguments: [file.locationID.uuidString, file.path]) ?? false
        }
    }

    /// Les morceaux qui ne sont reliés à aucun fichier, par numéro de ligne.
    public func tracksWithoutFile() throws -> [Int64: Track] {
        try db.read { db in
            let records = try TrackRecord.fetchAll(db, sql: """
                SELECT * FROM track WHERE rowID NOT IN (SELECT trackRowID FROM trackFile) ORDER BY rowID
                """)
            return Dictionary(uniqueKeysWithValues: records.compactMap { record in
                record.rowID.map { ($0, record.track) }
            })
        }
    }

    /// Quelques anciens emplacements de fichiers, pour reconnaître d'où vient la bibliothèque.
    public func sourceLocations(limit: Int) throws -> [URL] {
        try db.read { db in
            try URL.fetchAll(db, sql: "SELECT sourceLocation FROM track WHERE sourceLocation IS NOT NULL LIMIT ?",
                             arguments: [limit])
        }
    }

    public func trackWithoutFileCount() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track WHERE rowID NOT IN (SELECT trackRowID FROM trackFile)") ?? 0
        }
    }

    /// Les chemins déjà occupés dans un emplacement.
    public func usedPaths(in locationID: MusicLocation.ID) throws -> Set<String> {
        try db.read { db in
            try Set(String.fetchAll(db, sql: """
                SELECT trackFile.path FROM trackFile JOIN location ON location.rowID = trackFile.locationRowID
                WHERE location.id = ?
                """, arguments: [locationID.uuidString]))
        }
    }

    /// Tout le catalogue d'un coup (pour l'export vers d'autres logiciels et pour les tests).
    public func library() throws -> Library {
        try db.read { db in
            let trackRecords = try TrackRecord.order(Column("rowID")).fetchAll(db)
            let trackIDs = Dictionary(uniqueKeysWithValues: trackRecords.compactMap { record in
                record.rowID.map { ($0, record.track.id) }
            })

            let playlistRecords = try PlaylistRecord.order(Column("position")).fetchAll(db)
            let playlistIDs = Dictionary(uniqueKeysWithValues: playlistRecords.compactMap { record in
                record.rowID.map { ($0, record.id) }
            })
            var entries: [Int64: [Track.ID]] = [:]
            for entry in try PlaylistEntryRecord.order(Column("playlistRowID"), Column("position")).fetchAll(db) {
                if let trackID = trackIDs[entry.trackRowID] {
                    entries[entry.playlistRowID, default: []].append(trackID)
                }
            }

            let playlists = playlistRecords.map { record in
                var playlist = Playlist(
                    id: record.id, name: record.name,
                    parentID: record.parentRowID.flatMap { playlistIDs[$0] },
                    kind: record.isFolder ? .folder : .list(trackIDs: entries[record.rowID ?? -1] ?? []))
                playlist.externalIDs = record.externalIDs
                return playlist
            }
            return Library(tracks: trackRecords.map(\.track), playlists: playlists)
        }
    }

    /// Ce que les logiciels DJ doivent voir : les morceaux reliés à un fichier et toutes les
    /// playlists, dans l'ordre de la colonne de gauche, chaque dossier suivi de son contenu.
    public func exportContents() throws -> ITunesExporter.Contents {
        try db.read { db in
            var tracks: [ITunesExporter.Contents.Item] = []
            let rows = try Row.fetchCursor(db, sql: """
                SELECT track.*, location.lastPath AS locationFolder, trackFile.path AS filePath
                FROM track
                JOIN trackFile ON trackFile.trackRowID = track.rowID
                JOIN location ON location.rowID = trackFile.locationRowID
                WHERE location.lastPath IS NOT NULL
                ORDER BY track.rowID
                """)
            while let row = try rows.next() {
                let record = try TrackRecord(row: row)
                guard let number = record.rowID else { continue }
                let folder: String = row["locationFolder"], path: String = row["filePath"]
                tracks.append(.init(number: number, track: record.track, file: URL(filePath: folder).appending(path: path)))
            }
            let exported = Set(tracks.map(\.number))

            var entries: [Int64: [Int64]] = [:]
            for entry in try PlaylistEntryRecord.order(Column("playlistRowID"), Column("position")).fetchAll(db)
            where exported.contains(entry.trackRowID) {
                entries[entry.playlistRowID, default: []].append(entry.trackRowID)
            }

            let records = try PlaylistRecord.fetchAll(db, sql: """
                SELECT * FROM playlist ORDER BY isFolder DESC, name \(Self.textOrder), position
                """)
            // Une playlist intelligente sort comme une playlist ordinaire, avec son contenu du moment.
            for record in records {
                guard let number = record.rowID,
                      let rules = record.smartRules.flatMap({ try? JSONDecoder().decode(SmartRules.self, from: $0) })
                else { continue }
                entries[number] = try Self.smartTrackRows(rules, db).filter(exported.contains)
            }
            let ids = Dictionary(uniqueKeysWithValues: records.compactMap { record in record.rowID.map { ($0, record.id) } })
            var playlists: [ITunesExporter.Contents.List] = []
            func append(childrenOf parent: Int64?) {
                for record in records where record.parentRowID == parent {
                    guard let number = record.rowID else { continue }
                    playlists.append(.init(number: number, id: record.id, name: record.name,
                                           parentID: parent.flatMap { ids[$0] }, isFolder: record.isFolder,
                                           externalIDs: record.externalIDs, items: entries[number] ?? []))
                    if record.isFolder { append(childrenOf: number) }
                }
            }
            append(childrenOf: nil)

            let folder = try String.fetchOne(db, sql: "SELECT lastPath FROM location WHERE lastPath IS NOT NULL ORDER BY rowID")
            return ITunesExporter.Contents(musicFolder: folder.map { URL(filePath: $0).appending(path: LocationFolder.music) },
                                           tracks: tracks, playlists: playlists)
        }
    }

    // MARK: - Tri

    /// Tri des textes à la façon du Finder : sans tenir compte de la casse ni
    /// des accents, et « Piste 2 » avant « Piste 10 ».
    private static let textOrder = "COLLATE \(DatabaseCollation.localizedStandardCompare.name)"

    /// Une valeur du verdict du contrôle qualité (rangé en JSON), pour l'afficher ou trier dessus.
    static func qualityField(_ name: String, table: String = "analysis") -> String {
        "json_extract(CAST(\(table).quality AS TEXT), '$.\(name)')"
    }

    /// Le nom du format d'un morceau, comme à l'affichage (extension, et pour un .m4a, AAC ou ALAC) ;
    /// `NULL` tant que le morceau n'est pas analysé.
    static let formatSQL: String = {
        let lossless = "(SELECT \(qualityField("isLossless")) FROM analysis WHERE analysis.trackRowID = track.rowID)"
        let path = "(SELECT lower(path) FROM trackFile WHERE trackFile.trackRowID = track.rowID)"
        return """
            CASE WHEN \(lossless) IS NULL THEN NULL
                 WHEN \(path) LIKE '%.m4a' THEN (CASE WHEN \(lossless) THEN 'ALAC' ELSE 'AAC' END)
                 WHEN \(path) LIKE '%.mp3' THEN 'MP3' WHEN \(path) LIKE '%.flac' THEN 'FLAC'
                 WHEN \(path) LIKE '%.wav' THEN 'WAV' WHEN \(path) LIKE '%.ogg' THEN 'OGG'
                 WHEN \(path) LIKE '%.opus' THEN 'OPUS' WHEN \(path) LIKE '%.ac3' THEN 'AC3'
                 WHEN \(path) LIKE '%.mp2' THEN 'MP2' WHEN \(path) LIKE '%.wma' THEN 'WMA'
                 WHEN \(path) LIKE '%.ape' THEN 'APE' WHEN \(path) LIKE '%.wv' THEN 'WV'
                 WHEN \(path) LIKE '%.mpc' THEN 'MPC' WHEN \(path) LIKE '%.dsf' THEN 'DSF'
                 WHEN \(path) LIKE '%.shn' THEN 'SHN' WHEN \(path) LIKE '%.spc' THEN 'SPC'
                 WHEN \(path) LIKE '%.vgm' OR \(path) LIKE '%.vgz' THEN 'VGM'
                 WHEN \(path) LIKE '%.nsf' OR \(path) LIKE '%.nsfe' THEN 'NSF' WHEN \(path) LIKE '%.gbs' THEN 'GBS'
                 WHEN \(path) LIKE '%.gym' THEN 'GYM' WHEN \(path) LIKE '%.hes' THEN 'HES'
                 WHEN \(path) LIKE '%.kss' THEN 'KSS' WHEN \(path) LIKE '%.ay' THEN 'AY'
                 WHEN \(path) LIKE '%.sap' THEN 'SAP' ELSE 'AIFF' END
            """
    }()

    static func order(by key: TrackQuery.SortKey, ascending: Bool) -> String {
        let direction = ascending ? "ASC" : "DESC"
        // À égalité, on retombe sur l'ordre d'un album : disque, puis piste.
        let withinAlbum = "track.album \(textOrder), track.discNumber, track.trackNumber, track.title \(textOrder)"
        switch key {
        case .title: return "track.title \(textOrder) \(direction), track.artist \(textOrder)"
        case .artist: return "track.artist \(textOrder) \(direction), \(withinAlbum)"
        case .album: return "track.album \(textOrder) \(direction), track.discNumber, track.trackNumber"
        case .genre: return "track.genre \(textOrder) \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .year: return "track.year \(direction), \(withinAlbum)"
        case .duration: return "track.duration \(direction)"
        case .rating: return "track.rating \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .loved: return "track.isLoved \(direction), track.rating \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .playCount: return "track.playCount \(direction), track.title \(textOrder)"
        case .dateAdded: return "track.dateAdded \(direction), \(withinAlbum)"
        // Les morceaux jamais lus à la fin.
        case .lastPlayed: return "track.lastPlayed IS NULL, track.lastPlayed \(direction), \(withinAlbum)"
        case .composer, .comments, .grouping, .label, .catalogNumber, .country, .remixer, .featuring, .mixName:
            return "track.\(key.rawValue) \(textOrder) \(direction), track.artist \(textOrder), \(withinAlbum)"
        // Les morceaux pas encore analysés viennent toujours à la fin.
        case .bpm:
            let bpm = "(SELECT bpm FROM analysis WHERE analysis.trackRowID = track.rowID)"
            return "\(bpm) IS NULL, \(bpm) \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .key:
            // Dans l'ordre de la roue Camelot : 1A, 1B, 2A, 2B…
            let ranks = (0..<24).map { index -> String in
                let key = MusicalKey(index: index)!
                return "WHEN \(index) THEN \(key.camelotNumber * 2 + (key.isMinor ? 0 : 1))"
            }.joined(separator: " ")
            let rank = "(SELECT CASE key \(ranks) END FROM analysis WHERE analysis.trackRowID = track.rowID)"
            return "\(rank) IS NULL, \(rank) \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .quality:
            // Le défaut le plus grave d'abord (le bit le plus bas du masque) ; puis les morceaux sans défaut ;
            // les morceaux pas encore analysés à la fin.
            let issues = "(SELECT qualityIssues FROM analysis WHERE analysis.trackRowID = track.rowID)"
            return "\(issues) IS NULL, \(issues) = 0, (\(issues) & -\(issues)) \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .bitRate, .sampleRate, .bitDepth:
            // Les morceaux pas encore analysés à la fin.
            let value = "(SELECT \(qualityField(key.rawValue)) FROM analysis WHERE analysis.trackRowID = track.rowID)"
            return "\(value) IS NULL, \(value) \(direction), track.artist \(textOrder), \(withinAlbum)"
        case .format:
            return "(\(formatSQL)) IS NULL, (\(formatSQL)) \(direction), track.artist \(textOrder), \(withinAlbum)"
        }
    }
}
