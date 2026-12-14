import XCTest
import StrandAnalytics
@testable import Strand

final class StressDigestCodecTests: XCTestCase {
    private func sample() -> WhoopStress.Result {
        let eps: [WhoopStress.Epoch] = [
            .init(ts: 1_000_200, level: 0.0, meanHR: 52.4, rmssd: 71.3, kind: .sleep, motion: 0, usedHRV: true),
            .init(ts: 1_000_500, level: 1.5, meanHR: 78.0, rmssd: nil, kind: .waking, motion: 0.4, usedHRV: false),
            .init(ts: 1_000_800, level: nil, meanHR: nil, rmssd: nil, kind: .activity, motion: 1, usedHRV: false),
            .init(ts: 1_001_100, level: 3.0, meanHR: 140.0, rmssd: 12.0, kind: .activity, motion: 0.9, usedHRV: true),
        ]
        return WhoopStress.Result(epochs: eps,
                                  total: .init(low: 400, medium: 300, high: 20),
                                  nonActivity: .init(low: 100, medium: 200, high: 5),
                                  sleep: .init(low: 400, medium: 0, high: 0), current: 1.25)
    }

    func testRoundTrip() throws {
        let r = sample()
        let back = try XCTUnwrap(StressDigestCodec.decode(try XCTUnwrap(StressDigestCodec.encode(r))))
        XCTAssertEqual(back.epochs.count, 4)
        XCTAssertEqual(back.epochs.map(\.ts), r.epochs.map(\.ts))
        XCTAssertEqual(back.epochs.map(\.kind), r.epochs.map(\.kind))
        XCTAssertEqual(back.epochs.map(\.usedHRV), r.epochs.map(\.usedHRV))
        for (a, b) in zip(back.epochs, r.epochs) {
            XCTAssertEqual(a.level ?? -1, b.level ?? -1, accuracy: 0.001)
            XCTAssertEqual(a.meanHR ?? -1, b.meanHR ?? -1, accuracy: 0.06)
            XCTAssertEqual(a.rmssd ?? -1, b.rmssd ?? -1, accuracy: 0.06)
            XCTAssertEqual(a.motion, b.motion, accuracy: 0.003)
        }
        XCTAssertEqual(back.total, r.total)
        XCTAssertEqual(back.sleep, r.sleep)
        XCTAssertEqual(back.current ?? -1, 1.25, accuracy: 0.0001)
    }

    func testEmptyAndMalformedAreRefused() throws {
        XCTAssertNil(StressDigestCodec.encode(WhoopStress.Result(epochs: [], total: .init(), nonActivity: .init(), sleep: .init(), current: nil)))
        let good = try XCTUnwrap(StressDigestCodec.encode(sample()))
        XCTAssertNil(StressDigestCodec.decode(good.dropLast()))
        XCTAssertNil(StressDigestCodec.decode(Data([9, 0, 0])))
    }
}
