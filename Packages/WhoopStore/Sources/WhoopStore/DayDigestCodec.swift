import Foundation

// MARK: - Day digest codec (v50)
//
// A "digest" is the compact, permanent copy of one local day of a per-second stream, written when the day
// leaves the rescore window and BEFORE its raw rows may be trimmed. Two shapes, both tiny and both pure
// (no database, no clock), so they are unit-tested without a store:
//
//  • HR buckets   : the day cut into fixed slots (30 s), each slot carrying the mean, the lowest and the
//                   highest bpm and how many samples it held. The count is what lets a coarser view (the
//                   5-minute day chart) be rebuilt EXACTLY from the 30-second slots: a weighted mean, not a
//                   mean of means.
//  • Float series : any other curve (HRV, motion, skin temperature, sleep state, stress) as one Float32 per
//                   slot, NaN where the slot had no reading.
//
// Layout (all integers little-endian), shared header, then the slots:
//   [0] format version (UInt8)      [1] kind: 1 = HR buckets, 2 = Float series
//   [2..5] slot 0 start, unix seconds (UInt32)
//   [6..7] slot width, seconds (UInt16)
//   [8..9] slot count (UInt16)
//   HR slot (5 bytes): mean in tenths of a bpm (UInt16), lowest (UInt8), highest (UInt8), count (UInt8, capped)
//   Float slot (4 bytes): Float32 bit pattern
//
// A day is at most 25 hours (a DST change), so 30-second slots top out at 3,000: far inside UInt16.
public enum DayDigestCodec {

    public static let formatVersion: UInt8 = 1
    static let kindHR: UInt8 = 1
    static let kindSeries: UInt8 = 2
    static let headerBytes = 10

    // MARK: Value types

    /// One 30-second (or whatever width) heart-rate slot, as stored. `ts` is the slot start.
    public struct HRSlot: Equatable, Sendable {
        public let ts: Int
        public let avg: Double
        public let minBpm: Int
        public let maxBpm: Int
        public let count: Int
        public init(ts: Int, avg: Double, minBpm: Int, maxBpm: Int, count: Int) {
            self.ts = ts; self.avg = avg; self.minBpm = minBpm; self.maxBpm = maxBpm; self.count = count
        }
    }

    /// One point of a Float series. `ts` is the slot start.
    public struct SeriesPoint: Equatable, Sendable {
        public let ts: Int
        public let value: Double
        public init(ts: Int, value: Double) { self.ts = ts; self.value = value }
    }

    // MARK: Slot geometry

    /// The first slot's start: the day's start rounded DOWN to a whole number of slots since the epoch, so a
    /// store bucket `(ts / step) * step` always lands on a slot boundary whatever the time zone.
    public static func alignedStart(dayStart: Int, step: Int) -> Int {
        guard step > 0 else { return dayStart }
        return Int((Double(dayStart) / Double(step)).rounded(.down)) * step
    }

    /// Slots needed to cover `[alignedStart, dayEnd)`.
    public static func slotCount(alignedStart: Int, dayEnd: Int, step: Int) -> Int {
        guard step > 0, dayEnd > alignedStart else { return 0 }
        return (dayEnd - alignedStart + step - 1) / step
    }

    // MARK: HR buckets

    /// Pack heart-rate slots. Returns nil when the geometry cannot be represented (so the caller writes
    /// nothing rather than a corrupt digest). Slots outside the day, or with no samples, are dropped.
    public static func encodeHR(dayStart: Int, dayEnd: Int, step: Int, slots: [HRSlot]) -> Data? {
        let start = alignedStart(dayStart: dayStart, step: step)
        let n = slotCount(alignedStart: start, dayEnd: dayEnd, step: step)
        guard step > 0, step <= Int(UInt16.max), n > 0, n <= Int(UInt16.max),
              start >= 0, start <= Int(UInt32.max) else { return nil }
        var body = [UInt8](repeating: 0, count: n * 5)
        for s in slots where s.count > 0 {
            guard s.ts >= start else { continue }
            let i = (s.ts - start) / step
            guard i >= 0, i < n else { continue }
            let tenths = min(max(Int((s.avg * 10).rounded()), 0), Int(UInt16.max))
            let o = i * 5
            body[o] = UInt8(tenths & 0xFF)
            body[o + 1] = UInt8((tenths >> 8) & 0xFF)
            body[o + 2] = UInt8(min(max(s.minBpm, 0), 255))
            body[o + 3] = UInt8(min(max(s.maxBpm, 0), 255))
            body[o + 4] = UInt8(min(max(s.count, 1), 255))
        }
        var out = header(kind: kindHR, start: start, step: step, count: n)
        out.append(contentsOf: body)
        return Data(out)
    }

    /// Unpack heart-rate slots, oldest first. Returns nil for anything that is not a well-formed HR digest.
    public static func decodeHR(_ data: Data) -> [HRSlot]? {
        let b = [UInt8](data)
        guard let h = parseHeader(b, kind: kindHR), b.count == headerBytes + h.count * 5 else { return nil }
        var out: [HRSlot] = []
        for i in 0..<h.count {
            let o = headerBytes + i * 5
            let count = Int(b[o + 4])
            guard count > 0 else { continue }
            let tenths = Int(b[o]) | (Int(b[o + 1]) << 8)
            out.append(HRSlot(ts: h.start + i * h.step, avg: Double(tenths) / 10.0,
                              minBpm: Int(b[o + 2]), maxBpm: Int(b[o + 3]), count: count))
        }
        return out
    }

