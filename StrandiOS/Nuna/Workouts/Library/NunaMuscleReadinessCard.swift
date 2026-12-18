#if os(iOS)
import SwiftUI
import MuscleMap
import StrandDesign
import WhoopStore

/// The body with each muscle coloured by how far it has recovered (see `NunaMuscleReadiness`), in the Recovery score's colours, and
/// every muscle listed under it, the least recovered first, with the time left until it is back.
struct NunaMuscleReadinessCard: View {
    let recovery: [LiftMuscle: NunaMuscleReadiness.Recovery]
    @State private var showAll = false
    private static let collapsedCount = 4

    private func reading(_ m: LiftMuscle) -> NunaMuscleReadiness.Recovery { recovery[m] ?? .init() }

    private var ordered: [LiftMuscle] {
        LiftMuscle.allCases.enumerated().sorted { a, b in
            let x = reading(a.element), y = reading(b.element)
            if x.percent != y.percent { return x.percent < y.percent }
            if x.hoursLeft != y.hoursLeft { return x.hoursLeft > y.hoursLeft }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// A body part can hold several of the app's muscles; it takes the least recovered of them.
    private var bodyParts: [(muscle: Muscle, percent: Int)] {
        var byMap: [Muscle: Int] = [:]
        for m in LiftMuscle.allCases { byMap[m.bodyMap] = min(byMap[m.bodyMap] ?? 100, reading(m).percent) }
        return byMap.map { ($0.key, $0.value) }
    }

    private func figure(_ side: BodySide) -> BodyView {
        bodyParts.reduce(BodyView(gender: .male, side: side)) { body, part in
            body.highlight(part.muscle, color: NunaScoreStyle.chargeColor(Double(part.percent)))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NunaTitleRow(title: "Muscle map") { EmptyView() }
            NunaCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        ForEach(BodySide.allCases, id: \.self) { side in
                            figure(side).frame(maxWidth: .infinity).frame(height: 250)
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(showAll ? ordered : Array(ordered.prefix(Self.collapsedCount)), id: \.self) { row($0) }
                        if ordered.count > Self.collapsedCount {
                            Button { withAnimation(.easeInOut(duration: 0.2)) { showAll.toggle() } } label: {
                                HStack(spacing: 6) {
                                    Text(showAll ? "Show less" : "Show all")
                                    Image(systemName: showAll ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .bold))
                                }
                                .font(.nuna(size: 13, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("An estimate from the sets you logged: more sets take longer to recover, up to four days. Not a measurement.")
                        .font(.nuna(size: 12, weight: .semibold)).foregroundStyle(NunaPalette.textMuted).textCase(nil)
                }
            }
        }
    }

    private func row(_ m: LiftMuscle) -> some View {
        let r = reading(m)
        let color = NunaScoreStyle.chargeColor(Double(r.percent))
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: m.displayName).font(.nuna(size: 14.5, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                Text(verbatim: Self.timeLeft(r.hoursLeft)).font(.nuna(size: 12, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary).textCase(nil)
            }
            Spacer()
            Text(label(r.state)).font(.nuna(size: 13, weight: .bold)).foregroundStyle(color)
            Text(verbatim: "\(r.percent)%").font(.nuna(size: 13, weight: .semibold, design: NunaType.design)).foregroundStyle(color).frame(width: 42, alignment: .trailing)
        }
    }

    private func label(_ state: NunaMuscleReadiness.State) -> LocalizedStringKey {
        switch state {
        case .ready: "Ready to train"
        case .recovering: "Recovering"
        case .fatigued: "Fatigued"
        }
    }

    private static func timeLeft(_ hours: Double) -> String {
        if hours <= 0 { return String(localized: "Fully recovered") }
        let h = Int(hours.rounded(.up))
        if h < 24 { return String(localized: "\(h) h to full recovery") }
        let d = String(format: "%.1f", locale: AppLanguage.activeLocale, hours / 24)
        return String(localized: "\(d) days to full recovery")
    }
}
#endif
