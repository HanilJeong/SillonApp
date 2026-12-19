import Foundation

/// La dernière version publiée de Sillon, telle que GitHub la décrit (`/releases/latest`).
///
/// La version 1.1 lit elle-même `tag_name` et `html_url` dans la même réponse : ces champs ne changent pas.
public struct UpdateRelease: Sendable, Equatable {
    /// Le dépôt public de Sillon.
    public static let repository = "HanilJeong/SillonApp"
    /// Au-delà, un fichier n'est pas une image disque de Sillon (la 1.1 pèse quelques dizaines de Mo).
    public static let maximumSize: Int64 = 1_000_000_000
    /// Une signature Ed25519 en base64 tient en 88 caractères ; la marge couvre un saut de ligne.
    public static let maximumSignatureSize: Int64 = 1_024

    /// Le numéro de version, tel que publié (`v1.2`).
    public var version: String
    /// La page de la version sur GitHub.
    public var page: URL
    /// L'image disque et sa signature ; `nil` quand la version ne s'installe pas depuis l'app (pas de signature,
    /// adresse inattendue, plusieurs images…) : on propose alors la page, comme avant.
    public var package: Package?

    public struct Package: Sendable, Equatable {
        public var dmg: URL
        public var signature: URL
        /// La taille annoncée par GitHub : le fichier reçu doit la faire exactement.
        public var size: Int64
    }

    /// Lit la réponse de GitHub. Lance une erreur si elle n'a pas la forme prévue.
    public static func parse(_ data: Data) throws -> UpdateRelease {
        struct Answer: Decodable {
            let tag_name: String
            let html_url: URL
            let assets: [Lossy<Asset>]?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw URLError(.badServerResponse) }
        // On n'ouvrira que la page du dépôt, jamais une autre adresse.
        guard answer.html_url.scheme == "https", answer.html_url.host() == "github.com" else { throw URLError(.badServerResponse) }
        let assets = answer.assets?.compactMap(\.value) ?? []
        return UpdateRelease(version: answer.tag_name, page: answer.html_url, package: package(in: assets))
    }

    struct Asset: Decodable, Equatable {
        let name: String
        let browser_download_url: URL
        let size: Int64?
        let state: String?
    }

    /// Une pièce jointe illisible est ignorée plutôt que de faire échouer toute la recherche de version.
    struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    /// Exactement une image disque, et sa signature nommée `<image>.sig`, toutes deux sur le dépôt de Sillon.
    static func package(in assets: [Asset]) -> Package? {
        let ready = assets.filter { $0.state == nil || $0.state == "uploaded" }
        let images = ready.filter { $0.name.lowercased().hasSuffix(".dmg") }
        guard images.count == 1, let image = images.first else { return nil }
        let signatures = ready.filter { $0.name == image.name + ".sig" }
        guard signatures.count == 1, let signature = signatures.first else { return nil }
        guard isAllowedDownload(image.browser_download_url), isAllowedDownload(signature.browser_download_url),
              let size = image.size, (1...maximumSize).contains(size),
              (1...maximumSignatureSize).contains(signature.size ?? 1) else { return nil }
        return Package(dmg: image.browser_download_url, signature: signature.browser_download_url, size: size)
    }

    /// L'adresse de départ d'un téléchargement : une pièce jointe d'une version du dépôt de Sillon, en https.
    public static func isAllowedDownload(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "github.com", parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return false }
        let path = parts.percentEncodedPath
        guard path.hasPrefix("/\(repository)/releases/download/") else { return false }
        // Pas de « .. » ni de caractère encodé qui ferait sortir du dossier des versions.
        return !path.split(separator: "/").contains { $0 == ".." || $0 == "." } && !path.contains("%2F") && !path.contains("%2f")
    }

    /// GitHub renvoie le téléchargement vers son stockage : on ne suit que ses propres adresses, en https.
    public static func isAllowedRedirect(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased(), url.user() == nil else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }
}
