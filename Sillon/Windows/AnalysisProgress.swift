import SwiftUI

/// La petite fenêtre qui s'ouvre d'un clic sur « Analyse du son » dans la barre d'état :
/// où en est l'analyse, ce qui est en cours, le temps restant.
struct AnalysisProgress: View {
    let model: LibraryModel
    /// Ouverte en fenêtre (menu Édition → Analyse) : un bouton pour la fermer.
    var onClose: (() -> Void)?

    var body: some View {
        // Le temps restant se recalcule toutes les deux secondes, seulement tant que la fenêtre est ouverte.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            VStack(alignment: .leading, spacing: 10) {
                Text("Analyse du son").font(.headline)
                let done = max(0, model.analysisTotal - model.analysisBacklog)
                ProgressView(value: Double(done), total: Double(max(model.analysisTotal, 1)))
                Text("\(done) analysés sur \(model.analysisTotal)")
                    .monospacedDigit()
                if model.isAnalyzing {
                    Text(throughputText(bytes: model.analysisBytesSinceStart, since: model.analysisStarted))
                        .monospacedDigit()
                    if let remaining = model.analysisTimeRemaining {
                        Text("Temps restant : environ \(remaining.formatted(.units(allowed: [.hours, .minutes], width: .wide, fractionalPart: .hide)))")
                    } else {
                        Text("Temps restant : calcul en cours…")
                    }
                    if !model.analysisInProgress.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("En cours").foregroundStyle(.secondary)
                            ForEach(model.analysisInProgress.sorted { $0.key < $1.key }, id: \.key) { _, name in
                                Text(name).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                } else if model.isAnalysisPaused, model.analysisBacklog > 0 {
                    Text("En pause.")
                        .foregroundStyle(.secondary)
                } else if model.analysisBacklog > 0 {
                    Text("Les morceaux restants attendent que leur disque soit branché.")
                        .foregroundStyle(.secondary)
                }
                if model.analysisMissingCount > 0 {
                    Text("^[\(model.analysisMissingCount) fichier introuvable](inflect: true), ignoré jusqu'au prochain lancement.")
                        .foregroundStyle(.secondary)
                }
                Text("L'analyse tourne en arrière-plan sans gêner la lecture. Quitter Sillon ne perd rien : elle reprend où elle s'est arrêtée.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if model.isAnalysisPaused {
                        Button("Reprendre") { model.resumeAnalysis() }
                    } else {
                        Button("Mettre en pause") { model.pauseAnalysis() }
                            .disabled(model.analysisBacklog == 0)
                    }
                    Button("Tout réanalyser…") { model.reanalyzeLibrary() }
                    Spacer()
                    if let onClose {
                        Button("Fermer", action: onClose)
                            .keyboardShortcut(.defaultAction)
                            .prominentButton()
                    }
                }
                .padding(.top, 4)
            }
            .padding(14)
            .frame(width: 440, alignment: .leading)
        }
    }
}
