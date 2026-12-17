import Foundation

/// L'accès des IA à Sillon, réglable dans Réglages → IA (fermé par défaut).
nonisolated enum AIAccess {
    static let allowedKey = "aiAccess"
    static var isAllowed: Bool { UserDefaults.standard.bool(forKey: allowedKey) }

    /// La prise où l'app attend les IA : à côté du catalogue, pour qu'un catalogue de test ait la sienne.
    static var socketPath: String {
        LibraryModel.catalogFolder.appending(path: "ia.sock").path(percentEncoded: false)
    }
}

/// Le serveur que rejoint la passerelle `Sillon --mcp` : une prise Unix que seul l'utilisateur peut ouvrir.
/// Chaque ligne reçue est une requête JSON-RPC ; `handler` y répond sur le fil principal, par une ligne.
nonisolated final class AIServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (Data) -> Data?

    private let path: String
    private let listener: Int32
    private let handler: Handler

    init(path: String, handler: @escaping Handler) throws {
        self.path = path
        self.handler = handler
        listener = try UnixSocket.listener(at: path)
        Thread.detachNewThread { [self] in acceptConnections() }
    }

    /// Ferme la prise : plus aucune IA ne peut se brancher.
    func stop() {
        close(listener)
        unlink(path)
    }

    private func acceptConnections() {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            UnixSocket.ignoreBrokenPipe(client)
            let connection = Connection(socket: client)
            Thread.detachNewThread { [self] in serve(connection) }
        }
    }

    /// Lit les requêtes d'une IA jusqu'à ce qu'elle se débranche.
    private func serve(_ connection: Connection) {
        var pending: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(connection.socket, &buffer, buffer.count)
            guard count > 0 else { break }
            pending.append(contentsOf: buffer[..<count])
            while let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[..<newline])
                pending.removeFirst(newline + 1)
                guard !line.isEmpty else { continue }
                let handler = self.handler
                DispatchQueue.main.async {
                    if let reply = MainActor.assumeIsolated({ handler(line) }) { connection.send(reply) }
                }
            }
        }
        connection.close()
    }
}

/// Une IA branchée. Les réponses partent dans l'ordre, et plus rien ne part une fois la prise fermée.
private nonisolated final class Connection: @unchecked Sendable {
    let socket: Int32
    private let queue = DispatchQueue(label: "app.sillon.ia")
    private var isClosed = false

    init(socket: Int32) {
        self.socket = socket
    }

    func send(_ line: Data) {
        queue.async { [self] in
            guard !isClosed else { return }
            _ = UnixSocket.write(line + [10], to: socket)
        }
    }

    func close() {
        queue.async { [self] in
            isClosed = true
            Darwin.close(socket)
        }
    }
}

/// Les prises Unix : un fichier spécial par lequel deux programmes du même Mac se parlent.
nonisolated enum UnixSocket {
    static func listener(at path: String) throws -> Int32 {
        var address = try self.address(path)
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // Une prise restée d'une fois précédente (l'app a été coupée net) empêcherait d'ouvrir la nouvelle.
        unlink(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(socket, 8) == 0 else {
            let error = POSIXError(.init(rawValue: errno) ?? .EIO)
            Darwin.close(socket)
            throw error
        }
        return socket
    }

    /// Se branche sur la prise `path` ; `nil` si personne n'y attend.
    static func connection(to path: String) -> Int32? {
        guard var address = try? self.address(path) else { return nil }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            Darwin.close(socket)
            return nil
        }
        ignoreBrokenPipe(socket)
        return socket
    }

    /// Écrit tout `data` ; `false` si l'autre côté s'est débranché.
    static func write(_ data: Data, to socket: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(socket, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    /// Sans ça, écrire vers une IA qui vient de partir couperait l'app entière.
    static func ignoreBrokenPipe(_ socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
}
