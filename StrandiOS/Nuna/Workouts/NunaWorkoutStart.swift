#if os(iOS)
import SwiftUI
import UIKit
import ActivityKit
import MapKit
import CoreLocation
import StrandDesign
import StrandAnalytics
import WhoopProtocol
import WhoopStore

/// What the wearer asked for before starting. The live screen shows progress against it and nudges once when it is met.
struct NunaWorkoutGoal: Equatable {
    /// Time, distance and a heart-rate zone are three targets, each on or off by itself: any one, any two, or all three.
    var timeOn = false
    var minutes = 30
    var distanceOn = false
    var km = 5.0
    var zoneOn = false
    var zone = 2

    var isFree: Bool { !timeOn && !distanceOn && !zoneOn }

    init() {}

    /// The goal of a session that is already running, read back from the target it carries (also after a restore).
    init(target: AppModel.WorkoutTarget?) {
        guard let target else { return }
        if let s = target.seconds { timeOn = true; minutes = max(1, s / 60) }
        if let m = target.meters { distanceOn = true; km = m / 1000 }
        if let z = target.zone { zoneOn = true; zone = z }
    }

    /// Anya's session as a target: its length and the zone most of it is spent in. A session under 30 minutes is shown as 30, the shortest
    /// the setup offers.
    static func suggested(by plan: DayPlan.Plan) -> NunaWorkoutGoal {
        var g = NunaWorkoutGoal()
        g.timeOn = true
        g.minutes = min(300, max(30, Int((Double(plan.totalMinutes) / 5).rounded()) * 5))
        g.zoneOn = true
        g.zone = min(max(plan.mainZone, 1), 5)
        return g
    }

    /// Where a target starts when switched on with nothing chosen: Zone 2 alone.
    static var zoneOnly: NunaWorkoutGoal { var g = NunaWorkoutGoal(); g.zoneOn = true; return g }

    /// A planning estimate on the internal 0-100 axis for this session's activity Strain. The zone sets how hard;
    /// time, or the distance at an assumed 6 min/km when there is no time, sets how long (with both, the time). With neither, a typical
    /// 45 minutes is assumed.
    var estimatedEffort: Double {
        let scale = UnitFormatter.effortScaleFactor
        let mins: Double = timeOn ? Double(minutes) : (distanceOn ? km * 6 : 45)
        if zoneOn {
            // The zone's effort at an hour, stretched or shrunk with the length of the session.
            let atHour = 3.6 + Double(zone) * 2.55
            let length = 0.35 + 0.65 * log(1 + mins / 30) / log(3)
            return min(20, atHour * length) / scale
        }
        if !timeOn && !distanceOn { return 3.6 / scale }
        return min(20, 2.8 + mins / 17) / scale
    }
}


/// Convert today's recovery-based optimal DAILY Strain band into the equivalent ACTIVITY Strain
/// needed to reach each point in that band. This uses the scorer's method-specific logarithmic
/// denominator; daily and activity display values are never subtracted directly.
private func optimalActivityEffortTarget(dayEffort: Double?, recovery: Double?, denominator: Double)
    -> (range: ClosedRange<Double>, midpoint: Double, dailyMidpoint: Double)? {
    guard let dailyBand = CoupledView.optimalStrainRange(recovery: recovery) else { return nil }
    let factor = UnitFormatter.effortScaleFactor
    let day = dayEffort ?? 0
    let lower = StrainScorer.activityEffortNeeded(
        day: day, targetDay: Double(dailyBand.lowerBound) / factor, denominator: denominator)
    let upper = StrainScorer.activityEffortNeeded(
        day: day, targetDay: Double(dailyBand.upperBound) / factor, denominator: denominator)
    let dailyMidpoint = Double(dailyBand.lowerBound + dailyBand.upperBound) / 2
    let midpoint = StrainScorer.activityEffortNeeded(
        day: day, targetDay: dailyMidpoint / factor, denominator: denominator)
    return (lower...upper, midpoint, dailyMidpoint)
}

// MARK: - Start (WorkoutStart)

struct NunaWorkoutStartView: View {
    let sport: String?
    /// Opened to carry on a session that is already running: straight to its live screen instead of the start screen.
    var resume = false
    @State private var didResume = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var liveState: LiveState
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var router: NavRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var planned: NavRouter.PlannedSession?
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""
    @AppStorage("nuna.workout.zoneBuzz") private var zoneBuzz = true
    @State private var chosen: String = "Running"
    @State private var goal = NunaWorkoutGoal()
    @State private var lastGoal = NunaWorkoutGoal.zoneOnly
    /// Anya's session for today (from Charge, yesterday's load and the wearer's own sessions); the target starts as this.
    @State private var dayPlan: NunaDayPlanResult?
    @State private var didApplyAnya = false
    @State private var showPicker = false
    @State private var showStartSettings = false
    @State private var showTargetSetup = false
    @State private var startAfterTargetSetup = false
    @State private var countdown: Int?
    @State private var live = false
    @StateObject private var locationPreview = NunaWorkoutLocationPreview()
    @AppStorage(RecentSportsPrefs.key) private var recentSportsRaw = ""
    /// GPS is opt-in: new activity sessions start with it off.
    /// Turning it on records the route and adds the Map tab on the live screen for distance sports.
    @State private var trackRoute = false

