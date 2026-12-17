import Foundation

/// `Sillon --mcp` : le programme qu'une IA (Claude, ChatGPT…) lance pour parler à Sillon.
/// Il relaie chaque ligne entre l'IA (entrée et sortie standard) et l'app, qu'il ouvre au besoin.
/// Rien d'autre ne doit sortir sur la sortie standard : l'IA y attend seulement des réponses.
nonisolated enum MCPBridge {
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let relay = Relay(path: AIAccess.socketPath)
        while let line = readLine() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            relay.forward(line)
        }
        exit(0)
    }
}

private nonisolated final class Relay: @unchecked Sendable {
    let path: String
    private let lock = NSLock()
    /// La prise vers l'app, `-1` tant qu'on n'y est pas branché.
    private var socket: Int32 = -1
    private let outputLock = NSLock()

    init(path: String) {
        self.path = path
    }

    func forward(_ line: String) {
        let data = Data((line + "\n").utf8)
        // Une seconde tentative si l'app a été fermée depuis la ligne précédente.
        for _ in 0..<2 {
            guard let socket = connection() else { break }
            if UnixSocket.write(data, to: socket) { return }
            lock.withLock {
                if self.socket == socket { self.socket = -1 }
            }
            shutdown(socket, SHUT_RDWR)
        }
        replyError(to: line)
    }

    /// La prise vers l'app ; l'ouvre si elle ne tourne pas, et attend qu'elle soit prête.
    private func connection() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        if socket >= 0 { return socket }
        guard AIAccess.isAllowed else { return nil }
        var found = UnixSocket.connection(to: path)
        if found == nil {
            launchApp()
            let deadline = Date.now.addingTimeInterval(30)
            while found == nil, Date.now < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                found = UnixSocket.connection(to: path)
            }
        }
        guard let found else { return nil }
        socket = found
        Thread.detachNewThread { [self] in pump(found) }
        return found
    }

    /// Recopie les réponses de l'app vers l'IA, jusqu'à ce que l'app se débranche.
    private func pump(_ socket: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(socket, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            write(Data(buffer[..<count]))
        }
        lock.withLock {
            if self.socket == socket { self.socket = -1 }
        }
        close(socket)
    }

    /// Ouvre Sillon en arrière-plan, sur le même catalogue que celui demandé à la passerelle.
    private func launchApp() {
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", "-a", Bundle.main.bundlePath]
            + (UserDefaults.standard.string(forKey: "catalogue").map { ["--args", "-catalogue", $0] } ?? [])
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try? open.run()
        open.waitUntilExit()
    }

    /// Répond à la place de l'app quand elle est injoignable, pour que l'IA sache pourquoi.
    private func replyError(to line: String) {
        guard let request = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let id = request["id"] else { return }
        let message = AIAccess.isAllowed
            ? "Sillon did not respond. Ask the user to open Sillon, then try again."
            : "Access for AI is turned off in Sillon (Sillon > Settings > AI). Ask the user to turn it on."
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": message]]
        if let data = try? JSONSerialization.data(withJSONObject: reply) { write(data + [10]) }
    }

    private func write(_ data: Data) {
        outputLock.withLock {
            if !UnixSocket.write(data, to: STDOUT_FILENO) { exit(0) }
        }
    }
}
