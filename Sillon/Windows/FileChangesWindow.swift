import SillonCore
import SwiftUI

/// Les fichiers modifiés dans un autre logiciel : pour chaque morceau, ce que dit Sillon et ce que dit le fichier.
/// La fenêtre n'est pas modale : on peut continuer à travailler, et la rouvrir par Fichier tant qu'il reste des différences.
struct FileChangesWindow: View {
    static let id = "fileChanges"
    let model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fichiers modifiés ailleurs")
                .font(.headline)
            Text("Ces fichiers ont été modifiés dans un autre logiciel. Rien n'est changé tant qu'un choix n'est pas fait : prendre les valeurs du fichier, ou garder celles de Sillon, qui seront alors écrites dans le fichier.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.fileChanges.isEmpty {
                ContentUnavailableView("Aucune différence à régler", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.fileChanges) { change in ChangeBox(change: change, model: model) }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Theme.contentBackground)
                .border(Color.secondary.opacity(0.4))
            }
            HStack {
                Text("^[\(model.fileChanges.count) morceau](inflect: true)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Garder celles de Sillon") { model.keepSillonValues(of: model.fileChanges) }
                    .disabled(model.fileChanges.isEmpty || model.isReadOnly)
                Button("Prendre les valeurs du fichier") { model.takeFileValues(of: model.fileChanges) }
                    .prominentButton()
                    .disabled(model.fileChanges.isEmpty || model.isReadOnly)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 420)
        .background(Color(nsColor: Theme.panel))
    }

    /// Un morceau : ses différences et ses deux boutons.
    private struct ChangeBox: View {
        let change: FileChanges.Change
        let model: LibraryModel

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(change.title).font(.subheadline.weight(.semibold))
                        if let artist = change.artist { Text(artist).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button("Garder celles de Sillon") { model.keepSillonValues(of: [change]) }
                        .disabled(change.differences.isEmpty || model.isReadOnly)
                    Button(change.differences.isEmpty ? "Reprendre le son du fichier" : "Prendre les valeurs du fichier") {
                        model.takeFileValues(of: [change])
                    }
                    .disabled(model.isReadOnly)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    if !change.differences.isEmpty {
                        GridRow {
                            Text("Info").foregroundStyle(.secondary)
                            Text("Valeur de Sillon").foregroundStyle(.secondary)
                            Text("Valeur du fichier").foregroundStyle(.secondary)
                            Color.clear.frame(width: 1, height: 1)
                        }
                    }
                    ForEach(change.differences) { difference in
                        GridRow {
                            Text(Self.name(of: difference.field))
                            Text(Self.text(difference.sillon, of: difference.field)).textSelection(.enabled)
                            Text(Self.text(difference.file, of: difference.field)).textSelection(.enabled)
                            if difference.hasPendingWrite {
                                // Une écriture de Sillon attend sur cette info : on choisit laquelle des deux valeurs reste.
                                HStack(spacing: 4) {
                                    Text("Écriture en attente").foregroundStyle(.orange)
                                    Button("Fichier") { model.takeFileValues(of: [change], fields: difference.field) }
                                    Button("Sillon") { model.keepSillonValues(of: [change], fields: difference.field) }
                                }
                                .disabled(model.isReadOnly)
                            } else {
                                Color.clear.frame(width: 1, height: 1)
                            }
                        }
                    }
                }
                if let sound = change.sound {
                    Text(Self.soundText(sound))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: Theme.panel).opacity(0.6))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
        }

        static func name(of field: TagFields) -> String {
            switch field {
            case .title: InfoSheet.Field.title.label
            case .artist: InfoSheet.Field.artist.label
            case .albumArtist: InfoSheet.Field.albumArtist.label
            case .album: InfoSheet.Field.album.label
            case .composer: InfoSheet.Field.composer.label
            case .genre: InfoSheet.Field.genre.label
            case .grouping: InfoSheet.Field.grouping.label
            case .comments: InfoSheet.Field.comments.label
            case .year: InfoSheet.Field.year.label
            case .track: InfoSheet.Field.trackNumber.label
            case .disc: InfoSheet.Field.discNumber.label
            case .compilation: String(localized: "Compilation")
            case .label: InfoSheet.Field.recordLabel.label
            case .catalogNumber: InfoSheet.Field.catalogNumber.label
            case .remixer: String(localized: "Remixeur")
            case .featuring: String(localized: "Invités")
            case .mixName: String(localized: "Version")
            case .lyrics: String(localized: "Paroles")
            case .rating: String(localized: "Note")
            case .loved: String(localized: "Aimé")
            default: ""
            }
        }

        static func text(_ value: String?, of field: TagFields) -> String {
            guard let value else { return "—" }
            if field == .compilation || field == .loved { return value == "1" ? String(localized: "oui") : String(localized: "non") }
            if field == .rating, let stars = Int(value) { return String(repeating: "★", count: stars) }
            return value
        }

        static func soundText(_ sound: FileChanges.SoundChange) -> String {
            func time(_ seconds: TimeInterval?) -> String {
                seconds.map { Duration.seconds($0.rounded()).formatted(.time(pattern: .minuteSecond)) } ?? "—"
            }
            let (old, new) = (time(sound.oldDuration), time(sound.newDuration))
            return sound.formatChanged
                ? String(localized: "Le son du fichier a changé (durée \(old) → \(new), format différent) : l'analyse et la pochette seront refaites.")
                : String(localized: "Le son du fichier a changé (durée \(old) → \(new)) : l'analyse et la pochette seront refaites.")
        }
    }
}

/// Fichier → « Fichiers modifiés ailleurs… » : rouvre la fenêtre tant qu'il reste des différences.
struct FileChangesMenuButton: View {
    let model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Fichiers modifiés ailleurs…") { openWindow(id: FileChangesWindow.id) }
            .disabled(model.fileChanges.isEmpty)
    }
}
