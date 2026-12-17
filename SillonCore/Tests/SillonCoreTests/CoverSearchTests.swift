import Foundation
import Testing
@testable import SillonCore

/// Les réponses des services, recopiées sur leur forme réelle (raccourcies).
@Suite("Recherche de pochettes")
struct CoverSearchTests {
    @Test func iTunesDonneLaGrandeImageEnChangeantLaTaille() {
        let json = """
        {"resultCount":1,"results":[{"wrapperType":"collection","artistName":"Daft Punk","collectionName":"Discovery",
        "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/ab/cd/source/100x100bb.jpg","releaseDate":"2001-03-07T08:00:00Z"}]}
        """
        let found = CoverSearch.parseITunes(Data(json.utf8))
        #expect(found.count == 1)
        #expect(found[0].title == "Daft Punk — Discovery")
        #expect(found[0].detail == "2001")
        #expect(found[0].image.absoluteString.hasSuffix("/1200x1200bb.jpg"))
        #expect(found[0].thumbnail.absoluteString.hasSuffix("/300x300bb.jpg"))
    }

    @Test func deezerDonneLaVignetteEtLaGrandeImage() {
        let json = """
        {"data":[{"id":302127,"title":"Discovery","cover_medium":"https://e-cdns-images.dzcdn.net/images/cover/x/250x250.jpg",
        "cover_xl":"https://e-cdns-images.dzcdn.net/images/cover/x/1000x1000.jpg","artist":{"name":"Daft Punk"}}],"total":1}
        """
        let found = CoverSearch.parseDeezer(Data(json.utf8))
        #expect(found.map(\.title) == ["Daft Punk — Discovery"])
        #expect(found[0].image.absoluteString.hasSuffix("1000x1000.jpg"))
    }

    @Test func musicBrainzPasseParLeCoverArtArchive() {
        let json = """
        {"release-groups":[{"id":"48117b82-8c4b-3a0c-8c95-1d6b8a1b9d0e","title":"Discovery","primary-type":"Album",
        "first-release-date":"2001-03-12","artist-credit":[{"name":"Daft Punk"}]}]}
        """
        let found = CoverSearch.parseMusicBrainz(Data(json.utf8))
        #expect(found.count == 1)
        #expect(found[0].image.absoluteString == "https://coverartarchive.org/release-group/48117b82-8c4b-3a0c-8c95-1d6b8a1b9d0e/front-1200")
        #expect(found[0].detail == "2001 · Album")
    }

    @Test func discogsEcarteLesSortiesSansPochette() {
        let json = """
        {"results":[{"title":"Daft Punk - Discovery","year":"2001","format":["Vinyl","LP"],"label":["Virgin"],
        "thumb":"https://i.discogs.com/t.jpg","cover_image":"https://i.discogs.com/c.jpg"},
        {"title":"Daft Punk - Discovery","thumb":"","cover_image":"https://st.discogs.com/images/spacer.gif"}]}
        """
        let found = CoverSearch.parseDiscogs(Data(json.utf8))
        #expect(found.map(\.title) == ["Daft Punk — Discovery"])
        #expect(found[0].detail == "2001 · Vinyl · Virgin")
    }

    @Test func uneReponseIllisibleNeDonneRien() {
        #expect(CoverSearch.parseITunes(Data("<html>".utf8)).isEmpty)
        #expect(CoverSearch.parseDiscogs(Data("{}".utf8)).isEmpty)
    }

    @Test func lesRequetesNommentArtisteEtAlbum() throws {
        let deezer = try #require(CoverSearch.deezerRequest(artist: "Daft Punk", album: "Discovery")?.url)
        #expect(deezer.absoluteString.contains("artist:%22Daft%20Punk%22"))
        let discogs = try #require(CoverSearch.discogsRequest(artist: nil, album: "Discovery", token: "abc"))
        #expect(discogs.value(forHTTPHeaderField: "Authorization") == "Discogs token=abc")
        #expect(discogs.url?.query?.contains("artist=") == false)
    }

    /// Un vrai appel aux services, seulement quand on le demande (SILLON_RESEAU=1) : les tests restent hors ligne.
    @Test func vraieRecherche() async throws {
        guard ProcessInfo.processInfo.environment["SILLON_RESEAU"] != nil else { return }
        var found: [CoverCandidate] = []
        for source in CoverCandidate.Source.allCases {
            found += await CoverSearch.search(source, artist: "Daft Punk", album: "Discovery", discogsToken: nil)
        }
        #expect(!found.contains { $0.source == .discogs })
        for source in [CoverCandidate.Source.itunes, .deezer, .musicBrainz] {
            print("RESEAU", source.rawValue, found.filter { $0.source == source }.map(\.title).prefix(3))
        }
        for candidate in Dictionary(grouping: found, by: \.source).compactMap({ $0.value.first }) {
            let data = try? await CoverSearch.download(candidate.image)
            print("IMAGE", candidate.source.rawValue, data.flatMap { CoverWriter.pixelSize(of: $0) }.map { "\($0.width)×\($0.height)" } ?? "échec")
        }
    }
}

/// Une session dont les réponses sont fabriquées : aucun accès au réseau.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var contentType: String? = "image/jpeg"
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var headers: [String: String] = [:]
        if let type = Self.contentType { headers["Content-Type"] = type }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

@Suite("Téléchargement d'images", .serialized)
struct CoverDownloadTests {
    let url = URL(string: "https://example.test/cover.jpg")!

    @Test func uneImageNormaleArrive() async throws {
        StubProtocol.contentType = "image/jpeg"
        StubProtocol.body = Data(repeating: 1, count: 1_000)
        #expect(try await CoverSearch.download(url, session: StubProtocol.session).count == 1_000)
    }

    @Test func uneReponseTropGrosseEstRefusee() async {
        StubProtocol.contentType = "image/jpeg"
        StubProtocol.body = Data(repeating: 1, count: CoverSearch.maxImageBytes + 1)
        await #expect(throws: URLError.self) { try await CoverSearch.download(url, session: StubProtocol.session) }
    }

    @Test func uneReponseQuiNEstPasUneImageEstRefusee() async {
        StubProtocol.contentType = "text/html"
        StubProtocol.body = Data(repeating: 1, count: 100)
        await #expect(throws: URLError.self) { try await CoverSearch.download(url, session: StubProtocol.session) }
    }

    @Test func sansTypeAnnonceLImageEstAcceptee() async throws {
        StubProtocol.contentType = nil
        StubProtocol.body = Data(repeating: 1, count: 100)
        #expect(try await CoverSearch.download(url, session: StubProtocol.session).count == 100)
    }
}
