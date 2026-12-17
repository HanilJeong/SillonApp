import Foundation
import Testing
@testable import SillonCore

@Suite("Fichiers déjà traités")
struct HandledFilesTests {
    let sandbox = try! Sandbox()

    func write(_ name: String, _ text: String) throws -> URL {
        let url = sandbox.root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("Un fichier retenu n'est plus proposé, un autre l'est")
    func remembered() throws {
        let a = try write("Soulseek/Ana/01.mp3", "aaa")
        let b = try write("Soulseek/Ana/02.mp3", "bbb")
        var handled = HandledFiles()
        #expect(handled.newFiles(in: [a, b]).count == 2)
        handled.remember(handled.newFiles(in: [a]))
        #expect(handled.newFiles(in: [a, b]).map(\.path) == [b.path])
    }

    @Test("Un fichier changé redevient nouveau")
    func changed() throws {
        let a = try write("Soulseek/01.mp3", "aaa")
        var handled = HandledFiles()
        handled.remember(handled.newFiles(in: [a]))
        try Data("aaaa".utf8).write(to: a)
        #expect(handled.newFiles(in: [a]).count == 1)
    }

    @Test("La liste survit à un enregistrement ; un fichier abîmé donne une liste vide")
    func persistence() throws {
        let a = try write("Soulseek/01.mp3", "aaa")
        let saved = sandbox.root.appending(path: "Support/vus.json")
        var handled = HandledFiles()
        handled.remember(handled.newFiles(in: [a]))
        try handled.save(to: saved)
        #expect(HandledFiles(contentsOf: saved) == handled)
        #expect(HandledFiles(contentsOf: saved).newFiles(in: [a]).isEmpty)
        try Data("pas du json".utf8).write(to: saved)
        #expect(HandledFiles(contentsOf: saved).stamps.isEmpty)
    }

    @Test("Un fichier qui n'existe pas n'a pas d'empreinte")
    func missing() {
        #expect(HandledFiles().newFiles(in: [sandbox.root.appending(path: "rien.mp3")]).isEmpty)
    }
}
