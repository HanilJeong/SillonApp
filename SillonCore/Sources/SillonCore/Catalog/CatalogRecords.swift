import Foundation
import GRDB

// Les « fiches » telles qu'elles sont rangées dans la base. Elles restent
// internes au moteur : le reste de l'app ne manipule que `Track` et `Playlist`.

/// Un morceau et son numéro de ligne dans la base.
struct TrackRecord: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "track"

    var rowID: Int64?
    var track: Track

    init(track: Track) {
        self.track = track
    }

    // Les champs du morceau sont rangés à plat, une colonne par champ.
    private enum CodingKeys: String, CodingKey { case rowID }

    init(from decoder: Decoder) throws {
        track = try Track(from: decoder)
        rowID = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int64.self, forKey: .rowID)
    }

    func encode(to encoder: Encoder) throws {
        try track.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(rowID, forKey: .rowID)
    }

    static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        rowID = inserted.rowID
    }
}

struct PlaylistRecord: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "playlist"

    var rowID: Int64?
    var id: UUID
    var name: String
    var parentRowID: Int64?
    var isFolder: Bool
    /// Ordre d'affichage.
    var position: Int
    var externalIDs: [String: String]
    /// Les règles d'une playlist intelligente (`SmartRules` en JSON) ; `nil` pour une playlist faite à la main.
    var smartRules: Data? = nil

    static func databaseUUIDEncodingStrategy(for column: String) -> DatabaseUUIDEncodingStrategy {
        .uppercaseString
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        rowID = inserted.rowID
    }
}

struct PlaylistEntryRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "playlistEntry"

    var playlistRowID: Int64
    var position: Int
    var trackRowID: Int64
}
