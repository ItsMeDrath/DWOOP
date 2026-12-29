import Foundation
import WhoopStore
import WhoopProtocol
import StrandAnalytics
import StrandDesign
#if os(iOS)
import CoreMotion
#endif

/// Day digests: a compact stand-in for per-second raw rows once a day is older than the rescore window.
///
/// Policy (agreed with the owner):
///  - raw rows are kept for 16 calendar days (today + the 15 before it);
///  - a day is SEALED (digest written) from offset 15 on, BEFORE anything is allowed to delete it;
///  - HR is kept as 30 s avg/min/max/count buckets, HRV as a 5 min curve, motion / skin temp / sleep state
///    as 1 min curves;
///  - trimming raw rows is ON by default (Data and integrations → Shrink old data) and only touches sealed days.
/// Stored daily scores, sleep stages, steps totals and metricSeries are never touched here.
extension Repository {
    nonisolated static let digestTrimDefaultsKey = "digest.trimEnabled"
    nonisolated static let digestLastRunDefaultsKey = "digest.lastRunAt"
    /// Days older than today−15 are outside the raw window (16 days kept: offsets 0…15).
    nonisolated static let digestRawOffsetDays = 15
    nonisolated static let digestScanDays = 400
    nonisolated static let digestMaxSealPerRun = 10
    nonisolated static let digestMaxTrimPerRun = 5
    /// Failed tries after which the next one seals a day without whatever still fails (heart rate is always required).
    nonisolated static let digestMaxSealTries = 6
    /// Tries closer together than this count once, so "Shrink now" looping over days cannot use them all up at once.
    nonisolated static let digestSealTrySpacing: TimeInterval = 3_600

    // MARK: Geometry

    /// Start of the oldest day whose raw rows are still guaranteed kept.
    nonisolated static func digestCutoff(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let d = cal.date(byAdding: .day, value: -digestRawOffsetDays, to: cal.startOfDay(for: now)) ?? now
        return Int(d.timeIntervalSince1970)
    }

