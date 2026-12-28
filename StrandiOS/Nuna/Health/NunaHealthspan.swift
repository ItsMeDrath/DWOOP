#if os(iOS)
import Foundation
import StrandAnalytics
import WhoopStore

/// The latest rolling 30-day window as the WHOOP Age page reads it: the nine inputs (the ones a week has; the others are nil), what each adds or takes away, and the Body Age
/// they make, which is the one age the page shows.
struct NunaHealthspanResult: Codable {
    let inputs: VitalityEngine.Inputs
    let contributions: [VitalityEngine.Contribution]
    /// nil until three of the nine inputs are there.
    let bodyAge: Double?

    /// The years the input `key` adds (older, positive) or takes away (younger, negative), as the Body Age counts them; nil for an input with no data.
    func years(_ key: String) -> Double? { contributions.first { $0.key == key }.map(VitalityEngine.years(of:)) }

    /// How many of the nine inputs have data.
    var inputsUsed: Int { contributions.count }
}

/// Reads the rolling 30-day window through `VitalityWeekReader` (the reader the weekly job that stores `body_age` and the Health screen use too) and runs it through `VitalityEngine`, so
/// the figures here are the stored ones.
enum NunaHealthspan {
    /// The last age worked out, kept on disk so it is there on the first frame after the app is killed, with the Body Age history the pace is read from.
    private struct Stored: Codable {
        struct Week: Codable { let day: String; let value: Double }
        var key = ""
        var result: NunaHealthspanResult?
        var history: [Week] = []
    }
    private static let storeKey = "nuna.healthspan.stored.v1"

    @MainActor private static var stored: Stored = {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let value = try? JSONDecoder().decode(Stored.self, from: data) else { return Stored() }
        return value
    }()

    @MainActor private static func save() {
        if let data = try? JSONEncoder().encode(stored) { UserDefaults.standard.set(data, forKey: storeKey) }
    }

    /// The last result, whatever it was read for, so a screen can show it on its first frame while `latest` checks it is current.
    @MainActor static var lastResult: NunaHealthspanResult? { stored.result }
    @MainActor static var lastBodyAge: Double? { stored.result?.bodyAge }
    @MainActor static var lastHistory: [(day: String, value: Double)] { stored.history.map { (day: $0.day, value: $0.value) } }

    /// The stored weekly Body Ages. An empty read before the repository has loaded keeps what was there.
    @MainActor static func history(repo: Repository, days: Int) async -> [(day: String, value: Double)] {
        let read = await repo.exploreSeries(key: "body_age", source: "my-whoop", days: days)
        guard !read.isEmpty || repo.loaded else { return lastHistory }
        // The Health tab reads fewer days than the Healthspan page: a shorter read must not cut the longer history kept here.
        let older = stored.history.filter { kept in read.first.map { kept.day < $0.day } ?? false }
        stored.history = older + read.map { Stored.Week(day: $0.day, value: $0.value) }
        save()
        return read
    }

    /// The weekly readings as every screen shows them: this week's is the figure on the orb, so the trend page, the dashboard and the orb state one WHOOP Age.
    /// The stored row for the week is written by the analysis job at another moment and can differ from it.
    @MainActor static func shownHistory(repo: Repository, profile: ProfileStore, days: Int) async -> [(day: String, value: Double)] {
        let live = await latest(repo: repo, profile: profile)?.bodyAge
        var read = await history(repo: repo, days: days)
        guard repo.loaded, let live else { return read }
        let saturday = IntelligenceEngine.saturdayKey(onOrBefore: Repository.localDayKey(Date()))
        read.removeAll { $0.day >= saturday }
        read.append((day: saturday, value: live))
        return read
    }

    /// The age of the 30 days up to the last Friday. It is worked out again only when the week turns, the profile changes, the app is updated,
    /// or a late sync changes one of those 30 days; otherwise the stored figure is returned, across app launches too.
    @MainActor static func latest(repo: Repository, profile: ProfileStore) async -> NunaHealthspanResult? {
        // Before the days are loaded there is nothing to check against: show what was kept rather than an empty page.
        guard repo.loaded else { return stored.result }
        // WHOOP Age changes once a week: it is read from the 30 days up to Friday, so it holds from one Saturday to the next.
        let saturday = IntelligenceEngine.saturdayKey(onOrBefore: Repository.localDayKey(Date()))
        let (days, frozen) = window(repo.days, saturday: saturday)
        let key = "\(AppVersion.installed)-\(saturday)-\(profile.age)-\(Int(profile.dateOfBirth.timeIntervalSince1970))-\(profile.sex)-\(profile.waistCm)-\(fingerprint(days))"
        if stored.key == key { return stored.result }
        let vo2 = (await repo.exploreSeries(key: "vo2max_est", source: "my-whoop", days: 400)).last { !frozen || $0.day < saturday }?.value
        let result = await compute(days: days, vo2: vo2, repo: repo, profile: profile)
        stored.key = key
        stored.result = result
        save()
        return result
    }

    /// The days the age is read from, and whether they stop before this week's Saturday. A new wearer with too little before Saturday still gets
    /// a figure from what there is.
    static func window(_ days: [DailyMetric], saturday: String) -> (days: [DailyMetric], frozen: Bool) {
        let all = days.sorted { $0.day < $1.day }
        let before = all.filter { $0.day < saturday }
        let frozen = before.count >= BodyAgeHistory.minDays
        return (Array((frozen ? before : all).suffix(30)), frozen)
    }

    /// FNV-1a over the days, stable across launches (unlike `Hasher`).
    private static func fingerprint(_ days: [DailyMetric]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var h: UInt64 = 14695981039346656037
        for byte in (try? encoder.encode(days)) ?? Data() { h = (h ^ UInt64(byte)) &* 1099511628211 }
        return String(h, radix: 16)
    }

    @MainActor static func compute(days: [DailyMetric], vo2: Double?, repo: Repository, profile: ProfileStore) async -> NunaHealthspanResult? {
        guard profile.age > 0 else { return nil }
        let week = await VitalityWeekReader.read(repo: repo, days: days, age: profile.age, dateOfBirth: profile.dateOfBirth, sex: profile.sex, waistCm: profile.waistCm, vo2Estimate: vo2)
        let inputs = VitalityEngine.weeklyInputs(week)
        return NunaHealthspanResult(inputs: inputs, contributions: VitalityEngine.contributions(inputs), bodyAge: VitalityEngine.compute(inputs)?.bodyAge)
    }
}
#endif
