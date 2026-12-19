import Foundation
import Testing
@testable import SillonCore

@Suite("Nettoyage des tags")
struct TagCleanupTests {
    func track(_ title: String, artist: String? = nil) -> Track {
        var track = Track(title: title)
        track.artist = artist
        return track
    }

    func run(_ action: CleanupAction, _ track: Track) -> Track { action.applied(to: track) }

    // MARK: Invités

    @Test func inviteDansLeTitreSansParentheses() {
        let result = run(.extractFeaturing, track("Titre feat. X"))
        #expect(result.title == "Titre")
        #expect(result.featuring == "X")
    }

    @Test func inviteDansLArtisteAvecFt() {
        let result = run(.extractFeaturing, track("Song", artist: "Artist ft. Y"))
        #expect(result.artist == "Artist")
        #expect(result.featuring == "Y")
    }

    @Test func inviteEntreParenthesesOuCrochetsEtFeaturing() {
        #expect(run(.extractFeaturing, track("Titre (feat. X & Z)")).featuring == "X & Z")
        #expect(run(.extractFeaturing, track("Titre [ft. X]")).title == "Titre")
        #expect(run(.extractFeaturing, track("Titre featuring X")).featuring == "X")
    }

    @Test func inviteAvantUneVersionLaGarde() {
        let result = run(.extractFeaturing, track("Titre feat. X (Extended Mix)"))
        #expect(result.title == "Titre (Extended Mix)")
        #expect(result.featuring == "X")
    }

    @Test func inviteAjouteAuxInvitesExistantsSansDoublon() {
        var start = track("Titre feat. X")
        start.featuring = "A"
        #expect(run(.extractFeaturing, start).featuring == "A, X")
        start.featuring = "x"
        #expect(run(.extractFeaturing, start).featuring == "x")
        // Tour 872 de la manche 5 : X est déjà dans une liste de plusieurs invités.
        start.featuring = "X, Zoë & 東京"
        #expect(run(.extractFeaturing, start).featuring == "X, Zoë & 東京")
        start.featuring = "Zoë and X"
        #expect(run(.extractFeaturing, start).featuring == "Zoë and X")
        start.featuring = "Maxime"
        #expect(run(.extractFeaturing, start).featuring == "Maxime, X")
        // Relecture de Codex : « A+ » est un autre nom que « A », et seul Bob manque à « Alice ».
        start = track("Titre (feat. A+)")
        start.featuring = "A"
        #expect(run(.extractFeaturing, start).featuring == "A, A+")
        start = track("Titre (feat. Alice & Bob)")
        start.featuring = "Alice"
        #expect(run(.extractFeaturing, start).featuring == "Alice, Bob")
    }

    @Test func unMotQuiCommenceParFeatNEstPasUnInvite() {
        let start = track("Feature Film", artist: "Soft Machine")
        #expect(run(.extractFeaturing, start) == start)
    }

    // MARK: Remixeur et version

    @Test func remixeurEntreParenthesesCrochetsOuTiret() {
        for title in ["Opus (Four Tet Remix)", "Opus [Four Tet Remix]", "Opus - Four Tet Remix"] {
            let result = run(.extractRemixer, track(title))
            #expect(result.title == "Opus")
            #expect(result.remixer == "Four Tet")
            #expect(result.mixName == nil)
        }
    }

    @Test func uneVersionCommeClubRemixNAPasDeRemixeur() {
        let start = track("Titre (Club Remix)")
        #expect(run(.extractRemixer, start) == start)
    }

    @Test func versionExtraiteDuTitre() {
        for (title, mix) in [("Strobe (Extended Mix)", "Extended Mix"), ("Titre (Original Mix)", "Original Mix"),
                             ("Titre [Radio Edit]", "Radio Edit"), ("Titre (Dub)", "Dub"), ("Titre (Instrumental)", "Instrumental"),
                             ("Titre - Extended Mix", "Extended Mix")] {
            let result = run(.extractMixName, track(title))
            #expect(result.title == title.components(separatedBy: CharacterSet(charactersIn: "([-")).first!.trimmingCharacters(in: .whitespaces))
            #expect(result.mixName == mix)
        }
    }

    @Test func versionInconnueOuDejaSaisieResteDansLeTitre() {
        let start = track("Titre (Live in Paris)")
        #expect(run(.extractMixName, start) == start)
        var other = track("Titre (Extended Mix)")
        other.mixName = "Dub Mix"
        #expect(run(.extractMixName, other) == other)
    }

    @Test func remixSeulNeLaisseJamaisLaVersionRemplie() {
        let result = run(.extractRemixer, track("Opus (Four Tet Remix)"))
        #expect(result.mixName == nil)
    }

