#if os(iOS)
import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore

/// The stored sleep block an edit is written against, plus what the sheet needs to seed its pickers.
struct NunaSleepEditTarget: Identifiable {
    let detectedStartTs: Int
    let bedTs: Int
    let wakeTs: Int
    let stagesJSON: String?
    /// Hand-edited or hand-added. Deleting one writes no tombstone, so the copy must not promise one.
    let userEdited: Bool
    let isNap: Bool
    var id: Int { detectedStartTs }

    init(_ block: CachedSleepSession, isNap: Bool) {
        detectedStartTs = block.startTs
        bedTs = block.effectiveStartTs
        wakeTs = block.endTs
        stagesJSON = block.stagesJSON
        userEdited = block.userEdited || isNap
        self.isNap = isNap
    }
}

/// Correct when a night (or nap) started and ended. Same rules as the Default sleep editor: the stages are re-derived from the
/// strap's raw data, the edit survives the next sync, a bed time rolled past the wake falls back a day, a window with no recorded
/// data asks first, and a sleep can be deleted.
struct NunaSleepTimeSheet: View {
    let target: NunaSleepEditTarget
    /// Called once the edit or delete is saved. A delete hands back the snapshot the host offers to restore.
    let onDone: (SleepDeletionSnapshot?) async -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var intelligence: IntelligenceEngine
    @State private var bed: Date
    @State private var wake: Date
    @State private var previousBed: Date
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var confirmDisjoint = false

    init(target: NunaSleepEditTarget, onDone: @escaping (SleepDeletionSnapshot?) async -> Void) {
        self.target = target; self.onDone = onDone
        let seed = Date(timeIntervalSince1970: TimeInterval(min(target.bedTs, Int(Date().timeIntervalSince1970))))
        _bed = State(initialValue: seed)
        _previousBed = State(initialValue: seed)
        _wake = State(initialValue: Date(timeIntervalSince1970: TimeInterval(target.wakeTs)))
    }

    private var coverage: ClosedRange<Int> {
        let lo = min(target.detectedStartTs, target.bedTs)
        return lo...max(target.wakeTs, lo + 1)
    }

    private var window: (start: Int, end: Int)? {
        SleepEditGuard.clampedEditWindow(start: Int(bed.timeIntervalSince1970), end: Int(wake.timeIntervalSince1970),
                                         now: Int(Date().timeIntervalSince1970))
    }

    private enum Field { case bed, wake }
    @State private var editing: Field?

    /// "28 Oct at 9:32 PM", in the viewer's language and clock.
    private func chipText(_ d: Date) -> String {
        let day = DateFormatter(); day.locale = AppLanguage.activeLocale; day.setLocalizedDateFormatFromTemplate("d MMM")
        let time = DateFormatter(); time.locale = AppLanguage.activeLocale; time.setLocalizedDateFormatFromTemplate("jmm")
        return String(localized: "\(day.string(from: d)) at \(time.string(from: d))")
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 14) {
            Text(title).font(.nuna(size: 12, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase).foregroundStyle(NunaPalette.textSecondary)
            Rectangle().fill(NunaPalette.hairline).frame(height: 1)
        }
    }

