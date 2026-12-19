import CryptoKit
import Foundation
import Testing
@testable import SillonCore

// MARK: - Outils des tests

private let base = "https://github.com/HanilJeong/SillonApp/releases/download/v1.2/"

/// Une réponse de GitHub, avec les pièces jointes voulues : (nom, adresse, taille).
private func releaseJSON(_ assets: [(String, String, Int64)], page: String = "https://github.com/HanilJeong/SillonApp/releases/tag/v1.2") -> Data {
    let list = assets.map { #"{"name":"\#($0.0)","browser_download_url":"\#($0.1)","size":\#($0.2),"state":"uploaded"}"# }
    return Data(#"{"tag_name":"v1.2","html_url":"\#(page)","assets":[\#(list.joined(separator: ","))]}"#.utf8)
}

/// Un faux paquet d'app : `Contents/Info.plist` et un fichier témoin, de quoi reconnaître laquelle est où.
@discardableResult
private func makeApp(at url: URL, identifier: String = UpdateBundle.identifier, version: String = "1.2", build: String = "2",
                     marker: String = "nouvelle") throws -> URL {
    let contents = url.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleVersion": build,
                               "CFBundleExecutable": "Sillon", "CFBundlePackageType": "APPL", "CFBundleName": "Sillon"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
    try Data(marker.utf8).write(to: contents.appending(path: "Resources/temoin.txt"))
    return url
}

private func marker(of app: URL) -> String? {
    (try? Data(contentsOf: app.appending(path: "Contents/Resources/temoin.txt"))).flatMap { String(data: $0, encoding: .utf8) }
}

private func signatureFile(_ data: Data, key: Curve25519.Signing.PrivateKey) throws -> Data {
    Data((try key.signature(for: data).base64EncodedString() + "\n").utf8)
}

/// Le transport des tests : chaque adresse correspond à un fichier local. Jamais de réseau.
private struct LocalTransport: UpdateTransport {
    var files: [URL: URL]
    func download(_ url: URL, to destination: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let source = files[url] else { throw URLError(.networkConnectionLost) }
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int64 ?? 0
        guard size <= limit else { throw UpdateError.tooLarge }
        try FileManager.default.copyItem(at: source, to: destination)
        progress(size)
    }
}

/// Le montage des tests : l'« image » est un dossier déjà prêt ; on retient les démontages.
private final class FakeMounter: DiskImageMounting, @unchecked Sendable {
    let volume: URL
    private let lock = NSLock()
    private var attached = 0
    private var detached = 0
    init(volume: URL) { self.volume = volume }
    func attach(_ image: URL, under root: URL) throws -> URL { lock.withLock { attached += 1 }; return volume }
    func detach(_ mountPoint: URL) { lock.withLock { detached += 1 } }
    var counts: (attached: Int, detached: Int) { lock.withLock { (attached, detached) } }
}

/// Des opérations de fichiers qui échouent à la n-ième fois d'une opération donnée.
private struct FailingFiles: UpdateFileOperations {
    enum Operation: Sendable { case copy, move, remove, createFolder, swap }
    let failures: [(Operation, Int)]
    private let counter = Counter()

    init(_ failures: [(Operation, Int)]) { self.failures = failures }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func next(_ key: String) -> Int { lock.withLock { counts[key, default: 0] += 1; return counts[key]! } }
    }

    private func check(_ operation: Operation) throws {
        let count = counter.next("\(operation)")
        if failures.contains(where: { $0.0 == operation && $0.1 == count }) { throw CocoaError(.fileWriteUnknown) }
    }
    func copy(_ source: URL, to destination: URL) throws { try check(.copy); try SystemFileOperations().copy(source, to: destination) }
    func move(_ source: URL, to destination: URL) throws { try check(.move); try SystemFileOperations().move(source, to: destination) }
    func remove(_ url: URL) throws { try check(.remove); try SystemFileOperations().remove(url) }
    func createFolder(_ url: URL) throws { try check(.createFolder); try SystemFileOperations().createFolder(url) }
    func swap(_ first: URL, _ second: URL) throws { try check(.swap); try SystemFileOperations().swap(first, second) }
}

private let normalVolume: @Sendable (URL) -> UpdateVolumeInfo = { _ in UpdateVolumeInfo(isReadOnly: false, isDiskImage: false) }

/// Un dossier « Applications » avec la 1.1 installée, et le dossier des anciennes versions.
private struct Installation {
    let sandbox: Sandbox
    var applications: URL { sandbox.root.appending(path: "Applications") }
    var current: URL { applications.appending(path: "Sillon.app") }
    var archive: URL { sandbox.root.appending(path: "Application Support/Sillon/Anciennes versions") }

    init() throws {
        sandbox = try Sandbox()
        try makeApp(at: sandbox.root.appending(path: "Applications/Sillon.app"), version: "1.1", build: "1", marker: "ancienne")
    }

    func replacement(files: any UpdateFileOperations = SystemFileOperations()) -> AppReplacement {
        var replacement = AppReplacement(currentApp: current, currentVersion: "1.1", currentBuild: "1", archiveFolder: archive)
        replacement.files = files
        replacement.volumeInfo = normalVolume
        return replacement
    }

    /// Ce qui traîne à côté de l'app : copies et anciennes versions cachées.
    var hiddenLeftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: applications.path)) ?? []).filter { $0.hasPrefix(".Sillon") }
    }
}

