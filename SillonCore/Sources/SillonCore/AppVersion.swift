import Foundation

/// Compare deux numéros de version comme « 1.1 » ou « v1.10.2 ».
public enum AppVersion {
    /// Vrai quand `candidate` est une version plus récente que `current`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let new = numbers(candidate), old = numbers(current)
        guard !new.isEmpty else { return false }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0, b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    /// Pour installer une mise à jour : la version (`CFBundleShortVersionString`) d'abord, puis, à version égale,
    /// le numéro de build (`CFBundleVersion`). Un numéro illisible, d'un côté ou de l'autre, ne passe jamais :
    /// on ne remplace l'app que quand on sait qu'elle n'est pas plus ancienne.
    public static func isNewer(_ candidate: String, build candidateBuild: String,
                               than current: String, build currentBuild: String) -> Bool {
        let new = numbers(candidate), old = numbers(current)
        guard !new.isEmpty, !old.isEmpty else { return false }
        switch compare(new, old) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame:
            let newBuild = numbers(candidateBuild), oldBuild = numbers(currentBuild)
            guard !newBuild.isEmpty, !oldBuild.isEmpty else { return false }
            return compare(newBuild, oldBuild) == .orderedDescending
        }
    }

    /// « 1.1 » et « 1.1.0 » sont la même version.
    static func compare(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Les nombres d'un numéro de version, sans le « v » de tête ni ce qui suit un tiret (« 1.2-beta »).
    static func numbers(_ version: String) -> [Int] {
        let core = version.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" }.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.contains(nil) ? [] : parts.compactMap { $0 }
    }
}
