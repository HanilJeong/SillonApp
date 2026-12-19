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
    /// Combien des morceaux à venir, juste après celui en cours, ont été placés par « Lire ensuite » et n'ont pas
    /// encore joué : le mélange (et son arrêt) les laisse en tête de file.
    private var nextCount = 0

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
            nextCount = 0
            return
        }
        nextCount = 0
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
        // Ce qui vient de « Lire ensuite » garde sa place : seul le reste est mélangé, ou remis dans l'ordre.
        let kept = min(index + nextCount, items.count - 1)
        let played = items[...kept]
        let upcoming = items[(kept + 1)...]
        if shuffled {
            originalItems = items
            items = Array(played) + upcoming.shuffled(using: &generator)
        } else {
            // On reprend l'ordre d'origine parmi ce qui reste, à partir du morceau en cours : d'abord ce qui le suivait,
            // puis ce qui le précédait sans avoir été joué ; ce qui a été ajouté depuis va au bout.
            var remaining: [Int64: Int] = [:]
            for row in upcoming { remaining[row, default: 0] += 1 }
            // Sa place d'origine : s'il y est plusieurs fois, celle qui correspond aux fois où il a déjà été joué.
            let current = items[index]
            let playedBefore = items[..<index].count { $0 == current }
            let places = originalItems.indices.filter { originalItems[$0] == current }
            let pivot = places.isEmpty ? -1 : places[min(playedBefore, places.count - 1)]
            let order = originalItems.indices.filter { $0 > pivot } + originalItems.indices.filter { $0 <= pivot }
            var restored: [Int64] = []
            for row in order.map({ originalItems[$0] }) where remaining[row, default: 0] > 0 {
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
            nextCount = max(nextCount - 1, 0)
        } else if repeatMode != .off {
            self.index = 0
            nextCount = 0
        } else {
            items = []
            self.index = nil
            originalItems = []
            nextCount = 0
        }
        return current
    }

    /// Revient au morceau précédent et le renvoie ; `nil` (sans rien changer) si on est au premier.
    @discardableResult
    public mutating func goBack() -> Int64? {
        guard let index, index > 0 else { return nil }
        self.index = index - 1
        // Le morceau quitté redevient le suivant, devant ceux de « Lire ensuite » : il garde sa place avec eux.
        if nextCount > 0 { nextCount += 1 }
        return current
    }

    /// « Lire ensuite » : glisse ces morceaux juste après celui en cours.
    public mutating func playNext(_ rows: [Int64]) {
        guard let index else { return start(rows, at: 0) }
        items.insert(contentsOf: rows, at: index + 1)
        nextCount += rows.count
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
        nextCount = 0
    }

    /// Déplace des morceaux à venir (positions comptées à partir du morceau suivant), comme `onMove`.
    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        guard let index else { return }
        var upcoming = Array(items[(index + 1)...])
        let moved = source.filter { upcoming.indices.contains($0) }.map { upcoming[$0] }
        let target = destination - source.filter { $0 < destination }.count
        for offset in source.reversed() where upcoming.indices.contains(offset) { upcoming.remove(at: offset) }
        upcoming.insert(contentsOf: moved, at: min(max(target, 0), upcoming.count))
        // Les morceaux de « Lire ensuite » suivent leur déplacement : seuls ceux restés en tête gardent leur priorité.
        var flags = Array(repeating: false, count: items.count - index - 1)
        for offset in 0..<min(nextCount, flags.count) { flags[offset] = true }
        let movedFlags = source.filter { flags.indices.contains($0) }.map { flags[$0] }
        for offset in source.reversed() where flags.indices.contains(offset) { flags.remove(at: offset) }
        flags.insert(contentsOf: movedFlags, at: min(max(target, 0), flags.count))
        nextCount = flags.prefix { $0 }.count
        items = Array(items[...index]) + upcoming
    }

    /// Retire des morceaux à venir (positions comptées à partir du morceau suivant).
    public mutating func removeUpcoming(at offsets: IndexSet) {
        guard let index else { return }
        var upcoming = Array(items[(index + 1)...])
        for offset in offsets.reversed() where upcoming.indices.contains(offset) { upcoming.remove(at: offset) }
        nextCount -= offsets.count { $0 < nextCount }
        items = Array(items[...index]) + upcoming
    }

    /// La liste d'où vient la file a perdu ces morceaux (une place par élément) : chacun perd une place parmi les
    /// morceaux à venir. Le morceau en cours continue, et ceux de « Lire ensuite », choisis à la main, restent.
    public mutating func removeFromSource(_ rows: [Int64]) {
        guard let index else { return }
        let start = min(index + 1 + nextCount, items.count)
        var upcoming = Array(items[start...])
        for row in rows {
            if let place = upcoming.firstIndex(of: row) { upcoming.remove(at: place) }
        }
        items = Array(items[..<start]) + upcoming
    }
}

// MARK: - Lecture sans blanc (voir `GaplessJoin`)

extension PlayQueue {
    /// Le morceau qui jouera quand celui en cours finira tout seul (comme `advance(naturalEnd: true)`) :
    /// répétition, aléatoire, « lire ensuite » et bout de la file compris. `nil` s'il n'y en a pas, ou si
    /// « Arrêter après ce morceau » est armé (le suivant se charge alors en pause : rien à enchaîner).
    public func followingOnNaturalEnd(stopAfter: StopAfterTrack) -> Int64? {
        guard !stopAfter.isArmed else { return nil }
        var copy = self
        return copy.advance(naturalEnd: true)
    }

    /// Le morceau `row`, préparé d'avance, vient de s'enchaîner tout seul : la file avance comme à une fin
    /// naturelle. Si elle a changé entre-temps (trop tard pour retirer `row` du son), on fait comme si le
    /// changement avait eu lieu juste après le raccord : `row` devient le morceau en cours, placé juste après
    /// le précédent (et retiré plus loin, pour ne pas jouer deux fois), et le reste suit tel que modifié.
    public mutating func advance(toJoined row: Int64) {
        var natural = self
        if natural.advance(naturalEnd: true) == row {
            self = natural
            return
        }
        guard let index else { return start([row], at: 0) }
        if let later = items[(index + 1)...].firstIndex(of: row) {
            items.remove(at: later)
            if later <= index + nextCount { nextCount -= 1 }
        } else if isShuffled {
            // Un morceau qui n'était plus dans la file y revient, comme avec « lire ensuite ».
            originalItems.append(row)
        }
        items.insert(row, at: index + 1)
        self.index = index + 1
    }
}

/// « Arrêter après ce morceau » : armé, il agit une seule fois, à la fin du morceau en cours, puis s'éteint.
/// Un changement de morceau fait à la main (suivant, précédent, une lecture lancée) l'éteint aussi : il visait
/// le morceau qui jouait quand on l'a armé.
public struct StopAfterTrack: Equatable, Sendable {
    public private(set) var isArmed = false

    public init() {}

    /// Arme ou désarme (menu, clic droit).
    public mutating func toggle() {
        isArmed.toggle()
    }

    /// Le morceau a changé à la main, ou le lecteur s'est vidé : il n'y a plus rien à arrêter.
    public mutating func trackChangedByHand() {
        isArmed = false
    }

    /// Le morceau vient de finir tout seul. Vrai s'il faut s'arrêter : le suivant est alors chargé sans être
    /// lancé, et la file reste telle quelle. Dans tous les cas, il est éteint ensuite.
    public mutating func trackFinished() -> Bool {
        defer { isArmed = false }
        return isArmed
    }
}
