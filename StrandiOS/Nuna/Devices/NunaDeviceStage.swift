#if os(iOS)
import SwiftUI
import StrandDesign

/// The WHOOP MG strap product render used by Device Settings.
struct NunaStrapArt: View {
    var active: Bool

    var body: some View {
        Image("WHOOPBand")
            .resizable()
            .scaledToFit()
            // Calmer than the raw render, so the strap sits in the dark background like the WHOOP app's:
            // a little darker and with less contrast in the weave.
            .brightness(-0.03)
            .contrast(0.94)
            .saturation(0.9)
            .frame(width: 264, height: 304)
            .overlay {
                GeometryReader { proxy in
                    RadialGradient(
                        stops: [
                            .init(color: .clear, location: 0.42),
                            .init(color: .black.opacity(0.36), location: 1)
                        ],
                        center: .center,
                        startRadius: proxy.size.width * 0.34,
                        endRadius: proxy.size.width * 0.74
                    )
                    .mask {
                        Image("WHOOPBand")
                            .resizable()
                            .scaledToFit()
                    }
                }
                .allowsHitTesting(false)
            }
            .blur(radius: active ? 0 : 5)
            .opacity(active ? 1 : 0.7)
            .offset(x: -3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.18), value: active)
            .accessibilityHidden(true)
    }
}

/// The charging flow: three glowing dots between the battery pack and the strap's battery bar, lighting up
/// one after another from the top down.
struct NunaChargeFlow: View {
    static let height: CGFloat = 127
    private static let period = 1.5

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate / Self.period
            VStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { i in
                    // 1 while this dot has the light, falling off as it moves to the next one.
                    let distance = abs((t - Double(i) / 3).truncatingRemainder(dividingBy: 1))
                    let glow = max(0, 1 - min(distance, 1 - distance) * 3)
                    Circle()
                        .fill(NunaPalette.effort)
                        .overlay(Circle().fill(.white.opacity(0.55 * glow)))
                        .frame(width: 5, height: 5)
                        .opacity(0.45 + 0.55 * glow)
                        .shadow(color: NunaPalette.effort.opacity(glow), radius: 5)
                }
            }
        }
        .frame(width: 36, height: Self.height)
        .accessibilityHidden(true)
    }
}

/// The battery pack on top of the column: its charge with a small battery in the level's colour, the word
/// POWERPACK, and the pack's picture standing over the strap's battery bar.
struct NunaPowerPackRow: View {
    static let pictureWidth: CGFloat = 21
    let pct: Double?

    var body: some View {
        HStack(spacing: 11) {
            VStack(alignment: .trailing, spacing: 3) {
                if let pct {
                    HStack(spacing: 5) {
                        NunaPackBatteryGlyph(pct: pct)
                        Text(verbatim: "\(Int(pct.rounded()))%").font(.nuna(size: 14, weight: .bold, design: NunaType.design))
                            .foregroundStyle(NunaPalette.textPrimary)
                    }
                }
                Text(verbatim: "Powerpack").font(.nuna(size: 9.375, weight: .heavy)).tracking(nunaTrackingLabel)
                    .textCase(.uppercase).foregroundStyle(NunaPalette.textSecondary)
            }
            .fixedSize()
            Image("WHOOPPowerPack").resizable().scaledToFit().frame(width: Self.pictureWidth)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A small horizontal battery, filled to the level and coloured like the strap's bar.
private struct NunaPackBatteryGlyph: View {
    let pct: Double

    var body: some View {
        let tint = NunaBatteryGauge.tint(pct)
        HStack(spacing: 1) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(tint, lineWidth: 1.5)
                .frame(width: 13, height: 8)
                .overlay(alignment: .leading) {
                    Rectangle().fill(tint).frame(width: max(1, 8 * CGFloat(pct / 100)), height: 3.5).padding(.leading, 2.5)
                }
            Capsule().fill(tint).frame(width: 1.5, height: 3.5)
        }
        .accessibilityHidden(true)
    }
}

/// A vertical battery: a thin track filled from the bottom, with the figure beside it. While the strap charges, the battery pack stands above a
/// shorter bar, with the dots of `NunaChargeFlow` between them.
struct NunaBatteryGauge: View {
    let pct: Double?
    let charging: Bool
    let model: String
    let estimate: String?
    var packPct: Double? = nil

    /// The pack is shown while charging, and also whenever the strap has reported its charge.
    private var showsPack: Bool { charging || packPct != nil }

    /// Uses the WHOOP recovery colours: green at 50–100%, yellow at 21–49%, and red at 0–20%.
    static func tint(_ level: Double) -> Color {
        return level >= 50 ? StrandPalette.recovery100 : (level >= 21 ? StrandPalette.recovery055 : StrandPalette.recovery000)
    }
    private var barHeight: CGFloat { 187.5 * 0.85 }

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .trailing, spacing: 4) {
                if let pct {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(verbatim: "\(Int(pct.rounded()))").font(.nuna(size: 43.5, weight: .bold, design: NunaType.design)).foregroundStyle(NunaPalette.textPrimary)
                            .contentTransition(.numericText())
                        Text("%").font(.nuna(size: 18, weight: .bold)).foregroundStyle(NunaPalette.textPrimary)
                    }
                } else {
                    Text(verbatim: "–").font(.nuna(size: 36.975, weight: .bold, design: NunaType.design)).foregroundStyle(NunaPalette.textMuted)
                }
                Text(verbatim: model).font(.nuna(size: 9.375, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase).foregroundStyle(NunaPalette.textSecondary)
                if let estimate {
                    Text(verbatim: estimate).font(.nuna(size: 9, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary).textCase(nil)
                }
            }
            VStack(spacing: 0) {
                if showsPack {
                    // The dots mean current is flowing; without that their space stays empty, so the pack keeps its place.
                    NunaChargeFlow().opacity(charging ? 1 : 0).transition(.opacity)
                }
                ZStack(alignment: .bottom) {
                    Capsule().fill(NunaPalette.ink.opacity(0.10)).frame(width: 4.5, height: barHeight)
                    Capsule().fill(Self.tint(pct ?? 100)).frame(width: 4.5, height: max(4.5, barHeight * CGFloat((pct ?? 0) / 100)))
                        .animation(.easeOut(duration: 0.6), value: pct)
                }
            }
            .frame(width: NunaPowerPackRow.pictureWidth)
        }
        // The pack sits above the column, its picture centred on the bar and its text reaching to the left.
        .overlay(alignment: .topTrailing) {
            if showsPack { NunaPowerPackRow(pct: packPct).transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.3), value: charging)
        .animation(.easeInOut(duration: 0.3), value: showsPack)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: pct.map { "\(Int($0.rounded()))%" } ?? "–"))
        .accessibilityValue(charging ? Text(verbatim: String(localized: "Charging") + (packPct.map { ", Powerpack \(Int($0.rounded()))%" } ?? "")) : Text(verbatim: ""))
    }
}

/// The picture at the heart of the Status tab: the strap, large and cut off by the screen edge, with its battery beside it when it is
/// connected. When it is not, the same picture, blurred, with a red light.
struct NunaDeviceStage: View {
    let connected: Bool
    let batteryPct: Double?
    let charging: Bool
    let model: String
    let estimate: String?
    var packPct: Double? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            NunaStrapArt(active: connected)
            if connected {
                NavigationLink(value: NunaDeviceRoute.battery) {
                    NunaBatteryGauge(pct: batteryPct, charging: charging, model: model, estimate: estimate, packPct: packPct)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 20).padding(.bottom, 14)
            }
        }
        .frame(height: 340)
    }
}
#endif