    private var isDistance: Bool { WorkoutCatalog.sport(named: chosen)?.isDistanceSport ?? false }
    /// A route is shown and recorded: a route sport with the switch on.
    private var showsRoute: Bool { isDistance && trackRoute }
    /// Lifting activities, which offer the Strength Trainer shortcut. "Strength" and "Strength Training" are one activity (the catalogue
    /// name is "Strength Training"), so a stored or picked old name is matched through the canonical sport too.
    private var isStrength: Bool {
        WorkoutSource.canonicalSport(chosen) == "Strength Training" || ["Weightlifting", "Powerlifting", "Bodybuilding"].contains(chosen)
    }
    /// The Sleep tab's own need and debt, so the target sheet judges the session against the same sleep the rest of the app shows.
    private var sleepDebtMin: Double? {
        let need = SleepModel.debtNeedMin(days: repo.days)
        let ledger = SleepDebt.ledger(series: repo.days.map { (day: $0.day, totalSleepMin: $0.totalSleepMin) }, needHours: need / 60)
        return ledger.nightCount > 0 ? ledger.magnitudeMin : nil
    }
    private var hasSupportingDetails: Bool { repo.today?.recovery != nil || planned != nil || isStrength }
    private var zoneSet: HRZoneSet { profile.hrZoneSet }
    private var distanceSystem: UnitSystem {
        UnitPrefs.resolveDistance(system: UnitSystem(rawValue: unitSystemRaw) ?? .metric, override: distanceSystemRaw)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                heroHeader
                heroHeartRate.padding(.top, 4)
                locationStatus
                activitySelector
                quickPicks
                targetCard
            }
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if hasSupportingDetails {
                    VStack(spacing: NunaSpacing.section) {
                        readiness
                        anyaPlan
                        strengthShortcut
                    }
                    .padding(.horizontal, NunaSpacing.screenH)
                    .padding(.vertical, NunaSpacing.cardInnerSmall)
                    .background(NunaPalette.card)
                }
                actionDock
            }
        }
        .background(NunaBackdrop())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            model.startRealtimeHR()
            if resume, !didResume, model.activeWorkout != nil { didResume = true; live = true }
            // A session suggested by the day plan: hold its main zone, and keep its length for the Time goal.
            if let p = router.plannedSession {
                router.plannedSession = nil
                planned = p
                goal.zoneOn = true; goal.zone = min(max(p.zone, 1), 5)
                goal.timeOn = true; goal.minutes = max(30, min(Int((Double(p.minutes) / 5).rounded()) * 5, 300))
                lastGoal = goal
            }
            if let s = planned?.sport, let match = WorkoutCatalog.sport(named: s) { chosen = match.name }
            if let sport { chosen = sport } else if let a = model.activeWorkout { chosen = a.sport }
            updateLocationPreview()
        }
        .task {
            dayPlan = await NunaDayPlanResult.load(repo: repo, profile: profile)
            applyAnyaDefaults()
        }
        .onDisappear { model.stopRealtimeHR(); locationPreview.stop() }
        .onChange(of: chosen) { _, _ in
            if !showsRoute, goal.distanceOn { goal.distanceOn = false }
            updateLocationPreview()
        }
        .onChange(of: trackRoute) { _, _ in
            // A distance target is read from the GPS route, so without one there is nothing to count.
            if !showsRoute, goal.distanceOn { goal.distanceOn = false }
            updateLocationPreview()
        }
        .sheet(isPresented: $showPicker) { sportPicker.nunaSheetChrome(detents: [.large]) }
        .sheet(isPresented: $showStartSettings) {
            NunaWorkoutStartSettings(zoneBuzz: $zoneBuzz)
                .nunaSheetChrome(detents: [.height(240)])
        }
        .sheet(isPresented: $showTargetSetup, onDismiss: {
            guard startAfterTargetSetup else { return }
            startAfterTargetSetup = false
            begin()
        }) {
            NunaWorkoutTargetSheet(
                goal: $goal,
                lastGoal: $lastGoal,
                startRequested: $startAfterTargetSetup,
                sport: chosen,
                isDistanceActivity: showsRoute,
                distanceSystem: distanceSystem,
                zones: zoneSet.zones,
                charge: repo.today?.recovery,
                dayEffort: repo.today?.strain,
                sleepDebtMin: sleepDebtMin,
                suggestion: dayPlan,
                hasActiveWorkout: model.activeWorkout != nil)
                .nunaSheetChrome(detents: [.large])
        }
        .fullScreenCover(isPresented: $live) {
            NunaLiveWorkoutView(goal: NunaWorkoutGoal(target: model.workoutTarget), zoneBuzz: zoneBuzz,
                                dayEffort: repo.today?.strain, recovery: repo.today?.recovery,
                                onClose: { live = false })
        }
        .overlay { if let c = countdown { countdownView(c) } }
    }

    // MARK: Header, activity, GPS

    /// Before the session starts: the heart rate as a beating disc in the colour of the current zone, with the strap's battery in it.
    private var heroHeartRate: some View {
        let bpm = model.bpm
        let zone = bpm.map { zoneSet.zoneNumber(forBPM: Double($0)) } ?? 0
        let range = zoneSet.zones.first(where: { $0.number == zone })
        let caption = range.map { String(localized: "Zone \(zone) · \(Int($0.lower.rounded()))–\(Int($0.upper.rounded())) bpm") }
        return NunaHeartBeat(bpm: bpm, color: NunaHeartBeat.zoneColor(zone), zone: zone, battery: liveState.batteryPct,
                             caption: caption, captionColor: NunaPalette.textSecondary)
    }

    /// Close on the left, "Start activity" in the middle, settings on the right.
    private var heroHeader: some View {
        ZStack {
            Text("Start activity")
                .font(.nuna(size: 15, weight: .heavy))
                .tracking(nunaTrackingLabel)
                .textCase(.uppercase)
                .foregroundStyle(NunaPalette.textPrimary)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.nuna(size: 18, weight: .bold))
                        .foregroundStyle(NunaPalette.textPrimary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                Spacer(minLength: 0)
                Button { showStartSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.nuna(size: 17, weight: .bold))
                        .foregroundStyle(NunaPalette.textPrimary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Activity settings"))
            }
        }
    }

    /// "Selected activity", the name with a chevron on the left and the GPS switch on the right (only for activities that can use GPS).
    private var activitySelector: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Selected activity")
                    .font(.nuna(size: 12, weight: .heavy))
                    .tracking(nunaTrackingLabel)
                    .textCase(.uppercase)
                    .foregroundStyle(NunaPalette.textSecondary)
                Button { showPicker = true } label: {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(chosen))
                            .font(.nuna(size: 26, weight: .heavy))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Image(systemName: "chevron.down")
                            .font(.nuna(size: 14, weight: .bold))
                    }
                    .foregroundStyle(NunaPalette.textPrimary)
                    .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Select activity"))
            }
            Spacer(minLength: 0)
            if isDistance { gpsToggle }
        }
    }

    private var gpsToggle: some View {
        HStack(spacing: 10) {
            Text("GPS")
                .font(.nuna(size: 14, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(NunaPalette.textPrimary.opacity(0.85))
            Toggle("", isOn: $trackRoute.animation(reduceMotion ? nil : .easeInOut(duration: 0.25)))
                .labelsHidden()
                .tint(NunaPalette.effortModerate)
        }
        .onChange(of: trackRoute) { _, _ in UISelectionFeedbackGenerator().selectionChanged() }
        .accessibilityElement(children: .combine)
    }

    /// Four activity shortcuts (the chosen one, then the recent ones) and a search tile that opens the full list.
    private var quickPicks: some View {
        let defaults = ["Walking", "Running", "Strength Training", "Yoga"]
        let recents = RecentSportsPrefs.decode(recentSportsRaw)
        var names = recents.isEmpty ? defaults : recents
        let canonical = WorkoutSource.canonicalSport(chosen)
        names.removeAll { WorkoutSource.canonicalSport($0) == canonical }
        names.insert(chosen, at: 0)
        let shown = Array(names.prefix(4))
        return HStack(spacing: 10) {
            ForEach(shown, id: \.self) { name in
                let selected = WorkoutSource.canonicalSport(name) == canonical
                Button { chosen = name } label: {
                    NunaActivityGlyph(name: name, size: 28)
                        .foregroundStyle(NunaPalette.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(NunaPalette.field, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous)
                                    .stroke(NunaPalette.effortModerate, lineWidth: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(name)))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Button { showPicker = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.nuna(size: 22, weight: .semibold))
                    .foregroundStyle(NunaPalette.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .overlay(RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous).stroke(NunaPalette.hairline, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Search activities"))
        }
    }

    // MARK: Inline target

    /// "<Activity> Target" with a switch, then Duration, Distance (GPS only) and Zone, each ticked and set on the spot.
    private var targetCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Toggle("", isOn: targetEnabledBinding)
                    .labelsHidden()
                    .tint(NunaPalette.effortModerate)
                Text("\(String(localized: String.LocalizationValue(chosen))) Target")
                    .font(.nuna(size: 20, weight: .heavy))
                    .foregroundStyle(NunaPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 8)

            let enabled = !goal.isFree
            targetRow(title: "Duration", unit: "min", on: $goal.timeOn, value: "\(goal.minutes)",
                      minus: { goal.minutes = max(5, goal.minutes - 5) }, plus: { goal.minutes = min(300, goal.minutes + 5) })
            if showsRoute {
                NunaDivider()
                let shown = distanceSystem == .imperial ? goal.km * UnitFormatter.milesPerKilometer : goal.km
                let step = distanceSystem == .imperial ? 0.5 / UnitFormatter.milesPerKilometer : 0.5
                targetRow(title: "Distance", unit: UnitFormatter.distanceUnit(distanceSystem), on: $goal.distanceOn,
                          value: String(format: "%.1f", locale: AppLanguage.activeLocale, shown),
                          minus: { goal.km = max(0.5, goal.km - step) }, plus: { goal.km = min(100, goal.km + step) })
            }
            NunaDivider()
            targetRow(title: "Zone", unit: "", on: $goal.zoneOn, value: "\(goal.zone)",
                      minus: { goal.zone = max(1, goal.zone - 1) }, plus: { goal.zone = min(5, goal.zone + 1) })
            if enabled {
                Button { showTargetSetup = true } label: {
                    HStack(spacing: 4) {
                        Text("Plan and effort estimate")
                        Image(systemName: "chevron.right")
                    }
                    .font(.nuna(size: NunaTypeSize.caption, weight: .semibold))
                    .foregroundStyle(NunaPalette.textSecondary)
                    .frame(minHeight: NoopButtonMetrics.minHitTarget, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(NunaPalette.card, in: RoundedRectangle(cornerRadius: NunaRadius.card, style: .continuous))
    }

    private func targetRow(title: LocalizedStringKey, unit: String, on: Binding<Bool>, value: String,
                           minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button {
                on.wrappedValue.toggle()
                lastGoal = goal.isFree ? lastGoal : goal
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                Image(systemName: on.wrappedValue ? "checkmark.square.fill" : "square")
                    .font(.nuna(size: 24, weight: .regular))
                    .foregroundStyle(on.wrappedValue ? NunaPalette.effortModerate : NunaPalette.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
            Text(title)
                .font(.nuna(size: 18, weight: .semibold))
                .foregroundStyle(NunaPalette.textPrimary)
            if !unit.isEmpty {
                Text("(\(unit))")
                    .font(.nuna(size: 16, weight: .regular))
                    .foregroundStyle(NunaPalette.textSecondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button(action: minus) { Image(systemName: "minus").frame(width: 36, height: 44) }
                Text(verbatim: on.wrappedValue ? value : "--")
                    .font(.nuna(size: 18, weight: .bold)).monospacedDigit()
                    .frame(minWidth: 44)
                Button(action: plus) { Image(systemName: "plus").frame(width: 36, height: 44) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(on.wrappedValue ? NunaPalette.textPrimary : NunaPalette.textSecondary.opacity(0.5))
            .disabled(!on.wrappedValue)
            .padding(.horizontal, 4)
            .background(NunaPalette.field, in: RoundedRectangle(cornerRadius: NunaRadius.iconTile, style: .continuous))
        }
        .frame(minHeight: 56)
    }

    private var locationStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: showsRoute ? "location.fill" : "location.slash")
                .font(.nuna(size: 12, weight: .bold))
            Text(locationStatusText)
                .font(.nuna(size: 12.5, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(NunaPalette.textSecondary)
        .frame(height: 24)
        .accessibilityElement(children: .combine)
    }

    private var locationStatusText: LocalizedStringKey {
        guard isDistance else { return "No GPS for this activity" }
        guard trackRoute else { return "GPS off" }
        switch locationPreview.status {
        case .ready: return "GPS on · Current location"
        case .requesting: return "Finding current location"
        case .denied: return "Location is off"
        }
    }

    // MARK: Plan + target

    @ViewBuilder private var anyaPlan: some View {
        if let planned {
            NunaAnyaNote {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("From WHOOP's plan")
                            .font(.nuna(size: 11.5, weight: .heavy))
                            .tracking(nunaTrackingLabel)
                            .textCase(.uppercase)
                            .foregroundStyle(NunaPalette.textSecondary)
                        Text(verbatim: planned.title)
                            .font(.nuna(size: 15.5, weight: .bold))
                            .foregroundStyle(NunaPalette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textCase(nil)
                    }
                    Spacer(minLength: 6)
                    Button { clearPlan() } label: {
                        Text("Clear")
                            .font(.nuna(size: 13, weight: .bold))
                            .foregroundStyle(NunaPalette.textPrimary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var targetSummary: String {
        var parts: [String] = []
        if goal.timeOn { parts.append(String(localized: "\(goal.minutes) min")) }
        if goal.distanceOn {
            let value = distanceSystem == .imperial ? goal.km * UnitFormatter.milesPerKilometer : goal.km
            parts.append(String(format: "%.1f %@", locale: AppLanguage.activeLocale, value, UnitFormatter.distanceUnit(distanceSystem)))
        }
        if goal.zoneOn { parts.append(String(localized: "Zone \(goal.zone)")) }
        return parts.isEmpty ? String(localized: "Off") : parts.joined(separator: " · ")
    }

    // MARK: Parts

    private var readiness: some View {
        let charge = repo.today?.recovery
        return Group {
            if let c = charge {
                HStack(spacing: 10) {
                    Image(systemName: "bolt").foregroundStyle(NunaPalette.textPrimary)
                    Text(verbatim: String(localized: "Recovery \(Int(c.rounded()))%. \(c >= 67 ? String(localized: "Ready for a hard session.") : (c >= 34 ? String(localized: "A steady session suits today.") : String(localized: "Keep it easy today.")))"))
                        .font(.nuna(size: 14, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 12).background(NunaPalette.tint(NunaPalette.charge), in: RoundedRectangle(cornerRadius: NunaRadius.pill, style: .continuous))
            }
        }
    }

    @Environment(\.nunaPushWorkout) private var pushWorkout

    @ViewBuilder private var strengthShortcut: some View {
        if isStrength {
            Button {
                pushWorkout(.gym)
            } label: {
                NunaCard(highlight: true) {
                    NunaListRow("Log sets and weights", description: "Open Strength Trainer to run a program or a freehand session", systemImage: "act:strength-trainer", showsChevron: true)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var actionDock: some View {
        VStack(spacing: 12) {
            Button { begin() } label: {
                HStack(spacing: 8) {
                    Image(systemName: model.activeWorkout == nil ? "play.fill" : "arrow.up.right")
                        .font(.nuna(size: 14, weight: .bold))
                    Text(model.activeWorkout == nil ? "Start activity" : "View active workout")
                        .font(.nuna(size: 17, weight: .heavy))
                }
                .foregroundStyle(NunaPalette.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(NunaPalette.accent, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, NunaSpacing.screenH)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(NunaPalette.card)
        .overlay(alignment: .top) { NunaDivider() }
    }

    private var targetEnabledBinding: Binding<Bool> {
        Binding(get: { !goal.isFree }, set: { enabled in
            withAnimation(.easeInOut(duration: 0.28)) {
                if enabled {
                    goal = lastGoal.isFree ? .zoneOnly : lastGoal
                    if !showsRoute, goal.distanceOn { goal.distanceOn = false }
                } else {
                    if !goal.isFree { lastGoal = goal }
                    goal = NunaWorkoutGoal()
                }
            }
            UISelectionFeedbackGenerator().selectionChanged()
        })
    }

    private var sportPicker: some View {
        NunaSportPicker(selection: $chosen) { showPicker = false }
    }

    /// The target starts as Anya's session, once, unless a plan was already sent here or the sport has no target to set.
    private func applyAnyaDefaults() {
        guard !didApplyAnya, let plan = dayPlan?.plan else { return }
        didApplyAnya = true
        guard planned == nil, goal.isFree, !isStrength else { return }
        goal = .suggested(by: plan)
        lastGoal = goal
    }

    private func clearPlan() {
        withAnimation(.easeInOut(duration: 0.2)) {
            planned = nil
            goal = NunaWorkoutGoal()
            lastGoal = .zoneOnly
        }
    }

    private func updateLocationPreview() {
        if showsRoute { locationPreview.start() } else { locationPreview.stop() }
    }

    private func countdownView(_ c: Int) -> some View {
        ZStack {
            NunaPalette.shade.opacity(0.85).ignoresSafeArea()
            VStack(spacing: 16) {
                Text(verbatim: "\(c)").font(.nuna(size: 120, weight: .bold, design: NunaType.design)).tracking(nunaTrackingNumber(120)).foregroundStyle(NunaPalette.mapOverlayText)
                Button("Cancel") { countdown = nil }.font(.nuna(size: 17, weight: .bold)).foregroundStyle(NunaPalette.mapOverlayText.opacity(0.8))
            }
        }
        .transition(.opacity)
    }

    private func begin() {
        if model.activeWorkout != nil { live = true; return }
        countdown = 3
        Task {
            for n in stride(from: 3, through: 1, by: -1) {
                guard countdown != nil else { return }
                countdown = n
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard countdown != nil else { return }
            countdown = nil
            RecentSportsPrefs.recordSelection(chosen)
            // The weather and air at the start, so the session can be read against them afterwards.
            Task { await EnvironmentStore.shared.refreshIfNeeded(maxAge: 20 * 60) }
            model.startWorkout(sport: chosen, trackRoute: isDistance ? trackRoute : nil)
            model.workoutTarget = goal.isFree ? nil : .init(
                seconds: goal.timeOn ? goal.minutes * 60 : nil,
                meters: goal.distanceOn ? goal.km * 1000 : nil,
                zone: goal.zoneOn ? goal.zone : nil)
            live = true
        }
    }
}

/// A lightweight location read used only to place the pre-workout map. Route recording remains owned by
/// `GpsWorkoutRecorder` and starts only after the user starts a distance workout.
@MainActor
private final class NunaWorkoutLocationPreview: NSObject, ObservableObject {
    enum Status: Equatable { case requesting, ready, denied }

    @Published private(set) var coordinate: CLLocationCoordinate2D?
    @Published private(set) var status: Status = .requesting

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 50
    }

    func start() {
        guard CLLocationManager.locationServicesEnabled() else { status = .denied; return }
        switch manager.authorizationStatus {
        case .notDetermined:
            status = .requesting
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            status = .requesting
            manager.startUpdatingLocation()
        case .denied, .restricted:
            status = .denied
        @unknown default:
            status = .denied
        }
    }

    func stop() { manager.stopUpdatingLocation() }
}

extension NunaWorkoutLocationPreview: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            status = .requesting
            manager.startUpdatingLocation()
        case .denied, .restricted:
            status = .denied
            manager.stopUpdatingLocation()
        case .notDetermined:
            status = .requesting
        @unknown default:
            status = .denied
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0 else { return }
        coordinate = latest.coordinate
        status = .ready
        manager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let locationError = error as? CLError, locationError.code == .denied { status = .denied }
    }
}

// MARK: - Start settings + Effort target

private struct NunaWorkoutStartSettings: View {
    @Binding var zoneBuzz: Bool
    @AppStorage(AudioCoachingPreferences.enabledKey) private var audioCoachOn = false
    /// The audio coach has a lot to set and a test button, so it opens in a sheet of its own, as tall as the screen.
    @State private var showAudioCoach = false

    var body: some View {
        VStack(spacing: NunaSpacing.section) {
            Text("Activity settings")
                .font(.nuna(size: NunaTypeSize.h3, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                .frame(maxWidth: .infinity).padding(.top, 4)
            NunaCard(small: true) {
                HStack(spacing: 14) {
                    NunaIconTile("applewatch.radiowaves.left.and.right", tint: NunaPalette.charge)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Silent buzz")
                            .font(.nuna(size: 16, weight: .heavy))
                            .foregroundStyle(NunaPalette.textPrimary)
                        Text("Buzz when you leave the selected heart-rate range or complete a target.")
                            .font(.nuna(size: 13, weight: .semibold))
                            .foregroundStyle(NunaPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $zoneBuzz)
                        .labelsHidden()
                        .tint(NunaPalette.charge)
                }
            }
            Button { showAudioCoach = true } label: {
                NunaCard(small: true) {
                    NunaListRow("Audio coach", subtitle: LocalizedStringKey(audioCoachOn ? String(localized: "On") : String(localized: "Off")),
                                systemImage: "speaker.wave.2", showsChevron: true)
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, NunaSpacing.screenH)
        .padding(.top, NunaSpacing.section)
        .background(NunaBackdrop())
        .sheet(isPresented: $showAudioCoach) {
            NunaAnyaVoiceCoachView()
                .nunaSheetChrome(detents: [.large])
        }
    }
}

private struct NunaWorkoutTargetSheet: View {
    @Binding var goal: NunaWorkoutGoal
    @Binding var lastGoal: NunaWorkoutGoal
    @Binding var startRequested: Bool
    let sport: String
    let isDistanceActivity: Bool
    let distanceSystem: UnitSystem
    let zones: [HRZone]
    let charge: Double?
    let dayEffort: Double?
    /// Recency-weighted sleep debt in minutes (nil without enough nights): the sleep half of how much the day can take.
    let sleepDebtMin: Double?
    /// Anya's session for today, shown under the zones and applied with one tap.
    let suggestion: NunaDayPlanResult?
    let hasActiveWorkout: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The card whose controls are open; the others show their value on one line.
    @State private var open: Kind?
    @ObservedObject private var environment = EnvironmentStore.shared
    /// The explanation of the figures above; off until the ? is pressed.
    @State private var showHelp = false
    private enum Kind: Hashable { case time, distance, zone }

    private static let maximumDistanceKm = 60.0
    private static let minimumMinutes = 30
    private static let timePresets = [30, 45, 60, 90, 120, 180]
    /// In kilometres: 3, 5, 10, 15, the half marathon and the marathon.
    private static let distancePresets = [3.0, 5.0, 10.0, 15.0, 21.0975, 42.195]
    private static let minimumDistanceKm = 1.0

    private var estimatedEffort: Double { goal.estimatedEffort }
    private func effortNumber(_ value: Double) -> String { String(format: "%.1f", locale: AppLanguage.activeLocale, value) }
    private var unit: String { UnitFormatter.distanceUnit(distanceSystem) }
    private var perKm: Double { distanceSystem == .imperial ? UnitFormatter.milesPerKilometer : 1 }

    var body: some View {
        VStack(spacing: 0) {
            header
            NunaDivider()
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        effortCard
                            .overlay(alignment: .topTrailing) { helpButton }
                            .padding(.top, 20).padding(.bottom, showHelp ? 4 : 8)
                        if showHelp { helpText.padding(.horizontal, NunaSpacing.screenH).padding(.bottom, 10).transition(.opacity) }
                        anyaCard
                            .padding(.horizontal, NunaSpacing.screenH).padding(.bottom, 20)
                        panel
                    }
                    .frame(minHeight: geo.size.height, alignment: .top)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            }
            startDock
        }
        .background(NunaBackdrop())
        .onAppear {
            if !isDistanceActivity, goal.distanceOn { goal.distanceOn = false }
            open = goal.timeOn ? .time : (goal.distanceOn ? .distance : (goal.zoneOn ? .zone : nil))
        }
    }

    // MARK: Help

    private var helpButton: some View {
        Button { withAnimation(reduceMotion ? nil : StrandMotion.gentle) { showHelp.toggle() } } label: {
            Image(systemName: "info")
                .font(.nuna(size: 16, weight: .bold))
                .foregroundStyle(showHelp ? NunaPalette.textPrimary : NunaPalette.textSecondary)
                .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 6)
        .accessibilityLabel(Text("About these figures"))
        .accessibilityAddTraits(showHelp ? .isSelected : [])
    }

    private var helpText: some View {
        Text("Strain adds up on a log scale, so two Strains are not simply summed. Activity strain is what this session alone would score. After activity is where your day would end: the higher your Strain already is, the less the same session adds. All figures are estimates.")
            .font(.nuna(size: NunaTypeSize.caption + 1, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary)
            .fixedSize(horizontal: false, vertical: true).textCase(nil)
    }

    // MARK: Panel (three targets, each on or off by itself)

    /// The lower panel, in the manner of a choice sheet: a title, then one square card per target.
    private var panel: some View {
        VStack(spacing: 8) {
            Text("Choose your target")
                .font(.nuna(size: NunaTypeSize.h3, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                .frame(maxWidth: .infinity).padding(.bottom, 4)
            ForEach(order, id: \.self) { targetCard($0) }
        }
        // The cards sit in from the edges, as in the choice sheet they follow.
        .padding(.horizontal, 40).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(NunaPalette.card, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous))
        .animation(reduceMotion ? nil : StrandMotion.gentle, value: order)
    }

    /// The targets that are on come first, in a fixed order; the ones that are off follow, so a target that is switched off drops to the bottom.
    private var order: [Kind] {
        let all: [Kind] = isDistanceActivity ? [.time, .distance, .zone] : [.time, .zone]
        return all.filter { isOn($0) } + all.filter { !isOn($0) }
    }

    private func isOn(_ k: Kind) -> Bool {
        switch k { case .time: return goal.timeOn; case .distance: return goal.distanceOn; case .zone: return goal.zoneOn }
    }

    private func setOn(_ k: Kind, _ on: Bool) {
        withAnimation(reduceMotion ? nil : StrandMotion.gentle) {
            switch k {
            case .time: goal.timeOn = on; if on { goal.minutes = max(goal.minutes, Self.minimumMinutes) }
            case .distance: goal.distanceOn = on; if on { setShown(max(goal.km * perKm, Self.minimumDistanceKm * perKm)) }
            case .zone: goal.zoneOn = on
            }
            if on { open = k } else if open == k { open = nil }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func tap(_ k: Kind) {
        if !isOn(k) { setOn(k, true); return }
        withAnimation(reduceMotion ? nil : StrandMotion.gentle) { open = open == k ? nil : k }
    }

    private func title(_ k: Kind) -> LocalizedStringKey {
        switch k { case .time: return "Time"; case .distance: return "Distance"; case .zone: return "Heart rate zone" }
    }

    /// Off: what the target does, in a line. On: the value it is set to.
    private func subtitle(_ k: Kind) -> String {
        switch k {
        case .time:
            return goal.timeOn ? String(localized: "\(goal.minutes) min") : String(localized: "Reach a set duration.")
        case .distance:
            guard goal.distanceOn else { return String(localized: "Reach a set distance.") }
            let v = String(format: "%.1f %@", locale: AppLanguage.activeLocale, goal.km * perKm, unit)
            if abs(goal.km - 42.195) < 0.05 { return v + " · " + String(localized: "Marathon") }
            if abs(goal.km - 21.0975) < 0.05 { return v + " · " + String(localized: "Half marathon") }
            return v
        case .zone:
            guard goal.zoneOn else { return String(localized: "Stay in a heart-rate zone.") }
            let band = zones.first(where: { $0.number == goal.zone })
            return band.map { String(localized: "Zone \(goal.zone)") + " · \(Int($0.lower.rounded()))–\(Int($0.upper.rounded())) bpm" } ?? String(localized: "Zone \(goal.zone)")
        }
    }

    private func targetCard(_ k: Kind) -> some View {
        let on = isOn(k)
        let expanded = on && open == k
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    Text(title(k)).font(.nuna(size: 15, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                        .foregroundStyle(NunaPalette.textPrimary)
                    Text(verbatim: subtitle(k)).font(.nuna(size: 13, weight: .semibold)).textCase(nil)
                        .foregroundStyle(NunaPalette.textSecondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 44)
                Toggle("", isOn: Binding(get: { isOn(k) }, set: { setOn(k, $0) }))
                    .labelsHidden().tint(NunaPalette.effortModerate).scaleEffect(0.75, anchor: .topTrailing)
            }
            .frame(minHeight: 40)
            if expanded { controls(k) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 68)
        .background(NunaPalette.tile, in: shape)
        .overlay(shape.stroke(NunaPalette.hairline, lineWidth: 1))
        .contentShape(shape)
        .onTapGesture { tap(k) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func controls(_ k: Kind) -> some View {
        switch k {
        case .time: timeControls
        case .distance: distanceControls
        case .zone: HStack(spacing: 8) { ForEach(1...5, id: \.self) { z in zoneTile(z) } }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.nuna(size: NunaTypeSize.h3, weight: .semibold))
                    .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close target settings"))
            NunaActivityGlyph(name: sport, size: 28)
            Text(LocalizedStringKey(sport)).font(.nuna(size: NunaTypeSize.h3, weight: .bold)).lineLimit(1)
            Spacer(minLength: 8)
            if !goal.isFree {
                Button { clear() } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.nuna(size: NunaTypeSize.h3, weight: .semibold))
                        .foregroundStyle(NunaPalette.textSecondary)
                        .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }
            Button("Done") { dismiss() }
                .font(.nuna(size: NunaTypeSize.sub, weight: .bold))
                .frame(minHeight: NoopButtonMetrics.minHitTarget)
                .buttonStyle(.plain)
        }
        .foregroundStyle(NunaPalette.textPrimary)
        .padding(.horizontal, NunaSpacing.screenH)
        .padding(.top, 8)
    }

    // MARK: Effort

    /// Effort now, the target and the day after it, on the sheet with no card behind them; the range that suits today is a dashed
    /// bracket under the bar. The After figure takes the colour of where the day would end against that range.
    private var effortCard: some View {
        let day = dayEffort ?? 0
        let sex = UserDefaults.standard.string(forKey: "profile.sex") ?? ""
        let denominator = StrainScorer.logMapDenominator(method: PuffinExperiment.effortMethod, sex: sex)
        let factor = UnitFormatter.effortScaleFactor
        let free = goal.isFree
        let after = free ? day : StrainScorer.effortAfter(day: day, adding: estimatedEffort, denominator: denominator)
        let dailyBand = CoupledView.optimalStrainRange(recovery: charge).map {
            (Double($0.lowerBound) / factor)...(Double($0.upperBound) / factor)
        }
        let activityTarget = optimalActivityEffortTarget(dayEffort: dayEffort, recovery: charge, denominator: denominator)
        let afterColor: Color = {
            guard !free, let b = dailyBand else { return NunaPalette.textPrimary }
            return after < b.lowerBound ? NunaPalette.textPrimary : (after <= b.upperBound ? NunaPalette.charge : NunaPalette.warning)
        }()
        return VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 8) {
                stat("Current\nStrain", dayEffort.map { effortNumber($0 * factor) } ?? "–")
                stat("After activity\n(est.)", free ? "–" : effortNumber(after * factor), color: afterColor)
            }
            .padding(.horizontal, NunaSpacing.screenH + 18)
            effortBar(activity: estimatedEffort, activityBand: activityTarget?.range,
                      activityTarget: activityTarget?.midpoint, free: free,
                      target: free ? nil : effortNumber(estimatedEffort * factor))
        }
        .animation(reduceMotion ? nil : StrandMotion.gentle, value: estimatedEffort)
    }

    /// The bar uses the ACTIVITY-Strain axis. Its white midpoint marker and bracket are the
    /// activity Strain required to land inside today's optimal DAILY Strain band.
    private func effortBar(activity: Double, activityBand: ClosedRange<Double>?, activityTarget: Double?,
                           free: Bool, target: String?) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let unit = w / 100
            let lo = (activityBand?.lowerBound ?? 0).clamped(0, 100) * unit
            let hi = (activityBand?.upperBound ?? 0).clamped(0, 100) * unit
            let end = (free ? 0 : activity).clamped(0, 100) * unit
            let marker = (activityTarget ?? 0).clamped(0, 100) * unit
            let barH: CGFloat = 22, top: CGFloat = 20
            let pillW: CGFloat = 74
            let pillX = min(max(end / 2, 62), w - 62)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(NunaPalette.field).frame(width: w, height: barH).offset(y: top)
                NunaHatch(colors: nunaEffortRingColors(activity)).frame(width: max(end, 0), height: barH).offset(y: top)
                if activityTarget != nil {
                    Rectangle().fill(NunaPalette.mapOverlayText).frame(width: 3, height: barH + 8)
                        .offset(x: max(marker - 1.5, 0), y: top - 4)
                }
                if let target {
                    Text("Activity strain").font(.nuna(size: 11, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                        .foregroundStyle(NunaPalette.charge).fixedSize().position(x: pillX, y: 6)
                    Text(verbatim: target)
                        .font(.nuna(size: 18, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .foregroundStyle(NunaPalette.charge)
                        .frame(width: pillW, height: 30)
                        .background(NunaPalette.canvas, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(NunaPalette.charge, lineWidth: 2))
                        .position(x: pillX, y: top + barH / 2)
                }
                if let activityBand {
                    Canvas { ctx, _ in
                        var p = Path()
                        let y0 = top + barH + 4, y1 = top + barH + 22, r: CGFloat = 8
                        p.move(to: CGPoint(x: lo, y: y0))
                        p.addLine(to: CGPoint(x: lo, y: y1 - r))
                        p.addQuadCurve(to: CGPoint(x: lo + r, y: y1), control: CGPoint(x: lo, y: y1))
                        p.addLine(to: CGPoint(x: hi - r, y: y1))
                        p.addQuadCurve(to: CGPoint(x: hi, y: y1 - r), control: CGPoint(x: hi, y: y1))
                        p.addLine(to: CGPoint(x: hi, y: y0))
                        ctx.stroke(p, with: .color(NunaPalette.textSecondary.opacity(0.7)), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 3]))
                    }
                    Text(verbatim: "\(effortNumber(activityBand.lowerBound * UnitFormatter.effortScaleFactor))–\(effortNumber(activityBand.upperBound * UnitFormatter.effortScaleFactor))")
                        .font(.nuna(size: NunaTypeSize.caption, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .foregroundStyle(NunaPalette.textSecondary)
                        .padding(.horizontal, 8).background(NunaPalette.canvas)
                        .position(x: (lo + hi) / 2, y: top + barH + 22)
                }
            }
        }
        .frame(height: activityBand == nil ? 42 : 74)
        .padding(.bottom, 16)
    }

    private func stat(_ label: LocalizedStringKey, _ value: String, color: Color = NunaPalette.textPrimary) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value).font(.nuna(size: 34, weight: .bold, design: NunaType.design)).tracking(nunaTrackingNumber(34))
                .foregroundStyle(color).monospacedDigit().contentTransition(.numericText())
            Text(label).font(.nuna(size: 11, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                .foregroundStyle(NunaPalette.textSecondary).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private static func hoursText(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    // MARK: Time and distance controls

    private var timeControls: some View {
        valuePanel(value: "\(goal.minutes)", unit: String(localized: "min"),
                   up: { goal.minutes = min(300, max(Self.minimumMinutes, goal.minutes + 5)) },
                   down: { goal.minutes = max(Self.minimumMinutes, goal.minutes - 5) },
                   canUp: goal.minutes < 300, canDown: goal.minutes > Self.minimumMinutes,
                   templates: Self.timePresets.map { m in (m.formatted(), goal.minutes == m, { goal.minutes = m }) })
    }

    private var distanceControls: some View {
        let shown = goal.km * perKm
        let step = shown < 10 ? 0.5 : 1.0
        return valuePanel(value: String(format: "%.1f", locale: AppLanguage.activeLocale, shown), unit: unit,
                          up: { setShown(shown + step) }, down: { setShown(shown - step) },
                          canUp: shown < Self.maximumDistanceKm * perKm - 0.001,
                          canDown: shown > Self.minimumDistanceKm * perKm + 0.001,
                          templates: Self.distancePresets.map { km in
                              (Self.presetLabel(km * perKm), abs(goal.km - km) < 0.01, { goal.km = km })
                          })
    }

    private static func presetLabel(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// The value on the left with a triangle above to raise it and one below to lower it; on the right, six templates in two rows of three.
    private func valuePanel(value: String, unit: String, up: @escaping () -> Void, down: @escaping () -> Void,
                            canUp: Bool, canDown: Bool, templates: [(String, Bool, () -> Void)]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(spacing: 2) {
                triangle("arrowtriangle.up.fill", enabled: canUp, action: up).accessibilityLabel(Text("Increase"))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: value)
                        .font(.nuna(size: 38, weight: .bold, design: NunaType.design)).tracking(nunaTrackingNumber(38))
                        .foregroundStyle(NunaPalette.textPrimary).monospacedDigit().contentTransition(.numericText())
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(verbatim: unit).font(.nuna(size: NunaTypeSize.sub, weight: .bold)).foregroundStyle(NunaPalette.textSecondary)
                }
                .frame(height: 40)
                triangle("arrowtriangle.down.fill", enabled: canDown, action: down).accessibilityLabel(Text("Decrease"))
            }
            .frame(width: 128)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(templates.indices, id: \.self) { i in template(templates[i]) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func triangle(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : StrandMotion.gentle) { action() }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Image(systemName: symbol).font(.nuna(size: 20, weight: .bold))
                .foregroundStyle(enabled ? NunaPalette.textPrimary : NunaPalette.textMuted.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }

    private func template(_ item: (String, Bool, () -> Void)) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : StrandMotion.gentle) { item.2() }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Text(verbatim: item.0).font(.nuna(size: NunaTypeSize.h3, weight: .bold, design: NunaType.design)).monospacedDigit()
                .foregroundStyle(item.1 ? NunaPalette.effortModerate : NunaPalette.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                .background(NunaPalette.field, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous).stroke(item.1 ? NunaPalette.effortModerate : NunaPalette.hairline, lineWidth: item.1 ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item.1 ? .isSelected : [])
    }

    private func setShown(_ value: Double) {
        goal.km = min(max(value / perKm, Self.minimumDistanceKm), Self.maximumDistanceKm)
    }

    // MARK: Heart-rate zone tiles

    private func zoneTile(_ z: Int) -> some View {
        let on = goal.zoneOn && goal.zone == z
        let color = NunaHeartBeat.zoneColor(z)
        return Button {
            withAnimation(reduceMotion ? nil : StrandMotion.gentle) {
                if on { goal.zoneOn = false } else { goal.zoneOn = true; goal.zone = z }
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            VStack(spacing: 2) {
                Text(verbatim: "\(z)").font(.nuna(size: 22, weight: .bold, design: NunaType.design))
                Text("Zone").font(.nuna(size: 10, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
            }
            .foregroundStyle(on ? NunaHeartBeat.inkColor(zone: z, hasReading: true) : color)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(on ? color : NunaPalette.field, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous).stroke(on ? .clear : color.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Zone \(z)"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Anya's suggestion

    /// Anya's session for today in one sentence, with the tap that applies it. The target starts as this already.
    @ViewBuilder private var anyaCard: some View {
        if let suggestion {
            let suggested = NunaWorkoutGoal.suggested(by: suggestion.plan)
            let applied = goal.timeOn && !goal.distanceOn && goal.minutes == suggested.minutes && goal.zoneOn && goal.zone == suggested.zone
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image("WHOOPCoachLogo").resizable().scaledToFit().frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: sentence(suggestion))
                            .font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(NunaPalette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true).textCase(nil)
                        // Outdoor sports only: when the weather or the air is against it, one more line says so.
                        if isDistanceActivity, environment.isActive, let snap = environment.snapshot,
                           Date().timeIntervalSince1970 - Double(snap.ts) < 3 * 3600,
                           let a = environment.advice, let line = NunaInsightText.environmentShort(a, snap) {
                            Text(verbatim: line).font(.nuna(size: NunaTypeSize.caption + 1, weight: .bold)).foregroundStyle(NunaEnvironmentFormat.levelColor(a.level))
                                .fixedSize(horizontal: false, vertical: true).textCase(nil)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if applied {
                        Image(systemName: "checkmark.circle.fill").font(.nuna(size: 22, weight: .semibold)).foregroundStyle(NunaPalette.charge)
                            .accessibilityLabel(Text("Applied"))
                    } else {
                        Button {
                            withAnimation(reduceMotion ? nil : StrandMotion.gentle) { goal = suggested; open = .time }
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            Text("Use").font(.nuna(size: NunaTypeSize.sub, weight: .bold)).foregroundStyle(NunaPalette.mapOverlayText)
                                .padding(.horizontal, 16).frame(height: 34).background(NunaPalette.effortModerate, in: RoundedRectangle(cornerRadius: NunaRadius.pill, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                // No card behind it: a line that fades out at both ends sets it apart.
                LinearGradient(colors: [.clear, NunaPalette.charge.opacity(0.7), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 1)
            }
        } else if charge == nil {
            Text("WHOOP suggests a session once today's Recovery is ready.")
                .font(.nuna(size: NunaTypeSize.caption + 1, weight: .semibold)).foregroundStyle(NunaPalette.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The suggested session reports the activity Strain needed to reach today's optimal daily midpoint.
    private func sentence(_ s: NunaDayPlanResult) -> String {
        let title = s.title.prefix(1).lowercased() + s.title.dropFirst()
        let sex = UserDefaults.standard.string(forKey: "profile.sex") ?? ""
        let denominator = StrainScorer.logMapDenominator(method: PuffinExperiment.effortMethod, sex: sex)
        guard let target = optimalActivityEffortTarget(dayEffort: dayEffort, recovery: charge, denominator: denominator) else {
            return String(localized: "WHOOP suggests \(title) for Recovery \(s.charge).")
        }
        let activity = effortNumber(target.midpoint * UnitFormatter.effortScaleFactor)
        let daily = effortNumber(target.dailyMidpoint)
        if target.midpoint <= 0 {
            return String(localized: "WHOOP suggests \(title) for Recovery \(s.charge). Today's optimal Strain target (\(daily)) is already reached.")
        }
        return String(localized: "WHOOP suggests \(title) for Recovery \(s.charge) (+\(activity) activity Strain to reach today's optimal Strain of \(daily)).")
    }

    // MARK: Actions

    private func clear() {
        withAnimation(reduceMotion ? nil : StrandMotion.gentle) {
            if !goal.isFree { lastGoal = goal }
            let minutes = goal.minutes, km = goal.km, zone = goal.zone
            goal = NunaWorkoutGoal()
            goal.minutes = minutes; goal.km = km; goal.zone = zone
            open = nil
        }
    }

    private var startDock: some View {
        VStack(spacing: 0) {
            NunaDivider()
            Button {
                if !goal.isFree { lastGoal = goal }
                startRequested = true
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: hasActiveWorkout ? "arrow.up.right" : "play.fill").font(.nuna(size: 14, weight: .bold))
                    Text(hasActiveWorkout ? "View active workout" : "Start activity").font(.nuna(size: 17, weight: .heavy))
                }
                .foregroundStyle(NunaPalette.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(NunaPalette.accent, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.vertical, 12)
        }
        .background(NunaPalette.card)
    }
}

// MARK: - Live (in-exercise)

struct NunaLiveWorkoutView: View {
    let goal: NunaWorkoutGoal
    let zoneBuzz: Bool
    let dayEffort: Double?
    let recovery: Double?
    let onClose: () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var repo: Repository
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("workoutKeepScreenOn") private var keepScreenOn = false
    @AppStorage("nuna.live.hideBpm") private var hideBpm = false
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""
    @State private var confirmEnd = false
    @State private var goalHit = false
    @State private var distanceHit = false
    @State private var lastBuzz = Date.distantPast
    @State private var selectedTab = LiveTab.effort
    @State private var showCamera = false
    /// Whether iOS lets this app run Live Activities; read once and on change, not on every redraw of the live screen.
    @State private var liveActivitiesOn = true
    @State private var sessionSteps: Int?
    @State private var savedActivity: NunaWorkoutKey?
    @State private var savedActivityRow: WorkoutRow?
    @State private var openingSavedActivity = false
    @State private var saveError: String?
    /// The machine's own distance counter when the session began, so only the session's share is shown.
    @State private var treadmillBase: Int?
    /// The saved activity opens by itself once; coming back from it does not open it again.
    @State private var autoOpened = false
    /// The last 45 seconds of (active seconds, metres), for the pace right now.
    @State private var recentFixes: [(t: Double, d: Double)] = []
    /// The active second at which each whole kilometre (or mile) was passed; nil where it went by while the screen was away.
    @State private var splitMarks: [Double?] = []

    private var zoneSet: HRZoneSet { model.profile.hrZoneSet }
    private enum LiveTab: Hashable { case effort, heartRate, map }
    private struct StepWindow: Hashable {
        let start: Int
        let end: Int
        let sport: String
        let refresh: Int
    }

    private func stepWindow(_ workout: AppModel.ActiveWorkout, now: Date) -> StepWindow {
        let end = workout.pausedAt.map { Int($0.timeIntervalSince1970) } ?? (Int(now.timeIntervalSince1970) / 15 * 15)
        return StepWindow(start: Int(workout.start.timeIntervalSince1970), end: end, sport: workout.sport, refresh: repo.refreshSeq)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                NunaBackdrop()
                if let w = model.activeWorkout {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        content(w, now: tick.date)
                    }
                } else {
                    finished
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $savedActivity) { key in
                NunaWorkoutSummaryView(key: key, initialRow: savedActivityRow)
            }
            // Back from the summary of a session that has ended leaves the live screen too: there is nothing left on it.
            .onChange(of: savedActivity == nil) { _, gone in if gone, autoOpened || model.activeWorkout == nil, model.lastWorkout != nil { onClose() } }
        }
        .background {
            TwoFingerWorkoutMinimizeSwipe {
                guard model.activeWorkout != nil else { return }
                onClose()
            }
            .frame(width: 1, height: 1)
        }
        .task {
            let info = ActivityAuthorizationInfo()
            liveActivitiesOn = info.areActivitiesEnabled
            for await on in info.activityEnablementUpdates { liveActivitiesOn = on }
        }
        .onAppear {
            model.startRealtimeHR()
            holdScreenAwake()
            // A session picked up after the app was killed: targets already passed are not announced or buzzed a second time.
            if let w = model.activeWorkout {
                if goal.timeOn, w.elapsed(at: Date()) >= Double(goal.minutes * 60) { goalHit = true }
                if goal.distanceOn, model.gpsRecorder.distanceM >= goal.km * 1000 { distanceHit = true }
            }
        }
        .onDisappear {
            // Minimising the screen must not stop HR sampling for the still-running workout.
            if model.activeWorkout == nil { model.stopRealtimeHR() }
            ScreenIdle.keepAwake(false)
        }
        // iOS can drop the "keep awake" flag while the app is away (lock screen, another app, a sync that finished), so it is asked for
        // again every time the app comes back to the front.
        .onChange(of: scenePhase) { _, phase in if phase == .active { holdScreenAwake() } }
        .onChange(of: keepScreenOn) { _, _ in holdScreenAwake() }
        .onChange(of: model.activeWorkout == nil) { _, ended in
            if ended {
                model.stopRealtimeHR()
                ScreenIdle.keepAwake(false)
            }
        }
        .nunaEndFlow(isPresented: $confirmEnd, subject: .workout, save: { finishAndOpenActivity() }, discard: { model.discardWorkout(); onClose() })
    }

    /// Wait for the saved row before opening its detail; unsaved sessions retain a clear way back.
    private var finished: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Activity finished").font(.nuna(size: NunaTypeSize.h1, weight: .heavy, design: NunaType.design)).foregroundStyle(NunaPalette.textPrimary).padding(.top, 40)
                if let last = model.lastWorkout {
                    Text(verbatim: WorkoutSource.displaySport(last.sport) + " · " + NunaWorkoutFormat.duration(last.durationS)).font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary)
                    if openingSavedActivity {
                        ProgressView("Saving activity…")
                            .tint(NunaPalette.effortModerate)
                    } else {
                        if let saveError {
                            Text(verbatim: saveError)
                                .font(.nuna(size: NunaTypeSize.sub, weight: .regular))
                                .foregroundStyle(NunaPalette.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        Button("View activity") { openSavedActivity(last) }
                            .font(.nuna(size: NunaTypeSize.h3, weight: .bold))
                            .foregroundStyle(NunaPalette.effortModerate)
                            .frame(minHeight: NoopButtonMetrics.minHitTarget)
                    }
                    Button("Done", action: onClose)
                        .font(.nuna(size: NunaTypeSize.sub, weight: .semibold))
                        .foregroundStyle(NunaPalette.textSecondary)
                        .frame(minHeight: NoopButtonMetrics.minHitTarget)
                } else {
                    Text("The activity was not saved. It needs at least one minute and recorded heart rate or a GPS route.").font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary)
                    Button(action: onClose) { Text("OK").font(.nuna(size: 17, weight: .bold)).foregroundStyle(NunaPalette.onAccent).frame(maxWidth: .infinity).frame(height: 54).background(NunaPalette.accent, in: RoundedRectangle(cornerRadius: NunaRadius.pill, style: .continuous)) }.buttonStyle(.plain).padding(.top, 8)
                }
            }
            .padding(.horizontal, NunaSpacing.screenH).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        // However the session ended, the saved activity opens by itself; this page is only the way back when it could not be saved or loaded.
        .task {
            guard let last = model.lastWorkout, savedActivity == nil, !autoOpened else { return }
            autoOpened = true
            openSavedActivity(last)
        }
    }

    /// The summary opens at once from the row just built; the screen fills in the heart-rate curve and the rest as the save lands. Waiting for
    /// the store first left the wearer on a "Saving activity" page for seconds.
    private func finishAndOpenActivity() {
        model.endWorkout()
        guard let row = model.lastWorkout else { return }
        savedActivityRow = row
        savedActivity = NunaWorkoutKey(startTs: row.startTs, sport: row.sport, source: row.source)
    }

    private func openSavedActivity(_ row: WorkoutRow) {
        guard !openingSavedActivity else { return }
        openingSavedActivity = true
        saveError = nil
        Task {
            defer { openingSavedActivity = false }
            guard let store = await repo.storeHandle() else {
                saveError = String(localized: "The saved activity could not be loaded. Please try again.")
                return
            }
            do {
                for attempt in 0..<8 {
                    let rows = try await store.workouts(deviceId: model.deviceId, from: row.startTs, to: row.startTs, limit: 10)
                    if rows.contains(where: { $0.sport == row.sport && $0.source == row.source }) {
                        let visible = await repo.workoutRows()
                        let resolved = visible.first(where: { $0.startTs == row.startTs && $0.sport == row.sport })
                            ?? visible.first(where: { WorkoutSource.sameActivity($0, row) }) ?? row
                        savedActivityRow = resolved
                        savedActivity = NunaWorkoutKey(startTs: resolved.startTs, sport: resolved.sport, source: resolved.source)
                        return
                    }
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 125_000_000)
                }
                saveError = String(localized: "The activity is still being saved. Please try opening it again in a moment.")
            } catch {
                saveError = String(localized: "The saved activity could not be loaded. Please try again.")
            }
        }
    }

    private static let zoneColors = NunaHeartBeat.zoneColors
    private var distanceSystem: UnitSystem { UnitPrefs.resolveDistance(system: UnitSystem(rawValue: unitSystemRaw) ?? .metric, override: distanceSystemRaw) }

    private enum ZoneState { case none, inZone, below, above, farAbove }

    private func content(_ w: AppModel.ActiveWorkout, now: Date) -> some View {
        let elapsed = w.elapsed(at: now)
        #if DEBUG
        // `--demo-bpm=140` shows the live screen with that heart rate, to look at a zone without a strap.
        let bpm = CommandLine.arguments.first(where: { $0.hasPrefix("--demo-bpm=") }).flatMap { Int($0.dropFirst("--demo-bpm=".count)) } ?? model.bpm
        #else
        let bpm = model.bpm
        #endif
        let zone = bpm.map { zoneSet.zoneNumber(forBPM: Double($0)) } ?? 0
        let gps = model.gpsRecorder
        let state = zoneState(bpm: bpm, zone: zone)
        let tone = tone(zone: zone, state: state)
        let calories = kcal(w)
        // GPS on: a third tab with the map. With GPS off the screen has just Strain and Heart rate.
        let routeOn = usesRoute(w)
        let tab: LiveTab = (selectedTab == .map && !routeOn) ? .effort : selectedTab
        var tabOptions: [(value: LiveTab, title: LocalizedStringKey)] = [(.effort, "Strain"), (.heartRate, "Heart rate")]
        if routeOn { tabOptions.append((.map, "Map")) }
        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                header(w)
                if !goal.isFree { sessionProgress(w, elapsed: elapsed, distance: gps.distanceM) }
                NunaPageTabs(tabOptions, selection: $selectedTab)
                    .transaction { if reduceMotion { $0.disablesAnimations = true } }
            }
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.top, 8)
            GeometryReader { viewport in
                if tab == .map {
                    mapTab(w, distance: gps.distanceM)
                } else {
                    ScrollView {
                        VStack(spacing: NunaSpacing.section) {
                            if tab == .heartRate {
                                heartRateTab(w, bpm: bpm, zone: zone, now: now, height: viewport.size.height,
                                             guidance: goal.zoneOn ? guidance(bpm: bpm, state: state).map { ($0, state == .inZone ? NunaPalette.textPrimary : tone) } : nil)
                            } else {
                                activityRing(w, bpm: bpm, zone: zone, color: tone,
                                             size: min(330,
                                                       max(188, viewport.size.height - NunaSpacing.section * 2 - 80)))
                                effortHeartRate(bpm: bpm, color: tone)
                            }
                            if !liveActivitiesOn { liveActivityOffCard }
                        }
                        .padding(.vertical, NunaSpacing.section)
                        .padding(.horizontal, NunaSpacing.screenH)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            // The tabs swap at once: only the underline above moves. A fade between a ring and a beating disc made the switch feel late.
            .transaction(value: selectedTab) { $0.animation = nil }
            VStack(spacing: NunaSpacing.section) {
                switch tab {
                case .heartRate: heartTabStatistics(w, calories: calories)
                case .map: mapStatistics(w)
                case .effort: metricRow(w, calories: calories)
                }
            }
            .transaction(value: selectedTab) { $0.animation = nil }
            .padding(.horizontal, NunaSpacing.screenH)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controls(w, elapsed: elapsed)
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.vertical, 12)
            .background(NunaPalette.canvas)
            .overlay(alignment: .top) { NunaDivider() }
        }
        .fullScreenCover(isPresented: $showCamera) { NunaLiveCameraView(hideBpm: hideBpm).environmentObject(model) }
        .onChange(of: Int(elapsed)) { _, _ in
            checkGoal(elapsed: elapsed, zone: zone, distance: gps.distanceM)
            if routeOn { trackPace(distance: gps.distanceM, elapsed: elapsed) }
        }
        .onChange(of: routeOn) { _, on in if !on, selectedTab == .map { selectedTab = .effort } }
        .task(id: stepWindow(w, now: now)) {
            let window = stepWindow(w, now: now)
            let steps = await NunaLiveMetrics.steps(sport: w.sport, from: window.start, to: window.end, repo: repo, ticksPerStep: model.profile.stepTicksPerStep)
            guard !Task.isCancelled, model.activeWorkout?.start == w.start else { return }
            sessionSteps = steps
        }
    }

    // MARK: header + ring

    private func header(_ w: AppModel.ActiveWorkout) -> some View {
        let title = String(localized: String.LocalizationValue(w.sport))
        // A running session has no way out but End (reached through Pause), so there is one window to be in, and the page says only what it is.
        return Text(verbatim: title).font(.nuna(size: NunaTypeSize.sub, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
            .foregroundStyle(NunaPalette.textPrimary).lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    /// The Heart rate tab: the beating disc in the colour of the current zone (see `NunaHeartBeat`). With the heart rate hidden and a route being
    /// recorded, the tab shows the map of the run instead.
    private func heartRateBeat(bpm: Int?, zone: Int, width: CGFloat, height: CGFloat, showMap: Bool, guidance: (text: String, color: Color)?) -> some View {
        let range = zoneSet.zones.first(where: { $0.number == zone })
        let caption = range.map { String(localized: "Zone \(zone) · \(Int($0.lower.rounded()))–\(Int($0.upper.rounded())) bpm") }
        let level = bpm.map { NunaLiveMetrics.barPosition(bpm: $0, zoneSet: zoneSet) }
        // The ring takes the room the zone bar used to: as wide as the page allows, and as tall as the page leaves.
        let room = height - NunaSpacing.section * 2 - (guidance == nil ? 8 : 44)
        let ring = max(200, min(width - NunaSpacing.screenH * 2 - 8, room))
        return Group {
            if showMap {
                NunaLiveRouteMap(gps: model.gpsRecorder)
                    .frame(maxWidth: .infinity).frame(height: max(height - NunaSpacing.section * 2, 220))
                    .clipShape(RoundedRectangle(cornerRadius: NunaRadius.card, style: .continuous))
            } else {
                VStack(spacing: 14) {
                    // The ring and the disc are the colour of the zone the heart rate is in; whether that is the zone aimed for is said in words.
                    NunaZoneRing(bpm: bpm, zone: zone, level: hideBpm ? nil : level, numberText: hideBpm ? "•••" : nil,
                                 caption: hideBpm ? nil : caption, targetZone: goal.zoneOn ? goal.zone : nil, size: ring)
                    if let guidance {
                        Text(verbatim: guidance.text).font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(guidance.color)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: max(height - NunaSpacing.section * 2, 0), alignment: .center)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { hideBpm.toggle() } label: {
                Image(systemName: hideBpm ? "eye" : "eye.slash")
                    .font(.nuna(size: NunaTypeSize.h3, weight: .semibold))
                    .foregroundStyle(showMap ? NunaPalette.mapOverlayText : NunaPalette.textSecondary)
                    .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
                    .background(showMap ? AnyShapeStyle(.black.opacity(0.45)) : AnyShapeStyle(Color.clear), in: Circle())
                    .padding(showMap ? 8 : 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(hideBpm ? "Show bpm" : "Hide bpm"))
        }
    }

    // MARK: heart rate tab (screenshot style)

    /// The Heart rate tab: the reading large, its zone, and a bar of the six zones (0 to 5) with the time spent in each so far.
    private func heartRateTab(_ w: AppModel.ActiveWorkout, bpm: Int?, zone: Int, now: Date, height: CGFloat,
                              guidance: (text: String, color: Color)?) -> some View {
        let seconds = zoneSeconds(w, now: now)
        let hasReading = bpm != nil
        return VStack(spacing: 6) {
            Spacer(minLength: 12)
            Text(verbatim: hideBpm ? "•••" : (bpm.map(String.init) ?? "–"))
                .font(.nuna(size: 124, weight: .bold, design: NunaType.design))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(NunaPalette.textPrimary)
                .contentTransition(.numericText())
            Text("Heart rate")
                .font(.nuna(size: 24, weight: .semibold))
                .foregroundStyle(NunaPalette.textSecondary)
            Text(verbatim: String(localized: "Zone \(hasReading ? zone : 0)"))
                .font(.nuna(size: 28, weight: .bold))
                .foregroundStyle(NunaPalette.textPrimary)
                .padding(.top, 10)
            if let guidance {
                Text(verbatim: guidance.text).font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(guidance.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            Spacer(minLength: 24)
            zoneBar(seconds: seconds, current: hasReading ? zone : nil)
            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, minHeight: max(height - NunaSpacing.section * 2, 0))
        .overlay(alignment: .topTrailing) {
            Button { hideBpm.toggle() } label: {
                Image(systemName: hideBpm ? "eye" : "eye.slash")
                    .font(.nuna(size: NunaTypeSize.h3, weight: .semibold))
                    .foregroundStyle(NunaPalette.textSecondary)
                    .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(hideBpm ? "Show bpm" : "Hide bpm"))
        }
    }

    /// Six segments, Zone 0 to Zone 5, each with the time spent in it; the one the heart rate is in is full colour and taller, and named.
    private func zoneBar(seconds: [Int], current: Int?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<6, id: \.self) { z in
                let isCurrent = current == z
                let color = z == 0 ? NunaPalette.hairline : NunaHeartBeat.zoneColors[z - 1]
                VStack(spacing: 8) {
                    Capsule()
                        .fill(color.opacity(isCurrent ? 1 : 0.5))
                        .frame(height: isCurrent ? 16 : 8)
                        .overlay { if isCurrent { Capsule().stroke(NunaPalette.textPrimary, lineWidth: 2) } }
                        .frame(height: 16)
                    Text(verbatim: zoneClock(seconds[z]))
                        .font(.nuna(size: 16, weight: .bold)).monospacedDigit()
                        .minimumScaleFactor(0.7).lineLimit(1)
                        .foregroundStyle(isCurrent ? NunaPalette.textPrimary : NunaPalette.textSecondary)
                    Text(verbatim: isCurrent ? String(localized: "Zone \(z)") : " ")
                        .font(.nuna(size: 13, weight: .semibold))
                        .foregroundStyle(NunaPalette.textPrimary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: String(localized: "Zone \(z)") + " " + zoneClock(seconds[z])))
            }
        }
    }

    private func zoneClock(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Seconds spent in each zone (index 0 to 5) from the session's own heart-rate samples; a gap longer than 10 seconds counts as 10.
    private func zoneSeconds(_ w: AppModel.ActiveWorkout, now: Date) -> [Int] {
        var out = [Double](repeating: 0, count: 6)
        let samples = w.samples
        let endTs = Int((w.pausedAt ?? now).timeIntervalSince1970)
        for i in samples.indices {
            let next = i + 1 < samples.count ? samples[i + 1].ts : endTs
            let dt = Double(min(max(next - samples[i].ts, 0), 10))
            out[min(max(zoneSet.zoneNumber(forBPM: Double(samples[i].bpm)), 0), 5)] += dt
        }
        return out.map { Int($0.rounded()) }
    }

    /// Strain, average heart rate and calories as big figures under a label.
    private func heartTabStatistics(_ w: AppModel.ActiveWorkout, calories: Int?) -> some View {
        let strain = w.samples.isEmpty ? "--" : String(format: "%.1f", locale: AppLanguage.activeLocale, w.liveStrain * UnitFormatter.effortScaleFactor)
        return bigStatRow([
            (strain, "Strain"),
            (w.avgHr > 0 ? "\(w.avgHr)" : "--", "Avg. HR (bpm)"),
            (calories.map(String.init) ?? "--", "Calories")
        ])
    }

    private func bigStatRow(_ items: [(value: String, label: LocalizedStringKey)]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(items.indices, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(verbatim: items[i].value)
                        .font(.nuna(size: 40, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .foregroundStyle(NunaPalette.textPrimary)
                    Text(items[i].label)
                        .font(.nuna(size: 15, weight: .semibold))
                        .foregroundStyle(NunaPalette.textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: map tab

    /// The Map tab: the run so far on a map, with the distance large over its lower edge.
    private func mapTab(_ w: AppModel.ActiveWorkout, distance: Double) -> some View {
        let parts = split(UnitFormatter.distanceFromMeters(distance, system: distanceSystem))
        return ZStack(alignment: .bottom) {
            NunaLiveRouteMap(gps: model.gpsRecorder)
            LinearGradient(colors: [.clear, NunaPalette.canvas.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
                .allowsHitTesting(false)
            VStack(spacing: 2) {
                Text(verbatim: parts.0)
                    .font(.nuna(size: 72, weight: .bold, design: NunaType.design)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1)
                    .foregroundStyle(NunaPalette.textPrimary)
                Text(verbatim: String(localized: "Distance") + " (" + parts.1 + ")")
                    .font(.nuna(size: 20, weight: .semibold))
                    .foregroundStyle(NunaPalette.textSecondary)
            }
            .padding(.bottom, 8)
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Pace right now (the last 45 seconds), the pace of the whole session so far, and the last whole kilometre or mile.
    private func mapStatistics(_ w: AppModel.ActiveWorkout) -> some View {
        let sys = distanceSystem
        let unitLabel = sys == .imperial ? "/mi" : "/km"
        let unitMeters = sys == .imperial ? 1609.344 : 1000.0
        func shown(_ secPerKm: Double?) -> String {
            guard let secPerKm, secPerKm > 0, secPerKm <= 2400 else { return "--" }
            return split(UnitFormatter.paceFromSecPerKm(secPerKm, system: sys)).0
        }
        var current: Double?
        if let first = recentFixes.first, let last = recentFixes.last, last.d - first.d >= 5, last.t > first.t {
            current = (last.t - first.t) / ((last.d - first.d) / 1000)
        }
        var previous: Double?
        if let lastMark = splitMarks.last, let end = lastMark {
            let start: Double? = splitMarks.count == 1 ? 0 : splitMarks[splitMarks.count - 2]
            if let start { previous = (end - start) / (unitMeters / 1000) }
        }
        return bigStatRow([
            (shown(current), LocalizedStringKey("Pace (\(unitLabel))")),
            (shown(model.gpsRecorder.paceSecPerKm), LocalizedStringKey("Avg. Pace (\(unitLabel))")),
            (shown(previous), LocalizedStringKey("Prev. Split (\(unitLabel))"))
        ])
    }

    /// Called every second while a route is being recorded: keeps the recent distance for the current pace and notes each split crossed.
    private func trackPace(distance: Double, elapsed: Double) {
        recentFixes.append((t: elapsed, d: distance))
        recentFixes.removeAll { elapsed - $0.t > 45 }
        let unitMeters = distanceSystem == .imperial ? 1609.344 : 1000.0
        let done = Int(distance / unitMeters)
        while splitMarks.count < done {
            // Only a crossing seen as it happens has an exact time; one that went by while the screen was away has none.
            splitMarks.append(splitMarks.count == done - 1 ? elapsed : nil)
        }
    }

    /// The heart rate under the Effort ring, at the left: the heart, its name and the reading, so the session's effort and the pulse behind it are on one screen.
    private func effortHeartRate(bpm: Int?, color: Color) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Heart rate").font(.nuna(size: NunaTypeSize.caption, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                    .foregroundStyle(NunaPalette.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: hideBpm ? "•••" : (bpm.map(String.init) ?? "–"))
                        .font(.nuna(size: NunaTypeSize.numberL, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .foregroundStyle(NunaPalette.textPrimary)
                    Text("bpm").font(.nuna(size: NunaTypeSize.caption, weight: .bold)).foregroundStyle(NunaPalette.textSecondary).textCase(nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Heart rate"))
        .accessibilityValue(Text(verbatim: hideBpm ? "–" : (bpm.map { "\($0) bpm" } ?? "–")))
    }

    private func activityRing(_ w: AppModel.ActiveWorkout, bpm: Int?, zone: Int, color: Color, size: CGFloat) -> some View {
        let isHeartRate = selectedTab == .heartRate
        let factor = UnitFormatter.effortScaleFactor
        let liveActivityStrain = w.liveStrain * factor
        let sex = UserDefaults.standard.string(forKey: "profile.sex") ?? ""
        let denominator = StrainScorer.logMapDenominator(method: PuffinExperiment.effortMethod, sex: sex)
        let activityTarget = optimalActivityEffortTarget(dayEffort: dayEffort, recovery: recovery, denominator: denominator)?.midpoint
        let fraction = isHeartRate ? (hideBpm ? 0 : Double(bpm ?? 0) / max(zoneSet.maxHR, 1)) : w.liveStrain / 100
        let number = isHeartRate ? (hideBpm ? "•••" : bpm.map(String.init) ?? "–") : String(format: "%.1f", locale: AppLanguage.activeLocale, liveActivityStrain)
        return NunaRingGauge(
            fraction: fraction,
            color: isHeartRate ? color : nunaEffortColor(w.liveStrain),
            gradient: isHeartRate ? nil : nunaEffortRingColors(w.liveStrain),
            target: !isHeartRate ? activityTarget.map { ($0 / 100)...($0 / 100) } : nil,
            size: size,
            // Double the activity ring's stroke width, growing inward from the fixed outer edge.
            // Keep the gauge diameter and the centre content layout/font sizes unchanged.
            lineWidth: 32
        ) {
            VStack(spacing: 8) {
                Text(isHeartRate ? "Heart rate" : "Activity strain")
                    .font(.nuna(size: NunaTypeSize.caption, weight: .heavy))
                    .tracking(nunaTrackingLabel)
                    .textCase(.uppercase)
                    .foregroundStyle(NunaPalette.textSecondary)
                Text(verbatim: number)
                    .font(.nuna(size: NunaTypeSize.numberXL, weight: .bold, design: NunaType.design))
                    .tracking(nunaTrackingNumber(NunaTypeSize.numberXL))
                    .monospacedDigit()
                    .foregroundStyle(NunaPalette.textPrimary)
                    .contentTransition(.numericText())
                if isHeartRate {
                    Text(hideBpm ? "Hidden" : "bpm")
                        .font(.nuna(size: NunaTypeSize.sub, weight: .bold))
                        .foregroundStyle(NunaPalette.textSecondary)
                    if bpm == nil {
                        Text("Waiting for WHOOP")
                            .font(.nuna(size: NunaTypeSize.caption, weight: .semibold))
                            .foregroundStyle(NunaPalette.textSecondary)
                    }
                } else {
                    Text(w.samples.isEmpty ? "Waiting for HR" : (liveActivityStrain < 7 ? "Light" : (liveActivityStrain < 14 ? "Moderate" : "High")))
                        .font(.nuna(size: NunaTypeSize.sub, weight: .bold))
                        .foregroundStyle(NunaPalette.textSecondary)
                    Text("0–21")
                        .font(.nuna(size: NunaTypeSize.caption, weight: .semibold))
                        .foregroundStyle(NunaPalette.textMuted)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            if isHeartRate {
                Button { hideBpm.toggle() } label: {
                    Image(systemName: hideBpm ? "eye" : "eye.slash")
                        .font(.nuna(size: NunaTypeSize.h3, weight: .semibold))
                        .foregroundStyle(NunaPalette.textSecondary)
                        .frame(width: NoopButtonMetrics.minHitTarget, height: NoopButtonMetrics.minHitTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(hideBpm ? "Show bpm" : "Hide bpm"))
            } else {
                NunaLiveCameraButton { showCamera = true }
            }
        }
        .animation(reduceMotion ? nil : StrandMotion.gentle, value: fraction)
    }

    private func sessionProgress(_ w: AppModel.ActiveWorkout, elapsed: TimeInterval, distance: Double) -> some View {
        let hasTarget = !goal.isFree
        let hasProgress = goal.timeOn || goal.distanceOn
        // With both a time and a distance, the bar follows whichever is closer to done.
        let timeFraction = goal.timeOn ? elapsed / Double(max(goal.minutes, 1) * 60) : 0
        let distanceFraction = goal.distanceOn ? distance / (max(goal.km, 0.1) * 1000) : 0
        let fraction = min(max(max(timeFraction, distanceFraction), 0), 1)
        var targetParts: [String] = []
        if goal.timeOn { targetParts.append(String(localized: "\(goal.minutes) min")) }
        if goal.distanceOn {
            // The distance so far is on the statistics row; the bar and this line only say what the target is, unless it is the only one.
            let goalText = UnitFormatter.distanceFromMeters(goal.km * 1000, system: distanceSystem)
            targetParts.append(goal.timeOn || goal.zoneOn ? goalText : UnitFormatter.distanceFromMeters(distance, system: distanceSystem) + " / " + goalText)
        }
        // The zone only, as a number: the range in bpm is on the Heart rate tab.
        if goal.zoneOn { targetParts.append(String(localized: "Zone \(goal.zone)")) }
        let targetText = targetParts.joined(separator: " · ")
        return Text(verbatim: targetText)
            .font(.nuna(size: NunaTypeSize.h3, weight: .bold, design: NunaType.design))
            .foregroundStyle(NunaPalette.textPrimary)
            .monospacedDigit()
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, NunaSpacing.screenH)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    NunaPalette.card
                    if hasProgress {
                        LinearGradient(colors: [NunaPalette.effortModerate, NunaPalette.effortMinimal], startPoint: .leading, endPoint: .trailing)
                            .opacity(0.2 + fraction * 0.3)
                            .frame(width: geo.size.width * fraction)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: hasProgress ? targetText + " · " + fraction.formatted(.percent.precision(.fractionLength(0))) : targetText))
    }

    // MARK: heart rate

    /// Five visible segments follow the profile's canonical HR zones; below-range values stay at the beginning.
    private func heartStatistics(_ w: AppModel.ActiveWorkout, calories: Int?) -> some View {
        statisticsRow([
            Statistic(label: "Avg HR", value: w.avgHr > 0 ? "\(w.avgHr)" : "–", unit: "bpm", icon: NunaIcons.avgHr),
            Statistic(label: "Max HR", value: w.peakHr > 0 ? "\(w.peakHr)" : "–", unit: "bpm", icon: NunaIcons.maxHr),
            Statistic(label: "Calories", value: calories.map(String.init) ?? "–", unit: String(localized: "kcal"), icon: NunaIcons.calories)
        ])
    }

    private struct Statistic {
        let label: LocalizedStringKey
        let value: String
        let unit: String
        let icon: String
    }

    private func statisticsRow(_ tiles: [Statistic]) -> some View {
        let isSingle = tiles.count == 1
        return HStack(alignment: .top, spacing: 12) {
            ForEach(tiles.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle().fill(NunaPalette.hairline)
                        .frame(width: 1, height: 96)
                }
                let tile = tiles[index]
                VStack(alignment: isSingle ? .center : .leading, spacing: 8) {
                    NunaGlyph(tile.icon, pointSize: NunaTypeSize.h2, weight: .semibold)
                        .foregroundStyle(NunaPalette.textSecondary)
                    Text(tile.label)
                        .font(.nuna(size: NunaTypeSize.caption, weight: .heavy))
                        .tracking(nunaTrackingLabel)
                        .textCase(.uppercase)
                        .foregroundStyle(NunaPalette.textSecondary)
                    VStack(alignment: isSingle ? .center : .leading, spacing: 4) {
                        Text(verbatim: tile.value)
                            .font(.nuna(size: NunaTypeSize.numberL, weight: .bold, design: NunaType.design))
                            .foregroundStyle(NunaPalette.textPrimary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        if !tile.unit.isEmpty {
                            Text(verbatim: tile.unit)
                                .font(.nuna(size: NunaTypeSize.caption, weight: .semibold))
                                .foregroundStyle(NunaPalette.textSecondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: isSingle ? .center : .leading)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: metrics

    private func usesRoute(_ w: AppModel.ActiveWorkout) -> Bool {
        // The route switch chosen at the start decides it: a run with "Track Route" off has none, whatever the sport's default is.
        model.gpsRecorder.isRecording || model.activeWorkoutIsGps
    }

    private func split(_ s: String) -> (String, String) {
        guard let i = s.lastIndex(of: " ") else { return (s, "") }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }

    private func kcal(_ w: AppModel.ActiveWorkout) -> Int? { NunaLiveMetrics.kcal(w, model: model) }

    /// Metres on a treadmill so far: what the machine counted since the session began, or the step estimate.
    private func treadmillDistance(_ w: AppModel.ActiveWorkout, steps: Int?, seconds: TimeInterval) -> Double? {
        if let total = model.live.sensorDistanceM {
            if treadmillBase == nil || total < (treadmillBase ?? 0) { treadmillBase = total }
            return Double(max(0, total - (treadmillBase ?? total)))
        }
        guard let steps else { return nil }
        return NunaTreadmillEstimate.meters(sport: w.sport, steps: steps, durationS: seconds)
    }
    @ViewBuilder private func metricRow(_ w: AppModel.ActiveWorkout, calories: Int?) -> some View {
        let gps = model.gpsRecorder
        let sys = distanceSystem
        let dash = "–"
        let sensorSpeed = model.live.sensorSpeedKmh.flatMap { $0 > 0 ? $0 : nil }
        let activeSeconds = w.elapsed(at: Date())
        // A treadmill has no GPS: its own distance when the machine reports one, otherwise steps times a stride taken from the wearer's height.
        // The same goes for a run or walk with the route off.
        let treadmillMeters: Double? = NunaTreadmillEstimate.isOnFoot(w.sport) && !usesRoute(w) ? treadmillDistance(w, steps: sessionSteps, seconds: activeSeconds) : nil
        let meters: Double? = gps.pointCount > 0 ? gps.distanceM : treadmillMeters
        let dist = meters.map { split(UnitFormatter.distanceFromMeters($0, system: sys)) } ?? (dash, sys == .imperial ? "mi" : "km")
        // Pace: the GPS's, else the machine's speed, else the session average from the distance so far.
        let averagePace: Double? = treadmillMeters.flatMap { $0 >= 20 && activeSeconds >= 20 ? activeSeconds / ($0 / 1000) : nil }
        let paceSeconds = gps.paceSecPerKm ?? sensorSpeed.map { 3600 / $0 } ?? averagePace
        // A pace slower than 40 minutes a kilometre is a standstill, not a pace.
        let pace = paceSeconds.map { $0 <= 2400 } == true ? split(UnitFormatter.paceFromSecPerKm(paceSeconds, system: sys)) : (dash, sys == .imperial ? "/mi" : "/km")
        let kmh = gps.paceSecPerKm.flatMap { $0 > 0 ? 3600 / $0 : nil } ?? sensorSpeed ?? averagePace.map { 3600 / $0 }
        let speed = UnitFormatter.speedFromKilometersPerHour(kmh, system: sys).map(split) ?? (dash, sys == .imperial ? "mph" : "km/h")
        let gain = sys == .imperial ? gps.elevationGainM * 3.28084 : gps.elevationGainM
        // Cadence: the sensor's, else the steps of the session over its active minutes.
        let stepCadence = sessionSteps.flatMap { activeSeconds >= 30 ? Double($0) / (activeSeconds / 60) : nil }
        let cadence = (model.live.sensorCadence ?? stepCadence).map { String(Int($0.rounded())) } ?? dash
        let fields = NunaLiveMetricLayout.fields(sport: w.sport, usesGPS: usesRoute(w))
        let tiles: [Statistic] = fields.map { field in
            switch field {
            case .distance: return Statistic(label: "Distance", value: dist.0, unit: dist.1, icon: "point.topleft.down.to.point.bottomright.curvepath")
            case .pace: return Statistic(label: "Pace", value: pace.0, unit: pace.1, icon: "speedometer")
            case .steps: return Statistic(label: "Steps", value: sessionSteps.map { $0.formatted(.number.locale(AppLanguage.activeLocale)) } ?? dash, unit: "", icon: NunaIcons.steps)
            case .cadence: return Statistic(label: "Cadence", value: cadence, unit: "spm", icon: "figure.run")
            case .speed: return Statistic(label: "Speed", value: speed.0, unit: speed.1, icon: "speedometer")
            case .elevation: return Statistic(label: "Elevation", value: gps.pointCount > 0 ? "+\(Int(gain.rounded()))" : dash, unit: sys == .imperial ? "ft" : "m", icon: "mountain.2")
            case .calories: return Statistic(label: "Calories", value: calories.map(String.init) ?? dash, unit: String(localized: "kcal"), icon: NunaIcons.calories)
            }
        }
        if fields == [.calories], calories == nil {
            Text("Calorie data is not available for this activity yet.")
                .font(.nuna(size: NunaTypeSize.sub, weight: .regular))
                .foregroundStyle(NunaPalette.textSecondary)
                .multilineTextAlignment(.center)
        } else {
            statisticsRow(tiles)
        }
    }

    // MARK: footnote + controls

    /// Shown only while iOS has Live Activities switched off for this app: the session then has no banner on the Lock Screen or in the Island.
    private var liveActivityOffCard: some View {
        NunaCard(small: true) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(NunaPalette.warning)
                Text("Live Activities are off, so this session will not show on the Lock Screen or in the Dynamic Island.")
                    .font(.nuna(size: 13, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary).fixedSize(horizontal: false, vertical: true).textCase(nil)
                Spacer(minLength: 4)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("Settings").font(.nuna(size: 13, weight: .bold)).foregroundStyle(NunaPalette.onAccent).padding(.horizontal, 12).frame(height: 32)
                        .background(NunaPalette.accent, in: RoundedRectangle(cornerRadius: NunaRadius.chip, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
    }

    private func controls(_ w: AppModel.ActiveWorkout, elapsed: TimeInterval) -> some View {
        HStack(spacing: 12) {
            // The icon and the time are one control, centred, with no card behind it: the icon says what a touch does (pause or resume) and
            // the time is the session's clock, amber while the session is paused.
            Button { model.toggleWorkoutPause() } label: {
                HStack(spacing: 12) {
                    Image(systemName: w.isPaused ? "play.fill" : "pause.fill").font(.nuna(size: NunaTypeSize.h2, weight: .bold))
                    Text(verbatim: clock(elapsed)).font(.nuna(size: NunaTypeSize.numberM, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                .foregroundStyle(w.isPaused ? NunaPalette.warning : NunaPalette.textPrimary)
                .frame(maxWidth: .infinity).frame(height: 60).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel(Text(w.isPaused ? "Resume" : "Pause"))
            .accessibilityValue(Text("Session time \(clock(elapsed))"))
            // End is offered only while the session is paused: a running one cannot be ended by a stray tap, and pausing first is the way out.
            if w.isPaused {
                Button { confirmEnd = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "stop.fill").font(.nuna(size: NunaTypeSize.sub, weight: .bold))
                        Text("End").font(.nuna(size: NunaTypeSize.h3, weight: .bold))
                    }
                    .foregroundStyle(NunaPalette.onAccent).padding(.horizontal, 24).frame(height: 60)
                    .background(NunaPalette.alertText, in: RoundedRectangle(cornerRadius: NunaRadius.button, style: .continuous))
                }.buttonStyle(.plain)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: w.isPaused)
    }

    // MARK: zone guidance

    private func zoneState(bpm: Int?, zone: Int) -> ZoneState {
        guard goal.zoneOn, bpm != nil, zone > 0 else { return .none }
        if zone == goal.zone { return .inZone }
        if zone < goal.zone { return .below }
        return zone >= goal.zone + 2 || zone == 5 ? .farAbove : .above
    }

    /// Only the zone colour, the bpm and one sentence change when the heart rate leaves the target; time, distance and pace stay white.
    private func tone(zone: Int, state: ZoneState) -> Color {
        switch state {
        case .above: return NunaPalette.warning
        case .farAbove: return NunaPalette.alert
        default:
            if zone > 0 { return Self.zoneColors[min(zone, 5) - 1] }
            return goal.zoneOn ? Self.zoneColors[min(max(goal.zone, 1), 5) - 1] : NunaPalette.textMuted
        }
    }

    private func guidance(bpm: Int?, state: ZoneState) -> String? {
        guard let bpm, zoneSet.zones.contains(where: { $0.number == goal.zone }) else { return nil }
        switch state {
        case .none: return nil
        case .inZone: return String(localized: "Hold steady. You are in your target zone.")
        case .below: return String(localized: "Pick up the pace a little.")
        case .above: return String(localized: "Ease off a little.")
        case .farAbove: return String(localized: "Slow down now. \(bpm) bpm is too high.")
        }
    }

    private func checkGoal(elapsed: TimeInterval, zone: Int, distance: Double) {
        guard zoneBuzz else { return }
        if goal.timeOn, !goalHit, elapsed >= Double(goal.minutes * 60) { goalHit = true; cue(loops: 3) }
        if goal.distanceOn, !distanceHit, distance >= goal.km * 1000 { distanceHit = true; cue(loops: 3) }
        if goal.zoneOn, zone > 0, zone != goal.zone, Date().timeIntervalSince(lastBuzz) > 45 { lastBuzz = Date(); cue(loops: 1) }
    }

    private func holdScreenAwake() {
        ScreenIdle.keepAwake(keepScreenOn && model.activeWorkout != nil)
    }

    private func cue(loops: UInt8) {
        lastBuzz = Date()
        model.buzz(loops: loops)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func clock(_ s: TimeInterval) -> String {
        let t = Int(s); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    }
}

/// The run so far on a map: the blue dot of the wearer and the route drawn behind it. It follows the wearer and is only for looking.
struct NunaLiveRouteMap: View {
    @ObservedObject var gps: GpsWorkoutRecorder
    @State private var position: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)

    var body: some View {
        let coords = gps.currentTrack.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        Map(position: $position, interactionModes: []) {
            UserAnnotation()
            if coords.count > 1 { MapPolyline(coordinates: coords).stroke(NunaPalette.effortModerate, lineWidth: 5) }
        }
        .mapStyle(.standard(elevation: .flat))
        .accessibilityLabel(Text("Route map"))
    }
}

private struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath(); return p
    }
}

/// The three small squares of the planning strip: the day as it is (solid), the activity on top of it (hatched) and the day after it
/// (half and half).
private struct NunaEffortSwatch: View {
    enum Kind { case solid, hatched, half }
    let kind: Kind

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let shape = Path(roundedRect: rect, cornerRadius: 4)
            let blue = NunaPalette.effortModerate
            func stripes() -> Path {
                var p = Path()
                var x: CGFloat = -size.height
                while x < size.width {
                    p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += 5
                }
                return p
            }
            switch kind {
            case .solid:
                ctx.fill(shape, with: .color(blue))
            case .hatched:
                ctx.fill(shape, with: .color(blue.opacity(0.18)))
                ctx.clipToLayer { c in c.fill(shape, with: .color(.black)) }
                ctx.stroke(stripes(), with: .color(blue), lineWidth: 1.6)
            case .half:
                ctx.fill(shape, with: .color(blue.opacity(0.18)))
                ctx.clipToLayer { c in c.fill(shape, with: .color(.black)) }
                var tri = Path()
                tri.move(to: .zero); tri.addLine(to: CGPoint(x: size.width, y: 0)); tri.addLine(to: CGPoint(x: 0, y: size.height)); tri.closeSubpath()
                ctx.fill(tri, with: .color(blue))
                ctx.stroke(stripes(), with: .color(blue), lineWidth: 1.6)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Diagonal lines on a dark ground, in a run of colours from left to right: the hatching of a bar.
private struct NunaHatch: View {
    let colors: [Color]
    var body: some View {
        Canvas { ctx, size in
            let gradient = Gradient(colors: colors.count > 1 ? colors : colors + colors)
            let shading = GraphicsContext.Shading.linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: gradient.stops.map { $0.color.opacity(0.18) }), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            var p = Path(); var x: CGFloat = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 5
            }
            ctx.stroke(p, with: shading, lineWidth: 1.2)
        }
    }
}

/// Installs a two-finger downward pan on the hosting view so ordinary one-finger scrolling
/// and horizontal gestures never minimize an active session.
private struct TwoFingerWorkoutMinimizeSwipe: UIViewRepresentable {
    let onMinimize: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onMinimize: onMinimize) }
    private final class AnchorView: UIView {
        var onWindowChange: ((UIView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(self)
        }
    }

    func makeUIView(context: Context) -> UIView {
        let anchor = AnchorView(frame: .zero)
        anchor.backgroundColor = .clear
        anchor.onWindowChange = { [weak coordinator = context.coordinator] view in
            DispatchQueue.main.async { coordinator?.install(from: view) }
        }
        return anchor
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onMinimize = onMinimize
        (uiView as? AnchorView)?.onWindowChange = { [weak coordinator = context.coordinator] view in
            DispatchQueue.main.async { coordinator?.install(from: view) }
        }
        DispatchQueue.main.async { context.coordinator.install(from: uiView) }
    }
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        (uiView as? AnchorView)?.onWindowChange = nil
        coordinator.uninstall()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onMinimize: () -> Void
        private lazy var pan: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            gesture.minimumNumberOfTouches = 2
            gesture.maximumNumberOfTouches = 2
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            return gesture
        }()
        init(onMinimize: @escaping () -> Void) { self.onMinimize = onMinimize }
        func install(from anchor: UIView) {
            guard anchor.window != nil else { return }
            // Attach to this screen's hosting controller, not a stale ancestor from a previous presentation.
            var responder: UIResponder? = anchor
            var target: UIView?
            while let current = responder {
                if let controller = current as? UIViewController {
                    target = controller.view
                    break
                }
                responder = current.next
            }
            if target == nil {
                var fallback = anchor
                while let parent = fallback.superview, !(parent is UIWindow) { fallback = parent }
                target = fallback
            }
            guard let target else { return }
            // UIKit may detach a recognizer while a sheet/cover is dismissed and later reused.
            // Check the recognizer's actual attachment, not only the last view we intended to install it on.
            if pan.view === target { return }
            pan.view?.removeGestureRecognizer(pan)
            target.addGestureRecognizer(pan)
        }
        func uninstall() {
            pan.view?.removeGestureRecognizer(pan)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let translation = gesture.translation(in: gesture.view)
            let velocity = gesture.velocity(in: gesture.view)
            guard translation.y > 100, translation.y > abs(translation.x) * 1.25, velocity.y > 0 else { return }
            onMinimize()
        }
    }
}

#endif

private extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { min(max(self, lo), hi) }
}
