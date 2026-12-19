import SillonCore
import SwiftUI

/// « Nettoyer les tags » : une recette (une suite d'actions) à gauche, l'aperçu avant / après au centre.
/// La fenêtre agit sur la sélection au moment où elle s'ouvre ; rien ne change avant « Appliquer ».
struct TagCleanupWindow: View {
    static let id = "tagCleanup"
    let model: LibraryModel

    /// Une action de la recette en cours, avec une identité pour la liste.
    private struct Step: Identifiable, Equatable {
        let id = UUID()
        var action: CleanupAction
    }

    /// Un morceau qui change, pour l'aperçu.
    private struct Change: Identifiable {
        let row: Int64
        let before: Track
        let after: Track
        var id: Int64 { row }
    }

    @State private var rows: [Int64] = []
    @State private var tracks: [Int64: Track] = [:]
    @State private var steps: [Step] = []
    @State private var selectedStep: Step.ID?
    @State private var saved: [CleanupRecipe] = []
    @State private var recipeID: UUID?
    @State private var recipeName = ""
    @State private var changes: [Change] = []
    /// Monte à chaque nouvelle sélection ; avec les actions, il identifie l'aperçu en cours de calcul.
    @State private var selectionGeneration = 0
    /// La recette dont `changes` est le résultat : « Appliquer » n'utilise que celle-là.
    @State private var previewedRecipe: CleanupRecipe?
    @State private var isComputing = true
    @State private var failure: String?
    @State private var isConfirmingDelete = false

    private struct PreviewKey: Equatable {
        let actions: [CleanupAction]
        let selection: Int
    }

    /// L'aperçu montre les premiers morceaux seulement ; « Appliquer » traite tous ceux qui changent.
    private static let previewLimit = 200

    private var recipe: CleanupRecipe {
        CleanupRecipe(id: recipeID ?? UUID(), name: recipeName.isEmpty ? String(localized: "Sans nom") : recipeName, actions: steps.map(\.action))
    }

