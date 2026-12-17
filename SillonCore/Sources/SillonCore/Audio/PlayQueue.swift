import Foundation

/// Ce qui se passe au bout d'un morceau ou de la file.
public enum RepeatMode: String, Sendable, CaseIterable {
    case off, all, one
}

/// La file d'attente de lecture : les morceaux à jouer, dans l'ordre, et celui en cours.
///
/// Les morceaux sont désignés par leur numéro de ligne dans le catalogue.
public struct PlayQueue: Equatable, Sendable {
    public private(set) var items: [Int64] = []
    /// La place du morceau en cours dans `items`, `nil` si la file est vide ou terminée.
    public private(set) var index: Int?

    /// Les morceaux à venir sont mélangés.
    public private(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off
    /// L'ordre d'origine des morceaux, gardé tant que la file est mélangée pour pouvoir le rétablir.
    private var originalItems: [Int64] = []

    public init() {}

    public var current: Int64? {
        index.map { items[$0] }
    }

    /// Les morceaux qui viennent après celui en cours.
    public var upcoming: ArraySlice<Int64> {
        index.map { items[($0 + 1)...] } ?? []
    }

    /// Remplace la file par `items` et se place sur le morceau `index`.
    /// Mélangée, la file commence par le morceau choisi puis joue tout le reste au hasard.
    public mutating func start(_ items: [Int64], at index: Int) {
        var generator = SystemRandomNumberGenerator()
        start(items, at: index, using: &generator)
    }

    public mutating func start(_ items: [Int64], at index: Int, using generator: inout some RandomNumberGenerator) {
        guard items.indices.contains(index) else {
            self.items = items
            self.index = nil
            originalItems = []
            return
        }
        if isShuffled {
            originalItems = items
            var rest = items
            let first = rest.remove(at: index)
            self.items = [first] + rest.shuffled(using: &generator)
            self.index = 0
        } else {
            self.items = items
            self.index = index
        }
    }

    /// Active ou coupe le mélange. Le morceau en cours et ceux déjà passés ne bougent pas.
    public mutating func setShuffled(_ shuffled: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(shuffled, using: &generator)
    }

    public mutating func setShuffled(_ shuffled: Bool, using generator: inout some RandomNumberGenerator) {
        guard shuffled != isShuffled else { return }
        isShuffled = shuffled
        guard let index else { return }
        let played = items[...index]
        let upcoming = items[(index + 1)...]
        if shuffled {
            originalItems = items
            items = Array(played) + upcoming.shuffled(using: &generator)
        } else {
            // On reprend l'ordre d'origine parmi ce qui reste ; ce qui a été ajouté depuis va au bout.
            var remaining: [Int64: Int] = [:]
            for row in upcoming { remaining[row, default: 0] += 1 }
            var restored: [Int64] = []
            for row in originalItems where remaining[row, default: 0] > 0 {
                restored.append(row)
                remaining[row]! -= 1
            }
            for row in upcoming where remaining[row, default: 0] > 0 {
                restored.append(row)
                remaining[row]! -= 1
            }
            items = Array(played) + restored
            originalItems = []
        }
    }

    /// Passe au morceau suivant et le renvoie. Au bout de la file, elle repart du début en mode
    /// « tout répéter », sinon elle se vide. Quand le morceau vient de se terminer de lui-même
    /// (`naturalEnd`), « répéter un morceau » le rejoue ; une commande Suivant passe quand même.
    @discardableResult
    public mutating func advance(naturalEnd: Bool = false) -> Int64? {
        guard let index else { return nil }
        if naturalEnd, repeatMode == .one { return current }
        if index + 1 < items.count {
            self.index = index + 1
        } else if repeatMode != .off {
            self.index = 0
        } else {
            items = []
            self.index = nil
            originalItems = []
        }
        return current
    }

    /// Revient au morceau précédent et le renvoie ; `nil` (sans rien changer) si on est au premier.
    @discardableResult
    public mutating func goBack() -> Int64? {
        guard let index, index > 0 else { return nil }
        self.index = index - 1
        return current
    }

    /// « Lire ensuite » : glisse ces morceaux juste après celui en cours.
    public mutating func playNext(_ rows: [Int64]) {
        guard let index else { return start(rows, at: 0) }
        items.insert(contentsOf: rows, at: index + 1)
        if isShuffled { originalItems.append(contentsOf: rows) }
    }

    /// Ajoute ces morceaux au bout de la file.
    public mutating func append(_ rows: [Int64]) {
        guard index != nil else { return start(rows, at: 0) }
        items.append(contentsOf: rows)
        if isShuffled { originalItems.append(contentsOf: rows) }
    }

    /// Retire tout ce qui vient après le morceau en cours.
    public mutating func removeUpcoming() {
        guard let index else { return }
        items.removeSubrange((index + 1)...)
    }

    /// Déplace des morceaux à venir (positions comptées à partir du morceau suivant), comme `onMove`.
    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        guard let index else { return }
        var upcoming = Array(items[(index + 1)...])
        let moved = source.filter { upcoming.indices.contains($0) }.map { upcoming[$0] }
        let target = destination - source.filter { $0 < destination }.count
        for offset in source.reversed() where upcoming.indices.contains(offset) { upcoming.remove(at: offset) }
        upcoming.insert(contentsOf: moved, at: min(max(target, 0), upcoming.count))
        items = Array(items[...index]) + upcoming
    }

    /// Retire des morceaux à venir (positions comptées à partir du morceau suivant).
    public mutating func removeUpcoming(at offsets: IndexSet) {
        guard let index else { return }
        var upcoming = Array(items[(index + 1)...])
        for offset in offsets.reversed() where upcoming.indices.contains(offset) { upcoming.remove(at: offset) }
        items = Array(items[...index]) + upcoming
    }
}
