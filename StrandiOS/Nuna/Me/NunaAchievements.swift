#if os(iOS)
import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore

/// One badge a person can earn. Each time `count` reaches another multiple of five the badge goes up a level; `count % 5` is how far the next one is.
struct NunaAchievementDef: Identifiable {
    enum Group: String, CaseIterable {
        case sleep, recovery, strain, other, activities
        var title: LocalizedStringKey {
            switch self { case .sleep: "Sleep"; case .recovery: "Recovery"; case .strain: "Strain"; case .other: "Other"; case .activities: "Activities" }
        }
    }
    let id: String
    let title: LocalizedStringKey
    let group: Group
    let shape: NunaAchievementBadge.Shape
    let icon: String
    let count: Int
    /// The badge's own picture (an `ach-<id>` asset). When set it replaces the drawn frame and symbol, the level is the number of times it was earned
    /// (`perLevel` 1, as on WHOOP), and the tier stars above it follow `NunaAchievementTier`. Without one the badge keeps the drawn frame and goes up a level every 5.
    var picture: String? = nil
    var perLevel = 5

    var level: Int { id == "healthspanTimeTraveler" ? abs(count) : count / perLevel }
    var progress: Int { id == "healthspanTimeTraveler" ? 0 : count % perLevel }
    var tier: NunaAchievementTier? { NunaAchievementTier.of(id == "healthspanTimeTraveler" ? abs(count) : count) }
    var levelText: String? {
        guard id == "healthspanTimeTraveler" else { return nil }
        return count > 0 ? "+\(count)" : "\(count)"
    }
}

/// The tiers of a badge, from how many times it was earned: 1 star (Bronze) for 1–100, 2 (Silver) for 101–500, 3 (Gold) for 501–1,000,
/// 4 (Platinum) for 1,001–2,000 and 5 (Diamond) from 2,001 up (to 5,000 and beyond). These are the only numbers to change to move the tiers.
enum NunaAchievementTier: Int, CaseIterable {
    case bronze = 1, silver, gold, platinum, diamond
    /// The count each tier starts at.
    static let starts = [1, 101, 501, 1001, 2001]
    var stars: Int { rawValue }
    static func of(_ count: Int) -> NunaAchievementTier? {
        guard let i = starts.lastIndex(where: { count >= $0 }) else { return nil }
        return NunaAchievementTier(rawValue: i + 1)
    }
    var color: Color {
        switch self {
        case .bronze: Color(red: 0.80, green: 0.50, blue: 0.20)
        case .silver: Color(red: 0.78, green: 0.80, blue: 0.84)
        case .gold: Color(red: 1.00, green: 0.80, blue: 0.20)
        case .platinum: Color(red: 0.62, green: 0.86, blue: 0.90)
        case .diamond: Color(red: 0.45, green: 0.72, blue: 1.00)
        }
    }
}

/// Works the badges out from the stored days and saved workouts, on this phone. Nothing is filled in: a badge with no days behind it stays locked.
enum NunaAchievementCatalog {
    /// Signed difference in full years, counted from the age with its fraction as the screens count it: negative means WHOOP Age is younger; positive means it is older.
    static func healthspanAgeOffset(calendarAge: Double, bodyAge: Double?) -> Int {
        guard let bodyAge, calendarAge > 0 else { return 0 }
        return Int((-nunaAgeGap(calendarAge: calendarAge, bodyAge: bodyAge)).rounded(.towardZero))
    }

