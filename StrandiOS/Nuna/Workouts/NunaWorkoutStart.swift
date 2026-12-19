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
    /// A Strain to reach, on the scale the wearer reads (0-21 or 0-100).
    var strainOn = false
    var strain = 10.0

    var isFree: Bool { !timeOn && !distanceOn && !zoneOn && !strainOn }

    init() {}

    /// The goal of a session that is already running, read back from the target it carries (also after a restore).
    init(target: AppModel.WorkoutTarget?) {
        guard let target else { return }
        if let s = target.seconds { timeOn = true; minutes = max(1, s / 60) }
        if let m = target.meters { distanceOn = true; km = m / 1000 }
        if let z = target.zone { zoneOn = true; zone = z }
        if let e = target.strain { strainOn = true; strain = e * UnitFormatter.effortScaleFactor }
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
    private var hasSupportingDetails: Bool { planned != nil }
    private var zoneSet: HRZoneSet { profile.hrZoneSet }
    private var distanceSystem: UnitSystem {
        UnitPrefs.resolveDistance(system: UnitSystem(rawValue: unitSystemRaw) ?? .metric, override: distanceSystemRaw)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                heroHeader
                heroArea
                if trackRoute, locationPreview.status == .denied { locationStatus }
                activitySelector
                quickPicks
                targetCard
            }
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if hasSupportingDetails {
                    VStack(spacing: NunaSpacing.section) {
                        anyaPlan
                    }
                    .padding(.horizontal, NunaSpacing.screenH)
                    .padding(.vertical, NunaSpacing.cardInnerSmall)
                    .background(NunaPalette.card)
                }
                actionDock
            }
        }
        .background {
            ZStack(alignment: .top) {
                NunaBackdrop()
                // GPS on: the map is the ground of the top of the screen, fading into the page behind the activity picker.
                if showsRoute { NunaStartMapBackdrop() }
            }
        }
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

    private static let accentBlue = Color(hex: "#1E90FF")
    private static let accentGreen = Color(hex: "#00F19F")
    private static let cardFill = Color(hex: "#1B2024")
    private static let fieldFill = Color(hex: "#2C3236")

    /// The heart rate before the session: a dark navy disc with a blue heart, the reading and BPM, on a faint blue grid with a
    /// line running through it from edge to edge.
    private var heroHeartRate: some View {
        NunaStartPulseDisc(bpm: model.bpm, live: model.live)
            .padding(.horizontal, -NunaSpacing.screenH)
    }

    /// With GPS on the heart-rate disc gives way to the map behind the screen (see `NunaStartMapBackdrop`); the room it took stays, and the
    /// only thing said over the map is what the wearer needs before starting: the strap is not on, or the heart rate it reads.
    @ViewBuilder private var heroArea: some View {
        if showsRoute { mapHero } else { heroHeartRate }
    }

    private var mapHero: some View {
        VStack(spacing: 8) {
            if liveState.worn {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "heart.fill")
                        .font(.nuna(size: 22, weight: .bold))
                        .foregroundStyle(Self.accentBlue)
                    Text(verbatim: model.bpm.map(String.init) ?? "–")
                        .font(.nuna(size: 48, weight: .bold, design: NunaType.design))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                        .contentTransition(.numericText())
                    Text("BPM")
                        .font(.nuna(size: 15, weight: .heavy))
                        .tracking(3)
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(model.bpm.map { "Heart rate \($0) bpm" } ?? String(localized: "Heart rate unavailable")))
            } else {
                Image(systemName: "applewatch.slash")
                    .font(.nuna(size: 44, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.6))
                Text("Off Body")
                    .font(.nuna(size: 28, weight: .bold, design: NunaType.design))
                    .foregroundStyle(Color.white)
                Text("Wear your strap to proceed.")
                    .font(.nuna(size: 18, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 180)
    }

    /// "START ACTIVITY" in the middle, close on the left, settings on the right.
    private var heroHeader: some View {
        ZStack {
            Text("Start activity")
                .font(.nuna(size: 17, weight: .heavy))
                .tracking(2.2)
                .textCase(.uppercase)
                .foregroundStyle(Color.white)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.nuna(size: 22, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                Spacer(minLength: 0)
                Button { showStartSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.nuna(size: 18, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Activity settings"))
            }
        }
    }

    /// "SELECTED ACTIVITY", the name with a chevron on the left and the GPS switch on the right (only for activities that can use GPS).
    private var activitySelector: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Selected activity")
                    .font(.nuna(size: 14, weight: .heavy))
                    .tracking(2.4)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.white.opacity(0.6))
                Button { showPicker = true } label: {
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(chosen))
                            .font(.nuna(size: 32, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Image(systemName: "chevron.down")
                            .font(.nuna(size: 18, weight: .semibold))
                    }
                    .foregroundStyle(Color.white)
                    .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Select activity"))
            }
            Spacer(minLength: 0)
            if isDistance { gpsToggle.padding(.bottom, 6) }
        }
    }

    private var gpsToggle: some View {
        HStack(spacing: 14) {
            Text("GPS")
                .font(.nuna(size: 16, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Color.white)
            Toggle("", isOn: $trackRoute.animation(reduceMotion ? nil : .easeInOut(duration: 0.25)))
                .labelsHidden()
                .tint(Self.accentGreen)
        }
        .onChange(of: trackRoute) { _, _ in UISelectionFeedbackGenerator().selectionChanged() }
        .accessibilityElement(children: .combine)
    }

    /// Five activity shortcuts (the chosen one, then the recent ones) and a search tile that opens the full list: dark squares, the chosen
    /// one with a blue outline.
    private var quickPicks: some View {
        let defaults = ["Running", "Cycling", "Weightlifting", "Soccer", "Hiking"]
        let recents = RecentSportsPrefs.decode(recentSportsRaw)
        var names = recents.isEmpty ? defaults : recents
        let canonical = WorkoutSource.canonicalSport(chosen)
        // Keep shortcut positions stable when the selected activity changes.
        // Add an activity from the full picker only when there is an unused slot.
        if !names.contains(where: { WorkoutSource.canonicalSport($0) == canonical }), names.count < 5 {
            names.append(chosen)
        }
        let shown = Array(names.prefix(5))
        return HStack(spacing: 9) {
            ForEach(shown, id: \.self) { name in
                let selected = WorkoutSource.canonicalSport(name) == canonical
                Button { chosen = name } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? Color(hex: "#0F2A45") : Color.white.opacity(0.11))
                        NunaActivityGlyph(name: name, size: 26)
                            .foregroundStyle(Color.white)
                    }
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Self.accentBlue, lineWidth: 2.5)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(name)))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Button { showPicker = true } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.11))
                    Image(systemName: "magnifyingglass")
                        .font(.nuna(size: 22, weight: .regular))
                        .foregroundStyle(Color.white)
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Search activities"))
        }
    }

    // MARK: Inline target

    private static let zonePlanColors = ["#8FBBC9", "#4C9AB8", "#F2B33D", "#F26A2E", "#D8392B"]

    /// The Strain that suits today, on the scale the wearer reads: the middle of today's optimal band, else 10.
    private var recommendedStrain: Double {
        let sex = UserDefaults.standard.string(forKey: "profile.sex") ?? ""
        let denominator = StrainScorer.logMapDenominator(method: PuffinExperiment.effortMethod, sex: sex)
        if let mid = optimalActivityEffortTarget(dayEffort: repo.today?.strain, recovery: repo.today?.recovery, denominator: denominator)?.midpoint {
            return min(max((mid * UnitFormatter.effortScaleFactor * 2).rounded() / 2, 1), 20)
        }
        return 10
    }

    /// Planned minutes in each zone for the "Time in HR Zones" bar: today's plan when the zone is the one it aims at (its steps, scaled to the
    /// duration), otherwise the whole duration in the chosen zone.
    private var zonePlan: [(zone: Int, minutes: Int?)] {
        guard goal.zoneOn else { return [] }
        guard goal.timeOn else { return [(goal.zone, nil)] }
        if let plan = dayPlan?.plan, plan.mainZone == goal.zone, plan.totalMinutes > 0 {
            var byZone: [Int: Double] = [:]
            for step in plan.steps { byZone[step.zone, default: 0] += Double(step.minutes) }
            let scale = Double(goal.minutes) / Double(plan.totalMinutes)
            let rows = byZone.keys.sorted().map { (zone: $0, minutes: Int((byZone[$0]! * scale).rounded())) }.filter { $0.minutes > 0 }
            if !rows.isEmpty { return rows.map { ($0.zone, Optional($0.minutes)) } }
        }
        return [(goal.zone, goal.minutes)]
    }

    /// Strength activities use the same card slot for direct set-and-rep logging; other
    /// activities retain their duration, distance, strain and heart-zone targets.
    @ViewBuilder private var targetCard: some View {
        if isStrength {
            Button { pushWorkout(.gym) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "dumbbell")
                        .font(.nuna(size: 23, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("Log sets and reps")
                        .font(.nuna(size: 21, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.nuna(size: 15, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Open Strength Trainer to log exercises, sets and reps"))
        } else {
        let hours = Binding<Double>(get: { Double(goal.minutes) / 60 }, set: { goal.minutes = max(1, Int(($0 * 60).rounded())) })
        let perKm = UnitFormatter.milesPerKilometer
        let distance = Binding<Double>(
            get: { distanceSystem == .imperial ? goal.km * perKm : goal.km },
            set: { goal.km = distanceSystem == .imperial ? $0 / perKm : $0 })
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Toggle("", isOn: targetEnabledBinding)
                    .labelsHidden()
                    .tint(Self.accentGreen)
                Text(verbatim: "\(String(localized: String.LocalizationValue(chosen))) \(String(localized: "Target"))")
                    .font(.nuna(size: 21, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 12)

            rowDivider
            targetRow(title: "Duration", unit: "hrs", on: $goal.timeOn) {
                NunaTargetField(value: hours, enabled: goal.timeOn, range: 0.1...5, fill: Self.fieldFill,
                                format: { String(format: "%d:%02d", Int(($0 * 60).rounded()) / 60, Int(($0 * 60).rounded()) % 60) },
                                parse: Self.parseHours)
            }
            if showsRoute {
                rowDivider
                targetRow(title: "Distance", unit: UnitFormatter.distanceUnit(distanceSystem), on: $goal.distanceOn) {
                    NunaTargetField(value: distance, enabled: goal.distanceOn, range: 0.1...100, fill: Self.fieldFill)
                }
            }
            rowDivider
            targetRow(title: "Time in HR Zones", unit: "mins", on: $goal.zoneOn) {
                Button { showTargetSetup = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil").font(.nuna(size: 15, weight: .semibold))
                        Text("EDIT").font(.nuna(size: 15, weight: .heavy)).tracking(1.2)
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .background(Self.fieldFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Edit zone target"))
            }
            if goal.zoneOn { zonePlanBar.padding(.top, 6) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .background(Self.cardFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    /// Five-zone target strip. The target marker is a slim rectangular bar above its zone.
    private var zonePlanBar: some View {
        HStack(spacing: 8) {
            ForEach(1...5, id: \.self) { zone in
                let color = NunaHeartBeat.zoneColors[zone - 1]
                let selected = goal.zoneOn && goal.zone == zone
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(selected ? color : .clear)
                        .frame(height: 5)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(color.opacity(selected ? 1 : 0.24))
                        .frame(height: 10)
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(verbatim: "Zone \(zone) target" + (selected ? ", selected" : "")))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Target heart rate zone \(goal.zone)"))
    }

    /// "1:30" or "1.5" or "1,5" as hours.
    private static func parseHours(_ text: String) -> Double? {
        let t = text.replacingOccurrences(of: ",", with: ".")
        if let colon = t.firstIndex(of: ":") {
            guard let h = Double(t[..<colon].isEmpty ? "0" : String(t[..<colon])), let m = Double(String(t[t.index(after: colon)...]).isEmpty ? "0" : String(t[t.index(after: colon)...])) else { return nil }
            return h + m / 60
        }
        return Double(t)
    }

    private var rowDivider: some View {
        Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
    }

    private func targetRow<Trailing: View>(title: LocalizedStringKey, unit: String, on: Binding<Bool>,
                                           @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            Button {
                on.wrappedValue.toggle()
                if !goal.isFree { lastGoal = goal }
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                ZStack {
                    if on.wrappedValue {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(hex: "#5BAEEA"))
                        Image(systemName: "checkmark").font(.nuna(size: 15, weight: .heavy)).foregroundStyle(Color(hex: "#0B2338"))
                    } else {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.45), lineWidth: 2.5)
                    }
                }
                .frame(width: 28, height: 28)
                .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
            HStack(spacing: 5) {
                Text(title)
                    .font(.nuna(size: 20, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text("(\(unit))")
                        .font(.nuna(size: 18, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 70)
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
        if goal.strainOn { parts.append(String(localized: "Strain \(String(format: "%.1f", locale: AppLanguage.activeLocale, goal.strain))")) }
        return parts.isEmpty ? String(localized: "Off") : parts.joined(separator: " · ")
    }

    // MARK: Parts

    @Environment(\.nunaPushWorkout) private var pushWorkout

    /// A white START pill; the page fades out above it.
    private var actionDock: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, NunaPalette.canvas], startPoint: .top, endPoint: .bottom)
                .frame(height: 28)
                .allowsHitTesting(false)
            Button { begin() } label: {
                Text(verbatim: model.activeWorkout == nil
                     ? String(localized: "START") + " " + String(localized: String.LocalizationValue(chosen)).uppercased()
                     : String(localized: "VIEW ACTIVE WORKOUT"))
                    .font(.nuna(size: 18, weight: .heavy))
                    .tracking(2.2)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, NunaSpacing.screenH)
            .padding(.bottom, 8)
            .background(NunaPalette.canvas)
        }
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
        if !goal.strainOn { goal.strain = recommendedStrain }
        guard planned == nil, goal.isFree, !isStrength else { return }
        goal = .suggested(by: plan)
        goal.strain = recommendedStrain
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
                zone: goal.zoneOn ? goal.zone : nil,
                strain: goal.strainOn ? goal.strain / UnitFormatter.effortScaleFactor : nil)
            live = true
        }
    }
}

/// A number box for a target: the value on a dark field, empty (two dashes) while its row is off. Typing sets the target; leaving the field
/// tidies it. `format` and `parse` let a box show hours as h:mm.
private struct NunaTargetField: View {
    @Binding var value: Double
    let enabled: Bool
    let range: ClosedRange<Double>
    let fill: Color
    var format: ((Double) -> String)?
    var parse: ((String) -> Double?)?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("--", text: $text)
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.center)
            .font(.nuna(size: 20, weight: .bold, design: NunaType.design))
            .monospacedDigit()
            .foregroundStyle(Color.white)
            .frame(width: 78, height: 48)
            .background(fill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .focused($focused)
            .disabled(!enabled)
            .onAppear { text = shown(value) }
            .onChange(of: enabled) { _, _ in text = shown(value) }
            .onChange(of: value) { _, v in if !focused { text = shown(v) } }
            .onChange(of: text) { _, t in
                guard focused, let d = parsed(t), d > 0 else { return }
                value = min(max(d, range.lowerBound), range.upperBound)
            }
            .onChange(of: focused) { _, f in if !f { text = shown(value) } }
    }

    private func shown(_ v: Double) -> String {
        guard enabled else { return "" }
        return format?(v) ?? String(format: "%.1f", locale: AppLanguage.activeLocale, v)
    }

    private func parsed(_ t: String) -> Double? {
        parse?(t) ?? Double(t.replacingOccurrences(of: ",", with: "."))
    }
}

/// The start screen's map when GPS is on: the area around the wearer under the header, dark and a little dulled so the text over it reads, and
/// fading into the page behind the activity picker. Apple's mark and Legal link are kept above the fade. It is only for looking.
private struct NunaStartMapBackdrop: View {
    @State private var position: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)

    var body: some View {
        Map(position: $position, interactionModes: []) {
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .flat))
        .mapControlVisibility(.hidden)
        .environment(\.colorScheme, .dark)
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 90) }
        .overlay {
            LinearGradient(colors: [Color(hex: "#0B1620").opacity(0.55), Color(hex: "#0B1620").opacity(0.25)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.62),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .frame(height: 380)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A rolling trace built only from incoming live BPM samples. New readings enter at
/// the right edge and older readings move left; a steady HR stays honestly steady.
private struct NunaLiveHRTrace: Shape {
    var samples: [Int]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !samples.isEmpty, rect.width > 0, rect.height > 0 else { return path }
        let visible = Array(samples.suffix(48))
        guard visible.count > 1 else {
            path.move(to: CGPoint(x: 0, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
        let low = max(35, (visible.min() ?? 60) - 12)
        let high = min(210, (visible.max() ?? 100) + 12)
        let span = max(high - low, 24)
        for (index, value) in visible.enumerated() {
            let x = rect.width * CGFloat(index) / CGFloat(visible.count - 1)
            let normalized = min(max(CGFloat(value - low) / CGFloat(span), 0), 1)
            let y = rect.maxY - normalized * rect.height
            let point = CGPoint(x: x, y: y)
            if index == 0 { path.move(to: point) }
            else { path.addLine(to: point) }
        }
        return path
    }
}

/// The start screen's heart rate: a navy disc with a blue heart, the reading and BPM, on a faint blue grid, with a line through it edge to edge.
private struct NunaStartPulseDisc: View {
    let bpm: Int?
    let live: LiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var hrSamples: [Int] = []
    private let blue = Color(hex: "#1E90FF")

    var body: some View {
        ZStack {
            // The grid fades out downwards and sideways.
            Canvas { ctx, size in
                let step: CGFloat = 22
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y <= size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                ctx.stroke(path, with: .color(Color(hex: "#2C7BC4").opacity(0.22)), lineWidth: 1)
            }
            .mask(RadialGradient(colors: [.white, .clear], center: .center, startRadius: 40, endRadius: 230))
            // Live BPM history scrolls from right to left behind the translucent disc.
            NunaLiveHRTrace(samples: hrSamples)
                .stroke(blue, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .blur(radius: 4)
                .opacity(0.72)
                .frame(height: 60)
            NunaLiveHRTrace(samples: hrSamples)
                .stroke(blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(height: 60)
                .animation(.linear(duration: 0.25), value: hrSamples.count)
            Circle()
                // Translucent like WHOOP: the live ECG remains visible through the HR disc.
                .fill(Color(hex: "#071522").opacity(0.48))
                .background(.ultraThinMaterial.opacity(0.18), in: Circle())
                .frame(width: 176, height: 176)
                .overlay(Circle().stroke(blue.opacity(0.22), lineWidth: 1))
            VStack(spacing: 2) {
                Image(systemName: "heart.fill")
                    .font(.nuna(size: 28, weight: .bold))
                    .foregroundStyle(blue)
                    .scaleEffect(pulse ? 1.12 : 0.92)
                    .shadow(color: blue.opacity(pulse ? 0.55 : 0.18), radius: pulse ? 10 : 3)
                    .animation(.easeInOut(duration: 30 / Double(max(bpm ?? 60, 40))).repeatForever(autoreverses: true), value: pulse)
                Text(verbatim: bpm.map(String.init) ?? "–")
                    .font(.nuna(size: 66, weight: .bold, design: NunaType.design))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .contentTransition(.numericText())
                Text("BPM")
                    .font(.nuna(size: 15, weight: .heavy))
                    .tracking(3)
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
        .frame(height: 270)
        .frame(maxWidth: .infinity)
        .onAppear {
            if !reduceMotion { pulse = true }
            if let current = live.heartRate ?? bpm { hrSamples = [current] }
        }
        .onReceive(live.$heartRate) { value in
            guard let value else { return }
            hrSamples.append(value)
            if hrSamples.count > 96 { hrSamples.removeFirst(hrSamples.count - 96) }
        }
        .onChange(of: bpm) { _, value in
            guard let value, live.heartRate == nil else { return }
            hrSamples.append(value)
            if hrSamples.count > 96 { hrSamples.removeFirst(hrSamples.count - 96) }
        }
        .onChange(of: bpm) { _, _ in
            guard !reduceMotion else { return }
            pulse.toggle()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(bpm.map { "Heart rate \($0) bpm" } ?? String(localized: "Heart rate unavailable")))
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
    @State private var strainHit = false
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
    /// Bumped by the map's locate button; the map brings itself back to the wearer when it changes.
    @State private var recenterToken = 0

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
                if goal.strainOn, w.liveStrain * UnitFormatter.effortScaleFactor >= goal.strain { strainHit = true }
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
        var tabOptions: [(value: LiveTab, title: LocalizedStringKey)] = [(.effort, "Strain"), (.heartRate, "Heart Rate")]
        if routeOn { tabOptions.append((.map, "Map")) }
        return ZStack {
            // The map covers the whole screen behind the header, the figures and the buttons.
            if tab == .map { mapBackdrop }
            VStack(spacing: 0) {
                VStack(spacing: 18) {
                    header(w, elapsed: elapsed)
                    tabPills(tabOptions, current: tab)
                    if goal.timeOn || goal.distanceOn { sessionProgress(w, elapsed: elapsed, distance: gps.distanceM, zone: zone) }
                }
                .padding(.horizontal, NunaSpacing.screenH)
                .padding(.top, 8)
                GeometryReader { viewport in
                    if tab == .map {
                        mapDistance(distance: gps.distanceM)
                    } else {
                        ScrollView {
                            VStack(spacing: NunaSpacing.section) {
                                if tab == .heartRate {
                                    heartRateTab(w, bpm: bpm, zone: zone, now: now, height: viewport.size.height,
                                                 guidance: goal.zoneOn ? guidance(bpm: bpm, state: state).map { ($0, state == .inZone ? NunaPalette.textPrimary : tone) } : nil)
                                } else {
                                    // Laid out like the Heart rate tab (figure in the middle, zone bar at the same place near the bottom).
                                    // The ring is about 65% of the screen width (260 pt on a 402 pt screen), as in the WHOOP reference.
                                    VStack(spacing: 6) {
                                        Spacer(minLength: 12)
                                        activityRing(w, size: min(260, viewport.size.width * 0.647,
                                                                  max(180, (viewport.size.height - NunaSpacing.section * 2 - 110) / 1.05)))
                                        Spacer(minLength: 24)
                                        zoneBar(seconds: zoneSeconds(w, now: now), current: bpm == nil ? nil : zone,
                                                level: bpm.map { zoneLevel(bpm: $0, zone: zone) })
                                        Spacer(minLength: 12)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: max(viewport.size.height - NunaSpacing.section * 2, 0))
                                }
                                if !liveActivitiesOn { liveActivityOffCard }
                            }
                            .padding(.vertical, NunaSpacing.section)
                            .padding(.horizontal, NunaSpacing.screenH)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
                // The tabs swap at once: only the pills above change. A fade between a ring and a beating disc made the switch feel late.
                .transaction(value: selectedTab) { $0.animation = nil }
                VStack(spacing: NunaSpacing.section) {
                    switch tab {
                    case .heartRate: heartTabStatistics(w, calories: calories, elapsed: elapsed)
                    case .map: mapStatistics(w)
                    case .effort: strainTabStatistics(w, bpm: bpm, calories: calories, elapsed: elapsed)
                    }
                }
                .transaction(value: selectedTab) { $0.animation = nil }
                .padding(.horizontal, NunaSpacing.screenH)
                .padding(.bottom, 8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controls(w, elapsed: elapsed)
                .padding(.horizontal, NunaSpacing.screenH)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .fullScreenCover(isPresented: $showCamera) { NunaLiveCameraView(hideBpm: hideBpm).environmentObject(model) }
        .onChange(of: Int(elapsed)) { _, _ in
            checkGoal(elapsed: elapsed, zone: zone, distance: gps.distanceM, strain: w.liveStrain)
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

    /// Close on the left (the session goes on; this only minimises the screen), then the activity's name in grey and the clock large, with the
    /// seconds smaller. A pause icon stands before the clock while the session is paused.
    private func header(_ w: AppModel.ActiveWorkout, elapsed: TimeInterval) -> some View {
        let title = String(localized: String.LocalizationValue(WorkoutSource.displaySport(w.sport)))
        let t = Int(elapsed)
        let main = String(format: "%d:%02d", t / 3600, (t % 3600) / 60)
        let secs = String(format: ":%02d", t % 60)
        return VStack(spacing: 2) {
            Text(verbatim: title)
                .font(.nuna(size: 20, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
            HStack(spacing: 8) {
                if w.isPaused {
                    Image(systemName: "pause.fill")
                        .font(.nuna(size: 18, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                (Text(verbatim: main).font(.nuna(size: 52, weight: .bold, design: NunaType.design))
                 + Text(verbatim: secs).font(.nuna(size: 36, weight: .bold, design: NunaType.design)))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Session time \(clock(elapsed))"))
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            Button { onClose() } label: {
                Image(systemName: "xmark")
                    .font(.nuna(size: 22, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Minimise"))
        }
    }

    /// Strain, Heart Rate and (with GPS) Map as pills: the chosen one white with dark text, the others dark grey.
    private func tabPills(_ options: [(value: LiveTab, title: LocalizedStringKey)], current: LiveTab) -> some View {
        HStack(spacing: 12) {
            ForEach(options.indices, id: \.self) { i in
                let selected = options[i].value == current
                Button { selectedTab = options[i].value } label: {
                    Text(options[i].title)
                        .font(.nuna(size: 18, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .padding(.horizontal, 22)
                        .frame(height: 42)
                        .background(selected ? Color.white : Color.white.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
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
                .font(.nuna(size: 104, weight: .bold, design: NunaType.design))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(NunaPalette.textPrimary)
                .contentTransition(.numericText())
            Text("Heart Rate")
                .font(.nuna(size: 24, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
            Text(verbatim: String(localized: "Zone \(hasReading ? zone : 0)"))
                .font(.nuna(size: 28, weight: .bold))
                .foregroundStyle(NunaPalette.textPrimary)
                .padding(.top, 10)
            if let guidance {
                Text(verbatim: guidance.text).font(.nuna(size: NunaTypeSize.sub, weight: .semibold)).foregroundStyle(guidance.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            Spacer(minLength: 24)
            zoneBar(seconds: seconds, current: hasReading ? zone : nil, level: bpm.map { zoneLevel(bpm: $0, zone: zone) })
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

    /// The WHOOP zone bar, measured from the reference screenshot: six rounded strips 8 pt high with 4 pt gaps (zone 0 white, then the five zones
    /// in their dark tints), and under each one the time spent there. In the current zone the strip fills up to a white handle (8 x 24 pt) that sits
    /// at the heart rate's place in that zone. A target zone that is not the current one is filled whole in its colour.
    private func zoneBar(seconds: [Int], current: Int?, level: Double?) -> some View {
        let track = ["#2A3237", "#3F494E", "#203D4B", "#26463E", "#574225", "#572C1B"]
        let target = goal.zoneOn ? goal.zone : nil
        let handleWidth: CGFloat = 8
        func zoneTint(_ zone: Int) -> Color {
            zone == 0 ? Color.white : Self.zoneColors[min(max(zone, 1), 5) - 1]
        }

        return HStack(alignment: .top, spacing: 4) {
            ForEach(0..<6, id: \.self) { z in
                let isCurrent = current == z
                let isTarget = target == z
                let tint = zoneTint(z)
                VStack(spacing: 10) {
                    GeometryReader { geo in
                        let left = (geo.size.width - handleWidth) * CGFloat(min(max(level ?? 0, 0), 1))
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color(hex: track[z]))
                                .frame(height: 8)
                            if isTarget && !isCurrent {
                                // The target zone is lit like the live zone, but whole: no handle, since the heart rate is elsewhere.
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(tint)
                                    .frame(height: 8)
                            }
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(tint)
                                    .frame(width: left + handleWidth, height: 8)
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color.white)
                                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .strokeBorder(Color(white: 0.7), lineWidth: 1))
                                    .frame(width: handleWidth, height: 24)
                                    .offset(x: left)
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    }
                    .frame(height: 24)
                    zoneTime(seconds[z], bright: isCurrent)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: String(localized: "Zone \(z)") + " " + zoneClock(seconds[z])))
            }
        }
        // The reference keeps the bar 24 pt in from the screen edge: 16 pt of page padding plus 8.
        .padding(.horizontal, 8)
    }

    /// The time in a zone as m:ss with the seconds a little smaller.
    private func zoneTime(_ seconds: Int, bright: Bool) -> some View {
        let main: String
        if seconds >= 3600 { main = String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60) } else { main = String(format: "%d", seconds / 60) }
        let tail = String(format: ":%02d", seconds % 60)
        return (Text(verbatim: main).font(.nuna(size: 17, weight: .bold, design: NunaType.design))
                + Text(verbatim: tail).font(.nuna(size: 13, weight: .bold, design: NunaType.design)))
            .monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(bright ? Color.white : Color.white.opacity(0.7))
    }

    /// How far through its zone a heart rate is, 0 to 1 (Zone 0: how far up to where Zone 1 begins).
    private func zoneLevel(bpm: Int, zone: Int) -> Double {
        let value = Double(bpm)
        if zone <= 0 {
            let lower = zoneSet.zones.first(where: { $0.number == 1 })?.lower ?? 1
            return lower > 0 ? min(max(value / lower, 0), 1) : 0
        }
        guard let z = zoneSet.zones.first(where: { $0.number == min(zone, 5) }), z.upper > z.lower else { return 0 }
        return min(max((value - z.lower) / (z.upper - z.lower), 0), 1)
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

    /// Strain, average heart rate and calories as big figures under a label; two dashes until there is something to show.
    private func heartTabStatistics(_ w: AppModel.ActiveWorkout, calories: Int?, elapsed: TimeInterval) -> some View {
        let warm = elapsed >= 30 && !w.samples.isEmpty
        let strain = warm ? String(format: "%.1f", locale: AppLanguage.activeLocale, w.liveStrain * UnitFormatter.effortScaleFactor) : "--"
        let kcalText = (warm ? calories : nil).flatMap { $0 > 0 ? String($0) : nil } ?? "--"
        return bigStatRow([
            (strain, "Strain"),
            (w.avgHr > 0 ? "\(w.avgHr)" : "--", "Avg. HR (bpm)"),
            (kcalText, "Calories")
        ])
    }

    /// The Strain tab's figures, as in the WHOOP reference: the heart rate now, the session's average and the calories.
    private func strainTabStatistics(_ w: AppModel.ActiveWorkout, bpm: Int?, calories: Int?, elapsed: TimeInterval) -> some View {
        let warm = elapsed >= 30 && !w.samples.isEmpty
        let kcalText = (warm ? calories : nil).flatMap { $0 > 0 ? String($0) : nil } ?? "--"
        return bigStatRow([
            (hideBpm ? "•••" : (bpm.map(String.init) ?? "--"), "Heart Rate (bpm)"),
            (w.avgHr > 0 ? "\(w.avgHr)" : "--", "Avg. HR (bpm)"),
            (kcalText, "Calories")
        ])
    }

    /// Three equal columns, 24 pt in from the screen edge: the figure in DIN Bold (36 pt) over a 13 pt grey label, as in the reference.
    private func bigStatRow(_ items: [(value: String, label: LocalizedStringKey)]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                VStack(spacing: 8) {
                    let parts = items[i].value.split(separator: " ", omittingEmptySubsequences: false)
                    if parts.count > 1 {
                        (Text(verbatim: String(parts.dropLast().joined(separator: " ")))
                            .font(.nuna(size: 36, weight: .bold, design: NunaType.design))
                         + Text(verbatim: " " + String(parts.last ?? ""))
                            .font(.nuna(size: 14, weight: .semibold, design: NunaType.design)))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6).lineLimit(1)
                            .foregroundStyle(Color.white)
                    } else {
                        Text(verbatim: items[i].value)
                            .font(.nuna(size: 36, weight: .bold, design: NunaType.design)).monospacedDigit()
                            .minimumScaleFactor(0.6).lineLimit(1)
                            .foregroundStyle(Color.white)
                    }
                    Text(items[i].label)
                        .font(.nuna(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    // MARK: map tab

    /// The Map tab's map: it fills the whole screen. It is bright at the top, starts to fade at about the middle of the screen and is almost
    /// black by the buttons, so the distance, the figures and PAUSE stay readable (the same fade as the WHOOP map reference). A light shade at the
    /// very top keeps the clock and tabs legible.
    private var mapBackdrop: some View {
        ZStack {
            NunaLiveRouteMap(gps: model.gpsRecorder, recenter: recenterToken)
                .ignoresSafeArea()
            LinearGradient(stops: [
                .init(color: Color.black.opacity(0.55), location: 0),
                .init(color: Color.black.opacity(0), location: 0.16),
                .init(color: Color.black.opacity(0), location: 0.40),
                .init(color: Color.black.opacity(0.35), location: 0.52),
                .init(color: Color.black.opacity(0.68), location: 0.64),
                .init(color: Color.black.opacity(0.88), location: 0.77),
                .init(color: Color.black.opacity(0.97), location: 0.88),
                .init(color: Color.black, location: 1)
            ], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    /// The distance large at the bottom of the map, with a button at the right that brings the map back to where you are.
    private func mapDistance(distance: Double) -> some View {
        let parts = split(UnitFormatter.distanceFromMeters(distance, system: distanceSystem))
        return VStack {
            Spacer(minLength: 0)
            ZStack {
                VStack(spacing: 2) {
                    Text(verbatim: parts.0)
                        .font(.nuna(size: 84, weight: .bold, design: NunaType.design)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .foregroundStyle(Color.white)
                    Text(verbatim: String(localized: "Distance") + " (" + parts.1 + ")")
                        .font(.nuna(size: 22, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                .accessibilityElement(children: .combine)
                HStack {
                    Spacer(minLength: 0)
                    Button { recenterToken += 1 } label: {
                        Image(systemName: "location")
                            .font(.nuna(size: 22, weight: .regular))
                            .foregroundStyle(Color.white)
                            .frame(width: 56, height: 56)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Centre map on me"))
                }
                .padding(.horizontal, NunaSpacing.screenH)
                .padding(.top, 40)
            }
            .padding(.bottom, 16)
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

    /// The Strain ring as WHOOP draws it: a thin ring (16 pt on a 260 pt ring), the WHOOP wordmark in grey above the figure and
    /// "ACTIVITY STRAIN" under it. The white mark on the track is the Strain that lands today inside the optimal band.
    private func activityRing(_ w: AppModel.ActiveWorkout, size: CGFloat) -> some View {
        let factor = UnitFormatter.effortScaleFactor
        let liveActivityStrain = w.liveStrain * factor
        let sex = UserDefaults.standard.string(forKey: "profile.sex") ?? ""
        let denominator = StrainScorer.logMapDenominator(method: PuffinExperiment.effortMethod, sex: sex)
        let activityTarget = optimalActivityEffortTarget(dayEffort: dayEffort, recovery: recovery, denominator: denominator)?.midpoint
        let fraction = w.liveStrain / 100
        let number = String(format: "%.1f", locale: AppLanguage.activeLocale, liveActivityStrain)
        // The gauge scales the width it is asked for by `NunaRingStroke.scale`; ask for what gives 16 / 260 of the diameter.
        let stroke = size * (16.0 / 260.0) / NunaRingStroke.scale
        // The ring is 5% larger than `size`; the figure, wordmark and label inside stay sized by `size`.
        return NunaRingGauge(
            fraction: fraction,
            color: nunaEffortColor(w.liveStrain),
            gradient: nunaEffortRingColors(w.liveStrain),
            target: activityTarget.map { ($0 / 100)...($0 / 100) },
            size: size * 1.05,
            lineWidth: stroke
        ) {
            ZStack {
                Text(verbatim: number)
                    .font(.nuna(size: size * 0.262, weight: .bold, design: NunaType.design))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .contentTransition(.numericText())
                WhoopWordmark()
                    // The letters' ratio is 236:40: 84 x 14 pt on the 260 pt ring.
                    .frame(width: size * 0.323, height: size * 0.0548)
                    .opacity(0.5)
                    .offset(y: -size * 0.194)
                    .accessibilityHidden(true)
                Text("Activity strain")
                    .font(.nuna(size: size * 0.05, weight: .heavy))
                    .tracking(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.white)
                    .offset(y: size * 0.198)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Activity strain"))
            .accessibilityValue(Text(verbatim: number))
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { NunaLiveCameraButton { showCamera = true } }
        .animation(reduceMotion ? nil : StrandMotion.gentle, value: fraction)
    }

    private func sessionProgress(_ w: AppModel.ActiveWorkout, elapsed: TimeInterval, distance: Double, zone: Int) -> some View {
        // Time controls the coloured fill. Distance, when enabled, is shown by a separate
        // white position marker on the same pill.
        let timeFraction = goal.timeOn
            ? min(max(elapsed / Double(max(goal.minutes, 1) * 60), 0), 1)
            : 0
        let distanceFraction = goal.distanceOn
            ? min(max(distance / (max(goal.km, 0.1) * 1000), 0), 1)
            : nil
        let progressColor = zone > 0 && zone <= Self.zoneColors.count
            ? Self.zoneColors[zone - 1]
            : Color.white

        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(NunaPalette.card)
                if goal.timeOn {
                    Capsule()
                        .fill(progressColor)
                        .frame(width: geo.size.width * timeFraction)
                }
                if let distanceFraction {
                    Rectangle()
                        .fill(Color.white)
                        .overlay(Rectangle().stroke(Color.black.opacity(0.9), lineWidth: 1))
                        .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                        .frame(width: 4, height: 17)
                        .position(
                            x: min(max(geo.size.width * distanceFraction, 1.5), max(geo.size.width - 1.5, 1.5)),
                            y: geo.size.height / 2
                        )
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 11)
        .padding(.horizontal, NunaSpacing.screenH)
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Activity target progress"))
        .accessibilityValue(Text(verbatim:
            (goal.timeOn ? "Time " + timeFraction.formatted(.percent.precision(.fractionLength(0))) : "") +
            (goal.distanceOn ? (goal.timeOn ? " · " : "") + "Distance " + (distanceFraction ?? 0).formatted(.percent.precision(.fractionLength(0))) : "")
        ))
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
        let dist = meters.map { String(Int($0.rounded())) } ?? dash
        // Pace: the GPS's, else the machine's speed, else the session average from the distance so far.
        let averagePace: Double? = treadmillMeters.flatMap { $0 >= 20 && activeSeconds >= 20 ? activeSeconds / ($0 / 1000) : nil }
        let paceSeconds = gps.paceSecPerKm ?? sensorSpeed.map { 3600 / $0 } ?? averagePace
        // A pace slower than 40 minutes a kilometre is a standstill, not a pace.
        let pace = paceSeconds.map { $0 <= 2400 } == true ? split(UnitFormatter.paceFromSecPerKm(paceSeconds, system: .metric)).0 : dash
        let kmh = gps.paceSecPerKm.flatMap { $0 > 0 ? 3600 / $0 : nil } ?? sensorSpeed ?? averagePace.map { 3600 / $0 }
        let speed = UnitFormatter.speedFromKilometersPerHour(kmh, system: sys).map(split) ?? (dash, sys == .imperial ? "mph" : "km/h")
        let gain = sys == .imperial ? gps.elevationGainM * 3.28084 : gps.elevationGainM
        // Cadence: the sensor's, else the steps of the session over its active minutes.
        let stepCadence = sessionSteps.flatMap { activeSeconds >= 30 ? Double($0) / (activeSeconds / 60) : nil }
        let cadence = (model.live.sensorCadence ?? stepCadence).map { String(Int($0.rounded())) } ?? dash
        let fields = NunaLiveMetricLayout.fields(sport: w.sport, usesGPS: usesRoute(w))
        let tiles: [Statistic] = fields.map { field in
            switch field {
            case .distance: return Statistic(label: "Distance (m)", value: dist, unit: "", icon: "point.topleft.down.to.point.bottomright.curvepath")
            case .pace: return Statistic(label: "Pace (/km)", value: pace, unit: "", icon: "speedometer")
            case .steps: return Statistic(label: "Steps", value: sessionSteps.map { $0.formatted(.number.locale(AppLanguage.activeLocale)) } ?? dash, unit: "", icon: NunaIcons.steps)
            case .cadence: return Statistic(label: "Cadence (spm)", value: cadence, unit: "", icon: "figure.run")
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
            bigStatRow(tiles.map { tile in
                return (tile.value, tile.label)
            })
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

    /// A running session shows one PAUSE pill. Paused, it becomes RESUME (white) and FINISH (dark grey), side by side.
    private func controls(_ w: AppModel.ActiveWorkout, elapsed: TimeInterval) -> some View {
        func pill(_ title: LocalizedStringKey, light: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title)
                    .font(.nuna(size: 17, weight: .heavy))
                    .tracking(1.6)
                    .foregroundStyle(light ? Color.black : Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(light ? Color.white : Color.white.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        return Group {
            if w.isPaused {
                HStack(spacing: 12) {
                    pill("RESUME", light: true) { model.toggleWorkoutPause() }
                        .accessibilityLabel(Text("Resume"))
                    // Finishing is offered only while paused: a running session cannot be ended by a stray tap.
                    pill("FINISH", light: false) { confirmEnd = true }
                        .accessibilityLabel(Text("Finish"))
                }
            } else {
                pill("PAUSE", light: false) { model.toggleWorkoutPause() }
                    .accessibilityLabel(Text("Pause"))
                    .accessibilityValue(Text("Session time \(clock(elapsed))"))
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

    private func checkGoal(elapsed: TimeInterval, zone: Int, distance: Double, strain: Double) {
        guard zoneBuzz else { return }
        if goal.strainOn, !strainHit, strain * UnitFormatter.effortScaleFactor >= goal.strain { strainHit = true; cue(loops: 3) }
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
    /// Changes when the wearer asks for the map to come back to them.
    var recenter = 0
    @State private var position: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)

    var body: some View {
        let coords = gps.currentTrack.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        Map(position: $position, interactionModes: [.pan, .zoom]) {
            UserAnnotation()
            if coords.count > 1 { MapPolyline(coordinates: coords).stroke(Color(hex: "#1E90FF"), lineWidth: 5) }
        }
        .mapStyle(.standard(elevation: .flat))
        .environment(\.colorScheme, .dark)
        .onChange(of: recenter) { _, _ in
            position = .userLocation(followsHeading: false, fallback: .automatic)
        }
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
