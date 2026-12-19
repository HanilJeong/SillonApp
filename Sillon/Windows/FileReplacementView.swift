import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SillonCore

/// Des fichiers qui remplaceraient ceux de morceaux de la bibliothèque, en attente de validation.
struct ReplacementRequest: Identifiable {
    let id = UUID()
    let proposals: [FileReplacement.Proposal]
    /// Fichiers du choix qui ne sont pas du son lisible.
    let unreadable: Int
}

extension LibraryModel {
    /// Fichier → « Remplacer des fichiers par lot… » : chaque fichier choisi cherche son morceau.
    func chooseReplacementFiles() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choisir les nouveaux fichiers (ou les dossiers qui les contiennent). Sillon cherche le morceau que chacun remplace ; rien n'est fait avant validation.")
        panel.prompt = String(localized: "Choisir")
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let files = MusicImporter.audioFiles(in: panel.urls, cueSheets: false)
        guard !files.isEmpty else {
            notice = Notice(title: String(localized: "Aucun fichier audio"),
                            message: String(localized: "Sillon remplace par des fichiers audio : MP3, M4A, AIFF, WAV, FLAC, Ogg, Opus, WMA et autres formats."))
            return
        }
        let label = String(localized: "Recherche des morceaux à remplacer…")
        activity = label
        Task { [catalog, availableLocations] in
            defer { activity = nil }
            do {
                let scan = try await Task.detached {
                    try await FileReplacement.scan(files, catalog: catalog, locations: availableLocations) { done, total in
                        guard done % 25 == 0 else { return }
                        Task { @MainActor in if self.activity != nil { self.activity = "\(label) \(done) / \(total)" } }
                    }
                }.value
                replacementRequest = ReplacementRequest(proposals: scan.proposals, unreadable: scan.unreadable.count)
            } catch {
                notice = Notice(title: String(localized: "Recherche impossible"), message: error.localizedDescription)
            }
        }
    }

    /// « Remplacer le fichier… » sur un morceau : on choisit soi-même le nouveau fichier.
    func chooseReplacementFile(for row: Int64) {
        guard let stored = try? catalog.tracks(rows: [row])[row] else { return }
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choisir le nouveau fichier de « \(Self.displayName(of: stored.track)) ».")
        panel.prompt = String(localized: "Choisir")
        panel.allowedContentTypes = [.audio] + TagReader.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        Task { [catalog, availableLocations] in
            let proposal = try? await Task.detached {
                try await FileReplacement.proposal(for: file, row: row, catalog: catalog, locations: availableLocations)
            }.value
            guard let proposal else {
                notice = Notice(title: String(localized: "Fichier illisible"),
                                message: String(localized: "« \(file.lastPathComponent) » n'est pas un fichier son que Sillon sait lire."))
                return
            }
            replacementRequest = ReplacementRequest(proposals: [proposal], unreadable: 0)
        }
    }

    /// Des anciens fichiers que le dossier « Archive » n'a pas pu recevoir : ils sont restés dans la bibliothèque.
    nonisolated static func oldFilesLeftLine(_ paths: [String]) -> String {
        let names = paths.prefix(5).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + (paths.count > 5 ? "…" : "")
        return String(localized: "Le dossier « Archive » n'a pas pu recevoir ces anciens fichiers : ils sont restés à leur place, dans la bibliothèque (\(names)).")
    }

    /// Remplace pour de bon les fichiers validés.
    func replaceFiles(_ proposals: [FileReplacement.Proposal], convertForCDJ: Bool) {
        guard !proposals.isEmpty, let (location, folder) = locationForNewMusic() else { return }
        let locations = availableLocations
        let trackIDs = ((try? catalog.tracks(rows: proposals.flatMap(\.rows))) ?? [:]).values.map(\.track.id)
        run(String(localized: "Remplacement des fichiers…"), { [catalog] progress in
            var usedPaths = try catalog.usedPaths(in: location.id)
            var replaced = 0
            var failed: [String] = []
            var left: [String] = []
            for (number, proposal) in proposals.enumerated() {
                progress(number, proposals.count)
                do {
                    let result = try await FileReplacement.replace(rows: proposal.rows, with: proposal.file, convertForCDJ: convertForCDJ,
                                                                   into: folder, location: location, catalog: catalog,
                                                                   locations: locations, usedPaths: &usedPaths)
                    replaced += 1
                    left += result.oldFilesLeft
                } catch {
                    failed.append("\(proposal.file.lastPathComponent) : \(error.localizedDescription)")
                }
            }
            var lines: [String] = []
            if replaced > 0 {
                if left.isEmpty {
                    lines.append(replaced == 1
                        ? String(localized: "1 fichier remplacé. L'ancien est dans le dossier « Archive » de la bibliothèque.")
                        : String(localized: "\(replaced) fichiers remplacés. Les anciens sont dans le dossier « Archive » de la bibliothèque."))
                } else {
                    lines.append(replaced == 1 ? String(localized: "1 fichier remplacé.") : String(localized: "\(replaced) fichiers remplacés."))
                    lines.append(Self.oldFilesLeftLine(left))
                }
                lines.append(String(localized: "Dans rekordbox, ces morceaux reviennent comme nouveaux : à réanalyser, et les anciens apparaissent manquants."))
            }
            if !failed.isEmpty {
                lines.append(String(localized: "Non remplacés :") + "\n" + failed.prefix(5).joined(separator: "\n") + (failed.count > 5 ? "\n…" : ""))
            }
            return Notice(title: replaced > 0 ? String(localized: "Fichiers remplacés") : String(localized: "Aucun fichier remplacé"),
                          message: lines.joined(separator: "\n"))
        }, failureTitle: {
            String(localized: "Remplacement impossible")
        }, completion: { [self] in
            artwork.forget(trackIDs)
            artworkVersion += 1
            player.refreshCover()
        })
    }
}

