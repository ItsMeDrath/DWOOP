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

    var level: Int { count / perLevel }
    var progress: Int { count % perLevel }
    var tier: NunaAchievementTier? { picture == nil ? nil : NunaAchievementTier.of(count) }
}

/// The tiers of a picture badge, from how many times it was earned: Bronze with 1 star from 100, then Silver 2, Gold 3, Platinum 4 and Diamond 5 stars,
/// each tier another 100 times. Below 100 the badge is earned but has no star yet. These are the only numbers to change to move the tiers.
enum NunaAchievementTier: Int, CaseIterable {
    case bronze = 1, silver, gold, platinum, diamond
    static let firstAt = 100, step = 100
    var stars: Int { rawValue }
    static func of(_ count: Int) -> NunaAchievementTier? {
        guard count >= firstAt else { return nil }
        return NunaAchievementTier(rawValue: min((count - firstAt) / step + 1, 5))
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
    /// Whole years the WHOOP Age is under the real age; 0 when it is older, the same, or either is not known.
    static func yearsYounger(age: Int, bodyAge: Double?) -> Int {
        guard let bodyAge, age > 0 else { return 0 }
        return max(Int((Double(age) - bodyAge).rounded()), 0)
    }

    /// `consistency` is the imported sleep consistency per day (0–100) and `yearsYounger` is how many years the WHOOP Age is under the real age (0 when it is not); only the badges that need them read them.
    static func build(days: [DailyMetric], workouts: [WorkoutRow], consistency: [String: Double] = [:], yearsYounger: Int = 0) -> [NunaAchievementDef] {
        let sorted = days.sorted { $0.day < $1.day }
        func rest(_ d: DailyMetric) -> Double { AnalyticsEngine.Rest.composite(daily: d) ?? 0 }
        let strainAllOut = 18.0 / 21 * 100
        // Seven green days in a row, counted once each: every time a run of green days reaches another seven.
        var greenWeeks = 0, run = 0
        for d in sorted { if (d.recovery ?? 0) >= 67 { run += 1; if run % 7 == 0 { greenWeeks += 1 } } else { run = 0 } }
        // Zombie Sleeper: sleep performance under 30% three days in a row, counted each time a run reaches another three.
        var zombies = 0; var zRun = 0
        // Hibernation Hero: a night of 12 hours or more.
        let hibernations = sorted.filter { ($0.totalSleepMin ?? 0) >= 12 * 60 }.count
        // Human Metronome: seven days in a row with sleep consistency of 90% or more and an average sleep performance of 70% or more, counted once each.
        var metronomes = 0; var streak: [Double] = []; var prev: String?
        for d in sorted {
            let perf = AnalyticsEngine.Rest.composite(daily: d)
            let follows = prev.map { isNextDay($0, d.day) } ?? true
            prev = d.day
            if !follows { zRun = 0; streak = [] }
            if let perf, perf < 30 { zRun += 1; if zRun % 3 == 0 { zombies += 1 } } else { zRun = 0 }
            if let perf, let c = consistency[d.day], c >= 90 {
                streak.append(perf)
                if streak.count == 7 {
                    if streak.reduce(0, +) / 7 >= 70 { metronomes += 1; streak = [] } else { streak.removeFirst() }
                }
            } else { streak = [] }
        }
        func sport(_ test: (String) -> Bool) -> Int { workouts.filter { test(WorkoutSource.displaySport($0.sport).lowercased()) }.count }
        let kinds = Set(workouts.map { WorkoutSource.displaySport($0.sport).lowercased() }).count
        return [
            .init(id: "humanMetronome", title: "Human Metronome", group: .sleep, shape: .hexagon, icon: "metronome.fill", count: metronomes, picture: "ach-human-metronome", perLevel: 1),
            .init(id: "zombieSleeper", title: "Zombie Sleeper", group: .sleep, shape: .hexagon, icon: "figure.walk", count: zombies, picture: "ach-zombie-sleeper", perLevel: 1),
            .init(id: "hibernationHero", title: "Hibernation Hero", group: .sleep, shape: .hexagon, icon: "bed.double.fill", count: hibernations, picture: "ach-hibernation-hero", perLevel: 1),
            .init(id: "sandman", title: "Sandman", group: .sleep, shape: .hexagon, icon: "bed.double.fill", count: sorted.filter { (AnalyticsEngine.Rest.composite(daily: $0) ?? 0) >= 99.5 }.count, picture: "ach-sandman", perLevel: 1),
            .init(id: "healthspanTimeTraveler", title: "Healthspan Time Traveler", group: .other, shape: .hexagon, icon: "hourglass", count: max(yearsYounger, 0), picture: "ach-healthspan-time-traveler", perLevel: 1),
            .init(id: "runnersHigh", title: "Runner's High", group: .activities, shape: .seal, icon: "figure.run", count: sport { $0.contains("run") }, picture: "ach-runners-high", perLevel: 1),
            .init(id: "onePercentClub", title: "1% Club", group: .recovery, shape: .shield, icon: "bolt.slash.fill", count: sorted.filter { $0.recovery.map { Int($0.rounded()) == 1 } == true }.count, picture: "ach-one-percent-club", perLevel: 1),
            .init(id: "strainSeeker", title: "Strain Seeker", group: .strain, shape: .diamond, icon: "dumbbell.fill", count: sorted.filter { ($0.strain ?? 0) >= 15.0 / 21 * 100 }.count, picture: "ach-strain-seeker", perLevel: 1),
            .init(id: "sleepSpecialist", title: "Sleep Specialist", group: .sleep, shape: .hexagon, icon: "moon.fill", count: sorted.filter { rest($0) >= 70 }.count),
            .init(id: "greenMonster", title: "Green Monster", group: .recovery, shape: .shield, icon: "leaf.fill", count: sorted.filter { ($0.recovery ?? 0) >= 67 }.count),
            .init(id: "greenWeek", title: "Green Week", group: .recovery, shape: .shield, icon: "calendar", count: greenWeeks),
            .init(id: "peakDay", title: "Peak Day", group: .recovery, shape: .shield, icon: "bolt.fill", count: sorted.filter { ($0.recovery ?? 0) >= 90 }.count),
            .init(id: "steadyStepper", title: "Steady Stepper", group: .strain, shape: .diamond, icon: "shoeprints.fill", count: sorted.filter { ($0.steps ?? 0) >= 10_000 }.count),
            .init(id: "allOut", title: "All Out Day", group: .strain, shape: .diamond, icon: "flame.fill", count: sorted.filter { ($0.strain ?? 0) >= strainAllOut }.count),
            .init(id: "jack", title: "Jack of All Trades", group: .other, shape: .diamond, icon: "square.grid.2x2.fill", count: kinds),
            .init(id: "walkStar", title: "Walk Star", group: .activities, shape: .seal, icon: "figure.walk", count: sport { $0.contains("walk") }),
            .init(id: "bubblegum", title: "Bubblegum Body", group: .activities, shape: .seal, icon: "figure.flexibility", count: sport { $0.contains("stretch") || $0.contains("yoga") || $0.contains("pilates") }),
            .init(id: "barbell", title: "Barbell Boss", group: .activities, shape: .seal, icon: "dumbbell", count: workouts.filter { NunaWorkoutKind.isStrength($0) }.count),
        ]
    }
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
    @State private var bodyAge: Double? = NunaHealthspan.lastBodyAge
    @State private var workouts: [WorkoutRow] = []
    @State private var filter: NunaAchievementDef.Group?

    private var list: [NunaAchievementDef] { NunaAchievementCatalog.build(days: repo.days, workouts: workouts, consistency: repo.importedSleep.compactMapValues(\.consistencyPct),
                                                                                  yearsYounger: NunaAchievementCatalog.yearsYounger(age: profile.age, bodyAge: bodyAge)) }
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
            NunaAchievementBadge(shape: a.shape, icon: a.icon, level: a.level, picture: a.picture, tier: a.tier)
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