    /// `consistency` is imported sleep consistency (0–100); `healthspanAgeOffset` is negative when WHOOP Age is younger and positive when older.
    static func build(days: [DailyMetric], workouts: [WorkoutRow], consistency: [String: Double] = [:], performance: [String: Double] = [:], healthspanAgeOffset: Int = 0) -> [NunaAchievementDef] {
        let sorted = days.sorted { $0.day < $1.day }
        // Use the exact 60/20/10/10 Sleep Score shown by the DWOOP Sleep page.
        // Never substitute imported WHOOP sleep_performance or the legacy Rest composite.
        let sleepDays = Array(Set(sorted.map(\.day)).union(performance.keys)).sorted()
        func perfOpt(_ day: String) -> Double? { performance[day] }
        let strainAllOut = 20.0 / 21 * 100
        // A day counts as green the way its own ring reads: by the Recovery percentage rounded to a whole number, same as everywhere else it is
        // shown. A raw 66.6% reads "67%" on screen and must count here too, so the comparison is never on the unrounded value.
        func isGreen(_ r: Double?) -> Bool { r.map { Int($0.rounded()) >= 67 } ?? false }
        // Seven green days in a row, counted once each: every time a run of green days reaches another seven.
        var greenWeeks = 0, run = 0
        for d in sorted { if isGreen(d.recovery) { run += 1; if run % 7 == 0 { greenWeeks += 1 } } else { run = 0 } }
        // Zombie Sleeper: sleep performance under 30% three days in a row, counted each time a run reaches another three.
        var zombies = 0; var zRun = 0
        // Hibernation Hero: a night of 12 hours or more.
        let hibernations = sorted.filter { ($0.totalSleepMin ?? 0) >= 12 * 60 }.count
        // Human Metronome: seven days in a row with sleep consistency of 90% or more and an average sleep performance of 70% or more, counted once each.
        var metronomes = 0; var streak: [Double] = []; var prev: String?
        for day in sleepDays {
            let perf = perfOpt(day)
            let follows = prev.map { isNextDay($0, day) } ?? true
            prev = day
            if !follows { zRun = 0; streak = [] }
            if let perf, perf < 30 { zRun += 1; if zRun % 3 == 0 { zombies += 1 } } else { zRun = 0 }
            if let perf, let c = consistency[day], c >= 90 {
                streak.append(perf)
                if streak.count == 7 {
                    if streak.reduce(0, +) / 7 >= 70 { metronomes += 1; streak = [] } else { streak.removeFirst() }
                }
            } else { streak = [] }
        }
        // Pillow Perfect: seven consecutive scored nights at 100%, counted each time a run reaches another seven.
        var pillows = 0, pRun = 0, pPrev: String?
        for day in sleepDays {
            if let q = pPrev, !isNextDay(q, day) { pRun = 0 }
            pPrev = day
            if let score = perfOpt(day), score >= 99.5 { pRun += 1; if pRun % 7 == 0 { pillows += 1 } } else { pRun = 0 }
        }
        // Green At Last: a green Recovery (67%+) after 14 or more days out of the green; days with no Recovery are skipped.
        var backInGreen = 0, outOfGreen = 0
        for d in sorted {
            guard d.recovery != nil else { continue }
            if isGreen(d.recovery) { if outOfGreen >= 14 { backInGreen += 1 }; outOfGreen = 0 } else { outOfGreen += 1 }
        }
        // Monster Mash: one single workout of 10+ Strain on Halloween (October 31), counted once per year.
        let halloweens = Set(workouts.compactMap { w -> Int? in
            guard (w.strain ?? 0) >= 10.0 / 21 * 100 else { return nil }
            let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(w.startTs)))
            return c.month == 10 && c.day == 31 ? c.year : nil
        }).count
        func sport(_ test: (String) -> Bool) -> Int { workouts.filter { test(WorkoutSource.displaySport($0.sport).lowercased()) }.count }
        let kinds = Set(workouts.map { WorkoutSource.displaySport($0.sport).lowercased() }).count
        return [
            .init(id: "humanMetronome", title: "Human Metronome", group: .sleep, shape: .hexagon, icon: "metronome.fill", count: metronomes, picture: "ach-human-metronome", perLevel: 1),
            .init(id: "zombieSleeper", title: "Zombie Sleeper", group: .sleep, shape: .hexagon, icon: "figure.walk", count: zombies, picture: "ach-zombie-sleeper", perLevel: 1),
            .init(id: "hibernationHero", title: "Hibernation Hero", group: .sleep, shape: .hexagon, icon: "bed.double.fill", count: hibernations, picture: "ach-hibernation-hero", perLevel: 1),
            .init(id: "sandman", title: "Sandman", group: .sleep, shape: .hexagon, icon: "bed.double.fill", count: sleepDays.filter { (perfOpt($0) ?? 0) >= 99.5 }.count, picture: "ach-sandman", perLevel: 1),
            .init(id: "healthspanTimeTraveler", title: "Time Traveler", group: .other, shape: .hexagon, icon: "hourglass", count: healthspanAgeOffset, picture: "ach-healthspan-time-traveler", perLevel: 1),
            .init(id: "runnersHigh", title: "Runner's High", group: .activities, shape: .seal, icon: "figure.run", count: sport { $0.contains("run") }, picture: "ach-runners-high", perLevel: 1),
            .init(id: "onePercentClub", title: "1% Club", group: .recovery, shape: .shield, icon: "bolt.slash.fill", count: sorted.filter { $0.recovery.map { Int($0.rounded()) == 1 } == true }.count, picture: "ach-one-percent-club", perLevel: 1),
            .init(id: "strainSeeker", title: "Strain Seeker", group: .strain, shape: .diamond, icon: "dumbbell.fill", count: sorted.filter { ($0.strain ?? 0) >= 15.0 / 21 * 100 }.count, picture: "ach-strain-seeker", perLevel: 1),
            .init(id: "sleepSpecialist", title: "Sleep Specialist", group: .sleep, shape: .hexagon, icon: "moon.fill", count: sleepDays.filter { (perfOpt($0) ?? 0) >= 85 }.count, picture: "ach-sleep-specialist", perLevel: 1),
            .init(id: "pillowPerfect", title: "Pillow Perfect", group: .sleep, shape: .hexagon, icon: "bed.double.fill", count: pillows, picture: "ach-pillow-perfect", perLevel: 1),
            .init(id: "greenMonster", title: "Green Monster", group: .recovery, shape: .shield, icon: "leaf.fill", count: sorted.filter { isGreen($0.recovery) }.count, picture: "ach-green-monster", perLevel: 1),
            .init(id: "ninetyNineClub", title: "99% Club", group: .recovery, shape: .shield, icon: "percent", count: sorted.filter { ($0.recovery ?? 0) >= 98.5 }.count, picture: "ach-ninety-nine-club", perLevel: 1),
            .init(id: "greenAtLast", title: "Green At Last", group: .recovery, shape: .shield, icon: "leaf.fill", count: backInGreen, picture: "ach-green-at-last", perLevel: 1),
            .init(id: "greenWeek", title: "Green Week", group: .recovery, shape: .shield, icon: "calendar", count: greenWeeks, picture: "ach-green-week", perLevel: 1),
            .init(id: "peakDay", title: "Peak Day", group: .recovery, shape: .shield, icon: "bolt.fill", count: sorted.filter { $0.recovery.map { Int($0.rounded()) >= 90 } == true && (perfOpt($0.day) ?? 0) >= 99.5 }.count, picture: "ach-peak-day", perLevel: 1),
            .init(id: "steadyStepper", title: "Steady Stepper", group: .strain, shape: .diamond, icon: "shoeprints.fill", count: sorted.filter { ($0.steps ?? 0) >= 10_000 }.count, picture: "ach-steady-stepper"),
            .init(id: "allOut", title: "All Out Day", group: .strain, shape: .diamond, icon: "flame.fill", count: sorted.filter { ($0.strain ?? 0) >= strainAllOut }.count, picture: "ach-all-out-day", perLevel: 1),
            .init(id: "jack", title: "Jack of All Trades", group: .other, shape: .diamond, icon: "square.grid.2x2.fill", count: kinds, picture: "ach-jack-of-all-trades"),
            .init(id: "strideScholar", title: "Stride Scholar", group: .activities, shape: .seal, icon: "figure.elliptical", count: sport { $0.contains("elliptical") || $0.contains("stair") || $0.contains("stepmill") }, picture: "ach-stride-scholar", perLevel: 1),
            .init(id: "yogiMaster", title: "Yogi Master", group: .activities, shape: .seal, icon: "figure.yoga", count: sport { $0.contains("yoga") }, picture: "ach-yogi-master", perLevel: 1),
            .init(id: "summitSeeker", title: "Summit Seeker", group: .activities, shape: .seal, icon: "figure.hiking", count: sport { $0.contains("hik") || $0.contains("ruck") }, picture: "ach-summit-seeker", perLevel: 1),
            .init(id: "weedWarden", title: "Weed Warden", group: .activities, shape: .seal, icon: "leaf.fill", count: sport { $0.contains("yard") || $0.contains("garden") || $0.contains("lawn") }, picture: "ach-weed-warden", perLevel: 1),
            .init(id: "monsterMash", title: "Monster Mash", group: .other, shape: .diamond, icon: "flame.fill", count: halloweens, picture: "ach-monster-mash", perLevel: 1),
            .init(id: "pitchRoyalty", title: "Pitch Royalty", group: .activities, shape: .seal, icon: "soccerball", count: sport { $0.contains("soccer") }, picture: "ach-pitch-royalty", perLevel: 1),
            .init(id: "courtCommander", title: "Court Commander", group: .activities, shape: .seal, icon: "tennis.racket", count: sport { isRacketSport($0) }, picture: "ach-court-commander", perLevel: 1),
            .init(id: "walkStar", title: "Walk Star", group: .activities, shape: .seal, icon: "figure.walk", count: sport { $0.contains("walk") }, picture: "ach-walk-star", perLevel: 1),
            .init(id: "bubblegum", title: "Bubblegum Body", group: .activities, shape: .seal, icon: "figure.flexibility", count: sport { $0.contains("stretch") || $0.contains("yoga") || $0.contains("pilates") }, picture: "ach-bubblegum-body"),
            .init(id: "barbell", title: "Barbell Boss", group: .activities, shape: .seal, icon: "dumbbell", count: workouts.filter { isBarbell($0) }.count, picture: "ach-barbell-boss", perLevel: 1),
            .init(id: "wodStar", title: "WOD Star", group: .activities, shape: .seal, icon: "figure.cross.training", count: sport { $0.contains("functional") }, picture: "ach-wod-star", perLevel: 1),
            .init(id: "gearGrinder", title: "Gear Grinder", group: .activities, shape: .seal, icon: "bicycle", count: sport { $0.contains("cycl") }, picture: "ach-gear-grinder", perLevel: 1),
        ]
    }
}