/// La fenêtre « Remplacer des fichiers » : chaque nouveau fichier, le morceau qu'il remplace, et l'avis de Sillon.
/// Seuls les remplacements sûrs sont cochés d'office ; rien n'est fait avant « Remplacer ».
struct FileReplacementSheet: View {
    let request: ReplacementRequest
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("replacementForCDJ") private var convertForCDJ = true
    @State private var chosen: Set<URL>

    init(request: ReplacementRequest, model: LibraryModel) {
        self.request = request
        self.model = model
        _chosen = State(initialValue: Set(request.proposals.filter { $0.verdict == .better }.map(\.file)))
    }

    /// Les remplacements possibles d'abord, les sûrs en tête ; puis ceux qui ne se feront pas.
    private var ordered: [FileReplacement.Proposal] {
        func rank(_ verdict: FileReplacement.Verdict) -> Int {
            verdict == .better ? 0 : verdict.isPossible ? 1 : 2
        }
        return request.proposals.enumerated().sorted { first, second in
            (rank(first.element.verdict), first.offset) < (rank(second.element.verdict), second.offset)
        }.map(\.element)
    }

    private var possible: Int { request.proposals.count { $0.verdict.isPossible } }

    /// Les morceaux cochés qui portent des cues rekordbox.
    private var cueTracks: Int {
        request.proposals.filter { chosen.contains($0.file) }.reduce(0) { $0 + $1.cueTracks }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.proposals.count == 1 ? "Remplacer le fichier" : "Remplacer des fichiers").font(.title3)
            Text(summary).font(.callout).foregroundStyle(.secondary)

            List(ordered) { proposal in
                ProposalRow(proposal: proposal, isOn: Binding(
                    get: { chosen.contains(proposal.file) },
                    set: { if $0 { chosen.insert(proposal.file) } else { chosen.remove(proposal.file) } }))
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: request.proposals.count == 1 ? 70 : 280)