    /// A label on the left and the time as a chip on the right; touching the chip opens its wheel underneath.
    private func timeRow(_ label: LocalizedStringKey, _ field: Field, _ value: Binding<Date>) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(label).font(.nuna(size: 14.5, weight: .medium)).foregroundStyle(NunaPalette.textPrimary).textCase(nil)
                Spacer(minLength: 8)
                Button { withAnimation(.easeOut(duration: 0.2)) { editing = editing == field ? nil : field } } label: {
                    Text(verbatim: chipText(value.wrappedValue)).font(.nuna(size: 15.5, weight: .semibold, design: NunaType.design)).textCase(nil)
                        .foregroundStyle(NunaPalette.textPrimary).padding(.horizontal, 12).frame(height: 36)
                        .background(editing == field ? NunaPalette.ink.opacity(0.22) : NunaPalette.ink.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            if editing == field {
                DatePicker("", selection: value, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.wheel).labelsHidden().tint(NunaPalette.textPrimary)
                    .frame(maxWidth: .infinity).transition(.opacity)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Text(target.isNap ? "Edit nap" : "Edit time in bed")
                    .font(.nuna(size: 14, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase).foregroundStyle(NunaPalette.textPrimary)
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.nuna(size: 16, weight: .bold)).foregroundStyle(NunaPalette.textPrimary).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.top, 14).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sectionHeader("Time")
                    timeRow(target.isNap ? "Nap Start" : "Bed Time", .bed, $bed)
                    timeRow(target.isNap ? "Nap End" : "Wake Time", .wake, $wake)
                    Text("Stages are re-derived from your data. The edit is kept through the next strap sync.")
                        .font(.nuna(size: 12.5, weight: .semibold)).foregroundStyle(NunaPalette.textMuted).textCase(nil)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                }
                .padding(.top, 6)
            }
            .scrollIndicators(.hidden)
            Spacer(minLength: 12)
            VStack(spacing: 14) {
                Button { save() } label: { Text(saving ? "Saving…" : "Save") }
                    .buttonStyle(.nuna(.primary, fullWidth: true))
                    .disabled(saving || window == nil)
                Button { confirmDelete = true } label: {
                    Text(target.isNap ? "Delete" : "Delete").font(.nuna(size: 14, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                        .foregroundStyle(NunaPalette.textPrimary).frame(maxWidth: .infinity, minHeight: 56)
                        .overlay(Capsule().strokeBorder(NunaPalette.ink.opacity(0.28), lineWidth: 2))
                }
                .buttonStyle(.plain).disabled(saving)
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, NunaSpacing.screenH)
        .preferredColorScheme(NunaTheme.colorScheme)
        .nunaSheetChrome(detents: [.large])
        // A time-only roll that lands the bed in the future or after the wake means the previous evening.
        .onChange(of: bed) { _, newBed in
            let corrected = SleepEditGuard.autoCorrectedBed(
                previousBed: previousBed, candidateBed: newBed,
                originalWake: Date(timeIntervalSince1970: TimeInterval(coverage.upperBound)), now: Date())
            previousBed = corrected
            if corrected != newBed { bed = corrected }
        }
        .alert("Move this sleep?", isPresented: $confirmDisjoint) {
            Button("Cancel", role: .cancel) {}
            Button("Move anyway") { if let w = window { commit(w.start, w.end) } }
        } message: {
            Text("This moves the night to a time with no recorded data. Stages can't be derived there, so it may show as empty until data covers it.")
        }
        .alert("Delete this sleep session?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete() }
        } message: {
            Text(target.userEdited
                 ? "It is removed from your sleep and every score that uses it is recalculated. You can undo it for a few seconds."
                 : "It is removed and every score that uses it is recalculated. It will not be detected again. You can undo it for a few seconds.")
        }
    }

    private func save() {
        guard let w = window else { return }
        if SleepEditGuard.isDisjoint(newStart: w.start, newEnd: w.end,
                                     coverageStart: coverage.lowerBound, coverageEnd: coverage.upperBound) {
            confirmDisjoint = true
        } else {
            commit(w.start, w.end)
        }
    }

    private func commit(_ start: Int, _ end: Int) {
        saving = true
        Task {
            await repo.editSleepTimes(detectedStartTs: target.detectedStartTs, oldEndTs: target.wakeTs,
                                      storedStagesJSON: target.stagesJSON, newStartTs: start, newEndTs: end)
            if !target.isNap { await intelligence.analyzeRecent() }
            await repo.refresh()
            await onDone(nil)
            dismiss()
        }
    }

    private func delete() {
        saving = true
        Task {
            let snapshot = await repo.deleteSleepSession(detectedStartTs: target.detectedStartTs, endTs: target.wakeTs)
            if !target.isNap { await intelligence.analyzeRecent() }
            await repo.refresh()
            await onDone(snapshot)
            dismiss()
        }
    }
}

/// The sleeps and naps deleted moments ago. One list for every sleep screen, so there is a single strip and its Undo puts all of them back.
/// Each new delete restarts the countdown.
@MainActor
final class NunaSleepUndoCenter: ObservableObject {
    static let shared = NunaSleepUndoCenter()

