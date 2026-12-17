import Foundation
import Testing
@testable import SillonCore

/// Les réponses des services et le contenu des pages, recopiés sur leur forme réelle (raccourcis).
@Suite("Fiches de disque : sources")
struct ReleaseSourceTests {
    @Test func discogsSepareArtisteEtAlbumDansLaRecherche() {
        let json = """
        {"results":[{"id":10194735,"type":"release","title":"Overrocket (2) - Mariner's Valley","year":"2001","country":"Japan",
        "format":["CD","Album"],"label":["Neon Discs (3)","Daiki Sound"],"catno":"GOCA-2001","thumb":"https://i.discogs.com/t.jpg"},
        {"id":7,"title":"Sans tiret","catno":"none"}]}
        """
        let found = ReleaseSearch.parseDiscogsSearch(Data(json.utf8))
        #expect(found.count == 2)
        #expect(found[0].releaseID == "10194735")
        #expect(found[0].artist == "Overrocket" && found[0].title == "Mariner's Valley")
        #expect(found[0].year == 2001 && found[0].country == "Japan")
        #expect(found[0].label == "Neon Discs" && found[0].catalogNumber == "GOCA-2001" && found[0].format == "CD")
        #expect(found[1].artist == "" && found[1].title == "Sans tiret" && found[1].catalogNumber == nil)
    }

    @Test func discogsDonneLabelCatalogueStylesEtPistes() throws {
        let json = """
        {"id":10194735,"title":"Mariner's Valley","year":2001,"country":"Japan",
        "artists":[{"name":"Overrocket (2)","anv":"","join":""}],
        "labels":[{"name":"Neon Discs","catno":"GOCA-2001"}],
        "genres":["Electronic"],"styles":["Electro","Synth-pop"],
        "tracklist":[{"position":"","type_":"heading","title":"Disc 1","duration":""},
        {"position":"1","type_":"track","title":"Valley Of Mariner","duration":"5:12"},
        {"position":"2","type_":"track","title":"Equals To You","duration":"4:03","artists":[{"name":"Invité (4)","anv":"","join":"&"},{"name":"Autre","anv":"L'Autre","join":""}]},
        {"position":"3","type_":"track","title":"Neon Bell","duration":""}]}
        """
        let release = try #require(ReleaseSearch.parseDiscogsRelease(Data(json.utf8)))
        #expect(release.source == .discogs && release.id == "10194735")
        #expect(release.title == "Mariner's Valley" && release.artist == "Overrocket")
        #expect(release.year == 2001 && release.country == "Japan")
        #expect(release.label == "Neon Discs" && release.catalogNumber == "GOCA-2001")
        // Les styles, plus précis que le genre « Electronic ».
        #expect(release.genres == ["Electro", "Synth-pop"])
        #expect(release.tracks.map(\.title) == ["Valley Of Mariner", "Equals To You", "Neon Bell"])
        #expect(release.tracks.map(\.number) == [1, 2, 3])
        #expect(release.tracks[0].duration == 312 && release.tracks[2].duration == nil)
        #expect(release.tracks[1].artist == "Invité & L'Autre")
        #expect(!release.isCompilation)
    }

    @Test func discogsRetombeSurLeGenreSansStyle() throws {
        let json = #"{"id":1,"title":"T","artists":[{"name":"Various"}],"year":0,"genres":["Electronic"],"styles":[],"tracklist":[]}"#
        let release = try #require(ReleaseSearch.parseDiscogsRelease(Data(json.utf8)))
        #expect(release.genres == ["Electronic"])
        #expect(release.year == nil)
        #expect(release.isCompilation)
    }

    @Test func lesPositionsRangentLesPistesParDisque() {
        let tracks = ReleaseSearch.numbered([("A1", "a", nil, nil), ("A2", "b", nil, nil), ("B1", "c", nil, nil)])
        #expect(tracks.map(\.disc) == [1, 1, 1] && tracks.map(\.number) == [1, 2, 3])
        let discs = ReleaseSearch.numbered([("1-01", "a", nil, nil), ("1-02", "b", nil, nil), ("CD2-1", "c", nil, nil), ("2.02", "d", nil, nil)])
        #expect(discs.map(\.disc) == [1, 1, 2, 2] && discs.map(\.number) == [1, 2, 1, 2])
    }

    @Test func musicBrainzDonneLeNombreDePistesDesLaRecherche() {
        let json = """
        {"releases":[{"id":"488477d8-10b4-47fe-a482-549f011406a5","score":100,"title":"Discovery",
        "artist-credit":[{"name":"Daft Punk","artist":{"id":"056e4f3e","name":"Daft Punk"}}],
        "date":"2021","country":"XE","label-info":[{"catalog-number":"0190296610424","label":{"id":"3b0a155a","name":"ADA France"}}],
        "track-count":14,"media":[{"format":"CD","disc-count":1,"track-count":14}]}]}
        """
        let found = ReleaseSearch.parseMusicBrainzSearch(Data(json.utf8))
        #expect(found.count == 1)
        #expect(found[0].artist == "Daft Punk" && found[0].title == "Discovery")
        #expect(found[0].year == 2021 && found[0].country == "Europe" && found[0].trackCount == 14)
        #expect(found[0].label == "ADA France" && found[0].catalogNumber == "0190296610424" && found[0].format == "CD")
    }

