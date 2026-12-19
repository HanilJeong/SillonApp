import AppKit
import SwiftUI
import SillonCore

/// Une playlist intelligente en cours de création (`playlistID` à `nil`) ou de modification.
struct SmartEditor: Identifiable {
    let id = UUID()
    var playlistID: Playlist.ID?
    var parent: Playlist.ID?
    var name: String
    var rules: SmartRules
}

extension LibraryModel {
    // MARK: - Playlists intelligentes

    func newSmartPlaylist(in parent: Playlist.ID? = nil) {
        smartEditor = SmartEditor(playlistID: nil, parent: parent, name: String(localized: "Nouvelle playlist intelligente"),
                                  rules: SmartRules(conditions: [SmartCondition(.genre, .contains)]))
    }

    func editSmartPlaylist(_ id: Playlist.ID) {
        guard let summary = summaries[id], let rules = try? catalog.smartRules(of: id) else { return }
        smartEditor = SmartEditor(playlistID: id, parent: summary.parentID, name: summary.name, rules: rules)
    }

    func saveSmartPlaylist(_ editor: SmartEditor) {
        smartEditor = nil
        let trimmed = editor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? String(localized: "Nouvelle playlist intelligente") : trimmed
        do {
            if let id = editor.playlistID {
                // La photo prise avant le changement des règles couvre aussi le nom.
                let undo = try catalog.setSmartRules(editor.rules, of: id)
                if name != summaries[id]?.name { _ = try catalog.renamePlaylist(id, to: name) }
                registerUndo(String(localized: "Modifier les règles"), undo)
            } else {
                let created = try catalog.createSmartPlaylist(named: name, in: editor.parent, rules: editor.rules)
                registerUndo(String(localized: "Nouvelle playlist intelligente"), created.undo)
                selection = .playlist(created.id)
            }
            playlistsChanged()
        } catch {
            notice = Notice(title: String(localized: "Playlist intelligente impossible"), message: error.localizedDescription)
        }
    }

    // MARK: - Doublons

    /// Garde ce morceau et fusionne avec lui ses autres versions.
    func mergeDuplicates(keeping row: Int64) {
        guard let group = try? catalog.duplicateGroups().first(where: { $0.contains(row) }) else { return }
        merge([(row, group)])
    }

    /// Fusionne tous les groupes de doublons en gardant chaque fois la meilleure version.
    func mergeAllDuplicates() {
        guard let groups = try? catalog.duplicateGroups(), !groups.isEmpty else {
            notice = Notice(title: String(localized: "Aucun doublon"), message: String(localized: "Chaque morceau n'est présent qu'une fois."))
            return
        }
        merge(groups.map { ($0[0], $0) })
    }

    private func merge(_ choices: [(keep: Int64, group: [Int64])]) {
        let tracks = (try? catalog.tracks(rows: choices.flatMap(\.group))) ?? [:]
        let removed = choices.reduce(0) { $0 + $1.group.count - 1 }
        let alert = NSAlert()
        if choices.count == 1, let kept = tracks[choices[0].keep] {
            alert.messageText = String(localized: "Garder « \(Self.displayName(of: kept.track)) » et retirer ses \(removed) autres versions ?")
            alert.informativeText = String(localized: "Version gardée : \(Self.fileDescription(kept)).")
        } else {
            alert.messageText = String(localized: "Fusionner \(choices.count) groupes de doublons ?")
            alert.informativeText = String(localized: "Pour chaque morceau, la meilleure version est gardée (sans perte, puis meilleur débit binaire, puis la plus écoutée). \(removed) versions seront retirées.")
        }
        alert.informativeText += "\n\n" + String(localized: "La version gardée devient la version principale : elle prend la place des autres dans toutes les playlists, et leurs écoutes s'y ajoutent. Les autres versions quittent la bibliothèque et leurs fichiers vont dans le dossier Archive du disque.")
        alert.informativeText += "\n\n" + String(localized: "⚠️ Action irréversible : la fusion ne s'annule pas, même avec ⌘Z.")
        alert.alertStyle = .critical
        let mergeButton = alert.addButton(withTitle: String(localized: "Fusionner"))
        mergeButton.hasDestructiveAction = true
        mergeButton.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Annuler")).keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let folders = availableLocations
        run(String(localized: "Fusion des doublons…")) { [catalog] _ in
            var archived = 0, leftInPlace = 0
            for choice in choices {
                let report = try catalog.mergeDuplicates(keeping: choice.keep, removing: choice.group, folders: folders)
                archived += report.archived.count
                leftInPlace += report.leftInPlace.count
            }
            var message = String(localized: "\(removed) versions retirées, \(archived) fichiers placés dans l'archive.")
            if leftInPlace > 0 {
                message += " " + String(localized: "\(leftInPlace) fichiers sont restés en place : leur disque n'est pas branché.")
            }
            return Notice(title: String(localized: "Doublons fusionnés"), message: message)
        } failureTitle: {
            String(localized: "Fusion impossible")
        }
    }

