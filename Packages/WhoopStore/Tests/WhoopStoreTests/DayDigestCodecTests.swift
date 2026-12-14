import XCTest
@testable import WhoopStore

/// The day digest is the only copy of a day's heart-rate curve once its raw rows are trimmed, so the codec is
/// pinned hard: exact round trips, the coarse view built from the 30-second slots, and refusal of anything
/// malformed.
final class DayDigestCodecTests: XCTestCase {

    // A UTC midnight, so the slot maths in the tests is easy to read.
    private let dayStart = 1_800_000_000 - (1_800_000_000 % 86_400)
    private var dayEnd: Int { dayStart + 86_400 }

    func testHeartRateRoundTripKeepsMeanMinMaxAndCount() throws {
        let slots = [
            DayDigestCodec.HRSlot(ts: dayStart, avg: 61.4, minBpm: 58, maxBpm: 66, count: 30),
            DayDigestCodec.HRSlot(ts: dayStart + 30, avg: 150.0, minBpm: 140, maxBpm: 171, count: 12),
            DayDigestCodec.HRSlot(ts: dayStart + 86_370, avg: 49.9, minBpm: 49, maxBpm: 51, count: 1),
        ]
        let data = try XCTUnwrap(DayDigestCodec.encodeHR(dayStart: dayStart, dayEnd: dayEnd, step: 30, slots: slots))
        // 10 byte header + 2,880 slots of 5 bytes.
        XCTAssertEqual(data.count, 10 + 2_880 * 5)
        XCTAssertEqual(try XCTUnwrap(DayDigestCodec.decodeHR(data)), slots)
    }

    func testEmptySlotsAreOmittedNotZeroed() throws {
        let data = try XCTUnwrap(DayDigestCodec.encodeHR(
            dayStart: dayStart, dayEnd: dayEnd, step: 30,
            slots: [DayDigestCodec.HRSlot(ts: dayStart + 300, avg: 70, minBpm: 70, maxBpm: 70, count: 5)]))
        let back = try XCTUnwrap(DayDigestCodec.decodeHR(data))
        XCTAssertEqual(back.map(\.ts), [dayStart + 300])      // a worn-nothing second is absent, never "0 bpm"
    }

    func testSlotsOutsideTheDayAreDropped() throws {
        let data = try XCTUnwrap(DayDigestCodec.encodeHR(
            dayStart: dayStart, dayEnd: dayEnd, step: 30,
            slots: [DayDigestCodec.HRSlot(ts: dayStart - 30, avg: 60, minBpm: 60, maxBpm: 60, count: 3),
                    DayDigestCodec.HRSlot(ts: dayEnd, avg: 60, minBpm: 60, maxBpm: 60, count: 3)]))
        XCTAssertEqual(try XCTUnwrap(DayDigestCodec.decodeHR(data)), [])
    }

    func testAMidDayStartNotOnASlotBoundaryIsAlignedDown() {
        XCTAssertEqual(DayDigestCodec.alignedStart(dayStart: 1_000_017, step: 30), 999_990)
        XCTAssertEqual(DayDigestCodec.alignedStart(dayStart: 1_000_020, step: 30), 1_000_020)
        // A 25-hour (DST) day still fits comfortably.
        XCTAssertEqual(DayDigestCodec.slotCount(alignedStart: 0, dayEnd: 90_000, step: 30), 3_000)
    }

    func testFiveMinuteViewIsTheCountWeightedMeanOfTheThirtySecondSlots() {
        // Ten 30 s slots in one 5 minute bucket: nine quiet ones (count 30) and one hard one (count 3).
        var slots = (0..<9).map { DayDigestCodec.HRSlot(ts: dayStart + $0 * 30, avg: 60, minBpm: 55, maxBpm: 65, count: 30) }
        slots.append(DayDigestCodec.HRSlot(ts: dayStart + 270, avg: 120, minBpm: 100, maxBpm: 140, count: 3))
        let five = DayDigestCodec.regroupHR(slots, width: 300)
        XCTAssertEqual(five.count, 1)
        // (9*30*60 + 3*120) / 273 = 60.659..., NOT the mean of means (66).
        XCTAssertEqual(five[0].avg, (9 * 30 * 60.0 + 3 * 120.0) / 273.0, accuracy: 1e-9)
        XCTAssertEqual(five[0].minBpm, 55)
        XCTAssertEqual(five[0].maxBpm, 140)
        XCTAssertEqual(five[0].count, 273)
        XCTAssertEqual(five[0].ts, dayStart)
    }

