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

    /// Les nombres d'un numéro de version, sans le « v » de tête ni ce qui suit un tiret (« 1.2-beta »).
    static func numbers(_ version: String) -> [Int] {
        let core = version.trimmingCharacters(in: .whitespaces).drop { $0 == "v" || $0 == "V" }.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.contains(nil) ? [] : parts.compactMap { $0 }
    }
}
