import Foundation
import Security

/// Le contrôle de l'app trouvée dans l'image disque, avant que rien ne soit remplacé.
public enum UpdateBundle {
    public static let identifier = "app.sillon.Sillon"
    static let appName = "Sillon.app"

    /// Une app qui a passé tous les contrôles.
    public struct Checked: Sendable, Equatable {
        public var url: URL
        public var version: String
        public var build: String
    }

    /// Une seule app à la racine de l'image, `Sillon.app`, un vrai dossier (pas un lien), d'identifiant
    /// `app.sillon.Sillon`, plus récente que `version`/`build`, et dont la signature de code tient.
    public static func check(imageRoot: URL, newerThan version: String, build: String,
                             codeCheck: (URL) -> Bool = isCodeSignatureValid) throws -> Checked {
        let entries = (try? FileManager.default.contentsOfDirectory(at: imageRoot, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                                    options: [])) ?? []
        let apps = entries.filter { $0.pathExtension.lowercased() == "app" }
        guard apps.count <= 1 else { throw UpdateError.severalApps }
        guard let app = apps.first, app.lastPathComponent == appName else { throw UpdateError.noApp }
        return try check(app: app, newerThan: version, build: build, codeCheck: codeCheck)
    }

    /// Les mêmes contrôles sur une app précise : sert aussi à revérifier la copie posée à côté de l'app installée.
    static func check(app: URL, newerThan version: String, build: String, codeCheck: (URL) -> Bool) throws -> Checked {
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isSymbolicLink == false, values?.isDirectory == true else { throw UpdateError.noApp }
        let infoFile = app.appending(path: "Contents/Info.plist")
        let infoValues = try? infoFile.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard infoValues?.isSymbolicLink == false, infoValues?.isRegularFile == true,
              let data = try? Data(contentsOf: infoFile),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateError.noApp
        }
        guard info["CFBundleIdentifier"] as? String == identifier else { throw UpdateError.wrongIdentifier }
        let newVersion = info["CFBundleShortVersionString"] as? String ?? ""
        let newBuild = info["CFBundleVersion"] as? String ?? ""
        guard AppVersion.isNewer(newVersion, build: newBuild, than: version, build: build) else { throw UpdateError.notNewer }
        guard codeCheck(app) else { throw UpdateError.codeSignatureInvalid }
        return Checked(url: app, version: newVersion, build: newBuild)
    }

    /// La signature de code de l'app : toutes les architectures, le code imbriqué (frameworks, outils), en mode
    /// strict, sans lien qui sorte du paquet, et l'identifiant de Sillon.
    ///
    /// Sillon est signé « ad hoc » (sans certificat Apple) : cette vérification prouve seulement que le paquet est
    /// intact, que rien n'y a été ajouté, retiré ou modifié depuis la signature. La provenance, elle, est prouvée par la
    /// signature Ed25519 de l'image disque (`UpdateSignature`). Les deux sont nécessaires.
    public static func isCodeSignatureValid(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(identifier)\"" as CFString, [], &requirement) == errSecSuccess else {
            return false
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode
                                   | kSecCSRestrictSymlinks)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