    /// « AIFF, 1411 kbps », ou l'extension du fichier tant que le morceau n'est pas analysé.
    static func fileDescription(_ stored: StoredTrack) -> String {
        if let properties = stored.properties {
            return "\(properties.format), \(FileText.bitRate(properties.bitRate))"
        }
        return stored.file.map { ($0.path as NSString).pathExtension.uppercased() } ?? String(localized: "sans fichier")
    }
}

// MARK: - La fenêtre des règles

struct SmartRulesSheet: View {
    @State var editor: SmartEditor
    let save: (SmartEditor) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Nom", text: $editor.name)
                .font(.title3)
            HStack {
                Text("Correspond à")
                Picker("", selection: $editor.rules.match) {
                    Text("toutes les conditions").tag(SmartRules.Match.all)
                    Text("au moins une condition").tag(SmartRules.Match.any)
                }
                .labelsHidden()
                .fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($editor.rules.conditions.indices, id: \.self) { index in
                        HStack {
                            ConditionRow(condition: $editor.rules.conditions[index])
                            Spacer()
                            Button {
                                editor.rules.conditions.remove(at: index)
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help("Retirer cette condition")
                        }
                    }
                    Button {
                        editor.rules.conditions.append(SmartCondition(.genre, .contains))
                    } label: { Label("Ajouter une condition", systemImage: "plus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            .frame(minHeight: 120, maxHeight: 320)
            HStack {
                Toggle("Limiter à", isOn: Binding(
                    get: { editor.rules.limit != nil },
                    set: { editor.rules.limit = $0 ? 50 : nil }))
                TextField("", value: Binding(get: { editor.rules.limit ?? 50 }, set: { editor.rules.limit = max(1, $0) }),
                          format: .number)
                    .frame(width: 60)
                    .disabled(editor.rules.limit == nil)
                Text("morceaux, en gardant")
                Picker("", selection: $editor.rules.limitOrder) {
                    Text("les plus récemment ajoutés").tag(SmartRules.LimitOrder.recentlyAdded)
                    Text("les plus joués").tag(SmartRules.LimitOrder.mostPlayed)
                    Text("les plus récemment joués").tag(SmartRules.LimitOrder.recentlyPlayed)
                    Text("les mieux notés").tag(SmartRules.LimitOrder.highestRated)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(editor.rules.limit == nil)
            }
            Text("Le BPM, la tonalité, le format, le débit binaire et la qualité ne sont connus qu'une fois le morceau analysé.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Annuler", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("OK") { save(editor) }
                    .keyboardShortcut(.defaultAction).prominentButton()
            }
        }
        .padding(20)
        .frame(minWidth: 640)
    }
}

/// Une condition : le champ, l'opérateur, puis la valeur, dont la forme dépend du champ.
private struct ConditionRow: View {
    @Binding var condition: SmartCondition

    var body: some View {
        HStack {
            Picker("", selection: Binding(get: { condition.field }, set: { field in
                condition.field = field
                if !field.operators.contains(condition.op) { condition.op = field.operators[0] }
                if field == .key { condition.number = 21 }
                if field == .format { condition.text = "MP3" }
                if field.kind == .quality { condition.text = "" }
            })) {
                ForEach(SmartCondition.Field.allCases, id: \.self) { Text(Self.name(of: $0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Picker("", selection: $condition.op) {
                ForEach(condition.field.operators, id: \.self) { Text(Self.name(of: $0, for: condition.field)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            value
        }
    }

    @ViewBuilder private var value: some View {
        switch condition.field.kind {
        case .text where condition.field == .format:
            Picker("", selection: $condition.text) {
                ForEach(["MP3", "AAC", "ALAC", "AIFF", "WAV", "FLAC", "OGG", "OPUS", "AC3", "MP2", "WMA", "APE", "WV", "MPC", "DSF", "SHN", "SPC", "VGM", "NSF", "GBS", "GYM", "HES", "KSS", "AY", "SAP"], id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        case .text:
            TextField("", text: $condition.text)
                .frame(width: 180)
        case .number:
            numberField($condition.number)
            if condition.op == .between {
                Text("et")
                numberField($condition.number2)
            }
            Text(Self.unit(of: condition.field))
                .foregroundStyle(.secondary)
        case .date:
            numberField($condition.number)
            Text("jours").foregroundStyle(.secondary)
        case .key:
            Picker("", selection: Binding(get: { Int(condition.number) }, set: { condition.number = Double($0) })) {
                // Dans l'ordre de la roue Camelot.
                ForEach(Self.keysInWheelOrder, id: \.index) { key in
                    Text("\(key.camelot) · \(key.classic)").tag(key.index)
                }
            }
            .labelsHidden()
            .fixedSize()
        case .quality:
            Picker("", selection: $condition.text) {
                Text("n'importe quel défaut").tag("")
                ForEach(QualityReport.Issue.allCases, id: \.self) { Text(QualityText.label($0)).tag($0.rawValue) }
            }
            .labelsHidden()
            .fixedSize()
        case .flag:
            // « Aimé ♥ : oui / non » : rien de plus à donner.
            EmptyView()
        }
    }

    /// Un nombre ; la durée se tape en minutes mais se range en secondes.
    private func numberField(_ value: Binding<Double>) -> some View {
        let factor: Double = condition.field == .duration ? 60 : 1
        return TextField("", value: Binding(get: { value.wrappedValue / factor }, set: { value.wrappedValue = $0 * factor }),
                         format: .number)
            .frame(width: 70)
    }

    private static let keysInWheelOrder = (0..<24).compactMap(MusicalKey.init(index:))
        .sorted { ($0.camelotNumber, $0.isMinor ? 0 : 1) < ($1.camelotNumber, $1.isMinor ? 0 : 1) }

    static func name(of field: SmartCondition.Field) -> String {
        switch field {
        case .title: String(localized: "Titre")
        case .artist: String(localized: "Artiste")
        case .album: String(localized: "Album")
        case .genre: String(localized: "Genre")
        case .comments: String(localized: "Commentaires")
        case .year: String(localized: "Année")
        case .bpm: String(localized: "BPM")
        case .key: String(localized: "Tonalité")
        case .rating: String(localized: "Note")
        case .playCount: String(localized: "Écoutes")
        case .dateAdded: String(localized: "Date d'ajout")
        case .lastPlayed: String(localized: "Dernière écoute")
        case .duration: String(localized: "Durée")
        case .format: String(localized: "Format")
        case .bitRate: String(localized: "Débit binaire")
        case .quality: String(localized: "Qualité audio")
        case .label: String(localized: "Label")
        case .catalogNumber: String(localized: "N° de catalogue")
        case .country: String(localized: "Pays")
        case .remixer: String(localized: "Remixeur")
        case .featuring: String(localized: "Invités")
        case .mixName: String(localized: "Version")
        case .sampleRate: String(localized: "Fréquence d'échantillonnage")
        case .bitDepth: String(localized: "Profondeur de bits")
        case .composer: String(localized: "Compositeur")
        case .grouping: String(localized: "Regroupement")
        case .loved: String(localized: "Aimé ♥")
        }
    }

    static func name(of op: SmartCondition.Operator, for field: SmartCondition.Field) -> String {
        if field.kind == .flag { return op == .isNot ? String(localized: "non") : String(localized: "oui") }
        return switch op {
        case .contains: String(localized: "contient")
        case .doesNotContain: String(localized: "ne contient pas")
        case .is: String(localized: "est")
        case .isNot: String(localized: "n'est pas")
        case .startsWith: String(localized: "commence par")
        case .greaterThan: String(localized: "est supérieur à")
        case .lessThan: String(localized: "est inférieur à")
        case .between: String(localized: "est entre")
        case .inLast: String(localized: "dans les derniers")
        case .notInLast: String(localized: "pas dans les derniers")
        case .compatibleWith: String(localized: "est compatible avec")
        case .hasIssue: String(localized: "a le défaut")
        case .hasNoIssue: String(localized: "n'a pas le défaut")
        }
    }

    static func unit(of field: SmartCondition.Field) -> String {
        switch field {
        case .rating: String(localized: "étoiles")
        case .duration: String(localized: "minutes")
        case .bitRate: String(localized: "kbps")
        case .bpm: String(localized: "BPM")
        default: ""
        }
    }
}
