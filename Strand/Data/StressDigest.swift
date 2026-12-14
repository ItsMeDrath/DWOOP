import Foundation
import StrandAnalytics

/// Compact on-disk form of one day's `WhoopStress.Result` (5-minute epochs plus the zone totals), kept in
/// `dayDigest` under kind `stress5m` once the raw rows behind it are old enough to trim.
///
/// Layout (little endian): `[ver u8][count u16][zones 9×f32: total, nonActivity, sleep × low, medium, high]`
/// `[current f32, NaN = nil]` then per epoch `[ts u32][level u16][meanHR u16][rmssd u16][flags u8][motion u8]`.
/// level = value/3 × 65534; meanHR and rmssd in tenths; 0xFFFF = nil; flags = kind (0…2) | usedHRV << 2.
enum StressDigestCodec {
    static let version: UInt8 = 1
    private static let nilWord: UInt16 = 0xFFFF
    private static let headerBytes = 1 + 2 + 9 * 4 + 4
    private static let epochBytes = 4 + 2 + 2 + 2 + 1 + 1

    static func encode(_ r: WhoopStress.Result) -> Data? {
        guard !r.epochs.isEmpty, r.epochs.count <= Int(UInt16.max) else { return nil }
        var d = Data()
        d.append(version)
        put16(&d, UInt16(r.epochs.count))
        for z in [r.total, r.nonActivity, r.sleep] {
            for v in [z.low, z.medium, z.high] { put32f(&d, Float(v)) }
        }
        put32f(&d, r.current.map { Float($0) } ?? .nan)
        for e in r.epochs {
            guard e.ts >= 0, e.ts <= Int(UInt32.max) else { return nil }
            put32(&d, UInt32(e.ts))
            put16(&d, e.level.map { UInt16((min(max($0, 0), 3) / 3 * 65_534).rounded()) } ?? nilWord)
            put16(&d, tenths(e.meanHR))
            put16(&d, tenths(e.rmssd))
            let kind: UInt8 = e.kind == .sleep ? 0 : (e.kind == .activity ? 1 : 2)
            d.append(kind | (e.usedHRV ? 4 : 0))
            d.append(UInt8((min(max(e.motion, 0), 1) * 255).rounded()))
        }
        return d
    }

    static func decode(_ d: Data) -> WhoopStress.Result? {
        let b = [UInt8](d)
        guard b.count >= headerBytes, b[0] == version else { return nil }
        let n = Int(b[1]) | Int(b[2]) << 8
        guard b.count == headerBytes + n * epochBytes else { return nil }
        var o = 3
        func f() -> Float { defer { o += 4 }; return Float(bitPattern: u32(b, o)) }
        var zones: [WhoopStress.Zones] = []
        for _ in 0..<3 { zones.append(.init(low: Double(f()), medium: Double(f()), high: Double(f()))) }
        let cur = f()
        var epochs: [WhoopStress.Epoch] = []
        epochs.reserveCapacity(n)
        for _ in 0..<n {
            let ts = Int(u32(b, o)); let lv = u16(b, o + 4); let hr = u16(b, o + 6); let rm = u16(b, o + 8)
            let fl = b[o + 10]; let mo = b[o + 11]
            o += epochBytes
            let kind: WhoopStress.Kind = (fl & 3) == 0 ? .sleep : ((fl & 3) == 1 ? .activity : .waking)
            epochs.append(.init(ts: ts,
                                level: lv == nilWord ? nil : Double(lv) / 65_534 * 3,
                                meanHR: hr == nilWord ? nil : Double(hr) / 10,
                                rmssd: rm == nilWord ? nil : Double(rm) / 10,
                                kind: kind, motion: Double(mo) / 255, usedHRV: fl & 4 != 0))
        }
        return WhoopStress.Result(epochs: epochs, total: zones[0], nonActivity: zones[1], sleep: zones[2],
                                  current: cur.isNaN ? nil : Double(cur))
    }

    private static func tenths(_ v: Double?) -> UInt16 {
        guard let v, v >= 0 else { return nilWord }
        return UInt16(min((v * 10).rounded(), 65_534))
    }
    private static func put16(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8)) }
    private static func put32(_ d: inout Data, _ v: UInt32) { for i in 0..<4 { d.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
    private static func put32f(_ d: inout Data, _ v: Float) { put32(&d, v.bitPattern) }
    private static func u16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
}
