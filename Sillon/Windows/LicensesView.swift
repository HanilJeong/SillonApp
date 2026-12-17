import SwiftUI

/// Un composant livré dans l'app, avec sa licence.
private struct Component: Identifiable {
    let name: String
    let role: LocalizedStringKey
    let version: String
    let license: LocalizedStringKey
    let source: URL
    /// Le fichier du texte de la licence, dans les ressources de l'app (dossier `Licenses/`, ou `Fonts/` pour la police).
    let textFile: String
    var id: String { name }

    /// Le texte complet, lu dans l'app : il part avec elle.
    var text: String {
        Bundle.main.url(forResource: textFile, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? String(localized: "Texte de la licence introuvable : voir le lien vers la source officielle.")
    }

    static let all = [
        Component(name: "Sillon", role: "Bibliothèque musicale pour DJ", version: "",
                  license: "GNU General Public License 3", source: URL(string: "https://hanil.garden")!, textFile: "Sillon-GPL-3.0"),
        Component(name: "TagLib", role: "Écriture des tags dans les fichiers audio", version: "2.3.2",
                  license: "GNU Lesser General Public License 2.1", source: URL(string: "https://taglib.org/")!, textFile: "TagLib-LGPL-2.1"),
        Component(name: "utfcpp", role: "Conversions de texte UTF-8 et UTF-16 (pour TagLib)", version: "4.2.0",
                  license: "Boost Software License 1.0", source: URL(string: "https://github.com/nemtrif/utfcpp")!, textFile: "utfcpp-BSL-1.0"),
        Component(name: "LAME", role: "Encodage MP3 des morceaux convertis", version: "3.100",
                  license: "GNU Lesser General Public License", source: URL(string: "https://lame.sourceforge.io/")!, textFile: "LAME-LGPL"),
        Component(name: "FFmpeg", role: "Décodage des formats que macOS ne lit pas", version: "9.1",
                  license: "GNU Lesser General Public License 2.1", source: URL(string: "https://ffmpeg.org/")!, textFile: "FFmpeg-LGPL-2.1"),
        Component(name: "Game_Music_Emu", role: "Lecture des musiques de jeux", version: "0.6.4",
                  license: "GNU Lesser General Public License 2.1 ; émulateur de la Mega Drive : GNU General Public License 2",
                  source: URL(string: "https://github.com/libgme/game-music-emu")!, textFile: "GameMusicEmu-LGPL-GPL"),
        Component(name: "GRDB.swift", role: "Base de données de la bibliothèque", version: "7.12.1",
                  license: "Licence MIT", source: URL(string: "https://github.com/groue/GRDB.swift")!, textFile: "GRDB-MIT"),
        Component(name: "VT323", role: "Police des thèmes rétro", version: "",
                  license: "SIL Open Font License 1.1", source: URL(string: "https://github.com/phoikoi/VT323")!, textFile: "VT323-OFL"),
    ]
}

/// La fenêtre « Licences » : Sillon et ses composants tiers, leur licence et leur source officielle.
struct LicensesView: View {
    static let id = "licenses"
    @State private var selection = Component.all[0].id

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Component.all) { component in
                    Button { selection = component.id } label: {
                        Text((selection == component.id ? "▸ " : "   ") + component.name)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 160)
            Divider()
            if let component = Component.all.first(where: { $0.id == selection }) {
                detail(component)
            }
        }
        .frame(minWidth: 640, minHeight: 440)
        .background(Theme.contentBackground)
        .themedButtons()
    }

    private func detail(_ component: Component) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(component.name + (component.version.isEmpty ? "" : " " + component.version)).font(.title2.bold())
            Text(component.role)
            Text(component.license).foregroundStyle(.secondary)
            Link(component.source.absoluteString, destination: component.source)
            ScrollView {
                Text(component.text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Theme.contentBackground)
            .border(Color.secondary.opacity(0.4))
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// L'entrée « Licences » du menu de l'app.
struct LicensesMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Licences") { openWindow(id: LicensesView.id) }
    }
}

/// « À propos de Sillon » : l'icône en grand, la version, l'auteur et ses coordonnées.
struct AboutView: View {
    static let id = "about"

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 160, height: 160)
            Text(verbatim: "Sillon").font(.largeTitle.weight(.semibold))
            Text("Version \(version)").foregroundStyle(.secondary)
            Text("Bibliothèque musicale pour DJ").foregroundStyle(.secondary)
            Divider().padding(.vertical, 6)
            Text("Une app de Charles Hanil Roberge")
            HStack(spacing: 6) {
                Link(String("hanil.garden"), destination: URL(string: "https://hanil.garden")!)
                Text(verbatim: "·").foregroundStyle(.secondary)
                Link(String("hanil@vtms.ch"), destination: URL(string: "mailto:hanil@vtms.ch")!)
            }
            Text("Sillon est gratuit et libre. Les dons sont bienvenus : ils aident à le faire vivre.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "© 2026 Charles Hanil Roberge").font(.caption).foregroundStyle(.tertiary).padding(.top, 4)
        }
        .padding(28)
        .frame(width: 360)
    }
}

struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("À propos de Sillon") { openWindow(id: AboutView.id) }
    }
}
