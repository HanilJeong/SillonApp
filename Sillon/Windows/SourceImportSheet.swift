import AppKit
import SillonCore
import SwiftUI

/// « Venir d'un autre logiciel » : les bibliothèques trouvées sur le Mac et les disques branchés, prêtes à
/// importer d'un clic, puis les sources à choisir soi-même.
struct SourceImportSheet: View {
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [Candidate] = []
    /// Logiciels installés dont la bibliothèque demande d'abord un export.
    @State private var needsExport: Set<SourceDetector.Software> = []
    @State private var isSearching = true
    /// Ce que Sillon fait de la musique : la copier dans son dossier, ou la laisser où elle est.
    @State private var mode = FileAdoption.Mode.copy

    /// Une bibliothèque trouvée ou choisie, lue en arrière-plan avant d'être proposée.
    struct Candidate: Identifiable {
        enum State {
            case reading
            case ready(SourceImport.Result, bytes: Int64)
            case failed(String)
        }
        let id = UUID()
        let source: PlaylistSource
        let urls: [URL]
        var state = State.reading
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Venir d'un autre logiciel").font(.title3.weight(.semibold))
            Text("Sillon reprend toute la collection, les playlists (contenu, ordre, dossiers), les notes, les écoutes, les dates d'ajout et les commentaires. Rien n'est modifié dans l'autre logiciel.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("", selection: $mode) {
                choice("Copier dans Sillon",
                       "Sillon garde sa propre copie de la musique dans son dossier et devient l'application principale. L'autre logiciel continue de fonctionner avec ses fichiers : il y a alors deux dossiers de musique.")
                    .tag(FileAdoption.Mode.copy)
                choice("Laisser les fichiers où ils sont",
                       "Rien n'est copié : un seul dossier de musique. Sillon sert de boîte à outils, et l'autre logiciel garde ses chemins et ses cues. Attention : supprimer un morceau dans Sillon met alors le fichier lui-même à la corbeille.")
                    .tag(FileAdoption.Mode.inPlace)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    found
                    others
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(maxHeight: 420)

            Text("Mon logiciel n'est pas dans la liste : exporter ses playlists en M3U et les choisir ici, exporter sa bibliothèque au format iTunes (XML) ou rekordbox (XML), ou glisser simplement le dossier de musique dans la fenêtre de Sillon.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Fermer", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 600)
        .task { await search() }
    }

    private func choice(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }

    // MARK: - Trouvé sur ce Mac

    @ViewBuilder private var found: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trouvé sur ce Mac").font(.headline)
            if candidates.isEmpty {
                Text(isSearching ? "Recherche…" : "Aucune bibliothèque trouvée aux endroits habituels.")
                    .foregroundStyle(.secondary)
            }
            ForEach(candidates) { candidate in
                row(title: candidate.source.name, detail: detail(of: candidate), path: candidate.urls.first?.path) {
                    switch candidate.state {
                    case .reading:
                        ProgressView().controlSize(.small)
                    case .ready(let result, _):
                        Button("Importer") {
                            model.importLibrary(result, from: candidate.source, mode: mode)
                            dismiss()
                        }
                        .prominentButton()
                        .disabled(result.library.tracks.isEmpty)
                    case .failed:
                        EmptyView()
                    }
                }
            }
        }
    }

    private func detail(of candidate: Candidate) -> String {
        switch candidate.state {
        case .reading:
            return String(localized: "Lecture…")
        case .failed(let message):
            return message
        case .ready(let result, let bytes):
            var parts = [String(localized: "\(result.library.tracks.count) morceaux"),
                         String(localized: "\(result.playlistCount) playlists")]
            if bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
            if result.missingFiles > 0 { parts.append(String(localized: "\(result.missingFiles) fichiers absents de ce Mac")) }
            return parts.joined(separator: ", ")
        }
    }

    // MARK: - Choisir soi-même

    @ViewBuilder private var others: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choisir une bibliothèque").font(.headline)
            row(title: String(localized: "Musique / iTunes"),
                detail: String(localized: "Dans Musique : Fichier → Bibliothèque → Exporter la bibliothèque…, puis choisir ce fichier. Cet import remplace la bibliothèque de Sillon ; les fichiers se relient ensuite."),
                isHighlighted: needsExport.contains(.music)) {
                Button("Choisir…") {
                    dismiss()
                    model.isShowingImporter = true
                }
            }
            ForEach(PlaylistSource.allCases, id: \.self) { source in
                row(title: source.name, detail: source.hint, isHighlighted: source == .rekordbox && needsExport.contains(.rekordbox)) {
                    Button("Choisir…") {
                        if let urls = source.choose() { add(source, urls) }
                    }
                }
            }
        }
    }

    /// Une ligne : nom, explication, et son bouton à droite. `isHighlighted` : le logiciel est installé sur ce Mac.
    private func row(title: String, detail: String, path: String? = nil, isHighlighted: Bool = false,
                     @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.medium)
                    if isHighlighted { Text("installé sur ce Mac").font(.caption).foregroundStyle(.secondary) }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let path {
                    Text(path).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            action()
        }
    }

    // MARK: - Recherche et lecture

    private func search() async {
        let all = await Task.detached(priority: .userInitiated) { SourceDetector.find() }.value
        needsExport = Set(all.map(\.software)).intersection([.rekordbox, .music])
        isSearching = false
        for item in all {
            if let source = PlaylistSource(item.software) { add(source, [item.url]) }
        }
    }

    /// Ajoute une bibliothèque à la liste et la lit en arrière-plan : nombre de morceaux, de playlists, place.
    private func add(_ source: PlaylistSource, _ urls: [URL]) {
        let candidate = Candidate(source: source, urls: urls)
        candidates.append(candidate)
        Task {
            let state: Candidate.State = await Task.detached(priority: .userInitiated) {
                do {
                    let result = try source.read(urls)
                    return .ready(result, bytes: result.fileBytes())
                } catch {
                    return .failed(error.localizedDescription)
                }
            }.value
            if let index = candidates.firstIndex(where: { $0.id == candidate.id }) { candidates[index].state = state }
        }
    }
}