    func testSeriesRoundTripAndMissingSlots() throws {
        let pts = [DayDigestCodec.SeriesPoint(ts: dayStart, value: 33.25),
                   DayDigestCodec.SeriesPoint(ts: dayStart + 60, value: -0.5),
                   DayDigestCodec.SeriesPoint(ts: dayStart + 3_600, value: 2.0)]
        let data = try XCTUnwrap(DayDigestCodec.encodeSeries(dayStart: dayStart, dayEnd: dayEnd, step: 60, points: pts))
        XCTAssertEqual(data.count, 10 + 1_440 * 4)
        let back = try XCTUnwrap(DayDigestCodec.decodeSeries(data))
        XCTAssertEqual(back.step, 60)
        XCTAssertEqual(back.points.map(\.ts), pts.map(\.ts))
        for (a, b) in zip(back.points, pts) { XCTAssertEqual(a.value, b.value, accuracy: 1e-4) }
    }

    func testNonFiniteValuesNeverReachTheDigest() throws {
        let data = try XCTUnwrap(DayDigestCodec.encodeSeries(
            dayStart: dayStart, dayEnd: dayEnd, step: 300,
            points: [DayDigestCodec.SeriesPoint(ts: dayStart, value: .nan),
                     DayDigestCodec.SeriesPoint(ts: dayStart + 300, value: .infinity),
                     DayDigestCodec.SeriesPoint(ts: dayStart + 600, value: 1.5)]))
        XCTAssertEqual(try XCTUnwrap(DayDigestCodec.decodeSeries(data)).points.map(\.ts), [dayStart + 600])
    }

    func testRegroupSeriesMeanAndKeepLast() {
        let pts = [DayDigestCodec.SeriesPoint(ts: dayStart, value: 2),
                   DayDigestCodec.SeriesPoint(ts: dayStart + 60, value: 4),
                   DayDigestCodec.SeriesPoint(ts: dayStart + 300, value: 10)]
        XCTAssertEqual(DayDigestCodec.regroupSeries(pts, width: 300).map(\.value), [3, 10])
        XCTAssertEqual(DayDigestCodec.regroupSeries(pts, width: 300, keepLast: true).map(\.value), [4, 10])
    }

    func testMalformedPayloadsAreRefused() throws {
        XCTAssertNil(DayDigestCodec.decodeHR(Data()))
        XCTAssertNil(DayDigestCodec.decodeHR(Data([1, 1, 0, 0, 0, 0, 30, 0, 5, 0])))          // header says 5 slots, none present
        let series = try XCTUnwrap(DayDigestCodec.encodeSeries(dayStart: dayStart, dayEnd: dayEnd, step: 300,
                                                               points: [DayDigestCodec.SeriesPoint(ts: dayStart, value: 1)]))
        XCTAssertNil(DayDigestCodec.decodeHR(series))                                          // wrong kind
        var wrongVersion = series; wrongVersion[0] = 9
        XCTAssertNil(DayDigestCodec.decodeSeries(wrongVersion))
        XCTAssertNil(DayDigestCodec.decodeSeries(series.dropLast()))                           // truncated
        XCTAssertNil(DayDigestCodec.encodeHR(dayStart: dayStart, dayEnd: dayEnd, step: 0, slots: []))
        XCTAssertNil(DayDigestCodec.encodeSeries(dayStart: -5, dayEnd: dayEnd, step: 60, points: []))
    }
}
