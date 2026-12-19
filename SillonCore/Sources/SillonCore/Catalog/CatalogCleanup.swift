import Foundation
import GRDB

/// Les recettes de nettoyage des tags, gardées dans le catalogue : elles voyagent avec la bibliothèque.
extension Catalog {

    /// Les recettes enregistrées, par ordre alphabétique.
    public func cleanupRecipes() throws -> [CleanupRecipe] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, actions FROM cleanupRecipe ORDER BY name COLLATE NOCASE").compactMap { row in
                let json: String = row["actions"]
                guard let id = UUID(uuidString: row["id"]), let data = json.data(using: .utf8),
                      let actions = try? JSONDecoder().decode([CleanupAction].self, from: data) else { return nil }
                return CleanupRecipe(id: id, name: row["name"], actions: actions)
            }
        }
    }

    /// Enregistre une recette (la remplace si son identifiant existe déjà).
    public func saveCleanupRecipe(_ recipe: CleanupRecipe) throws {
        let json = String(decoding: try JSONEncoder().encode(recipe.actions), as: UTF8.self)
        try db.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO cleanupRecipe (id, name, actions) VALUES (?, ?, ?)",
                           arguments: [recipe.id.uuidString, recipe.name, json])
        }
    }

    public func deleteCleanupRecipe(id: UUID) throws {
        try db.write { try $0.execute(sql: "DELETE FROM cleanupRecipe WHERE id = ?", arguments: [id.uuidString]) }
    }

    /// Ce que la recette changerait : seuls les morceaux qui changent, avec leur état avant et après.
    /// Ne touche à rien ; `applyCleanup` donne exactement ces résultats.
    public func preview(_ recipe: CleanupRecipe, on tracks: [Int64: Track]) -> [Int64: (before: Track, after: Track)] {
        recipe.changes(in: tracks)
    }

    /// Applique la recette aux morceaux. Rend les anciennes valeurs de ceux qui ont changé : les redonner à `restore` annule.
    @discardableResult
    public func applyCleanup(_ recipe: CleanupRecipe, rows: [Int64]) throws -> [Int64: Track] {
        try edit(rows: rows, kind: .edited, detail: ["cleanup": recipe.name]) { $0 = recipe.applied(to: $0) }
    }
}