    @Test func versionEtRemixeurSurUnMemeTitre() {
        let recipe = CleanupRecipe(name: "r", actions: [.extractFeaturing, .extractRemixer, .extractMixName])
        let result = recipe.applied(to: track("Titre (feat. X) (Four Tet Remix) [Extended Mix]"))
        #expect(result.title == "Titre")
        #expect(result.featuring == "X")
        #expect(result.remixer == "Four Tet")
        #expect(result.mixName == "Extended Mix")
    }

    @Test func titreDejaProprePasTouche() {
        let start = track("Strobe", artist: "deadmau5")
        let recipe = CleanupRecipe(name: "r", actions: [.extractFeaturing, .extractRemixer, .extractMixName, .trimSpaces, .removeAds])
        #expect(recipe.applied(to: start) == start)
    }

    @Test func untitreQuiNeseraitQueLaVersionResteTel() {
        let start = track("(Extended Mix)")
        #expect(run(.extractMixName, start) == start)
    }

    // MARK: Casse

    @Test func casseDesMotsEtExceptions() {
        func cased(_ text: String) -> String { TextRules.titleCased(text) }
        #expect(cased("titre comme ça") == "Titre Comme Ça")
        #expect(cased("the sound of the underground") == "The Sound of the Underground")
        #expect(cased("rock and roll de paris") == "Rock and Roll de Paris")
        #expect(cased("dj snake vs. mc solaar") == "DJ Snake vs. MC Solaar")
        #expect(cased("one feat. two") == "One feat. Two")
        #expect(cased("Live in UK and NYC") == "Live In UK and NYC")
        #expect(cased("DeadMau5 x iPhone") == "DeadMau5 X iPhone")
        #expect(cased("don't stop (the party)") == "Don't Stop (The Party)")
        #expect(cased("hip-hop") == "Hip-Hop")
    }

    @Test func untexteToutEnMajusculesEstConverti() {
        #expect(TextRules.titleCased("BIG TRACK OF DJ KOOL") == "Big Track of DJ Kool")
    }

    @Test func casseSurLesChampsChoisisSeulement() {
        let start = track("some title", artist: "some artist")
        let result = run(.titleCase(fields: [.title]), start)
        #expect(result.title == "Some Title")
        #expect(result.artist == "some artist")
    }

    // MARK: Espaces et pubs

    @Test func espacesEnDoubleEtAutourRetires() {
        var start = track("  Titre   avec \u{00A0} trous ", artist: " Artiste ")
        start.comments = " ligne  un \n\n  ligne   deux  "
        start.album = "   "
        let result = run(.trimSpaces, start)
        #expect(result.title == "Titre avec trous")
        #expect(result.artist == "Artiste")
        #expect(result.comments == "ligne un\n\nligne deux")
        #expect(result.album == nil)
    }

    @Test func pubsRetireesDuTitreEtDesCommentaires() {
        #expect(run(.removeAds, track("Track [Free Download]")).title == "Track")
        #expect(run(.removeAds, track("Track (Free DL)")).title == "Track")
        #expect(run(.removeAds, track("www.site.com - Titre")).title == "Titre")
        #expect(run(.removeAds, track("Titre Out Now")).title == "Titre")
        #expect(run(.removeAds, track("Titre - Buy on Beatport!")).title == "Titre")
        #expect(run(.removeAds, track("Titre (Extended Mix) [Free Download]")).title == "Titre (Extended Mix)")
        var start = track("Titre")
        start.comments = "Super morceau\nTélécharger sur http://dj-site.net/titre.html ou site.com"
        #expect(run(.removeAds, start).comments == "Super morceau\nTélécharger sur ou")
        start.comments = "www.pub.com"
        #expect(run(.removeAds, start).comments == nil)
    }

    @Test func untitreQuiNEstQuUnePubResteTel() {
        #expect(run(.removeAds, track("Out Now")).title == "Out Now")
    }

    // MARK: Genres et remplacement

    @Test func genresRegroupes() {
        var start = track("T")
        start.genre = "Drum & Bass, Techno"
        let renames = [GenreRename(from: "drum & bass", to: "Drum and Bass"), GenreRename(from: "Dnb", to: "Drum and Bass")]
        #expect(run(.mergeGenres(renames: renames), start).genre == "Drum and Bass, Techno")
        start.genre = "DnB, Drum & Bass"
        #expect(run(.mergeGenres(renames: renames), start).genre == "Drum and Bass")
        start.genre = "Techno"
        #expect(run(.mergeGenres(renames: renames), start) == start)
        start.genre = "Dnb"
        #expect(run(.mergeGenres(renames: [GenreRename(from: "dnb", to: "")]), start).genre == nil)
    }