/// Racket and paddle sports: tennis (incl. table and paddle tennis), badminton, squash, racquetball, padel, pickleball.
private func isRacketSport(_ name: String) -> Bool {
    ["tennis", "badminton", "squash", "racquet", "racket", "padel", "paddle", "pickleball"].contains { name.contains($0) }
}

/// Anything lifted with a barbell: weightlifting, powerlifting, strength training and the like (the app's own strength test, plus lifting names it may miss).
private func isBarbell(_ w: WorkoutRow) -> Bool {
    if NunaWorkoutKind.isStrength(w) { return true }
    let s = WorkoutSource.displaySport(w.sport).lowercased()
    return ["weightlift", "powerlift", "strength", "barbell", "olympic", "deadlift", "squat", "bench"].contains { s.contains($0) }
}

private func isNextDay(_ a: String, _ b: String) -> Bool {
    let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let da = f.date(from: a), let db = f.date(from: b) else { return true }
    return Calendar(identifier: .gregorian).dateComponents([.day], from: da, to: db).day == 1
}

/// Achievements: the totals, a row of filters and every badge by group, each with its level and how far the next one is.
struct NunaAchievementsView: View {
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var profile: ProfileStore
    @ObservedObject private var sleepModel = NunaSleepModel.shared
    @State private var bodyAge: Double? = NunaHealthspan.lastBodyAge
    @State private var workouts: [WorkoutRow] = []
    @State private var filter: NunaAchievementDef.Group?

