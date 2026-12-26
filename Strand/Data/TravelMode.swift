import Foundation
import UserNotifications

/// Travel mode: for 1–5 hours, steps the strap counts (bumps in a car, bus or train) are taken off the day's total.
///
/// Nothing runs in the background. A trip is just a start and an end; its steps are worked out from the strap's samples
/// whenever they arrive, which can be after the trip, and go into `StepRemovals`. The strap data itself is not changed.
enum TravelMode {
    static let key = "travel.trips"
    static let hourChoices = [1, 2, 3, 4, 5]
    /// Trips are kept as long as the raw samples they are worked out from.
    private static let keptSeconds = 16 * 86_400
    private static let notificationId = "travel-mode"

    struct Trip: Codable, Equatable {
        var start: Int
        var end: Int
        /// Steps this trip has taken off, per "yyyy-MM-dd", so late samples add only the difference and Undo can give them back.
        var removed: [String: Int] = [:]
        var total: Int { removed.values.reduce(0, +) }
    }

    static func all(_ defaults: UserDefaults = .standard) -> [Trip] {
        guard let data = defaults.string(forKey: key)?.data(using: .utf8),
              let trips = try? JSONDecoder().decode([Trip].self, from: data) else { return [] }
        return trips
    }

    private static func save(_ trips: [Trip], _ defaults: UserDefaults = .standard) {
        let oldest = Int(Date().timeIntervalSince1970) - keptSeconds
        guard let data = try? JSONEncoder().encode(trips.filter { $0.end >= oldest }) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: key)
    }

    static func active(at now: Date = Date()) -> Trip? {
        let ts = Int(now.timeIntervalSince1970)
        return all().last { $0.start <= ts && ts < $0.end }
    }

    static func start(hours: Int) {
        guard active() == nil else { return }
        let now = Int(Date().timeIntervalSince1970)
        save(all() + [Trip(start: now, end: now + hours * 3600)])
        notify(after: TimeInterval(hours * 3600), title: String(localized: "Travel mode finished"))
    }

    static func stop() {
        let now = Int(Date().timeIntervalSince1970)
        var trips = all()
        guard let i = trips.lastIndex(where: { $0.start <= now && now < $0.end }) else { return }
        trips[i].end = now
        save(trips)
        notify(after: 1, title: String(localized: "Travel mode stopped"))
    }

    /// Gives a trip's steps back and forgets it.
    static func undo(_ trip: Trip) {
        var trips = all()
        guard let i = trips.firstIndex(where: { $0.start == trip.start }) else { return }
        for (day, steps) in trips[i].removed { StepRemovals.restore(steps, day: day) }
        trips.remove(at: i)
        save(trips)
    }

    /// The part of `from..<to` on each local day.
    static func daySegments(from: Int, to: Int, calendar: Calendar = .current) -> [(start: Date, from: Int, to: Int)] {
        var out: [(start: Date, from: Int, to: Int)] = []
        var cursor = from
        while cursor < to {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(cursor)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            let stop = min(to, Int(next.timeIntervalSince1970))
            out.append((day, cursor, stop))
            cursor = stop
        }
        return out
    }

    /// Takes off whatever the trips' samples show that has not been taken off yet.
    @MainActor static func reconcile(repo: Repository) async {
        let now = Int(Date().timeIntervalSince1970)
        for trip in all() {
            for segment in daySegments(from: trip.start, to: min(trip.end, now)) {
                guard let ticks = await repo.strapStepTicks(from: segment.from, to: segment.to - 1) else { continue }
                let steps = Int((Double(ticks) / max(ProfileStore.fixedStepTicksPerStep, 0.5)).rounded())
                // Read again after the wait: the trip may have been undone, or counted by another pass.
                var trips = all()
                guard let i = trips.firstIndex(where: { $0.start == trip.start }) else { break }
                let day = Repository.localDayKey(segment.start)
                let more = steps - (trips[i].removed[day] ?? 0)
                guard more > 0 else { continue }
                StepRemovals.add(more, day: day)
                trips[i].removed[day] = steps
                save(trips)
            }
        }
    }

    /// One request with a fixed identifier: stopping early replaces the one waiting for the timer.
    private static func notify(after delay: TimeInterval, title: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationId])
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = String(localized: "Your steps count again.")
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            center.add(UNNotificationRequest(identifier: notificationId, content: content, trigger: trigger))
        }
    }
}