    nonisolated private static func dayBounds(offset: Int, now: Date = Date()) -> (key: String, start: Int, end: Int) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let s = cal.date(byAdding: .day, value: -offset, to: today) ?? today
        let e = cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86_400)
        return (localDayKey(s), Int(s.timeIntervalSince1970), Int(e.timeIntervalSince1970))
    }

    nonisolated private static func digestKind(for metric: TimelineMetric) -> String? {
        switch metric {
        case .hr: return DayDigestKind.hr
        case .hrv: return DayDigestKind.hrv
        case .motion: return DayDigestKind.motion
        case .skinTemp: return DayDigestKind.skinTemp
        case .bandSleepState: return DayDigestKind.sleepState
        default: return nil
        }
    }

    // MARK: Read fallbacks

    /// Digest-aware HR buckets. Raw rows win per bucket; a window reaching before the raw cutoff is topped up
    /// from the stored 30 s digest (regrouped to the requested width, never finer than 30 s).
    func hrBuckets(deviceIds: [String], from: Int, to: Int, bucketSeconds: Int = 300) async -> [HRBucket] {
        let raw = await hrBucketsRaw(deviceIds: deviceIds, from: from, to: to, bucketSeconds: bucketSeconds)
        let cutoff = Self.digestCutoff()
        guard from < cutoff, to > from, !deviceIds.isEmpty, let store = await ensureStore() else { return raw }
        let step = WhoopStore.digestHRStepSeconds
        let width = max(step, ((bucketSeconds + step - 1) / step) * step)
        var byTs: [Int: HRBucket] = [:]
        for b in raw { byTs[b.ts] = b }
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(from)))
        let last = min(to, cutoff + 86_400)
        while Int(day.timeIntervalSince1970) < last {
            let key = Self.localDayKey(day)
            if let data = try? await store.dayDigestPayload(deviceIds: deviceIds, day: key, kind: DayDigestKind.hr),
               let slots = DayDigestCodec.decodeHR(data) {
                let inRange = slots.filter { $0.ts >= from && $0.ts <= to }
                let grouped = width == step ? inRange : DayDigestCodec.regroupHR(inRange, width: width)
                for s in grouped where byTs[s.ts] == nil {
                    byTs[s.ts] = HRBucket(ts: s.ts, bpm: s.avg, minBpm: Double(s.minBpm), maxBpm: Double(s.maxBpm))
                }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return byTs.values.sorted { $0.ts < $1.ts }
    }

    /// Digest-aware timeline. Raw points win; days before the cutoff that no longer have raw rows are filled
    /// from the stored curve. Only the default source (the user's own straps) has digests.
    func timelineSeries(metric: TimelineMetric, from: Int, to: Int,
                        targetPoints: Int = 600, source: String? = nil) async -> TimelineSeries {
        let raw = await timelineSeriesRaw(metric: metric, from: from, to: to,
                                          targetPoints: targetPoints, source: source)
        let cutoff = Self.digestCutoff()
        guard source == nil, from < cutoff, to > from,
              let kind = Self.digestKind(for: metric),
              let store = await ensureStore() else { return raw }
        let ids = rawPhysiologyReadIds(store: store)
        guard !ids.isEmpty else { return raw }

        let wanted = Self.timelineBucketSeconds(spanSeconds: to - from, targetPoints: targetPoints)
        let firstRaw = raw.points.first.map { Int($0.date.timeIntervalSince1970) }
        let limit = min(to, firstRaw ?? Int.max, cutoff + 86_400)

        var pts: [TrendPoint] = []
        var usedStep = 0
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(from)))
        while Int(day.timeIntervalSince1970) < limit {
            let key = Self.localDayKey(day)
            if let data = try? await store.dayDigestPayload(deviceIds: ids, day: key, kind: kind) {
                if kind == DayDigestKind.hr, let slots = DayDigestCodec.decodeHR(data) {
                    let step = WhoopStore.digestHRStepSeconds
                    let width = max(step, ((wanted + step - 1) / step) * step)
                    let sel = slots.filter { $0.ts >= from && $0.ts < limit }
                    let g = width == step ? sel : DayDigestCodec.regroupHR(sel, width: width)
                    pts += g.map { TrendPoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), value: $0.avg) }
                    usedStep = max(usedStep, width)
                } else if let (step, series) = DayDigestCodec.decodeSeries(data) {
                    let width = max(step, ((wanted + step - 1) / step) * step)
                    let sel = series.filter { $0.ts >= from && $0.ts < limit }
                    let g = width == step ? sel
                        : DayDigestCodec.regroupSeries(sel, width: width, keepLast: metric == .bandSleepState)
                    pts += g.map { TrendPoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), value: $0.value) }
                    usedStep = max(usedStep, width)
                }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        guard !pts.isEmpty else { return raw }
        let merged = (pts + raw.points).sorted { $0.date < $1.date }
        return TimelineSeries(points: merged, isRaw: false,
                              bucketSeconds: max(raw.isRaw ? 1 : raw.bucketSeconds, usedStep))
    }

    /// Digest-aware raw HR. Raw wins; a window with NO raw rows that reaches before the raw cutoff gets one
    /// synthetic sample per stored 30 s slot (bpm = the slot's mean). Zone-time code measures a sample's
    /// duration as its gap to the next one, so a 30 s spacing reads as 30 s per slot, which keeps
    /// zone minutes right for days whose per-second rows were trimmed.
    func hrSamples(deviceIds: [String], from: Int, to: Int, limit: Int = 8000) async -> [HRSample] {
        let raw = await hrSamplesRaw(deviceIds: deviceIds, from: from, to: to, limit: limit)
        guard raw.isEmpty else { return raw }
        return await digestHRSamples(deviceIds: deviceIds, from: from, to: to)
    }

    func hrSamples(from: Int, to: Int, limit: Int = 8000) async -> [HRSample] {
        let raw = await hrSamplesRaw(from: from, to: to, limit: limit)
        guard raw.isEmpty, from < Self.digestCutoff(), let store = await ensureStore() else { return raw }
        return await digestHRSamples(deviceIds: rawPhysiologyReadIds(store: store), from: from, to: to)
    }

    private func digestHRSamples(deviceIds: [String], from: Int, to: Int) async -> [HRSample] {
        let cutoff = Self.digestCutoff()
        guard from < cutoff, to > from, !deviceIds.isEmpty, let store = await ensureStore() else { return [] }
        var out: [HRSample] = []
        let cal = Calendar.current
        var day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(from)))
        let last = min(to, cutoff + 86_400)
        while Int(day.timeIntervalSince1970) < last {
            if let data = try? await store.dayDigestPayload(deviceIds: deviceIds, day: Self.localDayKey(day),
                                                            kind: DayDigestKind.hr),
               let slots = DayDigestCodec.decodeHR(data) {
                out += slots.filter { $0.ts >= from && $0.ts <= to }
                    .map { HRSample(ts: $0.ts, bpm: Int($0.avg.rounded())) }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    /// Whether the day starting at `from` was sealed: its raw rows are gone because they were trimmed, not because there never were any.
    func isSealedDay(from: Int) async -> Bool {
        guard let store = await ensureStore() else { return false }
        let key = Self.localDayKey(Date(timeIntervalSince1970: TimeInterval(from)))
        return (try? await store.dayDigestPayload(deviceIds: rawPhysiologyReadIds(store: store), day: key,
                                                  kind: DayDigestKind.hr)) != nil
    }

    /// A sealed day's stored stress reading, for a day whose raw HR is gone. Nil when none was stored.
    func storedStressDay(from: Int, to: Int) async -> WhoopStress.Result? {
        guard from < Self.digestCutoff(), let store = await ensureStore() else { return nil }
        let ids = rawPhysiologyReadIds(store: store)
        let key = Self.localDayKey(Date(timeIntervalSince1970: TimeInterval(from)))
        guard let data = try? await store.dayDigestPayload(deviceIds: ids, day: key, kind: DayDigestKind.stress),
              let r = StressDigestCodec.decode(data) else { return nil }
        let eps = r.epochs.filter { $0.ts >= from && $0.ts <= to }
        guard !eps.isEmpty else { return nil }
        return WhoopStress.Result(epochs: eps, total: r.total, nonActivity: r.nonActivity,
                                  sleep: r.sleep, current: r.current)
    }

    // MARK: Sealing

    /// Write digests for days that have left the raw window and have none yet. Never deletes anything.
    /// The `hr30` row is written LAST: its presence is what marks a day sealed (and trimmable).
    @discardableResult
    func sealDayDigests(maxDays: Int = Repository.digestMaxSealPerRun) async -> Int {
        guard let store = await ensureStore() else { return 0 }
        let ids = rawPhysiologyReadIds(store: store)
        guard !ids.isEmpty else { return 0 }
        let oldest = Self.dayBounds(offset: Self.digestScanDays)
        let newest = Self.dayBounds(offset: Self.digestRawOffsetDays)
        let sealed = (try? await store.sealedDigestDays(deviceIds: ids, kind: DayDigestKind.hr,
                                                        from: oldest.key, to: newest.key)) ?? []
        var done = 0
        // Newest first: recent days are the ones the user actually opens.
        for offset in Self.digestRawOffsetDays...Self.digestScanDays {
            if done >= maxDays || Task.isCancelled { break }
            let d = Self.dayBounds(offset: offset)
            if sealed.contains(d.key) { continue }
            guard let fp = await hrFingerprint(from: d.start, to: d.end - 1), fp.count > 0 else { continue }
            if await sealOne(store: store, ids: ids, key: d.key, start: d.start, end: d.end) { done += 1 }
        }
        return done
    }

    private func sealOne(store: WhoopStore, ids: [String], key: String, start: Int, end: Int) async -> Bool {
        let now = Int(Date().timeIntervalSince1970)
        let owner = deviceId
        let defaults = UserDefaults.standard
        let triesKey = "digest.sealTries." + key
        let lastTryKey = "digest.sealLastTry." + key
        let tries = defaults.integer(forKey: triesKey)
        let force = tries >= Self.digestMaxSealTries
        /// Remember one failed try. Always returns false, so a failure can `return failed()`.
        func failed() -> Bool {
            let t = Date().timeIntervalSince1970
            if t - defaults.double(forKey: lastTryKey) >= Self.digestSealTrySpacing {
                defaults.set(tries + 1, forKey: triesKey)
                defaults.set(t, forKey: lastTryKey)
            }
            return false
        }
        // Curves first. A curve that fails stops the day from being sealed (so its raw rows stay) until the tries are used up.
        let curves: [(TimelineMetric, String, Int, String)] = [
            (.hrv, DayDigestKind.hrv, 288, "rrInterval"),                 // 86 400 / 288 = 300 s
            (.motion, DayDigestKind.motion, 1_440, "gravitySample"),      // 60 s
            (.skinTemp, DayDigestKind.skinTemp, 1_440, "skinTempSample"),
            (.bandSleepState, DayDigestKind.sleepState, 1_440, "sleepStateSample"),
        ]
        for (metric, kind, target, table) in curves {
            let hasRaw: Bool
            do { hasRaw = try await store.hasRawRows(table: table, deviceIds: ids, from: start, to: end - 1) }
            catch {
                if force { continue }
                return failed()
            }
            guard hasRaw else { continue }
            let s = await timelineSeriesRaw(metric: metric, from: start, to: end, targetPoints: target)
            if s.points.isEmpty || s.bucketSeconds <= 1 {
                // Too few clean beats can honestly give no HRV curve, so that one alone does not block.
                if metric == .hrv || force { continue }
                return failed()
            }
            let pts = s.points.map {
                DayDigestCodec.SeriesPoint(ts: Int($0.date.timeIntervalSince1970), value: $0.value)
            }
            guard let data = DayDigestCodec.encodeSeries(dayStart: start, dayEnd: end,
                                                         step: s.bucketSeconds, points: pts),
                  DayDigestCodec.decodeSeries(data) != nil else {
                if force { continue }
                return failed()
            }
            do { try await store.upsertDayDigest(deviceId: owner, day: key, kind: kind, payload: data, sealedAt: now) }
            catch {
                if force { continue }
                return failed()
            }
        }
        // Stress: its curve and zone totals cannot be rebuilt once the raw rows are gone. An engine that is not
        // ready yet is not a failed try; the day simply waits.
        guard await StressEngine.shared.status(repo: self).isReady else { return false }
        if let r = await StressEngine.shared.day(repo: self, from: start, to: end - 1) {
            var saved = false
            if let data = StressDigestCodec.encode(r), StressDigestCodec.decode(data) != nil {
                saved = (try? await store.upsertDayDigest(deviceId: owner, day: key, kind: DayDigestKind.stress,
                                                          payload: data, sealedAt: now)) != nil
            }
            if !saved, !force { return failed() }
        }
        // HR is never forced: ids in precedence order (active strap first), per-slot first-wins.
        var byTs: [Int: DayDigestCodec.HRSlot] = [:]
        for id in ids {
            guard let slots = try? await store.hrSlots(deviceId: id, from: start, to: end - 1,
                                                       bucketSeconds: WhoopStore.digestHRStepSeconds) else { return failed() }
            for s in slots where byTs[s.ts] == nil { byTs[s.ts] = s }
        }
        let slots = byTs.values.sorted { $0.ts < $1.ts }
        guard !slots.isEmpty,
              let data = DayDigestCodec.encodeHR(dayStart: start, dayEnd: end,
                                                 step: WhoopStore.digestHRStepSeconds, slots: slots),
              let back = DayDigestCodec.decodeHR(data), back.count == slots.count else { return failed() }
        do { try await store.upsertDayDigest(deviceId: owner, day: key, kind: DayDigestKind.hr,
                                             payload: data, sealedAt: now) }
        catch { return failed() }
        defaults.removeObject(forKey: triesKey)
        defaults.removeObject(forKey: lastTryKey)
        return true
    }

    // MARK: Workout figures

    /// Write the step count onto every activity whose summary shows Steps. A recorded session is saved without one and the summary counts it from the raw
    /// rows, which are trimmed, so it has to be kept on the workout first. The other figures (heart rate, calories, distance, Strain)
    /// are on the row already. Runs after a session, before every trim and with the hourly maintenance.
    func saveWorkoutSteps() async {
        guard let store = await ensureStore() else { return }
        let now = Int(Date().timeIntervalSince1970)
        for w in await workoutRows() where w.endTs <= now && w.endTs > w.startTs {
            guard WorkoutCatalog.tracksSteps(w.sport) else { continue }
            // A recorded session is counted again while its raw rows are still here, as the strap may sync the rest later.
            let recent = now - w.endTs < Repository.digestRawOffsetDays * 86_400
            guard w.steps == nil || (w.source == "manual" && recent) else { continue }
            var count: Int?
            if let ticks = await strapStepTicks(from: w.startTs, to: w.endTs) {
                count = Int((Double(ticks) / ProfileStore.fixedStepTicksPerStep).rounded())
            }
            #if os(iOS)
            // The iPhone's own counter keeps about a week. Never prompt for Motion access from here.
            if count == nil, now - w.startTs < 7 * 86_400, CMPedometer.authorizationStatus() == .authorized {
                count = await WorkoutPedometer.steps(fromSec: w.startTs, toSec: w.endTs)
            }
            #endif
            if let count, count > 0 { _ = try? await store.raiseWorkoutSteps(startTs: w.startTs, sport: w.sport, steps: count) }
        }
    }

    // MARK: Trim (opt-in)

    nonisolated static var digestTrimEnabled: Bool {
        (UserDefaults.standard.object(forKey: digestTrimDefaultsKey) as? Bool) ?? true   // absent = on
    }

    /// Delete raw rows for SEALED days outside the 16-day window. No-op unless the owner turned it on.
    @discardableResult
    func trimSealedRawDays(maxDays: Int = Repository.digestMaxTrimPerRun) async -> Int {
        guard Self.digestTrimEnabled, let store = await ensureStore() else { return 0 }
        let ids = rawPhysiologyReadIds(store: store)
        guard !ids.isEmpty else { return 0 }
        await saveWorkoutSteps()
        let firstTrim = Self.digestRawOffsetDays + 1                 // offset ≥ 16
        let oldest = Self.dayBounds(offset: Self.digestScanDays)
        let newest = Self.dayBounds(offset: firstTrim)
        let sealed = (try? await store.sealedDigestDays(deviceIds: ids, kind: DayDigestKind.hr,
                                                        from: oldest.key, to: newest.key)) ?? []
        var trimmed = 0
        for offset in firstTrim...Self.digestScanDays {
            if trimmed >= maxDays || Task.isCancelled { break }
            let d = Self.dayBounds(offset: offset)
            guard sealed.contains(d.key) else { continue }
            if let n = try? await store.trimSealedDay(deviceIds: ids, day: d.key, from: d.start, to: d.end - 1), n > 0 {
                trimmed += 1
            }
        }
        return trimmed
    }

    /// Seal, then (if enabled) trim. Throttled to once an hour; safe to call from the idle tick.
    func runDigestMaintenance() async {
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: Self.digestLastRunDefaultsKey)
        let nowT = Date().timeIntervalSince1970
        guard nowT - last > 3_600 else { return }
        defaults.set(nowT, forKey: Self.digestLastRunDefaultsKey)
        await saveWorkoutSteps()
        await sealDayDigests()
        let trimmed = await trimSealedRawDays()
        // Hand the freed pages back to the OS, but only when it is worth it and there is room to do it.
        if Self.digestTrimEnabled { await compactIfWorthIt(afterTrim: trimmed > 0) }
    }

    /// Everything at once, for the "Shrink now" button: seal every old day, delete all their raw rows, then rebuild the file so
    /// the space is really given back. Returns the file size before and after, or nil when there is no store. `progress` gets a
    /// short status line.
    func shrinkNow(progress: @escaping @MainActor (String) -> Void) async -> (before: Int, after: Int, tables: String)? {
        guard let store = await ensureStore() else { return nil }
        let before = (try? await store.storeSpace())?.fileBytes ?? 0
        await progress(String(localized: "Summarising old days…"))
        while await sealDayDigests(maxDays: 20) > 0, !Task.isCancelled {}
        await progress(String(localized: "Removing old detail…"))
        while await trimSealedRawDays(maxDays: 20) > 0, !Task.isCancelled {}
        await progress(String(localized: "Freeing the space…"))
        var vacuum = "VACUUM not run"
        if let space = try? await store.storeSpace(), !space.path.isEmpty {
            let url = URL(fileURLWithPath: space.path)
            let room = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            let need = Int64(space.fileBytes) * 12 / 10 + (200 << 20)
            let freeMB = space.freeBytes >> 20
            if room > need {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "digest.lastCompactAt")
                do {
                    try await store.compact()
                    vacuum = "VACUUM ran (\(freeMB) MB was reusable)"
                } catch { vacuum = "VACUUM failed: \(error.localizedDescription)" }
            } else {
                vacuum = "VACUUM skipped: needs \(need >> 20) MB free, iPhone has \(room >> 20) MB"
            }
        }
        let after = (try? await store.storeSpace())?.fileBytes ?? before
        let big = ((try? await store.largestTables()) ?? []).map { t in
            t.bytes >= 0 ? "\(t.name) \(t.bytes >> 20) MB" : "\(t.name) \(-t.bytes) rows"
        }.joined(separator: "\n")
        return (before, after, vacuum + "\n" + big)
    }

    /// VACUUM when at least 64 MB (and 15 %) of the file is reusable free space, and the disk has room for a
    /// full copy. Runs at most once a day; a locked database or low disk just skips this round.
    func compactIfWorthIt(afterTrim: Bool) async {
        let defaults = UserDefaults.standard
        let key = "digest.lastCompactAt"
        let now = Date().timeIntervalSince1970
        guard now - defaults.double(forKey: key) > 86_400,
              let store = await ensureStore(),
              let space = try? await store.storeSpace(), !space.path.isEmpty else { return }
        let free = Double(space.freeBytes), size = Double(max(space.fileBytes, 1))
        guard space.freeBytes >= 64 << 20, free / size >= 0.15 else { return }
        let url = URL(fileURLWithPath: space.path)
        let room = (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard room > Int64(space.fileBytes) * 12 / 10 + (200 << 20) else { return }
        // Marked before the attempt so a failing VACUUM is not retried every hour.
        defaults.set(now, forKey: key)
        try? await store.compact()
    }
}
