import CryptoKit
import Foundation

/// Télécharger un fichier. Les tests en passent un qui copie des fichiers locaux : jamais de réseau.
public protocol UpdateTransport: Sendable {
    /// Écrit `url` dans `destination` ; lance `UpdateError.tooLarge` au-delà de `limit` octets.
    func download(_ url: URL, to destination: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// La mise à jour en un clic : télécharger, vérifier, contrôler, puis remplacer l'app.
///
/// `prepare` fait tout ce qui peut s'annuler, jusqu'à poser la nouvelle app, vérifiée, à côté de l'installée.
/// `install` fait l'échange, qui ne s'annule plus. À chaque échec, l'app installée reste telle quelle.
public struct UpdateInstaller: Sendable {
    public enum Step: Sendable, Equatable {
        case downloading(Double)
        case verifying
        case installing
    }

    /// La nouvelle app, posée et vérifiée à côté de l'installée, prête pour l'échange.
    public struct Prepared: Sendable, Equatable {
        public var staged: URL
        public var version: String
        /// Ce qu'on savait de la copie posée et de l'app installée, revérifié juste avant l'échange.
        public var stagedIdentity: AppIdentity
        public var installedIdentity: AppIdentity
    }

    public var package: UpdateRelease.Package
    public var key: Curve25519.Signing.PublicKey
    public var replacement: AppReplacement
    /// Un dossier temporaire à l'utilisateur : l'image et sa signature y sont téléchargées.
    public var workFolder: URL
    var transport: any UpdateTransport = URLSessionUpdateTransport()
    var mounter: any DiskImageMounting = Hdiutil()
    var codeCheck: @Sendable (URL) -> Bool = UpdateBundle.isCodeSignatureValid
    var availableSpace: @Sendable (URL) -> Int64? = { url in
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    public init(package: UpdateRelease.Package, key: Curve25519.Signing.PublicKey, replacement: AppReplacement, workFolder: URL) {
        self.package = package
        self.key = key
        self.replacement = replacement
        self.workFolder = workFolder
    }

    /// L'image à installer depuis l'app, s'il y en a une : il faut une vraie clé écrite dans l'app (pas la clé vide
    /// d'attente) et une image signée publiée. Sinon, on propose la page de téléchargement, comme la 1.1.
    public static func installablePackage(of release: UpdateRelease, key: Curve25519.Signing.PublicKey?) -> UpdateRelease.Package? {
        key == nil ? nil : release.package
    }

    /// Télécharge, vérifie la signature, monte l'image en lecture seule, contrôle l'app qu'elle contient et la copie
    /// à côté de l'installée. Annulable jusqu'au bout (`CancellationError`) ; rien n'est remplacé ici.
    public func prepare(progress: @escaping @Sendable (Step) -> Void) async throws -> Prepared {
        try replacement.checkReplaceable()
        guard let installed = AppIdentity.read(replacement.currentApp), installed.identifier == UpdateBundle.identifier else {
            throw UpdateError.wrongIdentifier
        }
        // L'image, l'app décompressée et sa copie : trois fois la taille annoncée, par prudence.
        for folder in [workFolder, replacement.currentApp.deletingLastPathComponent()] {
            if let free = availableSpace(folder), free < package.size * 3 { throw UpdateError.notEnoughSpace }
        }
        let fileManager = FileManager.default
        // Un dossier à nous seul, au nom imprévisible : personne d'autre ne peut y changer l'image entre sa
        // vérification et son montage.
        let folder = workFolder.appending(path: "Sillon-mise-a-jour-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: folder) }
        // Des noms fixes : le nom publié de l'image n'entre dans aucun chemin.
        let image = folder.appending(path: "Sillon.dmg"), signatureFile = folder.appending(path: "Sillon.dmg.sig")

        progress(.downloading(0))
        try await fetch(package.signature, to: signatureFile, limit: UpdateRelease.maximumSignatureSize) { _ in }
        let size = package.size
        try await fetch(package.dmg, to: image, limit: size) { bytes in progress(.downloading(min(1, Double(bytes) / Double(size)))) }
        try Task.checkCancellation()

        progress(.verifying)
        // L'image est lue une fois, vérifiée en mémoire ; c'est ce même fichier, dans notre dossier, qui est monté.
        guard let contents = try? Data(contentsOf: image), let signature = try? Data(contentsOf: signatureFile) else {
            throw UpdateError.downloadInterrupted
        }
        guard Int64(contents.count) <= size else { throw UpdateError.tooLarge }
        guard Int64(contents.count) == size else { throw UpdateError.downloadInterrupted }
        guard UpdateSignature.isValid(contents, signatureFile: signature, key: key) else { throw UpdateError.signatureRefused }
        try Task.checkCancellation()

        let mountRoot = folder.appending(path: "volume", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: mountRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let mountPoint = try mounter.attach(image, under: mountRoot)
        // Démontée avant que le dossier temporaire ne soit effacé (les `defer` passent du dernier au premier).
        defer { mounter.detach(mountPoint) }
        let checked = try UpdateBundle.check(imageRoot: mountPoint, newerThan: replacement.currentVersion,
                                             build: replacement.currentBuild, codeCheck: codeCheck)
        try Task.checkCancellation()
        let staged = try replacement.stage(checked, codeCheck: codeCheck)
        if Task.isCancelled {
            try? fileManager.removeItem(at: staged)
            throw CancellationError()
        }
        guard let stagedIdentity = AppIdentity.read(staged) else {
            try? fileManager.removeItem(at: staged)
            throw UpdateError.installFailed
        }
        return Prepared(staged: staged, version: checked.version, stagedIdentity: stagedIdentity, installedIdentity: installed)
    }

    /// L'échange, qui ne s'annule plus. Rend l'emplacement de l'ancienne version rangée.
    @discardableResult
    public func install(_ prepared: Prepared) throws -> URL {
        try replacement.install(staged: prepared.staged, stagedIdentity: prepared.stagedIdentity,
                                installed: prepared.installedIdentity, codeCheck: codeCheck)
    }

    /// Renoncer après `prepare` (une opération longue a commencé entre-temps) : la copie posée est effacée.
    public func discard(_ prepared: Prepared) {
        try? FileManager.default.removeItem(at: prepared.staged)
    }

    private func fetch(_ url: URL, to destination: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        do {
            try await transport.download(url, to: destination, limit: limit, progress: progress)
        } catch let error as UpdateError {
            throw error
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace { throw UpdateError.notEnoughSpace }
            throw UpdateError.downloadInterrupted
        }
    }
}

/// Le téléchargement réel, par URLSession : seulement depuis le dépôt de Sillon, et en ne suivant que les renvois de
/// GitHub vers son propre stockage, en https.
public struct URLSessionUpdateTransport: UpdateTransport {
    public init() {}

    public func download(_ url: URL, to destination: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard UpdateRelease.isAllowedDownload(url) else { throw UpdateError.downloadInterrupted }
        let delegate = DownloadDelegate(destination: destination, limit: limit, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Sillon", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                delegate.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let limit: Int64
    let progress: @Sendable (Int64) -> Void
    // Les méthodes du délégué arrivent sur la file de la session ; le verrou protège ce qui suit.
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var failure: (any Error)?
    private var saved = false

    init(destination: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.limit = limit
        self.progress = progress
    }

    func start(_ task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, any Error>) {
        lock.withLock { self.continuation = continuation }
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Refuser le renvoi laisse la réponse 302 comme réponse finale : le téléchargement échoue.
        completionHandler(request.url.map(UpdateRelease.isAllowedRedirect) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            lock.withLock { failure = UpdateError.tooLarge }
            downloadTask.cancel()
        } else {
            progress(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Le fichier reçu est effacé par URLSession au retour de cette méthode : on le range tout de suite.
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock { saved = true }
        } catch {
            lock.withLock { failure = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome): (CheckedContinuation<Void, any Error>?, Result<Void, any Error>) = lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            if let failure { return (continuation, .failure(failure)) }
            if let error { return (continuation, .failure(error)) }
            return (continuation, saved ? .success(()) : .failure(UpdateError.downloadInterrupted))
        }
        continuation?.resume(with: outcome)
    }
}
