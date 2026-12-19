import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    /// Morceau → « Nettoyer les tags… » : ouvre la fenêtre sur ces morceaux, fixés à l'ouverture.
    func requestCleanup(of rows: [Int64]) {
        guard !rows.isEmpty else { return NSSound.beep() }
        cleanupRows = rows
        cleanupWindowRequests += 1
    }

    /// Applique une recette de nettoyage : une seule modification, annulée d'un seul ⌘Z.
    func applyCleanup(_ recipe: CleanupRecipe, to rows: [Int64]) {
        edit(rows, detail: ["cleanup": recipe.name]) { $0 = recipe.applied(to: $0) }
        undoManager?.setActionName(String(localized: "Nettoyer les tags"))
    }
}
