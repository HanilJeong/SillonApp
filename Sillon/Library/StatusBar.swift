import AppKit
import SwiftUI
import SillonCore

/// La barre du bas : le nombre de morceaux et leur durée totale (ceux de la sélection quand elle en
/// compte plusieurs, sinon ceux de la liste), et le bouton de l'analyse du son quand elle travaille.
///
/// Le catalogue ne retient pas la taille des fichiers : la barre n'affiche donc que la durée.
struct StatusBar: View {
    let model: LibraryModel
    @State private var isShowingAnalysis = false
    /// Change à chaque nouvelle sélection dans le tableau ; relance le calcul du total.
    @State private var selectionVersion = 0
    @State private var duration: TimeInterval?
    @State private var selectedCount = 0

    var body: some View {
        HStack(spacing: 0) {
            if model.isShowingAlbumGrid {
                Text("^[\(model.albums.count) album](inflect: true)")
            } else if selectedCount > 1 {
                Text("\(selectedCount) morceaux sélectionnés") + Text(durationText)
            } else {
                Text("^[\(model.rows.count) morceau](inflect: true)") + Text(durationText)
            }
            if model.analysisBacklog > 0 {
                Text(" · ")
                Button(model.isAnalysisPaused ? "Analyse du son en pause : \(model.analysisBacklog) restants"
                                              : "Analyse du son : \(model.analysisBacklog) restants") { isShowingAnalysis.toggle() }
                    .buttonStyle(.plain)
                    .underline(isShowingAnalysis)
                    .help("Voir où en est l'analyse")
                    .popover(isPresented: $isShowingAnalysis, arrowEdge: .top) { AnalysisProgress(model: model).themedSheet() }
            }
        }
        .font(.callout)
        .foregroundStyle(Theme.statusText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Theme.statusBackground)
        .onReceive(NotificationCenter.default.publisher(for: NSTableView.selectionDidChangeNotification)) { note in
            if note.object is TrackTableView { selectionVersion += 1 }
        }
        // Le total ne se recalcule que quand la liste ou la sélection change, et hors du fil principal.
        // Une nouvelle sélection annule le calcul d'avant.
        .task(id: Key(rowsVersion: model.rowsVersion, selectionVersion: selectionVersion, isGrid: model.isShowingAlbumGrid)) {
            guard !model.isShowingAlbumGrid else { return }
            let selected = model.selectedTrackRows()
            selectedCount = selected.count
            let rows = selected.count > 1 ? selected : model.rows
            let catalog = model.catalog
            duration = await Task.detached { try? catalog.totalDuration(ofRows: rows) }.value
        }
    }

    private struct Key: Equatable {
        var rowsVersion: Int
        var selectionVersion: Int
        var isGrid: Bool
    }

    /// « · 9 h 12 min », vide tant que le total n'est pas calculé.
    private var durationText: String {
        guard let duration else { return "" }
        let units: Set<Duration.UnitsFormatStyle.Unit> = duration >= 3600 ? [.hours, .minutes] : [.minutes, .seconds]
        return " · " + Duration.seconds(duration.rounded()).formatted(.units(allowed: units, width: .abbreviated))
    }
}
