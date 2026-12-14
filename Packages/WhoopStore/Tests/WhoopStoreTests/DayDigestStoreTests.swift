import XCTest
import WhoopProtocol
@testable import WhoopStore

/// The store half of the day digest: sealing reads the same heart-rate numbers the charts read, and the trim
/// refuses any day that has no digest and never reaches a table that holds a score, a total or a sleep stage.
final class DayDigestStoreTests: XCTestCase {

    private let dev = "dev1"
    private let base = 1_799_971_200            // a 30-second-aligned UTC midnight

    private func seeded() async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        try await store.upsertDevice(id: dev, mac: nil, name: nil)
        try await store.upsertDevice(id: "other", mac: nil, name: nil)
        // Day 1: 60 seconds of HR across two 30 s slots, plus R-R beats.
        var hr: [HRSample] = []
        for s in 0..<30 { hr.append(HRSample(ts: base + s, bpm: 60)) }
        for s in 30..<60 { hr.append(HRSample(ts: base + s, bpm: 90 + (s % 2))) }
        _ = try await store.insert(Streams(hr: hr, rr: [RRInterval(ts: base + 5, rrMs: 800)]), deviceId: dev)
        // Day 2 (must survive a day-1 trim) and a decoy device.
        _ = try await store.insert(Streams(hr: [HRSample(ts: base + 86_400 + 10, bpm: 70)]), deviceId: dev)
        _ = try await store.insert(Streams(hr: [HRSample(ts: base + 10, bpm: 99)]), deviceId: "other")
        return store
    }

    func testHrSlotsMatchTheBucketsTheChartsRead() async throws {
        let store = try await seeded()
        let slots = try await store.hrSlots(deviceId: dev, from: base, to: base + 86_399, bucketSeconds: 30)
        XCTAssertEqual(slots.count, 2)
        XCTAssertEqual(slots[0].ts, base);      XCTAssertEqual(slots[0].count, 30)
        XCTAssertEqual(slots[0].avg, 60, accuracy: 1e-9)
        XCTAssertEqual(slots[0].minBpm, 60);    XCTAssertEqual(slots[0].maxBpm, 60)
        XCTAssertEqual(slots[1].ts, base + 30); XCTAssertEqual(slots[1].count, 30)
        XCTAssertEqual(slots[1].minBpm, 90);    XCTAssertEqual(slots[1].maxBpm, 91)
        // The numbers equal what hrBuckets returns for the same window, so a sealed chart looks the same.
        let buckets = try await store.hrBuckets(deviceId: dev, from: base, to: base + 86_399, bucketSeconds: 30)
        XCTAssertEqual(buckets.map(\.ts), slots.map(\.ts))
        for (b, s) in zip(buckets, slots) {
            XCTAssertEqual(b.bpm, s.avg, accuracy: 1e-9)
            XCTAssertEqual(Int(b.minBpm), s.minBpm)
            XCTAssertEqual(Int(b.maxBpm), s.maxBpm)
        }
    }

    func testDigestRoundTripAndDeviceOrder() async throws {
        let store = try await WhoopStore.inMemory()
        let payload = Data([1, 2, 3])
        try await store.upsertDayDigest(deviceId: "b", day: "2026-11-01", kind: DayDigestKind.hr, payload: payload, sealedAt: 10)
        try await store.upsertDayDigest(deviceId: "a", day: "2026-11-01", kind: DayDigestKind.hr, payload: Data([9]), sealedAt: 11)
        // The FIRST id that has a row wins, so the active strap's digest is preferred.
        let ab = try await store.dayDigestPayload(deviceIds: ["a", "b"], day: "2026-11-01", kind: DayDigestKind.hr)
        XCTAssertEqual(ab, Data([9]))
        let ba = try await store.dayDigestPayload(deviceIds: ["b", "a"], day: "2026-11-01", kind: DayDigestKind.hr)
        XCTAssertEqual(ba, payload)
        // Re-sealing replaces in place (idempotent by key).
        try await store.upsertDayDigest(deviceId: "b", day: "2026-11-01", kind: DayDigestKind.hr, payload: Data([7]), sealedAt: 12)
        let again = try await store.dayDigestPayload(deviceIds: ["b"], day: "2026-11-01", kind: DayDigestKind.hr)
        XCTAssertEqual(again, Data([7]))
        let none = try await store.dayDigestPayload(deviceIds: ["b"], day: "2026-11-02", kind: DayDigestKind.hr)
        XCTAssertNil(none)
        let days = try await store.sealedDigestDays(deviceIds: ["a", "b"], kind: DayDigestKind.hr, from: "2026-10-01", to: "2026-12-01")
        XCTAssertEqual(days, ["2026-11-01"])
    }

    func testTrimRefusesADayWithoutADigest() async throws {
        let store = try await seeded()
        let removed = try await store.trimSealedDay(deviceIds: [dev], day: "2027-01-15", from: base, to: base + 86_399)
        XCTAssertEqual(removed, 0)
        let left = try await store.hrFingerprint(deviceId: dev, from: base, to: base + 86_399)
        XCTAssertEqual(left.count, 60)                 // nothing was deleted
    }

    func testTrimRemovesOnlyTheSealedDaysRawRows() async throws {
        let store = try await seeded()
        try await store.upsertMetricSeries([MetricPoint(day: "2027-01-15", key: "steps_est", value: 6_100)], deviceId: dev + "-noop")
        try await store.upsertDayDigest(deviceId: dev, day: "2027-01-15", kind: DayDigestKind.hr, payload: Data([1]), sealedAt: 1)

        let removed = try await store.trimSealedDay(deviceIds: [dev], day: "2027-01-15", from: base, to: base + 86_399)
        XCTAssertGreaterThanOrEqual(removed, 61)       // 60 hr rows + 1 rr row

        let day1 = try await store.hrFingerprint(deviceId: dev, from: base, to: base + 86_399)
        XCTAssertEqual(day1.count, 0)
        let rr = try await store.rrIntervals(deviceId: dev, from: base, to: base + 86_399, limit: 100)
        XCTAssertEqual(rr.count, 0)
        // The next day, and another device's rows in the same window, are untouched.
        let day2 = try await store.hrFingerprint(deviceId: dev, from: base + 86_400, to: base + 172_799)
        XCTAssertEqual(day2.count, 1)
        let other = try await store.hrFingerprint(deviceId: "other", from: base, to: base + 86_399)
        XCTAssertEqual(other.count, 1)
        // The daily total written by the rescore is not a trimmable table: it is exactly as it was.
        let steps = try await store.metricSeries(deviceId: dev + "-noop", key: "steps_est", from: "2027-01-01", to: "2027-01-31")
        XCTAssertEqual(steps.map(\.value), [6_100])
        // The digest itself survives its own trim.
        let kept = try await store.dayDigestPayload(deviceIds: [dev], day: "2027-01-15", kind: DayDigestKind.hr)
        XCTAssertEqual(kept, Data([1]))
    }

    func testDeleteAllDataClearsTheDigest() async throws {
        let store = try await WhoopStore.inMemory()
        try await store.upsertDayDigest(deviceId: dev, day: "2027-01-15", kind: DayDigestKind.hr, payload: Data([1]), sealedAt: 1)
        try await store.deleteAllData(deviceId: dev)
        let gone = try await store.dayDigestPayload(deviceIds: [dev], day: "2027-01-15", kind: DayDigestKind.hr)
        XCTAssertNil(gone)
    }
}
