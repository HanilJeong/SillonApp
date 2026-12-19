import SwiftUI
import SillonCore

/// Le panneau du mini mix, au-dessus du lecteur : platine A, table de mixage, platine B.
struct MiniMixPanel: View {
    @Bindable var mix: MixModel

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            MixDeckView(mix: mix, deck: mix.deck(.a))
            Divider()
            mixer
            Divider()
            MixDeckView(mix: mix, deck: mix.deck(.b))
        }
        .frame(height: 372)
        .background(Theme.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var mixer: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Table de mixage").font(.headline)
                Spacer()
                Button {
                    mix.isShown = false
                } label: {
                    Label("Fermer la table de mixage", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            HStack(spacing: 18) {
                ForEach(mix.decks) { deck in
                    VStack(spacing: 6) {
                        Knob(label: "GAIN \(deck.label)", position: Binding(get: { deck.trim }, set: { deck.trim = $0 }), kind: .trim)
                        HStack(spacing: 4) {
                            VerticalFader(value: Binding(get: { deck.fader }, set: { deck.fader = $0 }))
                                .accessibilityLabel(Text("Volume \(deck.label)"))
                            LevelMeter(deck: deck)
                                .frame(width: 8, height: 110)
                                .accessibilityLabel(Text("Niveau \(deck.label)"))
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Text("A").font(.caption.weight(.semibold))
                    Crossfader(value: $mix.crossfader)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { mix.crossfader = 0 })
                    Text("B").font(.caption.weight(.semibold))
                }
                Text("Crossfader").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 190)
    }
}

/// Une platine : le morceau, sa forme d'onde, le transport, le tempo et l'égaliseur.
private struct MixDeckView: View {
    let mix: MixModel
    @Bindable var deck: MixDeck
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            waveform
            zoom
            transport
            loopTools
            HStack(alignment: .top, spacing: 14) {
                ForEach(EQBand.allCases, id: \.self) { band in
                    Knob(label: band.label, position: $deck.eqPositions[band.rawValue])
                }
                Divider().frame(height: 70)
                Knob(label: "DELAY", position: $deck.delayAmount, kind: .amount)
                Knob(label: "REVERB", position: $deck.reverbAmount, kind: .amount)
                Spacer(minLength: 0)
                gridTools
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(isTargeted ? Theme.accent.opacity(0.12) : .clear)
        .dropDestination(for: String.self) { items, _ in
            guard let row = items.lazy.compactMap({ $0.hasPrefix(DragPayload.tracks) ? Int64($0.dropFirst(DragPayload.tracks.count)) : nil }).first
            else { return false }
            mix.load(row, on: deck.side)
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(deck.label)
                .font(.title2.weight(.bold))
                .foregroundStyle(deck.isPlaying ? Theme.accent : .secondary)
                .frame(width: 22)
            RoundedRectangle(cornerRadius: 4)
                .fill(.quaternary)
                .overlay {
                    if let cover = deck.cover {
                        Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "music.note").foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(deck.track?.title ?? String(localized: "Glisser un morceau ici"))
                    .fontWeight(.medium).lineLimit(1)
                // Un morceau chargé sans artiste laisse la ligne vide : la consigne ne vaut que pour une platine vide.
                Text(deck.track.map { $0.artist ?? "" } ?? String(localized: "ou clic droit → Charger sur la platine \(deck.label)"))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(deck.currentBPM.map { Self.bpmText($0 * (1 + deck.bend)) } ?? "— BPM")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                Text(Self.tempoText(deck.tempo) + (deck.bpm.map { " · " + String(localized: "origine \(Self.bpmText($0))") } ?? ""))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private var waveform: some View {
        MixDeckProgress(mix: mix, deck: deck)
            .frame(height: 22)
            .disabled(deck.track == nil)
    }

    /// La forme d'onde zoomée sur quelques mesures, la tête de lecture au milieu, avec la grille des temps.
    private var zoom: some View {
        MixDeckZoom(mix: mix, deck: deck)
            .frame(height: 92)
            .overlay(alignment: .topLeading) {
                Menu("\(mix.zoomBars) mesures") {
                    ForEach(MixModel.zoomChoices, id: \.self) { bars in
                        Button("\(bars) mesures") { mix.zoomBars = bars }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.caption)
                .fixedSize()
                .padding(.horizontal, 3)
                .background(Color.black.opacity(0.6))
                .padding(2)
                .help("Combien de mesures montre la forme d'onde zoomée")
            }
    }

    /// Recaler la grille à l'oreille : la décaler, ou dire où tombe le premier temps de la mesure.
    private var gridTools: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Text("Grille rythmique").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Button { mix.shiftGrid(deck, by: -0.01) } label: { Image(systemName: "chevron.left") }
                    .help("Décaler la grille rythmique de 10 ms plus tôt")
                    .accessibilityLabel("Grille plus tôt")
                Button { mix.shiftGrid(deck, by: 0.01) } label: { Image(systemName: "chevron.right") }
                    .help("Décaler la grille rythmique de 10 ms plus tard")
                    .accessibilityLabel("Grille plus tard")
            }
            Button("Premier temps ici") { mix.setDownbeatHere(deck) }
                .help("Le premier temps d'une mesure tombe là où joue la platine (le trait du milieu)")
        }
        .controlSize(.small)
        .disabled(deck.track == nil || deck.bpm == nil)
    }

    /// Les boucles : une longueur en temps, ÷2 et ×2 sur la boucle en cours, et la sortie. Sans grille des temps, rien à caler.
    private var loopTools: some View {
        HStack(spacing: 4) {
            Text("Boucle").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(MixModel.loopChoices, id: \.self) { beats in
                Toggle(isOn: Binding(get: { deck.loop != nil && deck.loopBeats == Double(beats) },
                                     set: { _ in mix.setLoop(deck, beats: Double(beats)) })) {
                    Text(verbatim: "\(beats)").monospacedDigit().frame(minWidth: 14)
                }
                .toggleButton()
                .help("Boucle de \(beats) temps, à partir du temps le plus proche. Rappuyer pour en sortir.")
            }
            Divider().frame(height: 14)
            Button { mix.scaleLoop(deck, by: 0.5) } label: { Text(verbatim: "÷2") }
                .help("Raccourcir la boucle de moitié, en gardant son début")
                .accessibilityLabel("Boucle deux fois plus courte")
                .disabled(deck.loop == nil)
            Button { mix.scaleLoop(deck, by: 2) } label: { Text(verbatim: "×2") }
                .help("Allonger la boucle du double, en gardant son début")
                .accessibilityLabel("Boucle deux fois plus longue")
                .disabled(deck.loop == nil)
            Button("Sortir") { mix.exitLoop(deck) }
                .help("Sortir de la boucle : la lecture continue au-delà")
                .disabled(deck.loop == nil)
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .disabled(deck.track == nil || deck.beats == nil)
    }

    private var transport: some View {
        HStack(spacing: 10) {
            HoldButton(help: "Cue : retour au point de repère. À l'arrêt, maintenir pour écouter, relâcher pour revenir.") {
                Text("Cue").font(.callout.weight(.medium)).frame(width: 34, height: 20)
            } action: { $0 ? mix.cuePressed(deck) : mix.cueReleased(deck) }
            // Dessiné comme Cue (un bouton système paraissait éteint à côté) ; allumé pendant la lecture.
            Button {
                mix.togglePlay(deck)
            } label: {
                Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill")
                    .font(.callout)
                    .foregroundStyle(deck.isPlaying ? Theme.accent : Color.primary)
                    .frame(width: 34, height: 20)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(deck.isPlaying ? 0.25 : 0.12)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(deck.isPlaying ? "Pause" : "Lecture")
            .accessibilityLabel(deck.isPlaying ? "Pause" : "Lecture")
            Divider().frame(height: 18)
            HoldButton(help: "Ralentir temporairement (maintenir) pour recaler les temps") {
                Image(systemName: "backward.fill").font(.caption).frame(width: 22, height: 20)
            } action: { mix.bend(deck, $0 ? -1 : 0) }
            HoldButton(help: "Accélérer temporairement (maintenir) pour recaler les temps") {
                Image(systemName: "forward.fill").font(.caption).frame(width: 22, height: 20)
            } action: { mix.bend(deck, $0 ? 1 : 0) }
            Slider(value: Binding(get: { deck.tempo }, set: { mix.setTempo($0, of: deck) }),
                   in: -deck.range.rawValue...deck.range.rawValue)
                .controlSize(.small)
                .simultaneousGesture(TapGesture(count: 2).onEnded { mix.setTempo(0, of: deck) })
                .help("Tempo (double-clic : retour à 0 %)")
                .accessibilityLabel(Text("Tempo \(deck.label)"))
            Menu(deck.range.label) {
                ForEach(TempoRange.allCases) { range in
                    Button(range.label) { mix.setRange(range, of: deck) }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Plage du tempo")
            Toggle("Sync", isOn: Binding(get: { deck.isSynced }, set: { _ in mix.toggleSync(deck) }))
                .toggleButton()
                .help("Caler le tempo sur celui de l'autre platine, et le suivre")
        }
        .disabled(deck.track == nil)
    }

    static func bpmText(_ bpm: Double) -> String {
        bpm.formatted(.number.precision(.fractionLength(2))) + " BPM"
    }

    static func tempoText(_ tempo: Double) -> String {
        (tempo * 100).formatted(.number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false))) + " %"
    }
}
