import AppKit
import SillonCore
import SwiftUI

/// Les fenêtres de la sauvegarde, posées sur la fenêtre principale ; au lancement, les écritures retenues
/// après une restauration sont montrées si rien n'a encore été décidé.
struct BackupSheets: ViewModifier {
    @Bindable var model: LibraryModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.backupSheet) { sheet in
                switch sheet {
                case .save: SaveLibrarySheet(model: model).themedSheet()
                case .restore: RestoreLibrarySheet(model: model).themedSheet()
                case .heldWrites: HeldWritesSheet(model: model).themedSheet()
                }
            }
            .task { model.checkHeldWrites() }
    }
}

/// Fichier → « Sauvegarder la bibliothèque… » : ce qui est dans la sauvegarde, ce qui n'y est pas, puis le choix du dossier.
private struct SaveLibrarySheet: View {
    let model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sauvegarder la bibliothèque").font(.headline)
            Text("Sillon crée un dossier daté qui contient la bibliothèque (morceaux, playlists, notes, analyses, fiches des disques) et les réglages de Sillon. Le choisir de préférence sur un autre disque.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Ne sont pas dans la sauvegarde : la musique et l'archive, qui restent sur le disque de la bibliothèque (à copier à part, par exemple sur le NAS), et la mémoire des baladeurs, rangée sur chaque appareil.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Annuler") { model.backupSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Choisir le dossier…") { choose() }
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choisir où ranger la sauvegarde, de préférence sur un autre disque.")
        panel.prompt = String(localized: "Sauvegarder ici")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.backupSheet = nil
        model.saveLibrary(into: folder)
    }
}

/// Fichier → « Restaurer… » : les sauvegardes automatiques du Mac et des disques branchés, ou une sauvegarde choisie ailleurs.
private struct RestoreLibrarySheet: View {
    let model: LibraryModel
    @State private var choices: [RestoreChoice] = []
    @State private var selected: RestoreChoice?
    @State private var includesSettings = false
    @State private var isConfirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restaurer la bibliothèque").font(.headline)
            Text("La bibliothèque actuelle est remplacée par la sauvegarde choisie ; une copie de l'actuelle est d'abord gardée dans les sauvegardes du Mac. Aucun fichier de musique n'est touché.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if choices.isEmpty {
                        Text("Aucune sauvegarde trouvée sur ce Mac ni sur les disques branchés.")
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    ForEach(choices) { choice in
                        row(choice)
                    }
                }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.contentBackground)
            .border(Color.secondary.opacity(0.4))
            Toggle("Restaurer aussi les réglages", isOn: $includesSettings)
                .disabled(selected?.candidate.settingsFile == nil)
            HStack {
                Button("Choisir une sauvegarde ailleurs…") { chooseElsewhere() }
                Spacer()
                Button("Annuler") { model.backupSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Restaurer…") { isConfirming = true }
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 460)
        .onAppear { choices = model.automaticRestoreChoices() }
        .onChange(of: selected) { _, new in
            if new?.candidate.settingsFile == nil { includesSettings = false }
        }
        .confirmationDialog("Remplacer la bibliothèque actuelle ?", isPresented: $isConfirming, presenting: selected) { choice in
            Button("Restaurer", role: .destructive) {
                model.backupSheet = nil
                model.restoreLibrary(choice.candidate, includingSettings: includesSettings)
            }
        } message: { choice in
            Text("Elle sera remplacée par la sauvegarde du \(choice.candidate.date.formatted(date: .long, time: .shortened)). Une copie de l'actuelle est gardée dans les sauvegardes du Mac.")
        }
    }

    private func row(_ choice: RestoreChoice) -> some View {
        Button { selected = choice } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.candidate.date.formatted(date: .long, time: .shortened))
                    Text(description(of: choice)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(choice.candidate.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(selected == choice ? Color.accentColor.opacity(0.3) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    private func description(of choice: RestoreChoice) -> String {
        let kind = switch choice.candidate.kind {
        case .automatic:
            String(localized: "Copie automatique")
        case .setAside(let device):
            String(localized: "Bibliothèque de « \(device) », mise de côté")
        case .saved(let manifest):
            String(localized: "Sauvegarde : \(manifest.trackCount) morceaux, \(manifest.playlistCount) playlists et dossiers")
                + (manifest.hasSettings ? String(localized: ", avec les réglages") : "")
        case .file:
            String(localized: "Fichier de bibliothèque")
        }
        guard let place = choice.place else { return kind + " — " + choice.candidate.catalogFile.deletingLastPathComponent().path }
        return place + " — " + kind
    }

    private func chooseElsewhere() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = String(localized: "Choisir un dossier « Sauvegarde Sillon », ou un fichier de bibliothèque (.sqlite).")
        panel.prompt = String(localized: "Choisir")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let choice = RestoreChoice(candidate: try LibraryBackup.candidate(at: url), place: nil)
            if !choices.contains(choice) { choices.insert(choice, at: 0) }
            selected = choice
        } catch {
            model.backupSheet = nil
            model.notice = LibraryModel.Notice(title: String(localized: "Sauvegarde non reconnue"), message: error.localizedDescription)
        }
    }
}

/// Les écritures dans les fichiers que la bibliothèque restaurée avait en attente : elles datent de la sauvegarde,
/// et ne partent que si on le demande.
private struct HeldWritesSheet: View {
    let model: LibraryModel
    @State private var tracks: [Track] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Écritures en attente").font(.headline)
            Text(tracks.count == 1
                 ? String(localized: "La bibliothèque restaurée avait des infos à reporter dans le fichier d'un morceau. Elles datent de la sauvegarde : les écrire peut remettre d'anciennes infos dans ce fichier.")
                 : String(localized: "La bibliothèque restaurée avait des infos à reporter dans les fichiers de \(tracks.count) morceaux. Elles datent de la sauvegarde : les écrire peut remettre d'anciennes infos dans ces fichiers."))
                .fixedSize(horizontal: false, vertical: true)
            Text("En les abandonnant, les fichiers gardent leurs infos actuelles, et la bibliothèque les siennes.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                        Text(track.artist.map { "\($0) — \(track.title)" } ?? track.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.contentBackground)
            .border(Color.secondary.opacity(0.4))
            HStack {
                Button("Plus tard") { model.backupSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Abandonner ces écritures") { model.discardHeldWrites() }
                Button("Écrire dans les fichiers") { model.writeHeldWrites() }
                    .prominentButton()
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .onAppear { tracks = model.heldWriteTracks() }
    }
}
