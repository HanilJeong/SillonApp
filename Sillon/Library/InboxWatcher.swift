import Foundation

/// Surveille le dossier « À importer » : prévient quand on y dépose ou qu'on en retire quelque chose.
///
/// C'est le système qui réveille Sillon à ce moment-là : entre deux dépôts, la surveillance ne consomme rien.
final class InboxWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(folder: URL, onChange: @escaping @MainActor () -> Void) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit { source.cancel() }
}
