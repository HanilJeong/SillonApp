import AppKit
import SillonCore
import SwiftUI

struct LinkRequest: Identifiable {
    let id = UUID()
    /// Le dossier de l'ancienne bibliothèque choisi (par exemple « iTunes Media »).
    let mediaFolder: URL
}

/// Comment relier les fichiers d'une ancienne bibliothèque : les copier (conseillé), les déplacer, ou les laisser en place.
/// La place nécessaire est calculée avant ; « Relier » reste grisé s'il en manque.
struct LinkLibrarySheet: View {
    let request: LinkRequest
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode: FileAdoption.Mode = .copy
    /// Le dossier « Sillon » qui recevra la musique ; par défaut à côté de l'ancienne bibliothèque.
    @State private var destination: URL?
    /// Place occupée par l'ancienne bibliothèque (calculée en arrière-plan).
    @State private var libraryBytes: Int64?

    private var sillonFolder: URL { destination ?? LocationFolder.folder(forLibraryCopy: request.mediaFolder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Comment retrouver les fichiers de la musique ?").font(.title3.weight(.semibold))
            Text("Ancienne bibliothèque : « \(request.mediaFolder.lastPathComponent) »\(sizeText.map { ", \($0)" } ?? "")")
                .foregroundStyle(.secondary)
            Picker("", selection: $mode) {
                choice("Copier dans Sillon (conseillé)",
                       "La bibliothèque iTunes reste intacte et continue de fonctionner. Conseil : placer la bibliothèque Sillon sur un disque externe ; cela garde de la place sur le Mac et permet de l'emporter partout (rekordbox la retrouve par son chemin).")
                    .tag(FileAdoption.Mode.copy)
                choice("Déplacer dans Sillon",
                       "Pas de doublon. Mais Musique (ou iTunes) ne trouvera plus ces fichiers : ses morceaux apparaîtront introuvables. À choisir pour quitter iTunes définitivement.")
                    .tag(FileAdoption.Mode.move)
                choice("Laisser les fichiers où ils sont",
                       "Rien n'est copié ni déplacé : Sillon et Musique partagent les mêmes fichiers. Mais si Musique range ou renomme ses fichiers (réglage « Garder le dossier organisé »), Sillon les perd. Sillon y ajoute ses propres dossiers (« Musique » pour la musique ajoutée ensuite, « Archive », « Sauvegardes »).")
                    .tag(FileAdoption.Mode.inPlace)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if mode != .inPlace {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Dossier Sillon :")
                            Text(sillonFolder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Spacer()
                            Button("Choisir un autre disque…") { chooseDestination() }
                        }
                        if destination != nil {
                            Button("Remettre à côté de « \(request.mediaFolder.lastPathComponent) »") { destination = nil }
                                .buttonStyle(.link)
                        }
                    }
                    .padding(4)
                }
            }
            spaceLine
            HStack {
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Retrouver les fichiers") {
                    model.linkLibrary(request.mediaFolder, mode: mode, into: sillonFolder, clones: sameVolume && clonesOnVolume)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).prominentButton()
                .disabled(!hasRoom)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let folder = request.mediaFolder
            libraryBytes = await Task.detached(priority: .userInitiated) { FileAdoption.size(of: folder) }.value
        }
    }

    private func choice(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }

    // MARK: - Place

    private func values(_ url: URL) -> URLResourceValues? {
        // Le dossier Sillon n'existe peut-être pas encore : on regarde le premier dossier existant au-dessus.
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        return try? url.resourceValues(forKeys: [.volumeIdentifierKey, .volumeSupportsFileCloningKey,
                                                 .volumeAvailableCapacityForImportantUsageKey, .volumeNameKey])
    }

    private var sameVolume: Bool {
        guard let source = values(request.mediaFolder)?.volumeIdentifier as? NSObject,
              let target = values(sillonFolder)?.volumeIdentifier as? NSObject else { return false }
        return source.isEqual(target)
    }
    private var clonesOnVolume: Bool { values(sillonFolder)?.volumeSupportsFileCloning ?? false }
    private var freeBytes: Int64 { values(sillonFolder)?.volumeAvailableCapacityForImportantUsage ?? 0 }

    /// La place que demande le choix : rien pour des clones, un déplacement sur le même disque ou en place.
    private var neededBytes: Int64? {
        switch mode {
        case .inPlace: return 0
        case .move: return sameVolume ? 0 : libraryBytes
        case .copy: return sameVolume && clonesOnVolume ? 0 : libraryBytes
        }
    }

    private var hasRoom: Bool {
        guard let needed = neededBytes else { return false }
        return needed == 0 || freeBytes == 0 || needed < freeBytes
    }

    private var sizeText: String? { libraryBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } }

    @ViewBuilder private var spaceLine: some View {
        let free = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        let disk = values(sillonFolder)?.volumeName ?? ""
        switch (mode, neededBytes) {
        case (.inPlace, _):
            Label("Aucune place en plus : rien n'est copié.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case (_, nil):
            Label("Calcul de la place nécessaire…", systemImage: "hourglass").foregroundStyle(.secondary)
        case (.copy, 0):
            Label("Sur ce disque, la copie n'occupe pas de place supplémentaire.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case (.move, 0):
            Label("Même disque : les fichiers changent seulement de dossier, aucune place en plus.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case (_, let needed?) where !hasRoom:
            Label("Il faut environ \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) sur « \(disk) », et il n'en reste que \(free). Libérer de la place, ou choisir un autre disque.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case (_, let needed?):
            Label("Il faut environ \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) sur « \(disk) » ; il reste \(free).",
                  systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = String(localized: "Choisir le disque (ou le dossier) où Sillon rangera la musique. Il y créera un dossier « Sillon ».")
        panel.prompt = String(localized: "Choisir")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        destination = folder.lastPathComponent == LocationFolder.folderName ? folder : folder.appending(path: LocationFolder.folderName)
    }
}
