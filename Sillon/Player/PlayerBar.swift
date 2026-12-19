import SwiftUI
import SillonCore

/// La barre du lecteur : le morceau en cours, les commandes, la position et le volume.
struct PlayerBar: View {
    @Bindable var player: PlayerModel
    @Bindable var mix: MixModel
    /// La position choisie pendant qu'on fait glisser le curseur.
    @State private var draggedPosition: Double?
    @State private var isShowingQueue = false

    var body: some View {
        HStack(spacing: 16) {
            nowPlaying
                // Se réduit dans une fenêtre étroite (jusqu'à la pochette seule) plutôt que de pousser la barre hors de la fenêtre.
                .frame(minWidth: Theme.playerCoverSize, idealWidth: 250, maxWidth: 250, alignment: .leading)
                .contextMenu {
                    if player.current != nil {
                        Toggle("Arrêter après ce morceau", isOn: Binding(get: { player.stopAfter.isArmed },
                                                                        set: { _ in player.toggleStopAfterCurrent() }))
                    }
                }
            transport
            scrubber
            volume
            Button {
                player.isEqualizerShown.toggle()
            } label: {
                Label("Égaliseur", systemImage: "slider.vertical.3")
                    .foregroundStyle(player.isEqualizerShown || !player.isEqualizerFlat ? Theme.accent : Color.secondary)
            }
            .help(player.isEqualizerShown ? "Masquer l'égaliseur" : (player.isEqualizerFlat ? "Égaliseur" : "Égaliseur (actif)"))
            Button {
                mix.isShown.toggle()
            } label: {
                Label("Table de mixage", systemImage: "dial.medium")
                    .foregroundStyle(mix.isShown ? Theme.accent : Color.secondary)
            }
            .help(mix.isShown ? "Masquer la table de mixage" : "Afficher la table de mixage")
            Button {
                isShowingQueue.toggle()
            } label: {
                Label("À suivre", systemImage: "list.bullet")
            }
            .popover(isPresented: $isShowingQueue, arrowEdge: .top) {
                QueueList(player: player).themedSheet()
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var nowPlaying: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: Theme.playerCoverCornerRadius)
                .fill(.quaternary)
                .overlay {
                    if let cover = player.cover {
                        Image(nsImage: cover)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "music.note")
                            .foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.playerCoverCornerRadius))
                .frame(width: Theme.playerCoverSize, height: Theme.playerCoverSize)
                .contentShape(Rectangle())
                .onTapGesture { if let row = player.currentRow { player.library?.showAlbum(containing: row) } }
                .linkCursor(player.current != nil)
                .help(player.current == nil ? "" : String(localized: "Aller à l'album"))
            if let track = player.current {
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                    Text([track.artist, track.album].compactMap(\.self).joined(separator: " — "))
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .lineLimit(1)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { player.previous() } label: { Label("Précédent", systemImage: "backward.fill") }
            Button { player.togglePlayPause() } label: {
                Label(player.isPlaying ? "Pause" : "Lecture", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 24)
            }
            Button { player.next() } label: { Label("Suivant", systemImage: "forward.fill") }
            Button { player.isShuffled.toggle() } label: {
                Label("Aléatoire", systemImage: "shuffle")
                    .foregroundStyle(player.isShuffled ? Theme.accent : Color.secondary)
            }
            .help(player.isShuffled ? "Désactiver la lecture aléatoire" : "Activer la lecture aléatoire")
            Button { player.cycleRepeatMode() } label: {
                Label("Répéter", systemImage: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? Color.secondary : Theme.accent)
            }
            .help(Self.repeatHelp(player.repeatMode))
        }
        .disabled(player.current == nil)
    }

    private var scrubber: some View {
        // L'horloge ne tourne que pendant la lecture : en pause, la barre ne redessine rien.
        TimelineView(.animation(minimumInterval: 0.5, paused: !player.isPlaying)) { _ in
            let _ = player.positionVersion
            let duration = player.duration
            let position = draggedPosition ?? player.position
            HStack(spacing: 8) {
                Self.timeLabel(Self.timeText(position), widest: Self.timeText(duration), alignment: .trailing)
                if let waveform = player.waveform, duration > 0 {
                    WaveformScrubber(waveform: waveform, progress: position / duration) { fraction, isDone in
                        draggedPosition = fraction * duration
                        if isDone {
                            player.seek(to: fraction * duration)
                            draggedPosition = nil
                        }
                    }
                } else {
                    Slider(value: Binding(get: { position }, set: { draggedPosition = $0 }), in: 0...max(duration, 1)) { isEditing in
                        if !isEditing, let draggedPosition {
                            player.seek(to: draggedPosition)
                            self.draggedPosition = nil
                        }
                    }
                    .controlSize(.small)
                }
                Self.timeLabel("-" + Self.timeText(duration - position), widest: "-" + Self.timeText(duration), alignment: .leading)
            }
            .monospacedDigit()
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .disabled(player.current == nil)
    }

    private var volume: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
            Slider(value: $player.volume, in: 0...1)
                .controlSize(.small)
                .frame(width: 80)
        }
    }

    static func repeatHelp(_ mode: RepeatMode) -> LocalizedStringKey {
        switch mode {
        case .off: "Tout répéter"
        case .all: "Répéter le morceau"
        case .one: "Ne plus répéter"
        }
    }

    /// Un temps qui garde la largeur du plus long temps du morceau. Sans cela, la barre change de largeur
    /// dès qu'un temps gagne ou perd un chiffre (9:59 → 10:00, 59:59 → 1:00:00).
    static func timeLabel(_ text: String, widest: String, alignment: Alignment) -> some View {
        Text(widest)
            .hidden()
            .overlay(alignment: alignment) { Text(text).fixedSize() }
    }

    static func timeText(_ time: TimeInterval) -> String {
        let seconds = max(Int(time), 0)
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// La suite de la file d'attente. Un clic sur un morceau y saute directement.
private struct QueueList: View {
    let player: PlayerModel
    @State private var tracks: [Track] = []
    /// Le moment du dernier saut : le second clic d'un double-clic tomberait sur la ligne qui vient de remonter.
    @State private var jumpedAt = Date.distantPast
    /// On n'affiche que le début de la file : elle peut contenir toute la bibliothèque.
    private static let limit = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("À suivre")
                    .font(.headline)
                Spacer()
                Button("Tout retirer") { player.removeUpcoming() }
                    .disabled(tracks.isEmpty)
            }
            .padding(12)
            Divider()
            if tracks.isEmpty {
                Text("Rien à suivre")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { offset, track in
                        // Pas un bouton : il garderait le clic pour lui et la ligne ne se glisserait plus.
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title)
                            Text(track.artist ?? "")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard Date().timeIntervalSince(jumpedAt) > NSEvent.doubleClickInterval else { return }
                            jumpedAt = Date()
                            player.jump(toUpcoming: offset)
                        }
                        .contextMenu {
                            Button("Retirer") { player.removeUpcoming(at: IndexSet(integer: offset)) }
                        }
                    }
                    .onMove { player.moveUpcoming(from: $0, to: $1) }
                    .onDelete { player.removeUpcoming(at: $0) }
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 320, height: 380)
        // La file change, ou ses morceaux (titre, artiste modifiés, annulés ou rétablis : manche 5, tour 1049).
        .task(id: Key(queue: player.queue, content: player.library?.contentVersion ?? 0)) {
            tracks = player.upcoming(limit: Self.limit)
        }
    }

    private struct Key: Equatable {
        var queue: PlayQueue
        var content: Int
    }
}