    private var list: [NunaAchievementDef] {
        let sleepScores = NunaProfileSnapshot.scores(sleepModel)
        return NunaAchievementCatalog.build(days: repo.days, workouts: workouts,
                                             consistency: repo.importedSleep.compactMapValues(\.consistencyPct),
                                             performance: sleepScores,
                                             healthspanAgeOffset: NunaAchievementCatalog.healthspanAgeOffset(calendarAge: profile.exactAge, bodyAge: bodyAge))
    }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 3)

    var body: some View {
        let all = list
        NunaDetailScreen("Achievements", centersTitle: true) {
            HStack(spacing: 0) {
                total(all.reduce(0) { $0 + $1.level }, "Total")
                Rectangle().fill(NunaPalette.hairline).frame(width: 1, height: 56)
                total(all.filter { $0.level > 0 }.count, "Unique")
            }
            .padding(.top, 6)
            chips
            ForEach(NunaAchievementDef.Group.allCases.filter { filter == nil || filter == $0 }, id: \.rawValue) { g in
                let items = all.filter { $0.group == g }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(spacing: 14) {
                            Text(g.title).font(.nuna(size: 13.5, weight: .heavy)).tracking(nunaTrackingLabel * 1.3).textCase(.uppercase).foregroundStyle(NunaPalette.textSecondary)
                            Rectangle().fill(NunaPalette.hairline).frame(height: 1)
                        }
                        LazyVGrid(columns: columns, spacing: 24) { ForEach(items) { cell($0) } }
                    }
                    .padding(.top, 10)
                }
            }
        }
        .task(id: repo.refreshSeq) {
            workouts = await repo.workoutRows()
            bodyAge = await NunaHealthspan.latest(repo: repo, profile: profile)?.bodyAge
        }
    }

    private func total(_ n: Int, _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: "\(n)").font(.nunaBoldFigure(size: 44)).foregroundStyle(NunaPalette.textPrimary)
            Text(label).font(.nuna(size: 15, weight: .regular)).foregroundStyle(NunaPalette.textSecondary).textCase(nil)
        }.frame(maxWidth: .infinity)
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                chip("All", on: filter == nil) { filter = nil }
                ForEach(NunaAchievementDef.Group.allCases, id: \.rawValue) { g in chip(g.title, on: filter == g) { filter = g } }
            }
            .padding(.horizontal, NunaSpacing.screenH)
        }
        .scrollIndicators(.hidden).padding(.horizontal, -NunaSpacing.screenH)
    }

    private func chip(_ title: LocalizedStringKey, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.15)) { action() } } label: {
            Text(title).font(.nuna(size: 16, weight: .semibold)).textCase(nil)
                .foregroundStyle(on ? Color(red: 0.05, green: 0.06, blue: 0.08) : NunaPalette.textPrimary)
                .padding(.horizontal, 18).frame(height: 40)
                .background(on ? Color.white : NunaPalette.glassStrong, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.buttonStyle(.plain)
    }

    private func cell(_ a: NunaAchievementDef) -> some View {
        VStack(spacing: 8) {
            NunaAchievementBadge(shape: a.shape, icon: a.icon, level: a.level, picture: a.picture, tier: a.tier, levelText: a.levelText)
            Text(a.title).font(.nuna(size: 15, weight: .regular)).foregroundStyle(NunaPalette.textPrimary).textCase(nil).multilineTextAlignment(.center)
            if a.progress > 0 {
                (Text(verbatim: "\(a.progress)").font(.nuna(size: 15, weight: .semibold)).foregroundStyle(NunaPalette.textPrimary)
                 + Text(verbatim: " of \(a.perLevel)").font(.nuna(size: 15, weight: .regular)).foregroundStyle(NunaPalette.textSecondary)).textCase(nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }
}
#endif
