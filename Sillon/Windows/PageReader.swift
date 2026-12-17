import WebKit
import SillonCore

/// Charge une page web comme un navigateur, sans l'afficher, et y relève la fiche d'un disque (`ReleasePages`).
/// Bandcamp et khinsider n'ont pas d'accès officiel, et khinsider refuse les lectures qui ne viennent pas d'un navigateur.
@MainActor
final class PageReader: NSObject, WKNavigationDelegate {
    private let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
    private var loaded: CheckedContinuation<Void, Never>?

    /// La fiche que décrit la page ; `nil` si elle ne se charge pas ou n'en décrit pas.
    static func release(at url: URL) async -> Release? {
        await PageReader().read(url)
    }

    private func read(_ url: URL) async -> Release? {
        view.navigationDelegate = self
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        view.load(URLRequest(url: url, timeoutInterval: 20))
        await withCheckedContinuation { loaded = $0 }
        // Une page de vérification (« Just a moment… ») laisse parfois sa place à la vraie un instant plus tard : on repasse.
        for _ in 0..<8 {
            if let json = try? await view.evaluateJavaScript(ReleasePages.script) as? String,
               let release = ReleasePages.release(fromPageJSON: json) {
                return release
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
        return nil
    }

    private func finish() {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
}
