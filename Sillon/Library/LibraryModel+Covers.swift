import AppKit
import Foundation
import SillonCore

extension LibraryModel {
    // MARK: - Morceaux sans pochette

    /// Regarde en arrière-plan quels fichiers portent une pochette, pour la liste « Sans pochette ».
    /// Lire une pochette est rapide (pas de décodage du son) : 200 fichiers à la fois, à basse priorité.
    func checkCovers() {
        let generation = nextCoverCountGeneration()
        Task { [catalog] in
            let counts = await Self.coverCounts(catalog)
            if generation == coverCountGeneration { applyCoverCounts(counts, subtractingSkipped: false) }
            startCoverCheck(backlog: counts.backlog)
        }
    }

    /// Les compteurs de pochettes, calculés hors du fil principal (les albums se regroupent en base).
    private nonisolated static func coverCounts(_ catalog: Catalog) async -> (coverless: Int, partial: Int, backlog: Int) {
        await Task.detached(priority: .utility) {
            ((try? catalog.albumsWithoutCoverCount()) ?? 0, (try? catalog.partiallyCoveredAlbumCount()) ?? 0,
             (try? catalog.coverCheckBacklog()) ?? 0)
        }.value
    }

    /// Une demande plus récente de compteurs rend les résultats des précédentes inutiles : ils ne s'affichent pas.
    private func nextCoverCountGeneration() -> Int {
        coverCountGeneration += 1
        return coverCountGeneration
    }

    private func applyCoverCounts(_ counts: (coverless: Int, partial: Int, backlog: Int), subtractingSkipped: Bool) {
        coverlessAlbumCount = counts.coverless
        partialCoverAlbumCount = counts.partial
        coverCheckBacklog = subtractingSkipped ? max(0, counts.backlog - coverSkipped.count) : counts.backlog
    }

    private func startCoverCheck(backlog: Int) {
        guard coverTask == nil, !isReadOnly, backlog > 0, !availableLocations.isEmpty else { return }
        let locations = availableLocations
        coverTask = Task { [catalog] in
            var lastRefresh = ContinuousClock.now
            while !Task.isCancelled {
                let skipped = coverSkipped
                let (checked, missing) = await Task.detached(priority: .utility) { () -> (Int, Set<Int64>) in
                    let batch = ((try? catalog.tracksToCheckForCover(in: Set(locations.keys), limit: 200 + skipped.count)) ?? [])
                        .filter { !skipped.contains($0.row) }.prefix(200)
                    var results: [Int64: Bool] = [:]
                    var missing: Set<Int64> = []
                    for (row, file) in batch {
                        guard let folder = locations[file.locationID] else { continue }
                        let url = folder.appending(path: file.path)
                        if FileManager.default.fileExists(atPath: url.path) {
                            results[row] = ArtworkReader.hasCover(url)
                        } else {
                            missing.insert(row)
                        }
                    }
                    try? catalog.saveCoverChecks(results)
                    return (batch.count, missing)
                }.value
                coverSkipped.formUnion(missing)
                guard checked > 0 else { break }
                if ContinuousClock.now - lastRefresh > .seconds(3) {
                    lastRefresh = .now
                    coversChecked()
                }
            }
            coverTask = nil
            coversChecked()
        }
    }

    /// De nouveaux résultats : le compteur de la colonne et la grille « Sans pochette » suivent.
    private func coversChecked() {
        let generation = nextCoverCountGeneration()
        Task { [catalog] in
            let counts = await Self.coverCounts(catalog)
            if generation == coverCountGeneration { applyCoverCounts(counts, subtractingSkipped: true) }
        }
        if selection == .missingCovers { refresh(sameList: true) }
    }

    /// Une pochette vient d'être posée sur ces morceaux : ils seront regardés à nouveau.
    func coversChanged(rows: [Int64]) {
        try? catalog.forgetCoverChecks(rows: rows)
        checkCovers()
    }

