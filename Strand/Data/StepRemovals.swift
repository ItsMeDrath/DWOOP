import Foundation
import WhoopStore

/// Steps taken off by travel mode (phantom steps from a bumpy bus ride, for example), per day.
///
/// The strap's motion data and Apple Health are never rewritten: a later sync or rescore would only count the same
/// steps again. The removed amount is stored per day and subtracted wherever a day's steps are read.
enum StepRemovals {
    static let key = "steps.removals"

    /// Stored as "yyyy-MM-dd:steps" pairs joined by commas, so it rides the backup's flat settings file.
    static func all(_ defaults: UserDefaults = .standard) -> [String: Int] {
        var out: [String: Int] = [:]
        for pair in (defaults.string(forKey: key) ?? "").split(separator: ",") {
            let parts = pair.split(separator: ":")
            if parts.count == 2, let n = Int(parts[1]), n > 0 { out[String(parts[0])] = n }
        }
        return out
    }

    static func add(_ steps: Int, day: String, to defaults: UserDefaults = .standard) {
        guard steps > 0 else { return }
        var map = all(defaults)
        map[day, default: 0] += steps
        defaults.set(map.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ","), forKey: key)
    }

    /// Gives back steps a travel-mode trip took off.
    static func restore(_ steps: Int, day: String, to defaults: UserDefaults = .standard) {
        var map = all(defaults)
        map[day] = max(0, (map[day] ?? 0) - steps)
        defaults.set(map.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ","), forKey: key)
    }

    static func adjusted(_ value: Double, day: String, using map: [String: Int] = all()) -> Double {
        max(0, value - Double(map[day] ?? 0))
    }

    static func adjusted(_ value: Int, day: String, using map: [String: Int] = all()) -> Int {
        max(0, value - (map[day] ?? 0))
    }

    static func isStepKey(_ key: String) -> Bool { key == "steps" || key == "steps_est" }

    static func apply(to rows: [DailyMetric]) -> [DailyMetric] {
        let map = all()
        guard !map.isEmpty else { return rows }
        return rows.map { row in
            guard let steps = row.steps, map[row.day] != nil else { return row }
            return row.with(steps: adjusted(steps, day: row.day, using: map))
        }
    }
}
