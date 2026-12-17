import SillonCore
import SwiftUI

/// Les fichiers arrivés dans le dossier de téléchargements de Soulseek : on choisit ceux qui entrent dans la bibliothèque.
struct PendingImportsSheet: View {
    @Bindable var model: LibraryModel
    /// Les fichiers décochés ; tout est coché d'office.
    @State private var unchecked: Set<String> = []

    /// Les fichiers en attente, regroupés par dossier (un par personne ou par album).
    private var groups: [(folder: String, files: [FileStamp])] {
        Dictionary(grouping: model.soulseekPending) { URL(filePath: $0.path).deletingLastPathComponent().path }
            .map { (folder: $0.key, files: $0.value.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) }
            .sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
    }

    private var checked: [FileStamp] { model.soulseekPending.filter { !unchecked.contains($0.path) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("À importer")
                .font(.headline)
            Text("Ces fichiers sont arrivés dans le dossier de téléchargements de Soulseek. Ils y restent, partagés : Sillon en ajoute une copie à la bibliothèque.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groups, id: \.folder) { group in
                        Text(URL(filePath: group.folder).lastPathComponent)
                            .font(.subheadline.weight(.semibold))
                        ForEach(group.files, id: \.path) { file in
                            Toggle(isOn: Binding(get: { !unchecked.contains(file.path) },
                                                 set: { if $0 { unchecked.remove(file.path) } else { unchecked.insert(file.path) } })) {
                                HStack {
                                    Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(file.url.pathExtension.uppercased()).foregroundStyle(.secondary)
                                    Text(file.size.formatted(.byteCount(style: .file)))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 70, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color.secondary.opacity(0.4))
            HStack {
                Button("Fermer") { model.isShowingPendingImports = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ignorer") { model.rememberSoulseek(checked) }
                    .disabled(checked.isEmpty)
                Button("Ajouter à la bibliothèque") { model.addSoulseekFiles(checked) }
                    .prominentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(checked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 440)
        .background(Color(nsColor: Theme.panel))
        // Plus rien n'attend : la fenêtre se ferme.
        .onChange(of: model.soulseekPending.isEmpty) { _, isEmpty in
            if isEmpty { model.isShowingPendingImports = false }
        }
    }
}
