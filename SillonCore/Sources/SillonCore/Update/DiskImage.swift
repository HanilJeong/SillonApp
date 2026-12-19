import Foundation

/// Monter et démonter une image disque. Les tests en passent une fausse, qui n'a besoin d'aucune image.
public protocol DiskImageMounting: Sendable {
    /// Monte `image` en lecture seule dans un dossier au nom aléatoire sous `root` ; rend le point de montage.
    func attach(_ image: URL, under root: URL) throws -> URL
    func detach(_ mountPoint: URL)
}

/// `hdiutil`, l'outil de macOS. Les arguments passent en tableau, jamais par un shell ; les seuls chemins
/// donnés sont ceux que Sillon a construits dans son dossier temporaire (le nom publié de l'image n'y entre pas).
public struct Hdiutil: DiskImageMounting {
    static let tool = URL(filePath: "/usr/bin/hdiutil")

    public init() {}

    public func attach(_ image: URL, under root: URL) throws -> URL {
        // -nobrowse : invisible dans le Finder ; -noautoopen : rien ne s'ouvre ; -readonly : rien ne s'y écrit.
        let output = try Self.run(["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountrandom", root.path, "-plist", image.path])
        let mountPoints = Self.mountPoints(in: output)
        guard let mountPoint = mountPoints.first else { throw UpdateError.imageUnreadable }
        // Une image de Sillon n'a qu'un volume, monté là où on l'a demandé.
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard mountPoints.count == 1,
              mountPoint.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(rootPath) else {
            detach(mountPoint)
            throw UpdateError.imageUnreadable
        }
        return mountPoint
    }

    public func detach(_ mountPoint: URL) {
        if (try? Self.run(["detach", mountPoint.path])) == nil {
            _ = try? Self.run(["detach", "-force", mountPoint.path])
        }
    }

    /// Les points de montage de la réponse de `hdiutil attach -plist`.
    static func mountPoints(in plist: Data) -> [URL] {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let entities = root["system-entities"] as? [[String: Any]] else { return [] }
        return entities.compactMap { $0["mount-point"] as? String }.filter { !$0.isEmpty }.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Lance `hdiutil` et rend sa sortie.
    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Une image qui demanderait quelque chose (mot de passe, licence) ne reçoit rien et échoue.
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw UpdateError.imageUnreadable }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.imageUnreadable }
        return data
    }
}