    /// Pose sur les morceaux qui n'en ont pas la pochette des autres morceaux de leur album, quand ceux-ci
    /// portent tous la même image. Les albums aux pochettes différentes d'un morceau à l'autre ne sont pas touchés.
    func completePartialCovers() {
        let albums = (try? catalog.partiallyCoveredAlbums()) ?? []
        let stored = (try? catalog.tracks(rows: albums.flatMap { $0.withCover + $0.withoutCover })) ?? [:]
        let locations = availableLocations
        run(String(localized: "Lecture des pochettes…"), { [catalog] _ in
            // D'abord voir ce qui est sûr, sans rien écrire.
            var ready: [(jpeg: Data, tracks: [StoredTrack])] = []
            var mixed = 0
            for album in albums {
                let files = album.withCover.compactMap { row -> URL? in
                    guard let file = stored[row]?.file, let folder = locations[file.locationID] else { return nil }
                    return folder.appending(path: file.path)
                }
                guard files.count == album.withCover.count, let cover = CoverCompletion.commonCover(of: files),
                      let jpeg = CoverWriter.prepare(cover) else {
                    mixed += 1
                    continue
                }
                ready.append((jpeg, album.withoutCover.compactMap { stored[$0] }))
            }
            let trackCount = ready.reduce(0) { $0 + $1.tracks.count }
            guard await MainActor.run(body: { Self.confirmCompletion(albums: ready.count, tracks: trackCount, mixed: mixed) }) else {
                return nil
            }
            var written = 0, problems = 0
            for (jpeg, tracks) in ready {
                let report = CoverWriter.apply(jpeg, to: tracks, locations: locations, catalog: catalog)
                try? catalog.recordCover(tracks: report.writtenTracks)
                written += report.written
                problems += report.unreachable.count + report.failed.count
            }
            var message = written == 1
                ? String(localized: "1 morceau a reçu la pochette de son album. L'original est gardé dans l'archive.")
                : String(localized: "\(written) morceaux ont reçu la pochette de leur album. Les originaux sont gardés dans l'archive.")
            if problems > 0 { message += "\n" + String(localized: "\(problems) fichiers n'ont pas pu être modifiés (disque débranché ou fichier protégé).") }
            return Notice(title: String(localized: "Pochettes ajoutées"), message: message)
        }, failureTitle: { String(localized: "Pochettes non ajoutées") }, completion: { [self] in
            let rows = albums.flatMap(\.withoutCover)
            artwork.forget(rows.compactMap { stored[$0]?.track.id })
            artworkVersion += 1
            player.refreshCover()
            coversChanged(rows: rows)
        })
    }

    @MainActor private static func confirmCompletion(albums: Int, tracks: Int, mixed: Int) -> Bool {
        let alert = NSAlert()
        var lines: [String] = []
        if mixed > 0 {
            lines.append(String(localized: "\(mixed) albums sont laissés tels quels : leurs morceaux n'ont pas tous la même pochette, ou un fichier n'est pas lisible."))
        }
        guard albums > 0 else {
            alert.messageText = String(localized: "Aucune pochette à ajouter sans risque")
            alert.informativeText = lines.joined(separator: "\n\n")
            alert.runModal()
            return false
        }
        alert.messageText = switch (albums, tracks) {
        case (1, 1): String(localized: "Appliquer la pochette de l'album au morceau qui n'en a pas ?")
        case (1, _): String(localized: "Appliquer la pochette de l'album à ses \(tracks) morceaux qui n'en ont pas ?")
        default: String(localized: "Appliquer la pochette de leur album à \(tracks) morceaux de \(albums) albums ?")
        }
        lines.insert(String(localized: "Chaque morceau reçoit la pochette que portent déjà les autres morceaux de son album. L'original de chaque fichier est d'abord gardé dans l'archive."), at: 0)
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "Ajouter les pochettes"))
        alert.addButton(withTitle: String(localized: "Annuler"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
