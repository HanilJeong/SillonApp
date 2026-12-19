import Foundation
import SillonCore

/// Des morceaux dont on cherche la fiche du disque : la fenêtre « Fiche du disque » est ouverte.
struct ReleaseRequest: Identifiable {
    let id = UUID()
    /// Les morceaux concernés : tout l'album quand on en a choisi une partie.
    let rows: [Int64]
    var artist: String
    var album: String
    let year: Int?
    /// Le premier morceau : son titre sert à chercher quand le nom de l'album ne donne rien.
    let trackTitle: String?
    let trackArtist: String?
}

/// Des fiches cherchées à la suite : où on en est.
struct ReleaseBatch {
    var position: Int
    let total: Int
    /// Les albums qui restent, dans l'ordre.
    var waiting: [AlbumSummary]
}

extension LibraryModel {
    // MARK: - Fiches de disque

    /// Ouvre le panneau de la fiche du disque de ces morceaux. Un morceau d'un album désigne l'album entier.
    func searchRelease(for rows: [Int64]) {
        releaseBatch = nil
        guard let request = releaseRequest(for: rows) else { return }
        show(request)
    }

    /// Les fiches de plusieurs albums, l'une après l'autre : chacune est vérifiée avant d'être appliquée.
    func searchReleases(of albums: [AlbumSummary]) {
        guard albums.count > 1 else {
            if let album = albums.first {
                // Dans la grille, l'album dont on cherche la fiche reste sélectionné.
                selectedAlbums = [album.id]
                searchRelease(for: self.rows(of: album))
            }
            return
        }
        releaseBatch = ReleaseBatch(position: 0, total: albums.count, waiting: albums)
        nextRelease()
    }

    /// Passe à l'album suivant de la série ; referme le panneau quand il n'y en a plus (ou hors série).
    func nextRelease() {
        guard var batch = releaseBatch, !batch.waiting.isEmpty else {
            closeRelease()
            return
        }
        let album = batch.waiting.removeFirst()
        batch.position += 1
        releaseBatch = batch
        let prepared = preparedRelease?.album == album.id ? preparedRelease?.request : nil
        guard let request = prepared ?? releaseRequest(for: rows(of: album)) else { return nextRelease() }
        // L'album s'ouvre dans la liste au-dessus du panneau, pour comparer.
        if isBrowsingAlbums { openedAlbum = album }
        show(request)
    }

    func closeRelease() {
        releaseRequest = nil
        releaseBatch = nil
        releaseSearches = [:]
        preparedRelease = nil
    }

    private func show(_ request: ReleaseRequest) {
        // Un seul panneau à la fois au-dessus du lecteur.
        mix.isShown = false
        releaseRequest = request
    }

    private func releaseRequest(for rows: [Int64]) -> ReleaseRequest? {
        guard let cover = coverSearchRequest(for: rows), let first = rows.first else { return nil }
        let track = (try? catalog.tracks(rows: [first]))?[first]?.track
        return ReleaseRequest(rows: cover.albumRows ?? rows, artist: cover.artist, album: cover.album, year: track?.year,
                              trackTitle: track?.title, trackArtist: track?.artist)
    }

    /// Les sorties trouvées pour cette demande ; la recherche n'est lancée qu'une fois, même demandée d'avance.
    func releaseCandidates(for request: ReleaseRequest) async -> [ReleaseCandidate] {
        if let search = releaseSearches[request.id] { return await search.value }
        let search = Task { await ReleasePanel.find(request, count: request.rows.count) }
        releaseSearches[request.id] = search
        return await search.value
    }

    /// Dans une série, lance d'avance la recherche de l'album suivant : il s'affiche sans attendre.
    func prepareNextRelease() {
        guard let next = releaseBatch?.waiting.first, preparedRelease?.album != next.id,
              let request = releaseRequest(for: rows(of: next)) else { return }
        preparedRelease = (next.id, request)
        _ = Task { await releaseCandidates(for: request) }
    }

    /// Reporte la fiche sur les morceaux : dans le catalogue tout de suite, dans les fichiers dès que leur disque est branché.
    /// `assignment` : pour chaque morceau reconnu dans la fiche, sa piste. Les autres ne reçoivent que les infos du disque.
    func applyRelease(_ release: Release, to rows: [Int64], assignment: [Int64: ReleaseTrack], choices: ReleaseChoices) {
        let stored = (try? catalog.tracks(rows: rows)) ?? [:]
        let tracks = Dictionary(uniqueKeysWithValues: assignment.compactMap { row, track in stored[row].map { ($0.track.id, track) } })
        edit(rows, kind: .release, detail: ["source": release.source.externalIDKey, "id": release.id]) { track in
            release.apply(to: &track, as: tracks[track.id], choices: choices)
        }
    }

    /// Retire ces morceaux de « Fiches à chercher » sans leur donner de fiche.
    func setAsideRelease(rows: [Int64]) {
        edit(rows) { track in
            if track.releaseState == .toLookUp { track.releaseState = .setAside }
        }
    }

    func setAsideReleases(of albums: [AlbumSummary]) {
        setAsideRelease(rows: albums.flatMap(rows(of:)))
    }

    // MARK: - Tous les morceaux d'une valeur

    /// Affiche tous les morceaux qui remplissent `condition` : « Année 1999 », « Label Warp ».
    func showTracks(matching condition: SmartCondition, title: String) {
        extraSelection = []
        search = ""
        selection = .rules(SmartRules(conditions: [condition]), title: title)
    }

    /// Fait de la liste affichée par `showTracks` une playlist intelligente, qui se tient à jour toute seule.
    func keepShownRulesAsPlaylist() {
        guard case .rules(let rules, let title) = selection else { return }
        saveSmartPlaylist(SmartEditor(playlistID: nil, parent: nil, name: title, rules: rules))
    }
}
