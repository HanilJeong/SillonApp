import Foundation
import GRDB

extension Catalog {

    /// Des morceaux à analyser, reliés à un fichier sur l'un des emplacements `locations` :
    /// jamais analysés, ou par une version plus ancienne de l'analyse. Les plus récents d'abord.
    /// `excluding` : des morceaux à laisser de côté (fichier introuvable, par exemple).
    public func tracksToAnalyze(in locations: Set<MusicLocation.ID>, excluding: Set<Int64> = [],
                                limit: Int) throws -> [(row: Int64, file: FileReference)] {
        guard !locations.isEmpty else { return [] }
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT track.rowID, location.id, trackFile.path FROM track
                JOIN trackFile ON trackFile.trackRowID = track.rowID
                JOIN location ON location.rowID = trackFile.locationRowID
                LEFT JOIN analysis ON analysis.trackRowID = track.rowID
                WHERE (analysis.version IS NULL OR analysis.version < ?)
                  AND location.id IN (\(locations.map { "'\($0.uuidString)'" }.joined(separator: ",")))
                  AND track.rowID NOT IN (\(excluding.map(String.init).joined(separator: ",")))
                ORDER BY track.dateAdded DESC
                LIMIT ?
                """, arguments: [TrackAnalyzer.version, limit]).map { ($0[0], FileReference(locationID: $0[1], path: $0[2])) }
        }
    }

    /// Le nombre de morceaux reliés à un fichier qui attendent leur analyse.
    public func analysisBacklog() throws -> Int {
        try db.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM trackFile
                LEFT JOIN analysis ON analysis.trackRowID = trackFile.trackRowID
                WHERE analysis.version IS NULL OR analysis.version < ?
                """, arguments: [TrackAnalyzer.version]) ?? 0
        }
    }

    /// Le nombre de morceaux reliés à un fichier : ceux que l'analyse doit couvrir.
    public func analysableCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM trackFile") ?? 0 }
    }

    /// Enregistre l'analyse d'un morceau ; `nil` pour un fichier qui n'a pas pu être analysé,
    /// pour ne pas réessayer sans fin : il est alors noté comme abîmé. Un BPM corrigé à la main est gardé.
    public func saveAnalysis(_ analysis: TrackAnalysis?, row: Int64) throws {
        let issues = analysis == nil ? QualityReport.Issue.damaged.bit : analysis?.quality?.mask
        let quality = try analysis?.quality.map { try JSONEncoder().encode($0) }
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO analysis (trackRowID, version, bpm, key, waveform, qualityIssues, quality, bpmConfidence, firstBeat, downbeat)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (trackRowID) DO UPDATE SET
                    version = excluded.version, key = excluded.key, waveform = excluded.waveform,
                    qualityIssues = excluded.qualityIssues, quality = excluded.quality,
                    bpm = CASE WHEN bpmEdited THEN bpm ELSE excluded.bpm END,
                    bpmConfidence = excluded.bpmConfidence,
                    firstBeat = CASE WHEN gridEdited THEN firstBeat ELSE excluded.firstBeat END,
                    downbeat = CASE WHEN gridEdited THEN downbeat ELSE excluded.downbeat END
                """, arguments: [row, TrackAnalyzer.version, analysis?.bpm, analysis?.key?.index,
                                 analysis.map { Data($0.waveform.levels) }, issues, quality,
                                 analysis?.bpmConfidence, analysis?.grid?.firstBeat, analysis?.grid?.downbeat])
        }
    }

    /// Remet les morceaux `rows` dans la file de l'analyse (« Réanalyser »). Leurs résultats restent
    /// affichés jusqu'à la nouvelle analyse, qui garde un BPM ou une grille corrigés à la main.
    public func requestAnalysis(rows: [Int64]) throws {
        guard !rows.isEmpty else { return }
        try db.write { db in
            try db.execute(sql: "UPDATE analysis SET version = 0 WHERE trackRowID IN (\(rows.map(String.init).joined(separator: ",")))")
        }
    }

    /// Remet toute la bibliothèque dans la file de l'analyse (« Tout réanalyser »), aux mêmes conditions
    /// que `requestAnalysis(rows:)`.
    public func requestFullAnalysis() throws {
        try db.write { try $0.execute(sql: "UPDATE analysis SET version = 0") }
    }

    /// Le verdict du contrôle qualité d'un morceau, s'il a été analysé et que son format est reconnu.
    public func qualityReport(row: Int64) throws -> QualityReport? {
        try db.read { db in
            try Data.fetchOne(db, sql: "SELECT quality FROM analysis WHERE trackRowID = ?", arguments: [row])
                .flatMap { try? JSONDecoder().decode(QualityReport.self, from: $0) }
        }
    }

    /// Le nombre de morceaux qui ont au moins un défaut.
    public func qualityIssueCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM analysis WHERE qualityIssues > 0") ?? 0 }
    }

    /// Vrai si le morceau a été analysé par la version actuelle de l'analyse (même sans résultat).
    public func isAnalyzed(row: Int64) throws -> Bool {
        try db.read { db in
            try Bool.fetchOne(db, sql: "SELECT version >= ? FROM analysis WHERE trackRowID = ?",
                              arguments: [TrackAnalyzer.version, row]) ?? false
        }
    }

    /// La grille des temps d'un morceau, s'il a été analysé et qu'un tempo a été trouvé.
    public func grid(row: Int64) throws -> BeatGrid? {
        try db.read { db in
            guard let found = try Row.fetchOne(db, sql: "SELECT firstBeat, downbeat FROM analysis WHERE trackRowID = ?", arguments: [row]),
                  let first: Double = found[0], let downbeat: Int = found[1] else { return nil }
            return BeatGrid(firstBeat: first, downbeat: downbeat)
        }
    }

    /// Vrai si la grille du morceau a été recalée à la main (`setGrid`).
    public func isGridEdited(row: Int64) throws -> Bool {
        try db.read { db in
            try Bool.fetchOne(db, sql: "SELECT gridEdited FROM analysis WHERE trackRowID = ?", arguments: [row]) ?? false
        }
    }

    /// Recale la grille d'un morceau à la main : une nouvelle analyse la gardera.
    public func setGrid(_ grid: BeatGrid, row: Int64) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE analysis SET firstBeat = ?, downbeat = ?, gridEdited = 1 WHERE trackRowID = ?",
                           arguments: [grid.firstBeat, grid.downbeat, row])
        }
    }

    /// La forme d'onde d'un morceau, s'il a été analysé.
    public func waveform(row: Int64) throws -> Waveform? {
        try db.read { db in
            try Data.fetchOne(db, sql: "SELECT waveform FROM analysis WHERE trackRowID = ?", arguments: [row])
                .map { Waveform(levels: [UInt8]($0)) }
        }
    }

    /// Multiplie le BPM des morceaux `rows` par `factor` (2 ou 0,5) : une analyse qui a trouvé
    /// la moitié ou le double du vrai tempo. Rend les anciennes valeurs, pour annuler.
    @discardableResult
    public func multiplyBPM(rows: [Int64], by factor: Double) throws -> [Int64: Double] {
        try setBPM(try bpms(rows: rows).mapValues { ($0 * factor * 100).rounded() / 100 })
    }

    /// Remet des BPM (annuler, rétablir) ; ils comptent comme corrigés à la main.
    /// Rend les valeurs d'avant.
    @discardableResult
    public func setBPM(_ values: [Int64: Double]) throws -> [Int64: Double] {
        let old = try bpms(rows: Array(values.keys))
        try db.write { db in
            for (row, bpm) in values {
                try db.execute(sql: "UPDATE analysis SET bpm = ?, bpmEdited = 1 WHERE trackRowID = ?", arguments: [bpm, row])
            }
        }
        return old
    }

    private func bpms(rows: [Int64]) throws -> [Int64: Double] {
        try db.read { db in
            var result: [Int64: Double] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT trackRowID, bpm FROM analysis
                WHERE bpm IS NOT NULL AND trackRowID IN (\(rows.map(String.init).joined(separator: ",")))
                """) {
                result[row[0]] = row[1]
            }
            return result
        }
    }
}
