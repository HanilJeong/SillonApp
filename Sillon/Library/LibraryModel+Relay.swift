import AppKit
import Foundation
import SillonCore

/// Le catalogue déposé sur un disque par un autre Mac, que Sillon propose de reprendre.
struct RelayOffer: Identifiable {
    var deposit: CatalogRelay.Deposit
    var folder: URL
    var locationID: MusicLocation.ID
    var diskName: String
    /// Ce Mac a changé de son côté : il faut choisir laquelle des deux bibliothèques garder.
    var diverged: Bool
    var id: UUID { deposit.id }
}

extension LibraryModel {
    // MARK: - Catalogue qui voyage

    /// Fait le point avec chaque disque branché : dépose le catalogue s'il a changé,
    /// et propose de reprendre celui qu'un autre Mac y a laissé.
    func syncRelay() {
        updateHolder()
        let isReadOnly = isReadOnly
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let known = (try? catalog.knownLocations()) ?? [:]
        let knownIDs = Set(known.keys.map(\.id))
        let folders = LocationFolder.available(volumes: volumes, knownFolders: Array(known.values) + Self.extraFolders,
                                               preferred: Self.originalFolder)
        let relay = relay
        Task.detached(priority: .utility) {
            var offer: RelayOffer?
            for (id, folder) in folders {
                // Un disque que la bibliothèque ne connaît pas n'est que regardé : rien n'y est écrit.
                let state = knownIDs.contains(id)
                    ? (try? relay.deposit(onto: folder, id: id)) ?? relay.state(of: folder, id: id)
                    : relay.state(of: folder, id: id)
                // La reprise se demande toujours ; si ce Mac a changé de son côté, c'est un choix entre les deux.
                // En lecture seule avec des modifications à soi : on attend d'avoir la main pour choisir.
                if case .other(let deposit, let localModified) = state, !(isReadOnly && localModified) {
                    offer = RelayOffer(deposit: deposit, folder: folder, locationID: id,
                                       diskName: LocationFolder.identity(of: folder)?.name ?? folder.lastPathComponent,
                                       diverged: localModified)
                }
            }
            guard let offer else { return }
            await MainActor.run {
                // Une proposition refusée ne revient pas à chaque disque branché.
                guard self.relayOffer == nil, !self.relayDeclined.contains(offer.id) else { return }
                self.relayOffer = offer
            }
        }
    }

    /// Prend la main sur chaque disque branché de la bibliothèque ; si un autre Mac l'a déjà, tout passe en lecture seule.
    func updateHolder() {
        var holder: CatalogRelay.Holder?
        for folder in availableLocations.values {
            if let other = relay.take(in: folder) { holder = other }
        }
        guard holder != libraryHolder else { return }
        let wasReadOnly = isReadOnly
        libraryHolder = holder
        relay.isReadOnly = holder != nil
        if holder != nil {
            analysisTask?.cancel()
            analysisTask = nil
            coverTask?.cancel()
            coverTask = nil
            inboxTask?.cancel()
        } else if wasReadOnly {
            // Ce qui attendait reprend.
            analyzeLibrary()
            checkCovers()
            scanInbox()
            writePendingTags()
        }
    }

    /// « Prendre la main » : ce Mac modifie désormais la bibliothèque, l'autre passera en lecture seule.
    func takeOverLibrary() {
        for folder in availableLocations.values { relay.take(in: folder, force: true) }
        // `syncRelay` refait le point : si le verrou n'a toujours pas pu être écrit, la lecture seule reste.
        syncRelay()
    }

    /// En lecture seule, dit pourquoi une modification ne se fait pas.
    func refusesEdits() -> Bool {
        guard let libraryHolder else { return false }
        if libraryHolder.isUnknown {
            notice = Notice(title: String(localized: "Bibliothèque en lecture seule"),
                            message: String(localized: "Sillon ne peut pas écrire sur le disque de la bibliothèque (disque protégé, plein, ou verrou abîmé). Cliquer sur « Réessayer » en haut de la fenêtre."))
            return true
        }
        notice = Notice(title: String(localized: "Bibliothèque en lecture seule"),
                        message: String(localized: "Elle est utilisée par « \(libraryHolder.deviceName) ». Pour la modifier sur ce Mac, cliquer sur « Prendre la main » en haut de la fenêtre."))
        return true
    }

    /// Avant de quitter ou d'éjecter un disque : le catalogue y est déposé et la main rendue.
    /// `volume` à `nil` : tous les disques branchés.
    func leaveLocations(under volume: URL?) {
        guard !isReadOnly else { return }
        let root = volume.map { $0.standardizedFileURL.path(percentEncoded: false) }.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        for (id, folder) in availableLocations where root.map({ folder.standardizedFileURL.path(percentEncoded: false).hasPrefix($0) }) ?? true {
            _ = try? relay.deposit(onto: folder, id: id)
            relay.release(in: folder)
        }
    }

    func declineRelay(_ offer: RelayOffer) {
        relayDeclined.insert(offer.id)
    }

    /// Garde la bibliothèque de ce Mac : elle remplace celle du disque, qui est mise de côté dans ses sauvegardes.
    func keepLocalLibrary(_ offer: RelayOffer) {
        run(String(localized: "Dépôt de la bibliothèque…")) { [relay] _ in
            try relay.deposit(onto: offer.folder, id: offer.locationID, replacing: true)
            return nil
        } failureTitle: {
            String(localized: "Dépôt impossible")
        }
    }

    /// Remplace le catalogue de ce Mac par celui du disque (une copie de l'actuel est gardée dans les sauvegardes).
    func adoptRelay(_ offer: RelayOffer) {
        run(String(localized: "Reprise de la bibliothèque…"), whileReadOnly: true) { [relay] _ in
            let deposit = try relay.adopt(from: offer.folder, id: offer.locationID)
            let tracks = deposit.trackCount, playlists = deposit.playlistCount
            return Notice(title: String(localized: "Bibliothèque reprise"),
                          message: (tracks == 1 ? String(localized: "1 morceau") : String(localized: "\(tracks) morceaux")) + ", "
                            + (playlists == 1 ? String(localized: "1 playlist ou dossier.") : String(localized: "\(playlists) playlists et dossiers.")))
        } failureTitle: {
            String(localized: "Reprise impossible")
        } completion: { [self] in
            // Comme après un import : ce qui jouait n'existe peut-être plus, et plus rien n'est annulable.
            player.stop()
            undoManager?.removeAllActions()
            artwork.removeAll()
            // Les différences, les analyses prioritaires et les platines désignaient des lignes de l'ancien catalogue.
            fileChanges = []
            analysisPriority = []
            mix.unloadAll()
            selection = .recentAlbums
        }
    }
}
