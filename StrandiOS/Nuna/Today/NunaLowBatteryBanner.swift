#if os(iOS)
import SwiftUI
import StrandDesign

/// The strap is nearly flat: a black card under the day row, as the sync banner is, with the charge left, what to do, and a cross to put it
/// away. It comes back at the next level down (20%, then 10%) and is forgotten once the strap is charging or above 25%.
struct NunaLowBatteryBanner: View {
    let pct: Int
    let onDismiss: () -> Void
    static let height: CGFloat = 76

    /// The level a reading belongs to: 10 for 10% or less, 20 for 20% or less, nil when there is nothing to warn about. A strap that is
    /// charging, or has no reading yet, never warns.
    static func level(pct: Double?, charging: Bool?) -> Int? {
        guard charging != true, let pct else { return nil }
        let p = Int(pct.rounded())
        return p <= 10 ? 10 : (p <= 20 ? 20 : nil)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "battery.0percent").font(.system(size: 15.5, weight: .light)).foregroundStyle(Color.white.opacity(0.85))
                .overlay(alignment: .topLeading) { Circle().fill(NunaPalette.alert).frame(width: 8, height: 8).offset(x: -3, y: -3) }
                .frame(width: 21)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(pct)% \(String(localized: "charge remaining"))").font(.nunaWords(size: 11.3, semibold: true)).tracking(1.13).textCase(.uppercase)
                    .foregroundStyle(Color.white).lineLimit(1).minimumScaleFactor(0.7)
                Text("Charge your WHOOP to ensure uninterrupted data collection").font(.nunaWords(size: 12.5)).tracking(0).foregroundStyle(Color.white.opacity(0.78))
                    .textCase(nil).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.white).frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(Text("Dismiss"))
        }
        .padding(.leading, 14).padding(.trailing, 4).frame(height: Self.height)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Mirrors the strap's low charge into the screen, writing only when the figure changes. Today itself does not observe the live state, which
/// ticks with every heartbeat.
struct NunaLowBatteryWatcher: View {
    @Binding var pct: Int?
    /// The strap is charging or well above the warning range again (over 25%), so a banner put away may come back next time it runs low. A reading that
    /// is only missing for a moment, or that wobbles around a level, is not a recovery.
    let onRecovered: () -> Void
    @EnvironmentObject private var live: LiveState
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { update() }
            .onChange(of: live.batteryPct) { _, _ in update() }
            .onChange(of: live.charging) { _, _ in update() }
    }
    private func update() {
        if live.charging == true || (live.batteryPct ?? 0) > 25 { onRecovered() }
        let low = NunaLowBatteryBanner.level(pct: live.batteryPct, charging: live.charging) != nil ? live.batteryPct.map { Int($0.rounded()) } : nil
        if low != pct { pct = low }
    }
}

/// The strap has been off the wrist as long as the off-body reminder waits: the same kind of black card under the day row. It leaves by itself
/// when the strap is put back on or on its charger.
struct NunaOffBodyBanner: View {
    static let height: CGFloat = 76

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            NunaStrapIcon().foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 18, height: 23.96)
                .overlay(alignment: .topLeading) {
                    Circle().fill(NunaPalette.alert)
                        .frame(width: NunaStrapIconArt.dotDiameter, height: NunaStrapIconArt.dotDiameter)
                        .offset(x: NunaStrapIconArt.dotCenter.x - NunaStrapIconArt.dotDiameter / 2,
                                y: NunaStrapIconArt.dotCenter.y - NunaStrapIconArt.dotDiameter / 2)
                }
                .frame(width: 21)
            VStack(alignment: .leading, spacing: 3) {
                Text("Your WHOOP is off-body").font(.nunaWords(size: 11.3, semibold: true)).tracking(1.13).textCase(.uppercase)
                    .foregroundStyle(Color.white).lineLimit(1).minimumScaleFactor(0.7)
                Text("Wear your WHOOP 24/7 to unlock insights.").font(.nunaWords(size: 12.5)).tracking(0).foregroundStyle(Color.white.opacity(0.78))
                    .textCase(nil).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).frame(height: Self.height)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Turns the stored off-wrist time into "show the card", once the reminder's delay has passed.
struct NunaOffBodyWatcher: View {
    @Binding var offBody: Bool
    @AppStorage(AppModel.offWristSinceKey) private var since = 0.0
    @EnvironmentObject private var live: LiveState

    /// Show the Home banner one minute after off-body detection. Keep this separate from
    /// AppModel.offWristReminderDelay, which controls the independent notification timing.
    private let bannerDelay: TimeInterval = 60

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: since) {
                guard since > 0 else { offBody = false; return }
                let wait = since + bannerDelay - Date().timeIntervalSince1970
                if wait > 0 {
                    offBody = false
                    try? await Task.sleep(for: .seconds(wait))
                }
                if !Task.isCancelled { offBody = true }
            }
            // A heartbeat this long after it came off means it is back on and the strap's "on wrist" event was missed.
            .onChange(of: live.heartRate) { _, bpm in
                if offBody, let bpm, bpm >= 30 { AppModel.cancelOffWristReminder() }
            }
    }
}
#endif
