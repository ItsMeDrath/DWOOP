#if os(iOS)
import Foundation
import WhoopStore

/// How far each muscle has recovered from the last days of training, worked out from the sets that were logged. It is an estimate,
/// not a measurement: the strap cannot see a muscle, so this only reads the sets back.
///
/// Studies of resistance training find that strength takes about one to three days to come back, longer after more work and after
/// sets taken to failure. Here each session gives a muscle a number of weighted working sets (1 for the main muscle, ½ for the ones
/// an exercise also works). That sets how long it takes to recover (about a day for one or two sets, two days for four, three days
/// for seven, four at most) and how far it drops (six sets or more take it to 0%). It then climbs back evenly to 100%. Training a
/// muscle before it is back adds what is left to the new session. The exact figures are this app's own.
enum NunaMuscleReadiness {
    static let setsForEmpty = 6.0
    static let longestHours = 96.0
    /// Sessions older than this can no longer affect the reading.
    static let horizonDays = 14

    /// The same three bands as the Recovery score: 0 to 33% fatigued, 34 to 66% recovering, 67% and up ready.
    enum State { case ready, recovering, fatigued }

    struct Recovery {
        /// 0 (just trained hard) to 1 (fully recovered).
        var recovered: Double = 1
        /// Hours until fully recovered; 0 once it is.
        var hoursLeft: Double = 0
        var percent: Int { Int((recovered * 100).rounded()) }
        var state: State { percent >= 67 ? .ready : (percent >= 34 ? .recovering : .fatigued) }
    }

    /// `load` is what is left to recover, 0...1.
    static func state(_ load: Double) -> State { Recovery(recovered: 1 - load).state }

    static func recoveryHours(sets: Double) -> Double { min(longestHours, 16 + 8 * sets) }

    /// Every muscle's recovery. `sets` carry the time they were done.
    static func recovery(sets: [(set: LiftSetRow, at: Int)], now: Int) -> [LiftMuscle: Recovery] {
        var sessions: [LiftMuscle: [String: (sets: Double, at: Int)]] = [:]
        func add(_ muscle: LiftMuscle, _ weight: Double, _ session: String, _ at: Int) {
            var s = sessions[muscle]?[session] ?? (0, at)
            s.sets += weight
            s.at = max(s.at, at)
            sessions[muscle, default: [:]][session] = s
        }
        for (s, at) in sets where !s.isWarmup {
            if let p = s.primaryMuscle { add(p, 1, s.sessionId, at) }
            for m in s.secondaryMuscles where m != s.primaryMuscle { add(m, 0.5, s.sessionId, at) }
        }
        var out: [LiftMuscle: Recovery] = [:]
        for muscle in LiftMuscle.allCases {
            var depth = 0.0, total = 0.0, end = 0.0
            for s in (sessions[muscle] ?? [:]).values.sorted(by: { $0.at < $1.at }) {
                let at = Double(s.at)
                let left = max(0, end - at) / 3600
                let carried = total > 0 ? depth * left / total : 0
                depth = min(1, carried + s.sets / setsForEmpty)
                total = min(longestHours, recoveryHours(sets: s.sets) + 0.5 * left)
                end = at + total * 3600
            }
            let left = max(0, end - Double(now)) / 3600
            out[muscle] = total > 0 ? Recovery(recovered: 1 - depth * min(1, left / total), hoursLeft: left) : Recovery()
        }
        return out
    }

    /// What is left to recover (0...1) for each muscle still short of 100%.
    static func readings(sets: [(set: LiftSetRow, at: Int)], now: Int) -> [LiftMuscle: Double] {
        recovery(sets: sets, now: now).filter { $0.value.hoursLeft > 0 }.mapValues { 1 - $0.recovered }
    }

    /// The logged sets inside the horizon, each with the time it was done.
    @MainActor static func recentSets(repo: Repository) async -> [(set: LiftSetRow, at: Int)] {
        guard let store = await repo.storeHandle() else { return [] }
        let now = Int(Date().timeIntervalSince1970)
        let sessions = (try? await store.liftSessions(deviceId: repo.deviceId, fromTs: now - horizonDays * 86_400, toTs: now + 86_400)) ?? []
        var out: [(set: LiftSetRow, at: Int)] = []
        for s in sessions where s.endTs != nil {
            for set in (try? await store.liftSets(sessionId: s.id)) ?? [] { out.append((set, set.endTs ?? set.startTs ?? (s.endTs ?? s.startTs))) }
        }
        return out
    }
}
#endif
