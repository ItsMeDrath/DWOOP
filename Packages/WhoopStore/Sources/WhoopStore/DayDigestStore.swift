import Foundation
import GRDB

// MARK: - v50 day digest store
//
// The compact permanent copy of a day's per-second streams (see `DayDigestCodec`). One row per
// (deviceId, day, kind); `payload` is the packed blob. Written when a day leaves the rescore window and read
// back by the charts once the raw rows are gone. Nothing here is on any scoring path: it never feeds
// `analyzeRecent`, and no score, daily total, sleep stage or step count is derived from it.

/// What a digest row is a digest OF. Raw values are the `kind` column.
public enum DayDigestKind {
    public static let hr = "hr30"            // heart rate, 30 s slots (mean, min, max, count)
    public static let hrv = "hrv5"           // windowed rMSSD, 5 min slots
    public static let motion = "motion1m"    // gravity motion, 1 min slots
    public static let skinTemp = "skin1m"    // skin temperature, 1 min slots
    public static let sleepState = "sleep1m" // band sleep state, 1 min slots
    public static let stress = "stress5m"    // stress level, 5 min slots
}

extension WhoopStore {

    /// Local-day sealing width for heart rate.
    public static let digestHRStepSeconds = 30

    // MARK: Write

    /// Insert or replace one digest row. Idempotent by (deviceId, day, kind).
    public func upsertDayDigest(deviceId: String, day: String, kind: String, payload: Data, sealedAt: Int) async throws {
        try syncWrite { db in
            try db.execute(sql: """
                INSERT INTO dayDigest (deviceId, day, kind, payload, sealedAt)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(deviceId, day, kind) DO UPDATE SET
                    payload = excluded.payload,
                    sealedAt = excluded.sealedAt
                """, arguments: [deviceId, day, kind, payload, sealedAt])
        }
    }

    // MARK: Read

    /// The packed payload for a day and kind, from the first of `deviceIds` that has one (active strap first).
    public func dayDigestPayload(deviceIds: [String], day: String, kind: String) async throws -> Data? {
        guard !deviceIds.isEmpty else { return nil }
        return try syncRead { db -> Data? in
            for id in deviceIds {
                if let row = try Row.fetchOne(db, sql: """
                    SELECT payload FROM dayDigest WHERE deviceId = ? AND day = ? AND kind = ?
                    """, arguments: [id, day, kind]) {
                    let data: Data = row["payload"]
                    return data
                }
            }
            return nil
        }
    }

    /// Days in `[from, to]` (YYYY-MM-DD) that already have a digest of `kind` under any of `deviceIds`.
    public func sealedDigestDays(deviceIds: [String], kind: String, from: String, to: String) async throws -> Set<String> {
        guard !deviceIds.isEmpty else { return [] }
        return try syncRead { db -> Set<String> in
            var days = Set<String>()
            for id in deviceIds {
                let found = try String.fetchAll(db, sql: """
                    SELECT day FROM dayDigest
                    WHERE deviceId = ? AND kind = ? AND day >= ? AND day <= ?
                    """, arguments: [id, kind, from, to])
                days.formUnion(found)
            }
            return days
        }
    }

    // MARK: Heart-rate slots for sealing

    /// Heart rate cut into `bucketSeconds` slots over `[from, to]`, with the sample COUNT each slot held (which
    /// `hrBuckets` does not return). Same two sources and the same anti-join as `hrBuckets`: measured
    /// `hrSample` rows, plus `ppgHrSample` rows for seconds that have no measured row, so a day the strap only
    /// measured optically is still sealed. The count is what makes a later 5-minute view exact.
    public func hrSlots(deviceId: String, from: Int, to: Int, bucketSeconds: Int) async throws -> [DayDigestCodec.HRSlot] {
        let bucket = max(1, bucketSeconds)
        return try syncRead { db in
            try Row.fetchAll(db, sql: """
                SELECT (ts / ?) * ? AS bucket, AVG(bpm) AS avgBpm, MIN(bpm) AS minBpm,
                       MAX(bpm) AS maxBpm, COUNT(*) AS n FROM (
                    SELECT ts, bpm FROM hrSample
                    WHERE deviceId = ? AND ts >= ? AND ts <= ?
                    UNION ALL
                    SELECT p.ts, p.bpm FROM ppgHrSample p
                    WHERE p.deviceId = ? AND p.ts >= ? AND p.ts <= ?
                      AND NOT EXISTS (
                        SELECT 1 FROM hrSample h
                        WHERE h.deviceId = p.deviceId AND h.ts = p.ts)
                )
                GROUP BY ts / ?
                ORDER BY bucket ASC
                """, arguments: [bucket, bucket,
                                 deviceId, from, to,
                                 deviceId, from, to,
                                 bucket])
                .map { row -> DayDigestCodec.HRSlot in
                    let avg: Double = row["avgBpm"]
                    let lo: Double = row["minBpm"]
                    let hi: Double = row["maxBpm"]
                    let n: Int = row["n"]
                    return DayDigestCodec.HRSlot(ts: row["bucket"], avg: avg, minBpm: Int(lo.rounded()),
                                                 maxBpm: Int(hi.rounded()), count: n)
                }
        }
    }

    // MARK: Trim

    /// The raw per-second tables a sealed day gives up. `stepSample` is here on purpose: the daily step total
    /// lives in `dailyMetric` / `metricSeries`, written by the rescore, and is never recomputed from a day that
    /// has left the window. `sleepSession` (stages) and `dailyMetric` are NOT here and are never touched.
    static let trimmableRawTables = [
        "hrSample", "ppgHrSample", "rrInterval", "gravitySample",
        "skinTempSample", "stepSample", "sleepStateSample",
    ]

    /// Delete one sealed day's raw per-second rows (`[from, to]`, unix seconds) for every id in `deviceIds`, but
    /// ONLY when a heart-rate digest for that day exists under one of them, checked inside the same transaction
    /// as the delete. Returns rows removed (0 when the day has no digest, which is the refusal).
    @discardableResult
    public func trimSealedDay(deviceIds: [String], day: String, from: Int, to: Int) async throws -> Int {
        guard !deviceIds.isEmpty, to >= from else { return 0 }
        return try syncWrite { db -> Int in
            var sealed = false
            for id in deviceIds {
                let n = try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM dayDigest WHERE deviceId = ? AND day = ? AND kind = ?
                    """, arguments: [id, day, DayDigestKind.hr]) ?? 0
                if n > 0 { sealed = true; break }
            }
            guard sealed else { return 0 }
            var removed = 0
            for id in deviceIds {
                for table in Self.trimmableRawTables {
                    try db.execute(sql: "DELETE FROM \(table) WHERE deviceId = ? AND ts >= ? AND ts <= ?",
                                   arguments: [id, from, to])
                    removed += db.changesCount
                }
            }
            return removed
        }
    }
}
