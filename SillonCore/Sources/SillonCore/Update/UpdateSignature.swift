import CryptoKit
import Foundation

/// La signature des images disque de Sillon : Ed25519 (CryptoKit), sur tous les octets du fichier.
///
/// Un fichier téléchargé par l'app elle-même ne passe pas par Gatekeeper : cette signature est le seul contrôle
/// de sa provenance. Elle n'est jamais facultative, et il n'existe pas de « installer quand même ».
///
/// Le fichier `.sig` publié à côté de l'image contient la signature (64 octets) en base64, sur une ligne.
/// `outils/dmg/cle.swift` crée les clés et signe ; voir `outils/dmg/LISEZMOI.md`.
public enum UpdateSignature {
    // ╔══════════════════════════════════════════════════════════════════════════════════════════════╗
    // ║ CLÉ PUBLIQUE DES MISES À JOUR : le seul endroit où elle est écrite.                           ║
    // ║ Créée le 2026-12-18 ; la clé privée est dans le trousseau du propriétaire (« Sillon – clé    ║
    // ║ des mises à jour »). Ne jamais la changer : les versions installées ne s'installeraient plus. ║
    // ╚══════════════════════════════════════════════════════════════════════════════════════════════╝
    public static let publicKeyBase64 = "60+RWuw9sUCSAws7f7Rv06QKBrjRvheFCkBB3DfuZWA="

    /// La clé écrite dans l'app ; `nil` tant que ce n'est pas une vraie clé.
    public static var embeddedKey: Curve25519.Signing.PublicKey? { publicKey(from: publicKeyBase64) }

    /// Une clé publique en base64 ; `nil` si le texte est vide ou n'en est pas une.
    public static func publicKey(from text: String) -> Curve25519.Signing.PublicKey? {
        guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32 else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    /// La signature contenue dans un fichier `.sig` ; `nil` si elle n'a pas exactement 64 octets.
    static func signature(in file: Data) -> Data? {
        guard file.count <= UpdateRelease.maximumSignatureSize,
              let text = String(data: file, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let raw = Data(base64Encoded: text), raw.count == 64 else { return nil }
        return raw
    }

    /// Vrai seulement si `signatureFile` est la signature de `contents` par la clé `key`.
    public static func isValid(_ contents: Data, signatureFile: Data, key: Curve25519.Signing.PublicKey) -> Bool {
        guard let signature = signature(in: signatureFile) else { return false }
        return key.isValidSignature(signature, for: contents)
    }
}
