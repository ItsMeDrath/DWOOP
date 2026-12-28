#if os(iOS)
import Foundation
import Combine
import StrandAnalytics
import WhoopProtocol

/// Heart rate, Strain and the clock of the running gym session, in the same shape as a live workout, so the gym's "Live Workout"
/// tab is drawn by the live screen itself. It is deliberately not `AppModel.activeWorkout`: ending that saves a workout of its
/// own, and the gym session already saves one.
@MainActor
final class NunaLiftLiveMeter: ObservableObject {
    static let shared = NunaLiftLiveMeter()

    @Published private(set) var workout: AppModel.ActiveWorkout?
    private var ticks: AnyCancellable?

    /// What survives the app being killed mid-session.
    private struct Saved: Codable {
        var startTs: Int
        var ts: [Int]
        var bpm: [Int]
        var pausedAt: Date?
        var paused: TimeInterval
    }
    private static let key = "nuna.gym.liveMeter"

    /// Follows the session's one-second clock, also while its screen is minimised.
    func attach(session: LiftSessionController, model: AppModel) {
        ticks = session.$now.sink { [weak self, weak session, weak model] _ in
            guard let self, let session, let model else { return }
            guard let engine = session.engine else { self.reset(); return }
            self.tick(startTs: engine.startTs, model: model)
        }
    }

    /// Seconds paused so far, taken off the saved workout's duration.
    func pausedSeconds(at now: Date = Date()) -> TimeInterval {
        guard let w = workout else { return 0 }
        return w.pausedDuration + (w.pausedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    func togglePause() {
        guard var w = workout else { return }
        if let at = w.pausedAt {
            w.pausedDuration += Date().timeIntervalSince(at)
            w.pausedAt = nil
        } else {
            w.pausedAt = Date()
        }
        workout = w
        persist()
    }

    func reset() {
        workout = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    private func tick(startTs: Int, model: AppModel) {
        var w: AppModel.ActiveWorkout
        if let current = workout, Int(current.start.timeIntervalSince1970) == startTs {
            w = current
        } else {
            w = restored(startTs: startTs, model: model)
        }
        let ts = Int(Date().timeIntervalSince1970)
        if !w.isPaused, let hr = model.bpm, w.samples.last?.ts != ts {
            w.samples.append(HRSample(ts: ts, bpm: hr))
            score(&w, model: model)
        }
        if w != workout {
            workout = w
            persist()
        }
    }

    private func restored(startTs: Int, model: AppModel) -> AppModel.ActiveWorkout {
        var w = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: TimeInterval(startTs)), sport: LiftSessionView.sport)
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.startTs == startTs {
            w.samples = zip(saved.ts, saved.bpm).map { HRSample(ts: $0, bpm: $1) }
            w.pausedAt = saved.pausedAt
            w.pausedDuration = saved.paused
            score(&w, model: model)
        }
        return w
    }

    /// The same scoring a live workout gets from `AppModel`.
    private func score(_ w: inout AppModel.ActiveWorkout, model: AppModel) {
        guard !w.samples.isEmpty else { return }
        w.peakHr = w.samples.map(\.bpm).max() ?? 0
        w.avgHr = Int((Double(w.samples.map(\.bpm).reduce(0, +)) / Double(w.samples.count)).rounded())
        let start = Int(w.start.timeIntervalSince1970)
        let intervals = StrainScorer.strengthWorkoutMultiplier(for: w.sport) > 1.0
            ? [StrainScorer.WorkoutInterval(startTs: start, endTs: Int(Date().timeIntervalSince1970) + 1)] : []
        w.liveStrain = StrainScorer.liveStrain(w.samples, maxHR: Double(model.profile.hrMax),
                                               restingHR: model.repo.today?.restingHr.map(Double.init) ?? StrainScorer.defaultRestingHR,
                                               method: PuffinExperiment.effortMethod, sex: model.profile.sex,
                                               strengthWorkoutIntervals: intervals) ?? 0
    }

    private func persist() {
        guard let w = workout else { return }
        let saved = Saved(startTs: Int(w.start.timeIntervalSince1970), ts: w.samples.map(\.ts), bpm: w.samples.map(\.bpm),
                          pausedAt: w.pausedAt, paused: w.pausedDuration)
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
#endif