    // MARK: Float series

    /// Pack a curve. When two points fall in one slot the later one wins. Non-finite values are dropped.
    public static func encodeSeries(dayStart: Int, dayEnd: Int, step: Int, points: [SeriesPoint]) -> Data? {
        let start = alignedStart(dayStart: dayStart, step: step)
        let n = slotCount(alignedStart: start, dayEnd: dayEnd, step: step)
        guard step > 0, step <= Int(UInt16.max), n > 0, n <= Int(UInt16.max),
              start >= 0, start <= Int(UInt32.max) else { return nil }
        var values = [Float](repeating: Float.nan, count: n)
        for p in points where p.value.isFinite && p.ts >= start {
            let i = (p.ts - start) / step
            guard i >= 0, i < n else { continue }
            values[i] = Float(p.value)
        }
        var out = header(kind: kindSeries, start: start, step: step, count: n)
        for v in values {
            let bits = v.bitPattern
            out.append(UInt8(bits & 0xFF))
            out.append(UInt8((bits >> 8) & 0xFF))
            out.append(UInt8((bits >> 16) & 0xFF))
            out.append(UInt8((bits >> 24) & 0xFF))
        }
        return Data(out)
    }

    /// Unpack a curve, oldest first, empty slots omitted. Returns the slot width too. nil when malformed.
    public static func decodeSeries(_ data: Data) -> (step: Int, points: [SeriesPoint])? {
        let b = [UInt8](data)
        guard let h = parseHeader(b, kind: kindSeries), b.count == headerBytes + h.count * 4 else { return nil }
        var out: [SeriesPoint] = []
        for i in 0..<h.count {
            let o = headerBytes + i * 4
            let bits = UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
            let v = Float(bitPattern: bits)
            guard v.isFinite else { continue }
            out.append(SeriesPoint(ts: h.start + i * h.step, value: Double(v)))
        }
        return (h.step, out)
    }

    // MARK: Regrouping (a coarser view built from stored slots)

    /// Regroup 30-second slots into wider buckets (`width` a whole multiple of the stored step is ideal; any
    /// width works). The mean is weighted by sample count, so a 5-minute bucket equals the mean the raw
    /// aggregate would have produced, to the stored tenth of a bpm.
    public static func regroupHR(_ slots: [HRSlot], width: Int) -> [HRSlot] {
        guard width > 0 else { return slots }
        var order: [Int] = []
        var acc: [Int: (sum: Double, n: Int, lo: Int, hi: Int)] = [:]
        for s in slots {
            let key = Int((Double(s.ts) / Double(width)).rounded(.down)) * width
            if var a = acc[key] {
                a.sum += s.avg * Double(s.count); a.n += s.count
                a.lo = min(a.lo, s.minBpm); a.hi = max(a.hi, s.maxBpm)
                acc[key] = a
            } else {
                acc[key] = (s.avg * Double(s.count), s.count, s.minBpm, s.maxBpm)
                order.append(key)
            }
        }
        return order.sorted().compactMap { key in
            guard let a = acc[key], a.n > 0 else { return nil }
            return HRSlot(ts: key, avg: a.sum / Double(a.n), minBpm: a.lo, maxBpm: a.hi, count: a.n)
        }
    }

    /// Regroup a curve into wider buckets: the mean of the points in each bucket, or the LAST point when
    /// `keepLast` (for a state such as sleep stage, where an average of two states means nothing).
    public static func regroupSeries(_ points: [SeriesPoint], width: Int, keepLast: Bool = false) -> [SeriesPoint] {
        guard width > 0 else { return points }
        var order: [Int] = []
        var acc: [Int: (sum: Double, n: Int, last: Double)] = [:]
        for p in points {
            let key = Int((Double(p.ts) / Double(width)).rounded(.down)) * width
            if var a = acc[key] {
                a.sum += p.value; a.n += 1; a.last = p.value
                acc[key] = a
            } else {
                acc[key] = (p.value, 1, p.value)
                order.append(key)
            }
        }
        return order.sorted().compactMap { key in
            guard let a = acc[key], a.n > 0 else { return nil }
            return SeriesPoint(ts: key, value: keepLast ? a.last : a.sum / Double(a.n))
        }
    }

    // MARK: Header

    private static func header(kind: UInt8, start: Int, step: Int, count: Int) -> [UInt8] {
        let s = UInt32(start)
        return [formatVersion, kind,
                UInt8(s & 0xFF), UInt8((s >> 8) & 0xFF), UInt8((s >> 16) & 0xFF), UInt8((s >> 24) & 0xFF),
                UInt8(step & 0xFF), UInt8((step >> 8) & 0xFF),
                UInt8(count & 0xFF), UInt8((count >> 8) & 0xFF)]
    }

    private static func parseHeader(_ b: [UInt8], kind: UInt8) -> (start: Int, step: Int, count: Int)? {
        guard b.count >= headerBytes, b[0] == formatVersion, b[1] == kind else { return nil }
        let start = Int(b[2]) | (Int(b[3]) << 8) | (Int(b[4]) << 16) | (Int(b[5]) << 24)
        let step = Int(b[6]) | (Int(b[7]) << 8)
        let count = Int(b[8]) | (Int(b[9]) << 8)
        guard step > 0 else { return nil }
        return (start, step, count)
    }
}
