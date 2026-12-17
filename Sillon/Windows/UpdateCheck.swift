import AppKit
import SillonCore
import SwiftUI

/// La recherche de mises à jour : Sillon lit le numéro de la dernière version publiée sur GitHub et,
/// s'il y en a une plus récente, propose d'ouvrir sa page. Rien ne s'installe tout seul.
enum UpdateCheck {
    /// Le dépôt public de Sillon.
    nonisolated static let repository = "HanilJeong/SillonApp"
    static let enabledKey = "checksForUpdates"
    private static let lastCheckKey = "lastUpdateCheck"

    static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    struct Release {
        let version: String
        let page: URL
    }

    /// La dernière version publiée ; `nil` s'il n'y en a aucune. Lance une erreur si GitHub ne répond pas comme prévu.
    nonisolated static func latest() async throws -> Release? {
        struct Answer: Decodable {
            let tag_name: String
            let html_url: URL
        }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sillon", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        // 404 : aucune version n'est encore publiée. Toute autre réponse que « 200 » est une panne, pas un « à jour ».
        if status == 404 { return nil }
        guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw URLError(.badServerResponse) }
        // On n'ouvrira que la page du dépôt, jamais une autre adresse.
        guard answer.html_url.scheme == "https", answer.html_url.host() == "github.com" else { throw URLError(.badServerResponse) }
        return Release(version: answer.tag_name, page: answer.html_url)
    }

    /// Au lancement : une fois par jour au plus, en silence s'il n'y a rien de neuf ou pas de connexion.
    static func checkAtLaunch() async {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: enabledKey) as? Bool ?? true, LibraryModel.testFolder == nil,
              Date().timeIntervalSince1970 - defaults.double(forKey: lastCheckKey) > 86_400 else { return }
        guard let release = try? await latest() else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        if AppVersion.isNewer(release.version, than: currentVersion) { propose(release) }
    }

    /// Menu Sillon → Rechercher une mise à jour… : la réponse s'affiche dans tous les cas.
    static func checkNow() async {
        let release: Release?
        do { release = try await latest() } catch {
            return show(String(localized: "Vérification impossible"),
                        String(localized: "Sillon n'a pas pu joindre GitHub. Vérifier la connexion internet, puis réessayer."))
        }
        if let release, AppVersion.isNewer(release.version, than: currentVersion) {
            propose(release)
        } else {
            show(String(localized: "Sillon est à jour"), String(localized: "La version \(currentVersion) est la plus récente."))
        }
    }

    private static func propose(_ release: Release) {
        let alert = NSAlert()
        let version = release.version.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        alert.messageText = String(localized: "Sillon \(version) est disponible")
        alert.informativeText = String(localized: "La version installée est la \(currentVersion). La page de téléchargement dit ce qui a changé ; la bibliothèque et les réglages sont gardés.")
        alert.addButton(withTitle: String(localized: "Ouvrir la page de téléchargement"))
        alert.addButton(withTitle: String(localized: "Plus tard"))
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
    }

    private static func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// L'entrée « Rechercher une mise à jour… » du menu de l'app.
struct UpdateMenuButton: View {
    var body: some View {
        Button("Rechercher une mise à jour…") { Task { await UpdateCheck.checkNow() } }
    }
}
