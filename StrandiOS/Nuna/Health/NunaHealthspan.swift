#if os(iOS)
import Foundation
import StrandAnalytics
import WhoopStore

/// The latest rolling 30-day window as the WHOOP Age page reads it: the nine inputs (the ones a week has; the others are nil), what each adds or takes away, and the Body Age
/// they make, which is the one age the page shows.
struct NunaHealthspanResult {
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
    /// The result for the last read, so the Health tab's card and the fitness age page, which both ask for the latest age, read the week once and show the same figure.
    @MainActor private static var cached: (key: String, result: NunaHealthspanResult?)?

    /// The age of the 30 days up to the last Friday. Read once for the same days, profile and VO₂ max, and shared by every screen that shows the age.
    /// The body age of the last read, whatever it was read for, so a screen can show it on its first frame while `latest` checks it is current.
    @MainActor static var lastBodyAge: Double? { cached?.result?.bodyAge }

    /// The latest VO₂ max estimate and the `refreshSeq` it was read at: `latest` needs it just to build its cache key, and it is a 400-day read.
    @MainActor private static var vo2Cache: (seq: Int, value: Double?)?

    @MainActor static func latest(repo: Repository, profile: ProfileStore) async -> NunaHealthspanResult? {
        // WHOOP Age changes once a week: it is read from the 30 days up to Friday, so it holds from one Saturday to the next.
        let saturday = IntelligenceEngine.saturdayKey(onOrBefore: Repository.localDayKey(Date()))
        let all = repo.days.sorted { $0.day < $1.day }
        let before = all.filter { $0.day < saturday }
        // A new wearer with too little before Saturday still gets a figure from what there is.
        let frozen = before.count >= BodyAgeHistory.minDays
        let days = Array((frozen ? before : all).suffix(30))
        let vo2: Double?
        if let kept = vo2Cache, kept.seq == repo.refreshSeq {
            vo2 = kept.value
        } else {
            let seq = repo.refreshSeq
            vo2 = (await repo.exploreSeries(key: "vo2max_est", source: "my-whoop", days: 400)).last { !frozen || $0.day < saturday }?.value
            vo2Cache = (seq, vo2)
        }
        let key = "\(days.last?.day ?? "")-\(days.count)-\(repo.refreshSeq)-\(profile.age)-\(profile.sex)-\(profile.waistCm)-\(vo2 ?? -1)"
        if let cached, cached.key == key { return cached.result }
        let result = await compute(days: days, vo2: vo2, repo: repo, profile: profile)
        cached = (key, result)
        return result
    }

    @MainActor static func compute(days: [DailyMetric], vo2: Double?, repo: Repository, profile: ProfileStore) async -> NunaHealthspanResult? {
        guard profile.age > 0 else { return nil }
        let week = await VitalityWeekReader.read(repo: repo, days: days, age: profile.age, sex: profile.sex, waistCm: profile.waistCm, vo2Estimate: vo2)
        let inputs = VitalityEngine.weeklyInputs(week)
        return NunaHealthspanResult(inputs: inputs, contributions: VitalityEngine.contributions(inputs), bodyAge: VitalityEngine.compute(inputs)?.bodyAge)
    }
}
#endif