            Toggle("Convertir pour les CDJ", isOn: $convertForCDJ)
            Text("Les FLAC, ALAC, WAV et fichiers haute résolution deviennent des AIFF que lisent toutes les CDJ, jusqu'à la CDJ-2000 d'origine. Les MP3, AAC et AIFF restent tels quels.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Les playlists, notes, compteurs et BPM ne bougent pas. Le nouveau fichier reçoit les informations et la pochette de l'ancien, qui part dans l'archive. Les fichiers choisis ne sont pas touchés : Sillon en garde une copie.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if cueTracks > 0 {
                Label(cueTracks == 1
                      ? String(localized: "1 morceau choisi a des cues rekordbox. Ils sont gardés, mais le nouveau fichier peut commencer un peu plus tôt ou plus tard : leurs positions sont à vérifier.")
                      : String(localized: "\(cueTracks) morceaux choisis ont des cues rekordbox. Ils sont gardés, mais le nouveau fichier peut commencer un peu plus tôt ou plus tard : leurs positions sont à vérifier."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(chosen.count <= 1 ? "Remplacer" : "Remplacer \(chosen.count) fichiers") {
                    model.replaceFiles(ordered.filter { chosen.contains($0.file) }, convertForCDJ: convertForCDJ)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).prominentButton()
                .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 760)
    }

    private var summary: String {
        var parts: [String] = []
        let total = request.proposals.count
        if total > 1 {
            parts.append(String(localized: "\(total) fichiers : \(possible) peuvent remplacer un morceau, \(total - possible) non."))
        }
        if request.unreadable > 0 {
            parts.append(String(localized: "\(request.unreadable) fichiers illisibles ignorés."))
        }
        parts.append(String(localized: "Seuls les remplacements sûrs sont cochés : les autres peuvent être cochés à la main."))
        return parts.joined(separator: " ")
    }
}

private struct ProposalRow: View {
    let proposal: FileReplacement.Proposal
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle("", isOn: $isOn).labelsHidden().disabled(!proposal.verdict.isPossible)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium).lineLimit(1)
                Text(qualities).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text(proposal.file.lastPathComponent).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(note).font(.callout).foregroundStyle(noteColor).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 3)
        .opacity(proposal.verdict.isPossible ? 1 : 0.6)
    }

    private var title: String {
        guard let track = proposal.current?.track else { return proposal.file.deletingPathExtension().lastPathComponent }
        let name = LibraryModel.displayName(of: track)
        return proposal.rows.count > 1 ? String(localized: "\(name) (\(proposal.rows.count) morceaux)") : name
    }

    private var qualities: String {
        let quality = proposal.quality
        let new = Self.describe(FileProperties(format: FileProperties.formatName(path: proposal.file.path, isLossless: quality.isLossless),
                                               isLossless: quality.isLossless, bitRate: quality.bitRate,
                                               sampleRate: quality.sampleRate, bitDepth: quality.bitDepth, channels: 2))
        guard proposal.current != nil else { return new }
        let old: String = if let properties = proposal.current?.properties {
            Self.describe(properties)
        } else if let quality = proposal.currentQuality, let path = proposal.current?.file?.path {
            Self.describe(FileProperties(format: FileProperties.formatName(path: path, isLossless: quality.isLossless),
                                         isLossless: quality.isLossless, bitRate: quality.bitRate,
                                         sampleRate: quality.sampleRate, bitDepth: quality.bitDepth, channels: 2))
        } else if proposal.current?.file == nil {
            String(localized: "Aucun fichier")
        } else {
            String(localized: "Fichier actuel illisible")
        }
        return "\(old)  →  \(new)"
    }

    /// « FLAC 24 bits · 96 kHz », « MP3 320 kbps ».
    static func describe(_ file: FileProperties) -> String {
        guard file.isLossless else { return "\(file.format) \(FileText.bitRate(file.bitRate))" }
        return "\(file.format) \(file.bitDepth) bits · \(FileText.sampleRate(file.sampleRate))"
    }

    private var note: String {
        switch proposal.verdict {
        case .better: proposal.current?.file == nil ? String(localized: "Le morceau n'avait plus de fichier") : String(localized: "Meilleure qualité")
        case .notBetter: String(localized: "Pas meilleur que l'actuel")
        case .durationDiffers(let seconds): String(localized: "Durée différente de \(seconds) s : une autre version ?")
        case .alsoInBatch: String(localized: "Un meilleur fichier du lot vise ce morceau")
        case .noMatch: String(localized: "Aucun morceau correspondant")
        case .unreachable: String(localized: "Le disque du fichier actuel est débranché")
        case .sameFile: String(localized: "C'est déjà le fichier de ce morceau")
        }
    }

    private var noteColor: Color {
        switch proposal.verdict {
        case .better: .green
        case .notBetter, .durationDiffers: .orange
        default: .secondary
        }
    }
}
