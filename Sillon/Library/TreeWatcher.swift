import CoreServices
import Foundation

/// Surveille un dossier et tous ses sous-dossiers : prévient quand un fichier y arrive ou y change.
///
/// `InboxWatcher` ne voit que le dossier lui-même ; or Soulseek range ses téléchargements
/// dans un sous-dossier par personne ou par album. FSEvents, lui, suit tout l'arbre.
final class TreeWatcher {
    nonisolated(unsafe) private var stream: FSEventStreamRef?
    /// Le rappel, gardé ici pour que le système le retrouve (il ne sait appeler que du C).
    private let handler: Handler

    private final class Handler {
        let onChange: @MainActor () -> Void
        init(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    }

    init?(folder: URL, onChange: @escaping @MainActor () -> Void) {
        handler = Handler(onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { handler.onChange() }
        }
        // Une seconde de latence : le système regroupe les événements d'un téléchargement en cours.
        guard let stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
