import SillonCore
import SwiftUI

/// Une playlist dont on veut le bilan de santé.
struct SetHealthRequest: Identifiable {
    var id: Playlist.ID { playlist }
    let playlist: Playlist.ID
    let name: String
}

/// Le bilan de santé d'un set pour le lecteur choisi. Il signale seulement : rien n'est modifié.
struct SetHealthSheet: View {
    let request: SetHealthRequest
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("setHealthPlayer") private var storedPlayer = CDJProfile.Model.cdj2000.rawValue
    @State private var report: SetHealth.Report?
    @State private var progress: (done: Int, total: Int)?
    @State private var groupsByKind = false
    @State private var failed = false

    private var player: CDJProfile.Model { CDJProfile.Model(rawValue: storedPlayer) ?? .cdj2000 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bilan de santé : \(request.name)").font(.headline)
            Picker("Lecteur", selection: $storedPlayer) {
                ForEach(CDJProfile.Model.allCases) { Text($0.name).tag($0.rawValue) }
            }
            .frame(maxWidth: 280)
            if failed {
                Text("Le bilan n'a pas pu être fait : la playlist est illisible.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report {
                results(report)
            } else {
                VStack(spacing: 6) {
                    if let progress, progress.total > 0 {
                        ProgressView(value: Double(progress.done), total: Double(progress.total))
                        Text("Bilan en cours… \(progress.done) / \(progress.total)").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Ce bilan signale seulement : il ne modifie ni ne convertit aucun fichier.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let report, !report.findings.isEmpty {
                    Menu("Sélectionner par sorte") {
                        ForEach(SetHealth.Kind.allCases.filter { report.counts[$0] != nil }, id: \.self) { kind in
                            Button("\(Self.title(of: kind)) (\(report.counts[kind] ?? 0))") {
                                select(report.rows(of: kind))
                            }
                        }
                    }
                    .fixedSize()
                    Button("Sélectionner les morceaux concernés") { select(report.affectedRows) }
                        .prominentButton()
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 560)
        .background(Color(nsColor: Theme.panel))
        .task(id: storedPlayer) { await runCheck() }
    }

    @ViewBuilder private func results(_ report: SetHealth.Report) -> some View {
        Text(report.summary).font(.callout)
        Text(sizeLine(report)).font(.callout).foregroundStyle(.secondary)
        ForEach(report.player.notes, id: \.self) { note in
            Label(note, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if report.findings.isEmpty {
            Text(SetHealth.Report.nothingFoundText).fixedSize(horizontal: false, vertical: true)
            Spacer()
        } else {
            Picker("Ordre", selection: $groupsByKind) {
                Text("Ordre de la playlist").tag(false)
                Text("Par sorte de constat").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(shown(report).enumerated()), id: \.offset) { _, finding in
                        row(finding)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.contentBackground)
            .border(Color.secondary.opacity(0.4))
        }
    }

    private func shown(_ report: SetHealth.Report) -> [SetHealth.Finding] {
        groupsByKind ? report.findings.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
                     : report.findings
    }

    private func row(_ finding: SetHealth.Finding) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: Self.symbol(of: finding.severity)).foregroundStyle(Self.color(of: finding.severity))
                .accessibilityLabel(Self.label(of: finding.severity))
            Text("\(finding.position)").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Text(finding.artist.map { "\($0) – \(finding.title)" } ?? finding.title).lineLimit(1).truncationMode(.tail)
                .frame(width: 230, alignment: .leading)
            Text(finding.message).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func sizeLine(_ report: SetHealth.Report) -> String {
        let size = report.sizeOnStick.formatted(.byteCount(style: .file))
        return report.tracksWithoutSize > 0
            ? String(localized: "Place sur une clé : \(size), sans \(report.tracksWithoutSize) morceaux dont le fichier n'est pas là.")
            : String(localized: "Place sur une clé : \(size).")
    }

    private func select(_ rows: [Int64]) {
        model.selectHealthRows(rows, in: request.playlist)
        dismiss()
    }

    /// Lit la playlist et fait le bilan hors du fil principal ; le disque n'est interrogé que pour savoir si les fichiers sont là.
    private func runCheck() async {
        report = nil
        failed = false
        progress = nil
        let catalog = model.catalog, folders = model.availableLocations, id = request.playlist, player = player
        let result = await Task.detached(priority: .userInitiated) { () -> SetHealth.Report? in
            guard let rows = try? catalog.trackRows(matching: TrackQuery(scope: .playlist(id))) else { return nil }
            // Les hot cues repris de rekordbox : un morceau qui en a plus que le lecteur est signalé.
            let hotCues = (try? catalog.hotCueCounts(rows: rows)) ?? [:]
            return try? SetHealth.check(catalog, rows: rows, player: player, folders: folders, hotCueCounts: hotCues, progress: { done, total in
                Task { @MainActor in progress = (done, total) }
            })
        }.value
        guard !Task.isCancelled else { return }
        report = result
        failed = result == nil
    }

    static func title(of kind: SetHealth.Kind) -> String {
        switch kind {
        case .missingFile: String(localized: "Fichiers absents")
        case .unpluggedDisk: String(localized: "Disque non branché")
        case .notAnalyzed: String(localized: "Pas encore analysés")
        case .format: String(localized: "Problèmes de format")
        case .quality: String(localized: "Défauts de qualité")
        case .bpm: String(localized: "BPM douteux ou absents")
        case .hotCues: String(localized: "Trop de hot cues")
        case .duplicate: String(localized: "Doublons")
        }
    }

    private static func label(of severity: SetHealth.Severity) -> String {
        switch severity {
        case .blocking: String(localized: "Bloquant")
        case .toCheck: String(localized: "À vérifier")
        case .information: String(localized: "Information")
        }
    }

    private static func symbol(of severity: SetHealth.Severity) -> String {
        switch severity {
        case .blocking: "xmark.octagon.fill"
        case .toCheck: "exclamationmark.triangle.fill"
        case .information: "info.circle"
        }
    }

    private static func color(of severity: SetHealth.Severity) -> Color {
        switch severity {
        case .blocking: .red
        case .toCheck: .orange
        case .information: .secondary
        }
    }
}