    @Test func chercherRemplacerEnTexteSimpleEtEnExpression() {
        let start = track("Titre (2020 Remaster)")
        #expect(run(.replace(field: .title, find: "(2020 remaster)", with: "", isRegex: false, caseSensitive: false), start).title == "Titre ")
        #expect(run(.replace(field: .title, find: "(2020 remaster)", with: "", isRegex: false, caseSensitive: true), start) == start)
        let regex = run(.replace(field: .title, find: "\\((\\d{4}) Remaster\\)", with: "[$1]", isRegex: true, caseSensitive: true), start)
        #expect(regex.title == "Titre [2020]")
        // Une expression invalide ne change rien et est signalée.
        let broken = CleanupAction.replace(field: .title, find: "(", with: "", isRegex: true, caseSensitive: true)
        #expect(!broken.isValid)
        #expect(run(broken, start) == start)
        #expect(CleanupRecipe(name: "r", actions: [broken]).applied(to: start) == start)
    }

    @Test func chercherRemplacerNeVidePasUnTitre() {
        let start = track("abc")
        #expect(run(.replace(field: .title, find: "abc", with: "", isRegex: false, caseSensitive: false), start).title == "abc")
        var album = track("T")
        album.album = "abc"
        #expect(run(.replace(field: .album, find: "abc", with: "", isRegex: false, caseSensitive: false), album).album == nil)
    }

    // MARK: Catalogue

    func catalog(_ titles: [String]) throws -> (Catalog, [Int64]) {
        let catalog = try Catalog.inMemory()
        try catalog.replaceContents(with: Library(tracks: titles.map { track($0, artist: "A  ft. B") }, playlists: []))
        return (catalog, try catalog.trackRows(matching: TrackQuery(scope: .allTracks)).sorted())
    }

    @Test func apercuIdentiqueAuResultatPuisAnnulation() throws {
        let (catalog, rows) = try catalog(["Strobe (Extended Mix)", "Propre", "Opus (Four Tet Remix)"])
        let recipe = CleanupRecipe(name: "Tout", actions: [.extractFeaturing, .extractRemixer, .extractMixName, .trimSpaces])
        let before = try catalog.tracks(rows: rows).mapValues(\.track)
        let preview = catalog.preview(recipe, on: before)
        // « Propre » a bien un artiste « A  ft. B » à nettoyer : tous changent.
        #expect(preview.count == 3)

        let undo = try catalog.applyCleanup(recipe, rows: rows)
        let after = try catalog.tracks(rows: rows).mapValues(\.track)
        #expect(after == preview.mapValues(\.after))
        #expect(undo == before)
        #expect(after.values.allSatisfy { $0.artist == "A" && $0.featuring == "B" })
        #expect(try catalog.pendingWrites().count == 3)

        try catalog.restore(undo)
        #expect(try catalog.tracks(rows: rows).mapValues(\.track) == before)
    }

    @Test func apercuNeMontreQueCeQuiChange() throws {
        let catalog = try Catalog.inMemory()
        var clean = Track(title: "Propre")
        clean.artist = "Artiste"
        let preview = catalog.preview(CleanupRecipe(name: "r", actions: [.extractFeaturing, .trimSpaces]), on: [1: clean, 2: track("Dirty feat. X")])
        #expect(Array(preview.keys) == [2])
    }

    @Test func leRegistreNoteLeNomDeLaRecette() throws {
        let (catalog, rows) = try catalog(["Titre feat. X"])
        try catalog.applyCleanup(CleanupRecipe(name: "Ma recette", actions: [.extractFeaturing]), rows: rows)
        let events = try catalog.history(row: rows[0])
        #expect(events.contains { $0.detail["cleanup"] == "Ma recette" })
    }

    @Test func recettesAllerRetourAuCatalogue() throws {
        let catalog = try Catalog.inMemory()
        #expect(try catalog.cleanupRecipes().isEmpty)
        let recipe = CleanupRecipe(name: "Beatport", actions: [
            .extractFeaturing, .titleCase(fields: [.title, .artist]), .removeAds,
            .mergeGenres(renames: [GenreRename(from: "DnB", to: "Drum and Bass")]),
            .replace(field: .comments, find: "a(b)", with: "$1", isRegex: true, caseSensitive: false),
        ])
        let other = CleanupRecipe(name: "alpha", actions: [.trimSpaces])
        try catalog.saveCleanupRecipe(recipe)
        try catalog.saveCleanupRecipe(other)
        #expect(try catalog.cleanupRecipes() == [other, recipe])

        var renamed = recipe
        renamed.name = "Beatport 2"
        renamed.actions.removeLast()
        try catalog.saveCleanupRecipe(renamed)
        #expect(try catalog.cleanupRecipes() == [other, renamed])

        try catalog.deleteCleanupRecipe(id: other.id)
        #expect(try catalog.cleanupRecipes() == [renamed])
    }

    @Test func chaqueActionALeSonNom() {
        let actions: [CleanupAction] = [.extractFeaturing, .extractRemixer, .extractMixName, .titleCase(fields: [.title]), .trimSpaces,
                                        .removeAds, .mergeGenres(renames: []), .replace(field: .title, find: "a", with: "b", isRegex: false, caseSensitive: false)]
        #expect(Set(actions.map(\.name)).count == actions.count)
        #expect(actions.allSatisfy { !$0.name.isEmpty })
    }
}