// MARK: - La Release

@Suite("Mise à jour : la version publiée")
struct UpdateReleaseTests {
    @Test("L'image et sa signature sont trouvées")
    func imageEtSignature() throws {
        let release = try UpdateRelease.parse(releaseJSON([("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40_000_000),
                                                          ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89),
                                                          ("ffmpeg-9.1.tar.xz", base + "ffmpeg-9.1.tar.xz", 9_000_000)]))
        #expect(release.version == "v1.2")
        #expect(release.page.absoluteString == "https://github.com/HanilJeong/SillonApp/releases/tag/v1.2")
        let package = try #require(release.package)
        #expect(package.dmg.absoluteString == base + "Sillon-1.2.dmg")
        #expect(package.signature.absoluteString == base + "Sillon-1.2.dmg.sig")
        #expect(package.size == 40_000_000)
    }

    @Test("Sans pièce jointe utilisable, la page reste proposée : signature absente, mauvais hôte, http, plusieurs images…")
    func pageSeulement() throws {
        let cases: [[(String, String, Int64)]] = [
            [],
            [("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40_000_000)],
            [("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40_000_000), ("Sillon-1.1.dmg.sig", base + "Sillon-1.1.dmg.sig", 89)],
            [("Sillon-1.2.dmg", "https://example.com/HanilJeong/SillonApp/releases/download/v1.2/Sillon-1.2.dmg", 40_000_000),
             ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)],
            [("Sillon-1.2.dmg", "http://github.com/HanilJeong/SillonApp/releases/download/v1.2/Sillon-1.2.dmg", 40_000_000),
             ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)],
            [("Sillon-1.2.dmg", "https://github.com/Quelquun/Autre/releases/download/v1.2/Sillon-1.2.dmg", 40_000_000),
             ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)],
            [("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40_000_000), ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89),
             ("Sillon-1.2-Intel.dmg", base + "Sillon-1.2-Intel.dmg", 40_000_000)],
            [("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 5_000_000_000), ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)],
            [("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40_000_000), ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 900_000)],
            [("Sillon-1.2.dmg", base + "../../../../evil/x/releases/download/v/Sillon-1.2.dmg", 40_000_000),
             ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)],
        ]
        for assets in cases {
            let release = try UpdateRelease.parse(releaseJSON(assets))
            #expect(release.package == nil, "\(assets.map(\.0))")
            #expect(release.version == "v1.2")
        }
    }

    @Test("Une pièce jointe illisible ou pas encore envoyée est ignorée, sans casser la recherche de version")
    func pieceIllisible() throws {
        let json = #"{"tag_name":"v1.2","html_url":"https://github.com/HanilJeong/SillonApp/releases/tag/v1.2","assets":[{"name":42},"#
            + #"{"name":"Sillon-1.2.dmg","browser_download_url":"\#(base)Sillon-1.2.dmg","size":10,"state":"starter"},"#
            + #"{"name":"Sillon-1.2.dmg.sig","browser_download_url":"\#(base)Sillon-1.2.dmg.sig","size":89,"state":"uploaded"}]}"#
        let release = try UpdateRelease.parse(Data(json.utf8))
        #expect(release.version == "v1.2")
        #expect(release.package == nil)
        // Sans « assets » du tout (ce que lit la 1.1) : la version reste lisible.
        let old = try UpdateRelease.parse(Data(#"{"tag_name":"v1.2","html_url":"https://github.com/HanilJeong/SillonApp/releases/tag/v1.2"}"#.utf8))
        #expect(old.package == nil)
    }

    @Test("Une page hors de GitHub ou une réponse illisible est une panne")
    func reponseRefusee() {
        #expect(throws: (any Error).self) { try UpdateRelease.parse(releaseJSON([], page: "https://example.com/x")) }
        #expect(throws: (any Error).self) { try UpdateRelease.parse(releaseJSON([], page: "http://github.com/x")) }
        #expect(throws: (any Error).self) { try UpdateRelease.parse(Data("pas du json".utf8)) }
    }

    @Test("Les renvois ne sont suivis que vers GitHub, en https")
    func renvois() throws {
        #expect(UpdateRelease.isAllowedRedirect(try #require(URL(string: "https://objects.githubusercontent.com/x"))))
        #expect(UpdateRelease.isAllowedRedirect(try #require(URL(string: "https://release-assets.githubusercontent.com/x"))))
        #expect(!UpdateRelease.isAllowedRedirect(try #require(URL(string: "http://objects.githubusercontent.com/x"))))
        #expect(!UpdateRelease.isAllowedRedirect(try #require(URL(string: "https://githubusercontent.com.example.org/x"))))
        #expect(!UpdateRelease.isAllowedRedirect(try #require(URL(string: "https://evilgithubusercontent.com/x"))))
        #expect(!UpdateRelease.isAllowedDownload(try #require(URL(string: base + "Sillon.dmg?x=1"))))
        #expect(!UpdateRelease.isAllowedDownload(try #require(URL(string: "https://github.com:8443/HanilJeong/SillonApp/releases/download/v1.2/a.dmg"))))
        #expect(!UpdateRelease.isAllowedDownload(try #require(URL(string: "https://moi@github.com/HanilJeong/SillonApp/releases/download/v1.2/a.dmg"))))
    }
}

// MARK: - La signature

@Suite("Mise à jour : la signature Ed25519")
struct UpdateSignatureTests {
    let key = Curve25519.Signing.PrivateKey()
    let contents = Data((0..<10_000).map { UInt8($0 % 251) })

    @Test("Une signature juste passe ; un fichier modifié, une autre clé ou une signature tronquée sont refusés")
    func verification() throws {
        let signature = try signatureFile(contents, key: key)
        #expect(UpdateSignature.isValid(contents, signatureFile: signature, key: key.publicKey))

        var tampered = contents
        tampered[5_000] ^= 1
        #expect(!UpdateSignature.isValid(tampered, signatureFile: signature, key: key.publicKey))
        #expect(!UpdateSignature.isValid(contents + Data([0]), signatureFile: signature, key: key.publicKey))
        #expect(!UpdateSignature.isValid(contents, signatureFile: signature, key: Curve25519.Signing.PrivateKey().publicKey))

        let raw = try key.signature(for: contents)
        #expect(!UpdateSignature.isValid(contents, signatureFile: Data(raw.prefix(63).base64EncodedString().utf8), key: key.publicKey))
        #expect(!UpdateSignature.isValid(contents, signatureFile: Data(), key: key.publicKey))
        #expect(!UpdateSignature.isValid(contents, signatureFile: Data("pas de la base64".utf8), key: key.publicKey))
        // La signature brute (64 octets non encodés) n'est pas le format publié.
        #expect(!UpdateSignature.isValid(contents, signatureFile: raw, key: key.publicKey))
    }

    @Test("Sans vraie clé dans l'app, rien ne s'installe : seule la page est proposée")
    func cleAbsente() throws {
        #expect(UpdateSignature.publicKey(from: "") == nil)
        #expect(UpdateSignature.publicKey(from: "  ") == nil)
        #expect(UpdateSignature.publicKey(from: "AAAA") == nil)
        let text = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(UpdateSignature.publicKey(from: text)?.rawRepresentation == key.publicKey.rawRepresentation)
        // La clé écrite dans l'app est vide (en attendant la vraie) ou une vraie clé : jamais un texte mal recopié.
        #expect(UpdateSignature.publicKeyBase64.isEmpty || UpdateSignature.embeddedKey != nil)

        let release = try UpdateRelease.parse(releaseJSON([("Sillon-1.2.dmg", base + "Sillon-1.2.dmg", 40),
                                                          ("Sillon-1.2.dmg.sig", base + "Sillon-1.2.dmg.sig", 89)]))
        #expect(release.package != nil)
        #expect(UpdateInstaller.installablePackage(of: release, key: nil) == nil)
        #expect(UpdateInstaller.installablePackage(of: release, key: key.publicKey) == release.package)
    }
}

// MARK: - Les versions

@Suite("Mise à jour : plus récente ou non")
struct UpdateVersionTests {
    @Test("La version d'abord, puis le numéro de build ; jamais un retour en arrière")
    func table() {
        let table: [(String, String, String, String, Bool)] = [
            ("1.2", "1", "1.1", "1", true),
            ("1.2", "1", "1.2", "1", false),
            ("1.2.0", "1", "1.2", "1", false),
            ("1.10", "1", "1.9", "5", true),
            ("1.9", "9", "1.10", "1", false),
            ("1.2", "3", "1.2", "2", true),
            ("1.2", "2", "1.2", "3", false),
            ("1.2", "10", "1.2", "9", true),
            ("1.1", "99", "1.2", "1", false),
            ("2.0", "1", "1.99.9", "1", true),
            ("", "1", "1.1", "1", false),
            ("1.x", "1", "1.1", "1", false),
            ("1.2", "1", "", "1", false),
            ("1.2", "", "1.2", "1", false),
            ("1.2", "deux", "1.2", "1", false),
            ("1.3", "", "1.2", "1", true),
        ]
        for (new, newBuild, old, oldBuild, expected) in table {
            #expect(AppVersion.isNewer(new, build: newBuild, than: old, build: oldBuild) == expected, "\(new) (\(newBuild)) / \(old) (\(oldBuild))")
        }
    }
}

// MARK: - L'app de l'image

@Suite("Mise à jour : l'app de l'image disque")
struct UpdateBundleTests {
    let sandbox = try! Sandbox()
    var volume: URL { sandbox.root.appending(path: "Volume") }

    private func check(_ codeCheck: @escaping (URL) -> Bool = { _ in true }) throws -> UpdateBundle.Checked {
        try UpdateBundle.check(imageRoot: volume, newerThan: "1.1", build: "1", codeCheck: codeCheck)
    }

    @Test("Une seule Sillon.app, plus récente, bien signée : acceptée")
    func acceptee() throws {
        try makeApp(at: volume.appending(path: "Sillon.app"))
        try FileManager.default.createSymbolicLink(at: volume.appending(path: "Applications"), withDestinationURL: URL(filePath: "/Applications"))
        try FileManager.default.createDirectory(at: volume.appending(path: "Licences"), withIntermediateDirectories: true)
        let checked = try check()
        #expect(checked.version == "1.2")
        #expect(checked.build == "2")
    }

    @Test("Mauvais identifiant, version plus ancienne, signature de code abîmée : refusés")
    func refus() throws {
        let app = volume.appending(path: "Sillon.app")
        try makeApp(at: app, identifier: "com.exemple.Autre")
        #expect(throws: UpdateError.wrongIdentifier) { try check() }
        try FileManager.default.removeItem(at: app)
        try makeApp(at: app, version: "1.0", build: "9")
        #expect(throws: UpdateError.notNewer) { try check() }
        try FileManager.default.removeItem(at: app)
        try makeApp(at: app, version: "1.1", build: "1")
        #expect(throws: UpdateError.notNewer) { try check() }
        try FileManager.default.removeItem(at: app)
        try makeApp(at: app)
        #expect(throws: UpdateError.codeSignatureInvalid) { try check { _ in false } }
    }

    @Test("Aucune app, une autre app, deux apps, un lien à la place de l'app : refusés")
    func pasLaBonneApp() throws {
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        #expect(throws: UpdateError.noApp) { try check() }
        try makeApp(at: volume.appending(path: "Autre.app"))
        #expect(throws: UpdateError.noApp) { try check() }
        try makeApp(at: volume.appending(path: "Sillon.app"))
        #expect(throws: UpdateError.severalApps) { try check() }
        try FileManager.default.removeItem(at: volume.appending(path: "Autre.app"))
        try FileManager.default.removeItem(at: volume.appending(path: "Sillon.app"))
        let elsewhere = try makeApp(at: sandbox.root.appending(path: "Ailleurs/Sillon.app"))
        try FileManager.default.createSymbolicLink(at: volume.appending(path: "Sillon.app"), withDestinationURL: elsewhere)
        #expect(throws: UpdateError.noApp) { try check() }
    }

    /// Signe le faux paquet « ad hoc », comme Xcode signe Sillon (aucun certificat, rien du trousseau).
    private func adHocSign(_ app: URL) throws -> Bool {
        let executable = app.appending(path: "Contents/MacOS/Sillon")
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: executable)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-", app.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @Test("La vraie vérification de signature de code : intacte, modifiée, absente, autre identifiant")
    func signatureDeCode() throws {
        let app = try makeApp(at: sandbox.root.appending(path: "Signee/Sillon.app"))
        #expect(!UpdateBundle.isCodeSignatureValid(app))
        try #require(try adHocSign(app))
        #expect(UpdateBundle.isCodeSignatureValid(app))

        // Un fichier ajouté ou modifié après la signature.
        try Data("ajout".utf8).write(to: app.appending(path: "Contents/Resources/temoin.txt"))
        #expect(!UpdateBundle.isCodeSignatureValid(app))

        // Un lien qui sort du paquet.
        let linked = try makeApp(at: sandbox.root.appending(path: "Lien/Sillon.app"))
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "Contents/Dehors"), withDestinationURL: URL(filePath: "/etc"))
        if try adHocSign(linked) { #expect(!UpdateBundle.isCodeSignatureValid(linked)) }

        let other = try makeApp(at: sandbox.root.appending(path: "Autre/Sillon.app"), identifier: "com.exemple.Autre")
        try #require(try adHocSign(other))
        #expect(!UpdateBundle.isCodeSignatureValid(other))
    }
}

// MARK: - La mise en place

@Suite("Mise à jour : remplacer l'app sans jamais la perdre")
struct AppReplacementTests {
    private func checked(in installation: Installation, version: String = "1.2") throws -> UpdateBundle.Checked {
        let volume = installation.sandbox.root.appending(path: "Volume")
        try makeApp(at: volume.appending(path: "Sillon.app"), version: version)
        return try UpdateBundle.check(imageRoot: volume, newerThan: "1.1", build: "1") { _ in true }
    }

    /// La copie posée, et ce qu'on savait des deux apps à ce moment.
    private func prepared(_ installation: Installation, codeCheck: (URL) -> Bool = { _ in true }) throws
        -> (staged: URL, stagedIdentity: AppIdentity, installed: AppIdentity) {
        let installed = try #require(AppIdentity.read(installation.current))
        let staged = try installation.replacement().stage(try checked(in: installation)) { _ in true }
        return (staged, try #require(AppIdentity.read(staged)), installed)
    }

    private func install(_ replacement: AppReplacement, _ p: (staged: URL, stagedIdentity: AppIdentity, installed: AppIdentity),
                         codeCheck: (URL) -> Bool = { _ in true }) throws -> URL {
        try replacement.install(staged: p.staged, stagedIdentity: p.stagedIdentity, installed: p.installed, codeCheck: codeCheck)
    }

    @Test("La nouvelle prend la place, l'ancienne est rangée, rien ne traîne")
    func echange() throws {
        let installation = try Installation()
        let replacement = installation.replacement()
        try replacement.checkReplaceable()
        let p = try prepared(installation)
        #expect(p.staged.deletingLastPathComponent().path() == installation.applications.path() + "/")
        #expect(marker(of: installation.current) == "ancienne")
        let archived = try install(replacement, p)
        #expect(archived.lastPathComponent == "Sillon 1.1.app")
        #expect(archived.deletingLastPathComponent().lastPathComponent == "Anciennes versions")
        #expect(marker(of: installation.current) == "nouvelle")
        #expect(marker(of: archived) == "ancienne")
        #expect(installation.hiddenLeftovers.isEmpty)
        // L'app de l'image n'est pas touchée.
        #expect(marker(of: installation.sandbox.root.appending(path: "Volume/Sillon.app")) == "nouvelle")
    }

    @Test("Copie ratée ou copie qui ne passe pas les contrôles : rien n'a changé, rien ne traîne")
    func copieRatee() throws {
        let installation = try Installation()
        let failing = installation.replacement(files: FailingFiles([(.copy, 1)]))
        #expect(throws: UpdateError.installFailed) { try failing.stage(try checked(in: installation)) { _ in true } }
        let replacement = installation.replacement()
        // La copie posée à côté de l'app est revérifiée : abîmée en route, elle est refusée.
        #expect(throws: UpdateError.codeSignatureInvalid) {
            try replacement.stage(try checked(in: installation)) { _ in false }
        }
        #expect(marker(of: installation.current) == "ancienne")
        #expect(installation.hiddenLeftovers.isEmpty)
    }

    @Test("Un échec à chaque étape de l'échange laisse toujours une app à sa place")
    func echecs() throws {
        // (échec, erreur attendue, app en place ensuite)
        let cases: [([(FailingFiles.Operation, Int)], UpdateError?, String)] = [
            ([(.createFolder, 1)], .installFailed, "ancienne"),
            ([(.swap, 1)], .installFailed, "ancienne"),
            ([(.move, 1)], nil, "nouvelle"),
        ]
        for (failures, expected, inPlace) in cases {
            let installation = try Installation()
            let p = try prepared(installation)
            let replacement = installation.replacement(files: FailingFiles(failures))
            if let expected {
                #expect(throws: expected) { try install(replacement, p) }
                #expect(installation.hiddenLeftovers.isEmpty, "\(failures)")
            } else {
                // La nouvelle est en place ; l'ancienne n'a pas pu être rangée : elle reste à côté, cachée, pas effacée.
                let kept = try install(replacement, p)
                #expect(marker(of: kept) == "ancienne")
                #expect(installation.hiddenLeftovers.count == 1)
            }
            #expect(marker(of: installation.current) == inPlace, "\(failures)")
        }
    }

    @Test("L'échange est atomique : l'emplacement n'est jamais vide, et un disque sans échange ne change rien")
    func echangeAtomique() throws {
        let sandbox = try Sandbox()
        let first = try makeApp(at: sandbox.root.appending(path: "A.app"), marker: "a")
        let second = try makeApp(at: sandbox.root.appending(path: "B.app"), marker: "b")
        try SystemFileOperations().swap(first, second)
        #expect(marker(of: first) == "b")
        #expect(marker(of: second) == "a")
        #expect(throws: (any Error).self) { try SystemFileOperations().swap(first, sandbox.root.appending(path: "absente.app")) }
        #expect(marker(of: first) == "b")
    }

    @Test("Avant l'échange, une app installée remplacée ou changée est refusée : rien n'est remplacé")
    func installeeChangee() throws {
        // Remplacée par une autre app (autre fichier), même identifiant.
        let replaced = try Installation()
        let p1 = try prepared(replaced)
        try FileManager.default.removeItem(at: replaced.current)
        try makeApp(at: replaced.current, version: "1.1", build: "1", marker: "autre")
        #expect(throws: UpdateError.changedMeanwhile) { try install(replaced.replacement(), p1) }
        #expect(marker(of: replaced.current) == "autre")
        #expect(replaced.hiddenLeftovers.isEmpty)
        // Un autre paquet, un autre identifiant, au même endroit.
        let other = try Installation()
        let p2 = try prepared(other)
        try Data(contentsOf: other.current.appending(path: "Contents/Info.plist")).write(to: other.sandbox.root.appending(path: "copie.plist"))
        let info: [String: Any] = ["CFBundleIdentifier": "com.autre.App", "CFBundleShortVersionString": "1.1", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: other.current.appending(path: "Contents/Info.plist"))
        #expect(throws: UpdateError.changedMeanwhile) { try install(other.replacement(), p2) }
        #expect(marker(of: other.current) == "ancienne")
        #expect(other.hiddenLeftovers.isEmpty)
        // Devenue plus récente que la copie : la copie n'est plus une mise à jour.
        let newer = try Installation()
        let p3 = try prepared(newer)
        let newerInfo: [String: Any] = ["CFBundleIdentifier": UpdateBundle.identifier, "CFBundleShortVersionString": "1.3", "CFBundleVersion": "3"]
        try PropertyListSerialization.data(fromPropertyList: newerInfo, format: .xml, options: 0)
            .write(to: newer.current.appending(path: "Contents/Info.plist"))
        #expect(throws: UpdateError.changedMeanwhile) { try install(newer.replacement(), p3) }
        #expect(marker(of: newer.current) == "ancienne")
    }

    @Test("Avant l'échange, une copie préparée changée (autre fichier, autre identifiant, signature) est refusée")
    func copieChangee() throws {
        // Signature de code qui ne tient plus.
        let signed = try Installation()
        let p1 = try prepared(signed)
        #expect(throws: UpdateError.changedMeanwhile) { try install(signed.replacement(), p1) { _ in false } }
        #expect(marker(of: signed.current) == "ancienne")
        #expect(signed.hiddenLeftovers.isEmpty)
        // Copie remplacée par un autre dossier.
        let swapped = try Installation()
        let p2 = try prepared(swapped)
        try FileManager.default.removeItem(at: p2.staged)
        try makeApp(at: p2.staged, marker: "piege")
        #expect(throws: UpdateError.changedMeanwhile) { try install(swapped.replacement(), p2) }
        #expect(marker(of: swapped.current) == "ancienne")
        #expect(swapped.hiddenLeftovers.isEmpty)
        // Identifiant de la copie changé sur place.
        let renamed = try Installation()
        let p3 = try prepared(renamed)
        let info: [String: Any] = ["CFBundleIdentifier": "com.autre.App", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "2"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: p3.staged.appending(path: "Contents/Info.plist"))
        #expect(throws: UpdateError.changedMeanwhile) { try install(renamed.replacement(), p3) }
        #expect(marker(of: renamed.current) == "ancienne")
    }

    @Test("Seules les deux anciennes versions les plus récentes sont gardées, et rien d'autre n'est touché")
    func anciennesVersions() throws {
        let installation = try Installation()
        for name in ["Sillon 0.9.app", "Sillon 1.0.app", "Sillon 1.10.app", "Sillon 1.9.app", "Sillon ancienne.app"] {
            try makeApp(at: installation.archive.appending(path: name))
        }
        try Data("à garder".utf8).write(to: installation.archive.appending(path: "notes.txt"))
        let replacement = installation.replacement()
        let installed = try #require(AppIdentity.read(installation.current))
        let staged = try replacement.stage(try checked(in: installation, version: "1.11")) { _ in true }
        try replacement.install(staged: staged, stagedIdentity: try #require(AppIdentity.read(staged)), installed: installed) { _ in true }
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: installation.archive.path))
        #expect(left == ["Sillon 1.10.app", "Sillon 1.9.app", "Sillon ancienne.app", "notes.txt"])
        // 1.1 est plus ancienne que 1.9 et 1.10 : elle vient d'être rangée, puis écartée.
        #expect(AppReplacement.safeVersion("1.2/../x") == "1.2..")
        #expect(AppReplacement.safeVersion("") == "ancienne")
    }

    @Test("Emplacement provisoire, image disque, disque en lecture seule, dossier non modifiable : la page à la place")
    func refus() throws {
        let installation = try Installation()
        var replacement = installation.replacement()
        try replacement.checkReplaceable()

        replacement.volumeInfo = { _ in UpdateVolumeInfo(isReadOnly: true, isDiskImage: true) }
        #expect(throws: UpdateError.runningFromDiskImage) { try replacement.checkReplaceable() }
        replacement.volumeInfo = { _ in UpdateVolumeInfo(isReadOnly: true, isDiskImage: false) }
        #expect(throws: UpdateError.readOnlyVolume) { try replacement.checkReplaceable() }

        let translocated = installation.sandbox.root.appending(path: "private/var/folders/x/AppTranslocation/ABC/d/Sillon.app")
        try makeApp(at: translocated)
        var moved = installation.replacement()
        moved.currentApp = translocated
        #expect(throws: UpdateError.translocated) { try moved.checkReplaceable() }

        let link = installation.sandbox.root.appending(path: "Lien/Sillon.app")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: installation.current)
        moved.currentApp = link
        #expect(throws: UpdateError.folderNotWritable) { try moved.checkReplaceable() }

        let fileManager = FileManager.default
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: installation.applications.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installation.applications.path) }
        #expect(throws: UpdateError.folderNotWritable) { try installation.replacement().checkReplaceable() }
    }

    @Test("Le vrai disque des tests est reconnu modifiable, et pas comme une image disque")
    func vraiDisque() throws {
        let installation = try Installation()
        let info = UpdateVolumeInfo.of(installation.current)
        #expect(!info.isReadOnly)
        #expect(!info.isDiskImage)
    }
}

// MARK: - Tout le parcours

@Suite("Mise à jour : du téléchargement à l'échange")
struct UpdateInstallerTests {
    let key = Curve25519.Signing.PrivateKey()

    private struct Setup {
        let installation: Installation
        var installer: UpdateInstaller
        let mounter: FakeMounter
        var work: URL { installation.sandbox.root.appending(path: "Temp") }
    }

    /// Une fausse Release locale : l'image (quelques octets suffisent, le montage est simulé), sa signature, et le
    /// volume « monté » qui contient la nouvelle app.
    private func setup(signWith signer: Curve25519.Signing.PrivateKey? = nil, declaredSize: Int64? = nil,
                       tamper: Bool = false, newVersion: String = "1.2",
                       space: Int64? = nil) throws -> Setup {
        let installation = try Installation()
        let root = installation.sandbox.root
        let served = root.appending(path: "Serveur")
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        let image = Data((0..<4_096).map { UInt8($0 % 199) })
        var published = image
        if tamper { published[100] ^= 0xFF }
        try published.write(to: served.appending(path: "Sillon-1.2.dmg"))
        try signatureFile(image, key: signer ?? key).write(to: served.appending(path: "Sillon-1.2.dmg.sig"))
        let volume = root.appending(path: "Volume")
        try makeApp(at: volume.appending(path: "Sillon.app"), version: newVersion)
        let work = root.appending(path: "Temp")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let dmgURL = URL(string: base + "Sillon-1.2.dmg")!, sigURL = URL(string: base + "Sillon-1.2.dmg.sig")!
        let package = UpdateRelease.Package(dmg: dmgURL, signature: sigURL, size: declaredSize ?? Int64(image.count))
        var installer = UpdateInstaller(package: package, key: key.publicKey, replacement: installation.replacement(), workFolder: work)
        installer.transport = LocalTransport(files: [dmgURL: served.appending(path: "Sillon-1.2.dmg"),
                                                     sigURL: served.appending(path: "Sillon-1.2.dmg.sig")])
        let mounter = FakeMounter(volume: volume)
        installer.mounter = mounter
        installer.codeCheck = { _ in true }
        installer.availableSpace = { _ in space }
        return Setup(installation: installation, installer: installer, mounter: mounter)
    }

    private func leftovers(_ setup: Setup) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: setup.work.path)) ?? []
    }

    @Test("Téléchargée, vérifiée, contrôlée, posée, puis échangée ; l'image est démontée et effacée")
    func parcours() async throws {
        let setup = try setup()
        let steps = StepLog()
        let prepared = try await setup.installer.prepare { steps.append($0) }
        #expect(prepared.version == "1.2")
        #expect(setup.mounter.counts == (1, 1))
        #expect(leftovers(setup).isEmpty)
        #expect(steps.values.first == .downloading(0))
        #expect(steps.values.contains(.downloading(1)))
        #expect(steps.values.last == .verifying)
        #expect(marker(of: setup.installation.current) == "ancienne")
        try setup.installer.install(prepared)
        #expect(marker(of: setup.installation.current) == "nouvelle")
        #expect(setup.installation.hiddenLeftovers.isEmpty)
    }

    @Test("Image modifiée, autre clé : la signature est refusée, rien n'est monté ni posé")
    func signatureRefusee() async throws {
        for setup in [try setup(tamper: true), try setup(signWith: Curve25519.Signing.PrivateKey())] {
            await #expect(throws: UpdateError.signatureRefused) { try await setup.installer.prepare { _ in } }
            #expect(setup.mounter.counts == (0, 0))
            #expect(leftovers(setup).isEmpty)
            #expect(setup.installation.hiddenLeftovers.isEmpty)
            #expect(marker(of: setup.installation.current) == "ancienne")
        }
    }

    @Test("Taille différente de l'annonce, place insuffisante, version pas plus récente : refusés proprement")
    func autresRefus() async throws {
        let shorter = try setup(declaredSize: 5_000)
        await #expect(throws: UpdateError.downloadInterrupted) { try await shorter.installer.prepare { _ in } }
        let longer = try setup(declaredSize: 1_000)
        await #expect(throws: UpdateError.tooLarge) { try await longer.installer.prepare { _ in } }
        let full = try setup(space: 10_000)
        await #expect(throws: UpdateError.notEnoughSpace) { try await full.installer.prepare { _ in } }
        let old = try setup(newVersion: "1.0")
        await #expect(throws: UpdateError.notNewer) { try await old.installer.prepare { _ in } }
        #expect(old.mounter.counts == (1, 1))
        for setup in [shorter, longer, full, old] {
            #expect(leftovers(setup).isEmpty)
            #expect(setup.installation.hiddenLeftovers.isEmpty)
            #expect(marker(of: setup.installation.current) == "ancienne")
        }
    }

    @Test("Un téléchargement coupé est dit interrompu ; une annulation ne laisse rien")
    func interruptionEtAnnulation() async throws {
        var cut = try setup()
        cut.installer.transport = LocalTransport(files: [:])
        await #expect(throws: UpdateError.downloadInterrupted) { try await cut.installer.prepare { _ in } }

        let cancelled = try setup()
        let installer = cancelled.installer
        let task = Task { try await installer.prepare { _ in } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(leftovers(cancelled).isEmpty)
        #expect(cancelled.installation.hiddenLeftovers.isEmpty)
        #expect(marker(of: cancelled.installation.current) == "ancienne")

        // Renoncer après la préparation efface la copie posée.
        let late = try setup()
        let prepared = try await late.installer.prepare { _ in }
        late.installer.discard(prepared)
        #expect(late.installation.hiddenLeftovers.isEmpty)
        #expect(marker(of: late.installation.current) == "ancienne")
    }

    @Test("La réponse de hdiutil : le point de montage est lu")
    func reponseHdiutil() throws {
        let plist: [String: Any] = ["system-entities": [
            ["content-hint": "GUID_partition_scheme", "dev-entry": "/dev/disk9"],
            ["content-hint": "Apple_HFS", "dev-entry": "/dev/disk9s1", "mount-point": "/private/tmp/x/dmg.Ab12Cd"],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #expect(Hdiutil.mountPoints(in: data).map(\.path) == ["/private/tmp/x/dmg.Ab12Cd"])
        #expect(Hdiutil.mountPoints(in: Data("rien".utf8)).isEmpty)
    }
}

/// Les étapes annoncées pendant la préparation.
private final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [UpdateInstaller.Step] = []
    func append(_ step: UpdateInstaller.Step) { lock.withLock { steps.append(step) } }
    var values: [UpdateInstaller.Step] { lock.withLock { steps } }
}