    @Test func musicBrainzGardeLesGenresLesMieuxNotes() throws {
        let json = """
        {"id":"488477d8-10b4-47fe-a482-549f011406a5","title":"Discovery","date":"2001-03-12","country":"JP",
        "artist-credit":[{"name":"Daft Punk","joinphrase":""}],
        "label-info":[{"catalog-number":"VJCP-68275","label":{"name":"Virgin"}}],"genres":[],
        "release-group":{"genres":[{"name":"boogie","count":1},{"name":"house","count":21},{"name":"electronic","count":15},
        {"name":"french house","count":9},{"name":"dance-pop","count":2},{"name":"disco","count":2}]},
        "media":[{"position":1,"format":"CD","tracks":[
        {"number":"1","position":1,"length":321253,"title":"One More Time","artist-credit":[{"name":"Daft Punk","joinphrase":""}]},
        {"number":"2","position":2,"length":212000,"title":"Aerodynamic","artist-credit":[{"name":"Daft Punk","joinphrase":" feat. "},{"name":"Invité","joinphrase":""}]}]},
        {"position":2,"tracks":[{"number":"1","position":1,"length":null,"title":"Bonus"}]}]}
        """
        let release = try #require(ReleaseSearch.parseMusicBrainzRelease(Data(json.utf8)))
        #expect(release.artist == "Daft Punk" && release.year == 2001 && release.country == "Japan")
        #expect(release.label == "Virgin" && release.catalogNumber == "VJCP-68275")
        // À égalité de votes, par ordre alphabétique.
        #expect(release.genres == ["House", "Electronic", "French House", "Dance-Pop"])
        #expect(release.tracks.map(\.position) == ["1-1", "1-2", "2-1"])
        #expect(release.tracks.map(\.disc) == [1, 1, 2])
        #expect(abs(release.tracks[0].duration! - 321.253) < 0.001)
        // L'artiste de la piste n'est gardé que s'il diffère de celui du disque.
        #expect(release.tracks[0].artist == nil && release.tracks[1].artist == "Daft Punk feat. Invité")
        #expect(release.discCount == 2 && release.trackCount(onDisc: 1) == 2)
    }

    @Test func uneReponseIllisibleNeDonneRien() {
        #expect(ReleaseSearch.parseDiscogsSearch(Data("<html>".utf8)).isEmpty)
        #expect(ReleaseSearch.parseDiscogsRelease(Data("{}".utf8)) == nil)
        #expect(ReleaseSearch.parseMusicBrainzRelease(Data(#"{"message":"busy"}"#.utf8)) == nil)
    }

    @Test func lesRequetesPortentLeJetonEtLeNomDeLApp() throws {
        let search = try #require(ReleaseSearch.discogsSearchRequest(.init(kind: .exact, artist: "Overrocket", text: "Mariner's Valley"), token: "abc"))
        #expect(search.value(forHTTPHeaderField: "Authorization") == "Discogs token=abc")
        #expect(search.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Sillon/") == true)
        #expect(search.url?.absoluteString.contains("release_title=Mariner") == true)
        let release = try #require(ReleaseSearch.discogsRequest("releases/12", token: "abc")?.url)
        #expect(release.absoluteString == "https://api.discogs.com/releases/12")
        let musicBrainz = try #require(ReleaseSearch.musicBrainzReleaseRequest(id: "x")?.url)
        #expect(musicBrainz.absoluteString.contains("inc=recordings+artist-credits+labels+release-groups+genres"))
    }

    @Test func unNomDAlbumEncombreEstNettoye() {
        #expect(ReleaseSearch.cleanAlbum("Blu - EP") == "Blu")
        #expect(ReleaseSearch.cleanAlbum("JRVA001 - Jelly red - Various Artists") == "Jelly red")
        #expect(ReleaseSearch.cleanAlbum("Various - Santa Claude Vol. 4 [DKOHS08]") == "Santa Claude Vol. 4")
        #expect(ReleaseSearch.cleanAlbum("Wild Child (Remixes) - EP") == "Wild Child")
        #expect(ReleaseSearch.cleanAlbum("AAR003 - Acid Avengers 003") == "Acid Avengers 003")
        #expect(ReleaseSearch.cleanAlbum("Discovery") == "Discovery")
        #expect(ReleaseSearch.cleanAlbum("EP") == "EP")
        #expect(ReleaseSearch.cleanTitle("03 - One More Time (Original Mix)") == "One More Time")
    }