    struct Item: Equatable {
        let snapshot: SleepDeletionSnapshot
        let isNap: Bool
    }

    @Published private(set) var items: [Item] = []
    private var timer: Task<Void, Never>?

    func add(_ snapshot: SleepDeletionSnapshot, isNap: Bool) {
        items.append(Item(snapshot: snapshot, isNap: isNap))
        timer?.cancel()
        timer = Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { items = [] }
        }
    }

    /// Hands over everything waiting to be restored and clears the strip, so a second tap does nothing.
    func takeAll() -> [Item] {
        timer?.cancel()
        let taken = items
        items = []
        return taken
    }
}

/// The strip shown after a delete: what was removed and an Undo that puts it all back where it came from.
/// Attach it to a screen's outer container, never to a `Group`: a `Group` hands the modifier to each child, which draws one strip per child.
private struct NunaSleepUndoModifier: ViewModifier {
    let onRestored: () async -> Void
    @ObservedObject private var center = NunaSleepUndoCenter.shared
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var intelligence: IntelligenceEngine

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let last = center.items.last {
                    HStack(spacing: 12) {
                        Image(systemName: "trash").font(.nuna(size: 15, weight: .bold)).foregroundStyle(NunaPalette.textSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title).font(.nuna(size: 14.5, weight: .heavy)).foregroundStyle(NunaPalette.textPrimary)
                            if center.items.count == 1 {
                                Text(verbatim: "\(NunaSleepFormat.clock(Date(timeIntervalSince1970: TimeInterval(last.snapshot.session.effectiveStartTs)))) – \(NunaSleepFormat.clock(Date(timeIntervalSince1970: TimeInterval(last.snapshot.session.endTs))))")
                                    .font(.nuna(size: 12.5, weight: .semibold)).foregroundStyle(NunaPalette.textSecondary).textCase(nil)
                            }
                        }
                        Spacer(minLength: 8)
                        Button { restore() } label: {
                            Text("Undo").font(.nuna(size: 14.5, weight: .heavy)).foregroundStyle(NunaPalette.charge)
                                .padding(.horizontal, 10).frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(NunaPalette.canvas, in: RoundedRectangle(cornerRadius: NunaRadius.cardSmall, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: NunaRadius.cardSmall, style: .continuous).strokeBorder(NunaPalette.ink.opacity(0.18), lineWidth: 1))
                    .padding(.horizontal, NunaSpacing.screenH).padding(.bottom, 110)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: center.items)
    }

    private var title: String {
        let count = center.items.count
        if center.items.allSatisfy(\.isNap) {
            return count == 1 ? String(localized: "Nap deleted") : String(localized: "\(count) naps deleted")
        }
        return count == 1 ? String(localized: "Sleep deleted") : String(localized: "\(count) sleeps deleted")
    }

    private func restore() {
        let items = center.takeAll()
        Task {
            for item in items { await repo.undoDeleteSleepSession(item.snapshot) }
            if items.contains(where: { !$0.isNap }) { await intelligence.analyzeRecent() }
            await repo.refresh()
            await onRestored()
        }
    }
}

extension View {
    /// Offers to put just-deleted sleeps back for a few seconds.
    func nunaSleepUndo(onRestored: @escaping () async -> Void) -> some View {
        modifier(NunaSleepUndoModifier(onRestored: onRestored))
    }
}
#endif