    var body: some View {
        HStack(spacing: 0) {
            recipePane
                .frame(width: 320)
            Divider()
            previewPane
        }
        .frame(minWidth: 860, minHeight: 520)
        .background(Color(nsColor: Theme.panel))
        // Cette fenêtre a son propre gestionnaire d'annulation : ⌘Z et ⇧⌘Z suivent celui de la bibliothèque,
        // pour qu'un nettoyage appliqué s'annule sans repasser par la fenêtre principale.
        .background {
            Group {
                Button("") { model.undoManager?.undo() }.keyboardShortcut("z")
                Button("") { model.undoManager?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .onChange(of: model.cleanupWindowRequests, initial: true) { loadSelection() }
        // Un morceau changé ailleurs (⌘Z, fenêtre d'infos) : l'aperçu repart des infos à jour.
        .onChange(of: model.contentVersion) { loadSelection() }
        .onAppear { reloadSaved() }
        .task(id: PreviewKey(actions: steps.map(\.action), selection: selectionGeneration)) { await refreshPreview() }
    }

    // MARK: - Recette

    private var recipePane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recette").font(.headline)
            HStack {
                Menu("Recettes enregistrées") {
                    if saved.isEmpty { Text("Aucune recette enregistrée") }
                    ForEach(saved) { item in
                        Button(item.name) { load(item) }
                    }
                }
                .disabled(saved.isEmpty)
                Button("Nouvelle") { newRecipe() }
            }
            ScrollViewReader { proxy in
            List(selection: $selectedStep) {
                ForEach($steps) { $step in
                    HStack(spacing: 4) {
                        if !step.action.isValid {
                            Image(systemName: "exclamationmark.triangle")
                                .help("Réglages à compléter : l'aperçu saute cette action et « Appliquer » attend qu'ils le soient.")
                        }
                        Text(step.action.name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .tag(step.id)
                }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { steps.remove(atOffsets: $0) }
            }
            // Une action ajoutée ou déplacée reste visible dans la liste (manche 5, tour 885).
            .onChange(of: selectedIndex) {
                guard let id = selectedStep else { return }
                // Après que le cadre des réglages a pris sa place et réduit la liste.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
            }
            }
            .frame(minHeight: 120)
            .overlay { if steps.isEmpty { Text("Ajouter une action pour commencer.").foregroundStyle(.secondary) } }
            HStack {
                Menu("Ajouter une action") {
                    ForEach(Self.templates, id: \.title) { template in
                        Button(template.title) { add(template.action) }
                    }
                }
                Spacer()
                Button { move(by: -1) } label: { Image(systemName: "arrow.up") }
                    .disabled(selectedIndex == nil || selectedIndex == 0)
                    .help("Monter l'action")
                Button { move(by: 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(selectedIndex == nil || selectedIndex == steps.count - 1)
                    .help("Descendre l'action")
                Button { removeSelected() } label: { Image(systemName: "minus") }
                    .disabled(selectedIndex == nil)
                    .help("Retirer l'action")
            }
            if let index = selectedIndex {
                GroupBox("Réglages") { settings(of: index).frame(maxWidth: .infinity, alignment: .leading).padding(4) }
            }
            Divider()
            TextField("Nom de la recette", text: $recipeName)
            HStack {
                Button("Enregistrer") { save() }
                    .disabled(recipeName.trimmingCharacters(in: .whitespaces).isEmpty || steps.isEmpty)
                Button("Supprimer…") { isConfirmingDelete = true }
                    .disabled(recipeID == nil)
            }
            // Supprimer une recette ne s'annule pas par ⌘Z : on demande d'abord (manche 5, tour 917).
            .confirmationDialog("Supprimer la recette « \(saved.first { $0.id == recipeID }?.name ?? recipeName) » ?",
                                isPresented: $isConfirmingDelete) {
                Button("Supprimer", role: .destructive) { deleteSaved() }
            } message: {
                Text("Elle disparaît de la liste des recettes enregistrées. Les morceaux déjà nettoyés ne changent pas.")
            }
            if let failure { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(16)
    }

    /// Les actions proposées, avec des réglages de départ.
    private static let templates: [(title: String, action: CleanupAction)] = [
        (String(localized: "Sortir les invités (feat.)"), .extractFeaturing),
        (String(localized: "Sortir le remixeur"), .extractRemixer),
        (String(localized: "Sortir la version (Extended Mix…)"), .extractMixName),
        (String(localized: "Majuscule à chaque mot"), .titleCase(fields: [.title, .artist, .album])),
        (String(localized: "Espaces en double et autour"), .trimSpaces),
        (String(localized: "Adresses web et pubs"), .removeAds),
        (String(localized: "Regrouper des genres"), .mergeGenres(renames: [])),
        (String(localized: "Chercher / remplacer"), .replace(field: .title, find: "", with: "", isRegex: false, caseSensitive: false)),
    ]

    private var selectedIndex: Int? { steps.firstIndex { $0.id == selectedStep } }

    private func add(_ action: CleanupAction) {
        let step = Step(action: action)
        steps.append(step)
        selectedStep = step.id
    }

    private func move(by offset: Int) {
        guard let index = selectedIndex, steps.indices.contains(index + offset) else { return }
        steps.swapAt(index, index + offset)
    }

    private func removeSelected() {
        guard let index = selectedIndex else { return }
        steps.remove(at: index)
        selectedStep = nil
    }

    // MARK: - Réglages d'une action

    @ViewBuilder
    private func settings(of index: Int) -> some View {
        switch steps[index].action {
        case .titleCase(let fields):
            VStack(alignment: .leading, spacing: 4) {
                ForEach([CleanupField.title, .artist, .albumArtist, .album, .genre, .comments, .label], id: \.self) { field in
                    Toggle(field.name, isOn: Binding(
                        get: { fields.contains(field) },
                        set: { on in
                            var chosen = fields.filter { $0 != field }
                            if on { chosen.append(field) }
                            steps[index].action = .titleCase(fields: chosen)
                        }))
                }
            }
        case .mergeGenres(let renames):
            VStack(alignment: .leading, spacing: 4) {
                Text("Une règle par ligne : ancien → nouveau. Sans nouveau nom, le genre est retiré.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GenreRulesEditor(renames: renames) { steps[index].action = .mergeGenres(renames: $0) }
                    .id(steps[index].id)
            }
        case .replace:
            let spec = Binding<ReplaceSpec>(get: { ReplaceSpec(steps[index].action) }, set: { steps[index].action = $0.action })
            VStack(alignment: .leading, spacing: 6) {
                Picker("Champ", selection: spec.field) {
                    ForEach(CleanupField.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                TextField("Chercher", text: spec.find)
                TextField("Remplacer par", text: spec.with)
                Toggle("Expression régulière", isOn: spec.isRegex)
                Toggle("Respecter la casse", isOn: spec.caseSensitive)
                if spec.wrappedValue.isRegex, !steps[index].action.isValid, !spec.wrappedValue.find.isEmpty {
                    Text("Expression invalide.").foregroundStyle(.red)
                }
            }
        default:
            Text("Cette action n'a pas de réglage.").foregroundStyle(.secondary)
        }
    }

    /// Les réglages d'« Chercher / remplacer », en un seul bloc modifiable.
    private struct ReplaceSpec {
        var field: CleanupField = .title
        var find = ""
        var with = ""
        var isRegex = false
        var caseSensitive = false

        init(_ action: CleanupAction) {
            if case .replace(let field, let find, let with, let isRegex, let caseSensitive) = action {
                self.field = field; self.find = find; self.with = with; self.isRegex = isRegex; self.caseSensitive = caseSensitive
            }
        }

        var action: CleanupAction { .replace(field: field, find: find, with: with, isRegex: isRegex, caseSensitive: caseSensitive) }
    }

    /// La table des genres, en texte : une règle « ancien → nouveau » par ligne.
    private struct GenreRulesEditor: View {
        let onChange: ([GenreRename]) -> Void
        @State private var text: String

        init(renames: [GenreRename], onChange: @escaping ([GenreRename]) -> Void) {
            self.onChange = onChange
            _text = State(initialValue: renames.map { "\($0.from) → \($0.to)" }.joined(separator: "\n"))
        }

        var body: some View {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(height: 90)
                .border(Color.secondary.opacity(0.4))
                .onChange(of: text) { onChange(Self.parse(text)) }
        }

        static func parse(_ text: String) -> [GenreRename] {
            text.components(separatedBy: .newlines).compactMap { line in
                guard let split = line.range(of: "→") ?? line.range(of: "=>") else { return nil }
                let from = line[..<split.lowerBound].trimmingCharacters(in: .whitespaces)
                guard !from.isEmpty else { return nil }
                return GenreRename(from: from, to: line[split.upperBound...].trimmingCharacters(in: .whitespaces))
            }
        }
    }

    // MARK: - Aperçu

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Aperçu").font(.headline)
            if rows.isEmpty {
                ContentUnavailableView("Aucun morceau sélectionné", systemImage: "music.note")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if changes.isEmpty {
                ContentUnavailableView(steps.isEmpty ? "Ajouter des actions pour voir ce qui changerait" : "Rien ne change sur ces morceaux",
                                       systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(changes.prefix(Self.previewLimit)) { change in ChangeBox(before: change.before, after: change.after) }
                        if changes.count > Self.previewLimit {
                            Text("… et \(changes.count - Self.previewLimit) autres morceaux, traités de la même façon.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Theme.contentBackground)
                .border(Color.secondary.opacity(0.4))
            }
            HStack {
                if steps.contains(where: { !$0.action.isValid }) {
                    Text("Une action est à compléter avant d'appliquer.").foregroundStyle(.red)
                } else if changes.isEmpty {
                    Text("^[\(rows.count) morceau](inflect: true)").foregroundStyle(.secondary)
                } else {
                    Text("\(changes.count) à modifier sur \(rows.count)").foregroundStyle(.secondary)
                }
                Spacer()
                Button(changes.count == 1 ? String(localized: "Appliquer à ce morceau") : String(localized: "Appliquer à \(changes.count) morceaux")) { apply() }
                    .prominentButton()
                    .disabled(changes.isEmpty || isComputing || steps.contains(where: { !$0.action.isValid }) || previewedRecipe == nil || model.isReadOnly)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
    }

    /// Un morceau : pour chaque champ qui change, la valeur d'avant (barrée) et celle d'après (en gras).
    private struct ChangeBox: View {
        let before: Track
        let after: Track

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(before.title).font(.subheadline.weight(.semibold))
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    ForEach(CleanupField.allCases.filter { $0.value(of: before) != $0.value(of: after) }, id: \.self) { field in
                        GridRow {
                            Text(field.name).foregroundStyle(.secondary)
                            Text(Self.shown(field.value(of: before))).strikethrough().foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            Text(Self.shown(field.value(of: after))).fontWeight(.semibold)
                        }
                    }
                }
                .textSelection(.enabled)
            }
            .padding(.bottom, 6)
            Divider()
        }

        private static func shown(_ text: String?) -> String {
            guard let text, !text.isEmpty else { return String(localized: "(vide)") }
            return text.replacingOccurrences(of: "\n", with: " ⏎ ")
        }
    }

    // MARK: - Chargement, aperçu, enregistrement

    private func loadSelection() {
        rows = model.cleanupRows
        tracks = ((try? model.catalog.tracks(rows: rows)) ?? [:]).mapValues(\.track)
        changes = []
        previewedRecipe = nil
        isComputing = true
        selectionGeneration += 1
    }

    /// Lancé par `.task(id:)`, qui annule le calcul précédent dès que la sélection ou la recette change.
    private func refreshPreview() async {
        isComputing = true
        let recipe = recipe
        let tracks = tracks
        let order = Dictionary(rows.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let found = await Task.detached(priority: .userInitiated) {
            recipe.changes(in: tracks)
                .map { Change(row: $0.key, before: $0.value.before, after: $0.value.after) }
                .sorted { (order[$0.row] ?? 0) < (order[$1.row] ?? 0) }
        }.value
        guard !Task.isCancelled else { return }
        changes = found
        previewedRecipe = recipe
        isComputing = false
    }

    private func apply() {
        // Exactement la recette et les morceaux de l'aperçu affiché.
        guard !isComputing, var applied = previewedRecipe else { return }
        applied.name = recipe.name
        model.applyCleanup(applied, to: changes.map(\.row))
        loadSelection()
    }

    private func reloadSaved() { saved = (try? model.catalog.cleanupRecipes()) ?? [] }

    private func load(_ item: CleanupRecipe) {
        steps = item.actions.map { Step(action: $0) }
        recipeID = item.id
        recipeName = item.name
        selectedStep = nil
        failure = nil
    }

    private func newRecipe() {
        steps = []
        recipeID = nil
        recipeName = ""
        selectedStep = nil
        failure = nil
    }

    private func save() {
        var item = recipe
        item.name = recipeName.trimmingCharacters(in: .whitespaces)
        do {
            try model.catalog.saveCleanupRecipe(item)
            recipeID = item.id
            failure = nil
            reloadSaved()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func deleteSaved() {
        guard let recipeID else { return }
        do {
            try model.catalog.deleteCleanupRecipe(id: recipeID)
            newRecipe()
            reloadSaved()
        } catch {
            failure = error.localizedDescription
        }
    }
}