    @Test func leNumeroDeCatalogueSeLitDansLeNomDeLAlbum() {
        #expect(ReleaseSearch.catalogNumber(in: "JRVA001 - Jelly red") == "JRVA001")
        #expect(ReleaseSearch.catalogNumber(in: "Santa Claude Vol. 4 [DKOHS08]") == "DKOHS08")
        #expect(ReleaseSearch.catalogNumber(in: "RM12012") == "RM12012")
        #expect(ReleaseSearch.catalogNumber(in: "Acid Avengers 003") == nil)
        #expect(ReleaseSearch.catalogNumber(in: "WipEout 2048 Soundtrack") == nil)
        #expect(ReleaseSearch.catalogNumber(in: "LIVING THINGS") == nil)
    }

    @Test func laRechercheEssaieDuPlusPrecisAuPlusLarge() {
        let attempts = ReleaseSearch.attempts(artist: "Various Artists", album: "Various - Santa Claude Vol. 4 [DKOHS08]",
                                              trackTitle: "02 - Nuit Blanche (Original Mix)", trackArtist: "Anee Molly")
        #expect(attempts == [
            .init(kind: .catalogNumber, artist: nil, text: "DKOHS08"),
            .init(kind: .exact, artist: nil, text: "Various - Santa Claude Vol. 4 [DKOHS08]"),
            .init(kind: .exact, artist: nil, text: "Santa Claude Vol. 4"),
            .init(kind: .loose, artist: nil, text: "Santa Claude Vol. 4"),
            .init(kind: .track, artist: "Anee Molly", text: "Nuit Blanche"),
        ])
        // Un nom déjà propre : pas de demande en double. Sans album, il reste le titre.
        #expect(ReleaseSearch.attempts(artist: "Daft Punk", album: "Discovery", trackTitle: nil, trackArtist: nil).map(\.kind) == [.exact, .loose, .loose])
        #expect(ReleaseSearch.attempts(artist: "Janeret", album: " ", trackTitle: "Traveller", trackArtist: nil)
                == [.init(kind: .track, artist: "Janeret", text: "Traveller")])
        let catno = ReleaseSearch.discogsSearchRequest(.init(kind: .catalogNumber, artist: nil, text: "DKOHS08"), token: "abc")
        #expect(catno?.url?.absoluteString.contains("catno=DKOHS08") == true)
        let track = ReleaseSearch.musicBrainzSearchRequest(.init(kind: .track, artist: "Janeret", text: "Traveller"))
        #expect(track?.url?.path() == "/ws/2/recording/")
    }

    @Test func uneDemandeLargeNeGardeQueCeQuiRessemble() {
        func plausible(_ kind: ReleaseSearch.Attempt.Kind, _ artist: String?, _ album: String, found: (String, String)) -> Bool {
            ReleaseSearch.isPlausible(ReleaseCandidate(source: .musicBrainz, releaseID: "1", artist: found.0, title: found.1),
                                      for: .init(kind: kind, artist: artist, text: album), artist: artist, album: album)
        }
        #expect(plausible(.loose, "Ross from Friends", "Don't Sleep, There Are Snakes - EP", found: ("Ross From Friends", "Don't Sleep, There Are Snakes")))
        #expect(plausible(.loose, "Daniel Maloso", "In And Out (Cómeme LP 02)", found: ("Daniel Maloso", "In & Out")))
        #expect(!plausible(.loose, "Ben khan", "Savage", found: ("Soul Khan", "Vandal Savage")))
        #expect(!plausible(.loose, "Lanujee", "Gravity EP", found: ("Yan Cook", "Gravity EP")))
        #expect(!ReleaseSearch.isPlausible(ReleaseCandidate(source: .musicBrainz, releaseID: "1", artist: "Yan Cook", title: "Gravity EP"),
                                           for: .init(kind: .loose, artist: nil, text: "Gravity"), artist: "Lanujee", album: "Gravity EP"))
        #expect(ReleaseSearch.isPlausible(ReleaseCandidate(source: .discogs, releaseID: "1", artist: "Various", title: "Santa Claude Vol. 4"),
                                          for: .init(kind: .loose, artist: nil, text: "Santa Claude Vol. 4"), artist: "D.KO Records", album: "Various - Santa Claude Vol. 4 [DKOHS08]"))
        #expect(!plausible(.catalogNumber, "Loz Koleszko", "[CF006] Tetra-Pak Gardening Quarter EP", found: ("Loz Goddard", "Drunken Monk EP")))
        #expect(!plausible(.loose, nil, "[CF006] Tetra-Pak Gardening Quarter EP", found: ("Orange", "Quarter EP")))
        #expect(plausible(.catalogNumber, "Misiu", "RNTD031 // Misiu Edits", found: ("Misiu", "Misiu Edits")))
        #expect(plausible(.track, "Meek Mill", "4/4", found: ("Meek Mill", "Dreamchasers 4")))
        #expect(!plausible(.track, "Atjazz", "Sittin' Here", found: ("Jesse Raub Jr.", "Sittin' Here")))
        #expect(plausible(.exact, "Graeme Norgate", "Jet Force Gemini", found: ("Robin Beanland, Alistair Lindsay & Graeme Norgate", "Jet Force Gemini")))
    }

    @Test func musicBrainzDonneLesSortiesDUnMorceau() {
        let json = #"""
        {"recordings":[{"id":"r1","title":"Traveller","artist-credit":[{"name":"Janeret"}],
          "releases":[{"id":"a1","title":"Traveller EP","date":"2017-03-01","country":"FR","media":[{"format":"12\" Vinyl","track-count":4}]},
                      {"id":"a2","title":"Compilation","track-count":12,"artist-credit":[{"name":"Various Artists"}]}]},
         {"id":"r2","title":"Traveller","releases":[{"id":"a1","title":"Traveller EP"}]}]}
        """#
        let found = ReleaseSearch.parseMusicBrainzRecordings(Data(json.utf8))
        #expect(found.map(\.releaseID) == ["a1", "a2"])
        #expect(found[0].artist == "Janeret")
        #expect(found[0].title == "Traveller EP")
        #expect(found[0].year == 2017)
        #expect(found[0].trackCount == 4)
        #expect(found[1].artist == "Various Artists")
        #expect(found[1].trackCount == 12)
    }

    @Test func uneAdresseColleeDitQuelleFicheLire() {
        #expect(ReleaseLink("https://www.discogs.com/release/10194735-Overrocket-Mariners-Valley") == .discogsRelease("10194735"))
        #expect(ReleaseLink(" https://www.discogs.com/fr/master/4567-Titre \n") == .discogsMaster("4567"))
        #expect(ReleaseLink("https://www.discogs.com/Artiste-Titre/release/42") == .discogsRelease("42"))
        #expect(ReleaseLink("https://musicbrainz.org/release/488477D8-10b4-47fe-a482-549f011406a5/cover-art")
                == .musicBrainz("488477d8-10b4-47fe-a482-549f011406a5"))
        #expect(ReleaseLink("https://bicep.bandcamp.com/album/isles") == .page(URL(string: "https://bicep.bandcamp.com/album/isles")!))
        #expect(ReleaseLink("https://www.discogs.com/artist/123") == nil)
        #expect(ReleaseLink("Mariner's Valley") == nil)
        #expect(ReleaseLink("file:///etc/passwd") == nil)
    }

    /// Ce que `ReleasePages.script` relève dans une page d'album Bandcamp.
    @Test func bandcampDonneLeLabelLesStylesEtLesDurees() throws {
        let ld = """
        {"@type":"MusicAlbum","name":"Isles","datePublished":"22 Jan 2021 00:00:00 GMT","numTracks":2,
        "albumRelease":[{"@type":["MusicRelease","Product"],"name":"Isles","recordLabel":{"@type":"MusicGroup","name":"Ninja Tune"}}],
        "byArtist":{"@type":"MusicGroup","name":"Bicep"},
        "publisher":{"@type":"MusicGroup","name":"Bicep","foundingLocation":{"@type":"Place","name":"London, UK"}},
        "keywords":["DISCO","Electronic","HOUSE","London"],
        "track":{"@type":"ItemList","itemListElement":[
        {"@type":"ListItem","position":2,"item":{"@type":"MusicRecording","name":"Cazenove","duration":"P00H04M45S"}},
        {"@type":"ListItem","position":1,"item":{"@type":"MusicRecording","name":"Atlas","duration":"P00H05M48S"}}]}}
        """
        let page = try String(data: JSONSerialization.data(withJSONObject: ["url": "https://bicep.bandcamp.com/album/isles", "ld": [ld]]), encoding: .utf8)!
        let release = try #require(ReleasePages.release(fromPageJSON: page))
        #expect(release.source == .bandcamp && release.id == "https://bicep.bandcamp.com/album/isles")
        #expect(release.title == "Isles" && release.artist == "Bicep" && release.year == 2021)
        #expect(release.label == "Ninja Tune")
        // La ville de l'artiste n'est pas un style.
        #expect(release.genres == ["Disco", "Electronic", "House"])
        #expect(release.tracks.map(\.title) == ["Atlas", "Cazenove"])
        #expect(release.tracks.map(\.duration) == [348, 285])
    }

    @Test func khinsiderLitLeTableauDesPistes() throws {
        let page = """
        {"url":"https://downloads.khinsider.com/game-soundtracks/album/streets-of-rage-2-data-discs-vinyl","ld":[],
        "kh":{"title":"STREETS OF RAGE 2",
        "info":"Platforms: Genesis / Mega Drive\\nYear: 2016\\nCatalog Number: DATA005\\nPublished by: Data Discs\\n\\nNumber of Files: 25\\nAlbum type: Soundtrack\\n",
        "header":["","CD","#","Song Name","MP3","FLAC","",""],
        "tracks":[["","1","1.","S.O.R Super Mix","3:18","8.35 MB","62.61 MB","get_app","playlist_add"],
        ["","1","2.","Player Select","0:40","2.32 MB","12.29 MB","get_app","playlist_add"],
        ["","2","1.","In the Bar (Alternate Version)","2:22","6.20 MB","45.37 MB","get_app","playlist_add"]]}}
        """
        let release = try #require(ReleasePages.release(fromPageJSON: page))
        #expect(release.source == .khinsider && release.title == "STREETS OF RAGE 2")
        #expect(release.year == 2016 && release.catalogNumber == "DATA005" && release.label == "Data Discs")
        #expect(release.genres.isEmpty && release.artist.isEmpty)
        #expect(release.tracks.map(\.title) == ["S.O.R Super Mix", "Player Select", "In the Bar (Alternate Version)"])
        #expect(release.tracks.map(\.position) == ["1-1", "1-2", "2-1"])
        #expect(release.tracks.map(\.duration) == [198, 40, 142])
    }

    @Test func unePageSansFicheNeDonneRien() {
        #expect(ReleasePages.release(fromPageJSON: #"{"url":"https://exemple.org","ld":[]}"#) == nil)
        #expect(ReleasePages.release(fromPageJSON: #"{"url":"https://exemple.org","ld":["{\"@type\":\"WebSite\",\"name\":\"x\"}"]}"#) == nil)
        #expect(ReleasePages.release(fromPageJSON: "pas du JSON") == nil)
    }

    @Test func lesDureesISO() {
        #expect(ReleasePages.isoDuration("P00H05M48S") == 348)
        #expect(ReleasePages.isoDuration("PT1H2M3S") == 3723)
        #expect(ReleasePages.isoDuration("5:48") == nil)
    }
}

@Suite("Fiches de disque : rapprochement")
struct ReleaseMatcherTests {
    let tracks = [
        ReleaseTrack(position: "1", number: 1, title: "Valley Of Mariner", duration: 312),
        ReleaseTrack(position: "2", number: 2, title: "Equals To You", duration: 243),
        ReleaseTrack(position: "3", number: 3, title: "Neon Bell", duration: 327),
    ]

    @Test func associeDesFichiersDansLeDesordre() {
        let files = [
            ReleaseMatcher.File(row: 30, title: "Neon Bell", trackNumber: 3, duration: 327),
            ReleaseMatcher.File(row: 10, title: "Valley of Mariner", trackNumber: 1, duration: 311),
            ReleaseMatcher.File(row: 20, title: "Equals to You", trackNumber: 2, duration: 243),
        ]
        #expect(ReleaseMatcher.assign(files, to: tracks) == [10, 20, 30])
    }

    @Test func reconnaitDesTitresMalEcritsSansNumero() {
        // Des téléchargements mal tagués : le titre porte le numéro et l'artiste, une faute de frappe, un accent en trop.
        let files = [
            ReleaseMatcher.File(row: 1, title: "03 - Overrocket - Néon Bell", duration: 326),
            ReleaseMatcher.File(row: 2, title: "01. Valey Of Mariner (Original Mix)", duration: 313),
            ReleaseMatcher.File(row: 3, title: "02 Overrocket - Equals To You", duration: 244),
        ]
        #expect(ReleaseMatcher.assign(files, to: tracks) == [2, 3, 1])
    }

    @Test func unePisteSansFichierEtUnFichierEnTropRestentSeuls() {
        let files = [
            ReleaseMatcher.File(row: 1, title: "Valley Of Mariner", trackNumber: 1, duration: 312),
            ReleaseMatcher.File(row: 2, title: "Tout autre chose", trackNumber: 9, duration: 95),
            ReleaseMatcher.File(row: 3, title: "Neon Bell", trackNumber: 3, duration: 327),
        ]
        #expect(ReleaseMatcher.assign(files, to: tracks) == [1, nil, 3])
    }

    @Test func deuxVersionsDuMemeTitreSeDepartagentParLaDuree() {
        let versions = [
            ReleaseTrack(position: "1", number: 1, title: "Neon Bell", duration: 327),
            ReleaseTrack(position: "2", number: 2, title: "Neon Bell (Remix)", duration: 415),
        ]
        let files = [
            ReleaseMatcher.File(row: 1, title: "Neon Bell", duration: 414),
            ReleaseMatcher.File(row: 2, title: "Neon Bell", duration: 328),
        ]
        #expect(ReleaseMatcher.assign(files, to: versions) == [2, 1])
    }

    @Test func laSortieLaPlusProbableVientEnTete() {
        var live = ReleaseCandidate(source: .discogs, releaseID: "1", artist: "Overrocket", title: "Mariner's Valley Live")
        live.year = 2003
        var other = ReleaseCandidate(source: .musicBrainz, releaseID: "2", artist: "Quelqu'un d'autre", title: "Mariners Valley")
        other.trackCount = 5
        var good = ReleaseCandidate(source: .musicBrainz, releaseID: "3", artist: "Overrocket", title: "Mariner’s Valley")
        good.trackCount = 12
        good.year = 2001
        let ranked = ReleaseMatcher.rank([live, other, good], artist: "Overrocket", album: "Mariner's Valley", year: 2001, trackCount: 12)
        #expect(ranked.map(\.releaseID) == ["3", "1", "2"])
    }

    @Test func aEgaliteLOrdreDArriveeEstGarde() {
        let a = ReleaseCandidate(source: .discogs, releaseID: "a", artist: "X", title: "Y")
        let b = ReleaseCandidate(source: .discogs, releaseID: "b", artist: "X", title: "Y")
        #expect(ReleaseMatcher.rank([a, b], artist: "X", album: "Y", year: nil, trackCount: 3).map(\.releaseID) == ["a", "b"])
    }

    @Test func laRessemblanceIgnoreCasseAccentsEtPonctuation() {
        #expect(ReleaseMatcher.similarity("Café & Crème", "cafe and creme") == 1)
        #expect(ReleaseMatcher.similarity("Neon Bell", "Tout autre chose") < 0.4)
        #expect(ReleaseMatcher.normalized("07 - Catch (Original Mix)") == "catch")
    }
}

@Suite("Fiches de disque : application")
struct ReleaseApplyTests {
    static var release: Release {
        var release = Release(source: .discogs, id: "10194735", title: "Mariner's Valley", artist: "Overrocket")
        release.year = 2001
        release.country = "Japan"
        release.label = "Neon Discs"
        release.catalogNumber = "GOCA-2001"
        release.genres = ["Electro", "Synth-pop"]
        release.tracks = [ReleaseTrack(position: "1", number: 1, title: "Valley Of Mariner"),
                          ReleaseTrack(position: "2", number: 2, title: "Equals To You")]
        return release
    }

    @Test func parDefautLeTitreEtLAnneeDejaLaNeBougentPas() {
        var track = Track(title: "valley of mariner")
        track.genre = "Electronic"
        track.year = 2019
        track.releaseState = .toLookUp
        Self.release.apply(to: &track, as: Self.release.tracks[0], choices: ReleaseChoices(genres: ["Electro", "Synth-pop"]))
        #expect(track.genre == "Electro, Synth-pop")
        #expect(track.label == "Neon Discs" && track.catalogNumber == "GOCA-2001" && track.country == "Japan")
        #expect(track.title == "valley of mariner" && track.year == 2019 && track.trackNumber == nil)
        #expect(track.externalIDs["discogs"] == "10194735")
        #expect(track.releaseState == .done)
    }

    @Test func sansGenreRetenuLeGenreResteEtChaqueCaseCompte() {
        var track = Track(title: "T")
        track.genre = "Mon genre"
        var choices = ReleaseChoices(genres: [])
        choices.label = false
        choices.country = false
        choices.year = true
        Self.release.apply(to: &track, as: nil, choices: choices)
        #expect(track.genre == "Mon genre" && track.label == nil && track.country == nil)
        #expect(track.catalogNumber == "GOCA-2001" && track.year == 2001)
    }

    @Test func avecLesInfosDePisteLeMorceauPrendCellesDeLaFiche() {
        var track = Track(title: "02 equals")
        var choices = ReleaseChoices(genres: [])
        choices.trackInfo = true
        Self.release.apply(to: &track, as: Self.release.tracks[1], choices: choices)
        #expect(track.title == "Equals To You" && track.artist == "Overrocket" && track.albumArtist == "Overrocket")
        #expect(track.album == "Mariner's Valley" && track.trackNumber == 2 && track.trackCount == 2 && track.discNumber == nil)

        // Un fichier que la fiche ne connaît pas garde son titre.
        var extra = Track(title: "Bonus caché")
        Self.release.apply(to: &extra, as: nil, choices: choices)
        #expect(extra.title == "Bonus caché" && extra.album == "Mariner's Valley")
    }

    @Test func lesGenresSEcriventSansDoublonNiVirguleDansUnNom() {
        #expect(Track.genreText(["Electro", "electro", " Acid House ", ""]) == "Electro, Acid House")
        #expect(Track.genreText(["Folk, World, & Country"]) == "Folk World & Country")
        #expect(Track.genreText([]) == nil)
        #expect(Track.genres(in: "Electro, Acid House ,Techno") == ["Electro", "Acid House", "Techno"])
        #expect(Track.genres(in: nil).isEmpty)
    }
}

/// Quatre morceaux : deux d'un album à chercher, un déjà traité, un d'avant les fiches.
@Suite("Fiches de disque : catalogue")
struct ReleaseCatalogTests {
    let catalog: Catalog
    let rows: [Int64]

    init() throws {
        catalog = try Catalog.inMemory()
        let location = MusicLocation(id: UUID(), name: "A")
        try catalog.saveLocation(location, folder: URL(filePath: "/tmp/A"))
        let specs: [(title: String, album: String, genre: String?, label: String?, state: ReleaseState?)] = [
            ("Un", "Mariner's Valley", "Electro, Synth-pop", "Neon Discs", .toLookUp),
            ("Deux", "Mariner's Valley", "Electro", "Neon Discs", .toLookUp),
            ("Trois", "Autre album", "Electro House", "Warp", .done),
            ("Quatre", "Vieil album", nil, nil, nil),
        ]
        var rows: [Int64] = []
        for (number, spec) in specs.enumerated() {
            var track = Track(title: spec.title)
            track.artist = "Artiste"
            track.album = spec.album
            track.genre = spec.genre
            track.label = spec.label
            track.catalogNumber = spec.label == nil ? nil : "CAT-00\(number)"
            track.country = number == 0 ? "Japan" : nil
            track.releaseState = spec.state
            rows.append(try catalog.add(track, file: FileReference(locationID: location.id, path: "\(number).mp3")))
        }
        self.rows = rows
    }

    @Test func lesLabelsSeParcourentCommeLesArtistes() throws {
        let groups = try catalog.groups(by: .label)
        #expect(groups.map(\.name) == ["", "Neon Discs", "Warp"])
        #expect(groups.map(\.trackCount) == [1, 2, 1])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .label("Neon Discs"))).sorted() == [rows[0], rows[1]])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .label(""))) == [rows[3]])
    }

    @Test func unFiltreSAjouteALaVueEtALaRecherche() throws {
        var query = TrackQuery(scope: .label("Neon Discs"))
        query.filters = [SmartRules(conditions: [SmartCondition(.genre, .is, text: "Synth-pop")])]
        #expect(try catalog.trackRows(matching: query) == [rows[0]])
        // Dans un filtre, plusieurs valeurs d'un même champ : l'une ou l'autre. Entre filtres : tous.
        var genres = SmartRules(conditions: [SmartCondition(.genre, .is, text: "Synth-pop"), SmartCondition(.genre, .is, text: "Electro House")])
        genres.match = .any
        query = TrackQuery()
        query.filters = [genres]
        #expect(try catalog.trackRows(matching: query).sorted() == [rows[0], rows[2]])
        query.filters.append(SmartRules(conditions: [SmartCondition(.label, .is, text: "Warp")]))
        #expect(try catalog.trackRows(matching: query) == [rows[2]])
        query.search = "Un"
        #expect(try catalog.trackRows(matching: query).isEmpty)
    }

    @Test func lesValeursAProposerViennentDeLaVue() throws {
        #expect(try catalog.values(of: .genre, in: TrackQuery()) == ["Electro", "Electro House", "Synth-pop"])
        #expect(try catalog.values(of: .label, in: TrackQuery()) == ["Neon Discs", "Warp"])
        #expect(try catalog.values(of: .genre, in: TrackQuery(scope: .label("Warp"))) == ["Electro House"])
        // Les filtres en cours ne retirent pas de choix : on doit pouvoir cocher un deuxième genre.
        var query = TrackQuery()
        query.filters = [SmartRules(conditions: [SmartCondition(.genre, .is, text: "Synth-pop")])]
        #expect(try catalog.values(of: .genre, in: query).count == 3)
        #expect(try catalog.values(of: .country, in: query) == ["Japan"])
    }

    @Test func compositeurEtRegroupementSontDesChampsDeRegle() throws {
        _ = try catalog.edit(rows: [rows[3]]) { $0.composer = "Bach"; $0.grouping = "Warm-up" }
        for condition in [SmartCondition(.composer, .is, text: "bach"), SmartCondition(.grouping, .contains, text: "warm")] {
            #expect(try catalog.trackRows(matching: TrackQuery(scope: .rules(SmartRules(conditions: [condition])))) == [rows[3]])
        }
    }

    @Test func leMorceauRelitSesNouvellesInfos() throws {
        let track = try #require(try catalog.tracks(rows: [rows[0]])[rows[0]]).track
        #expect(track.label == "Neon Discs" && track.catalogNumber == "CAT-000" && track.country == "Japan")
        #expect(track.releaseState == .toLookUp)
    }

    @Test func unGenreMultipleCompteSousChacunDeSesGenres() throws {
        let groups = try catalog.groups(by: .genre)
        #expect(groups.map(\.name) == ["", "Electro", "Electro House", "Synth-pop"])
        #expect(groups.map(\.trackCount) == [1, 2, 1, 1])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .genre("Electro"))).sorted() == [rows[0], rows[1]])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .genre("Synth-pop"))) == [rows[0]])
        #expect(try catalog.trackRows(matching: TrackQuery(scope: .genre(""))) == [rows[3]])
    }

    @Test func lesFiltresValentPourLesAlbumsEtLesGroupes() throws {
        for (row, year) in zip(rows, [1999, 2001, 2005, 2010]) { _ = try catalog.edit(rows: [row]) { $0.year = year } }
        let electro = SmartRules(conditions: [SmartCondition(.genre, .is, text: "Electro")])
        let years = SmartRules(conditions: [SmartCondition(.year, .between, number: 2000, number2: 2006)])

        // Sans filtre, rien ne change.
        #expect(try catalog.albums(filters: []).map(\.trackCount).sorted() == [1, 1, 2])
        #expect(try catalog.groups(by: .genre, filters: []) == catalog.groups(by: .genre))

        // Un album reste s'il a au moins un morceau qui passe, et ne compte que ceux-là.
        let byGenre = try catalog.albums(byArtist: true, filters: [electro])
        #expect(byGenre.map(\.title) == ["Mariner's Valley"])
        #expect(byGenre.first { $0.title == "Mariner's Valley" }?.trackCount == 2)
        let byYear = try catalog.albums(filters: [years])
        #expect(Set(byYear.map(\.title)) == ["Mariner's Valley", "Autre album"])
        #expect(byYear.first { $0.title == "Mariner's Valley" }?.trackCount == 1)
        #expect(try catalog.albums(filters: [electro, years]).first { $0.title == "Mariner's Valley" }?.trackCount == 1)

        // Les groupes ne comptent que les morceaux qui passent ; « Electro, Synth-pop » reste sous chacun de ses genres.
        let groups = try catalog.groups(by: .genre, filters: [SmartRules(conditions: [SmartCondition(.year, .between, number: 1990, number2: 2000)])])
        #expect(groups.map(\.name) == ["Electro", "Synth-pop"])
        #expect(groups.map(\.trackCount) == [1, 1])
        #expect(try catalog.groups(by: .label, filters: [years]).map(\.trackCount) == [1, 1])
    }

    @Test func leGenreEstElectroQuandElectroEstLUnDeSesGenres() throws {
        func matching(_ condition: SmartCondition) throws -> [Int64] {
            try catalog.trackRows(matching: TrackQuery(scope: .rules(SmartRules(conditions: [condition])))).sorted()
        }
        #expect(try matching(SmartCondition(.genre, .is, text: "electro")) == [rows[0], rows[1]])
        #expect(try matching(SmartCondition(.genre, .isNot, text: "Electro")) == [rows[2], rows[3]])
        #expect(try matching(SmartCondition(.genre, .contains, text: "Electro")) == [rows[0], rows[1], rows[2]])
        #expect(try matching(SmartCondition(.label, .is, text: "warp")) == [rows[2]])
        #expect(try matching(SmartCondition(.catalogNumber, .startsWith, text: "CAT-")) == [rows[0], rows[1], rows[2]])
        #expect(try matching(SmartCondition(.country, .is, text: "Japan")) == [rows[0]])
    }

    @Test func laRechercheTrouveUnLabelOuUnNumeroDeCatalogue() throws {
        var query = TrackQuery()
        query.search = "neon"
        #expect(try catalog.trackRows(matching: query).sorted() == [rows[0], rows[1]])
        query.search = "CAT-002"
        #expect(try catalog.trackRows(matching: query) == [rows[2]])
    }

    @Test func leTriParLabelRangeLesMorceaux() throws {
        var query = TrackQuery()
        query.sortKey = .label
        query.ascending = false
        #expect(try catalog.trackRows(matching: query).first == rows[2])
    }

    @Test func seulsLesAlbumsAChercherSontListes() throws {
        #expect(try catalog.albumsToLookUpCount() == 1)
        let albums = try catalog.albums(toLookUp: true)
        #expect(albums.map(\.title) == ["Mariner's Valley"])
        #expect(albums[0].trackCount == 2)

        // Une fiche appliquée, ou l'album mis de côté : il quitte la liste. Annuler l'y remet.
        let old = try catalog.edit(rows: [rows[0], rows[1]]) { $0.releaseState = .setAside }
        #expect(try catalog.albumsToLookUpCount() == 0)
        // Mettre de côté ne demande aucune écriture dans les fichiers.
        #expect(try catalog.pendingWrites().isEmpty)
        try catalog.restore(old)
        #expect(try catalog.albumsToLookUpCount() == 1)
    }

    @Test func appliquerUneFicheDemandeDEcrireLeGenreLeLabelEtLeCatalogue() throws {
        let release = ReleaseApplyTests.release
        try catalog.edit(rows: [rows[3]]) { release.apply(to: &$0, as: nil, choices: ReleaseChoices(genres: release.genres)) }
        let pending = try #require(try catalog.pendingWrites()[rows[3]])
        // Le pays reste dans le catalogue : pas de tag pour lui.
        #expect(pending.fields == [.genre, .label, .catalogNumber])
        #expect(pending.stored.track.country == "Japan")
    }
}

@Suite("Fiches de disque : import")
struct ReleaseImportTests {
    @Test func unMorceauAjouteAttendSaFiche() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseImportTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = folder.appendingPathComponent("Sillon")
        let source = folder.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent("id3v23.mp3")
        try FileManager.default.copyItem(at: TagReaderTests.fixture("id3v23.mp3"), to: file)

        let catalog = try Catalog.inMemory()
        let location = try LocationFolder.prepare(library, name: "Test")
        try catalog.saveLocation(location, folder: library)
        let report = try await MusicImporter.add([file], into: library, location: location, catalog: catalog)
        #expect(report.added == 1)
        #expect(try catalog.albumsToLookUpCount() == 1)
    }
}
