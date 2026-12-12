import XCTest
@testable import StrandAnalytics

final class VitalityEngineTests: XCTestCase {

    /// An average-for-their-age person nets ~0 hazard → Body Age == chronological age, Vitality 50.
    func testAveragePersonReadsAtTheirAge() {
        let r = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 60, vo2max: 45, expectedVO2max: 45,
            sleepHours: 7.5, sleepConsistency: 0.70, rmssd: 45, rmssdNorm: 45, steps: 7000))!
        XCTAssertEqual(r.bodyAge, 40, accuracy: 0.01)
        XCTAssertEqual(r.vitality, 50, accuracy: 0.01)
        XCTAssertEqual(r.deltaYears, 0, accuracy: 0.01)
        XCTAssertEqual(r.factorsUsed, 6)
    }

    /// A clearly healthy person reads younger + higher vitality under the revised direct year mapping.
    func testHealthyPersonIsYounger() {
        let r = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 52, vo2max: 55.5, expectedVO2max: 45,
            sleepHours: 7.5, sleepConsistency: 0.9, rmssd: 54, rmssdNorm: 45, steps: 11000))!
        XCTAssertEqual(r.bodyAge, 34.33, accuracy: 0.1)
        XCTAssertEqual(r.vitality, 64.17, accuracy: 0.2)
        XCTAssertGreaterThan(r.deltaYears, 0)   // younger than chrono age
    }

    /// A clearly unhealthy person reads older + lower vitality under the revised direct year mapping.
    func testUnhealthyPersonIsOlder() {
        let r = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 80, vo2max: 34.5, expectedVO2max: 45,
            sleepHours: 5.5, sleepConsistency: 0.5, rmssd: 31.5, rmssdNorm: 45, steps: 3000))!
        XCTAssertEqual(r.bodyAge, 48.94, accuracy: 0.1)
        XCTAssertEqual(r.vitality, 27.65, accuracy: 0.2)
        XCTAssertLessThan(r.deltaYears, 0)      // older than chrono age
    }

    /// The combined age adjustment is symmetric and capped at 25 years in either direction.
    func testCombinedAgeAdjustmentIsClampedToPlusOrMinus25Years() {
        let older = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 80, vo2max: 15, expectedVO2max: 45,
            sleepHours: 4, sleepConsistency: 0.4, steps: 0,
            zonesLowMin: 0, zonesHighMin: 0, strengthMin: 0, leanMassPct: 60))!
        XCTAssertEqual(older.bodyAge, 65, accuracy: 1e-9)

        let younger = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 40, vo2max: 70, expectedVO2max: 45,
            sleepHours: 9, sleepConsistency: 1.0, steps: 16000,
            zonesLowMin: 180, zonesHighMin: 60, strengthMin: 240, leanMassPct: 90))!
        XCTAssertEqual(younger.bodyAge, 15, accuracy: 1e-9)
    }

    /// Below the minimum-factor honesty gate → nil (don't show a number on too little data).
    func testNilBelowMinFactors() {
        XCTAssertNil(VitalityEngine.compute(.init(chronoAge: 40, restingHR: 65, sleepHours: 7.5))) // 2 factors
        XCTAssertNotNil(VitalityEngine.compute(.init(chronoAge: 40, restingHR: 65, sleepHours: 7.5,
                                                     sleepConsistency: 0.75)))                     // 3 factors
    }

    /// Body Age + Vitality stay within their clamped ranges at the extremes.
    func testClamps() {
        let young = VitalityEngine.compute(.init(
            chronoAge: 22, restingHR: 40, vo2max: 70, expectedVO2max: 40,
            sleepHours: 7.5, sleepConsistency: 1.0, rmssd: 90, rmssdNorm: 45, steps: 11000))!
        XCTAssertGreaterThanOrEqual(young.bodyAge, VitalityEngine.minBodyAge)
        XCTAssertLessThan(young.bodyAge, 18) // the UI presents this as "<18"
        XCTAssertLessThanOrEqual(young.vitality, 100)
        XCTAssertGreaterThanOrEqual(young.vitality, 0)

        let old = VitalityEngine.compute(.init(
            chronoAge: 85, restingHR: 110, vo2max: 12, expectedVO2max: 35,
            sleepHours: 3, sleepConsistency: 0.1, rmssd: 8, rmssdNorm: 30, steps: 200))!
        XCTAssertLessThanOrEqual(old.bodyAge, VitalityEngine.maxBodyAge)
        XCTAssertGreaterThanOrEqual(old.vitality, 0)
    }

    /// Someone exactly at each existing break-even contributes zero years, so the activity factors leave the average person at their age.
    func testActivityFactorsAtBreakEvenAreNeutral() {
        let r = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: VitalityEngine.restingHRBreakEven, sleepHours: 7.5, sleepConsistency: VitalityEngine.consistencyBreakEven,
            zonesLowMin: VitalityEngine.lowZoneBreakEven, zonesHighMin: VitalityEngine.highZoneBreakEven, strengthMin: VitalityEngine.strengthBreakEven))!
        XCTAssertEqual(r.bodyAge, 40, accuracy: 0.01)
        XCTAssertEqual(r.factorsUsed, 6)
    }

    /// No activity uses the new year mappings for zones 1–3 and 4–5, while the existing strength positive-side mapping is retained.
    func testNoActivityAgesTheWearer() {
        let c = VitalityEngine.contributions(.init(chronoAge: 40, zonesLowMin: 0, zonesHighMin: 0, strengthMin: 0))
        XCTAssertEqual(c.first { $0.key == "zonesLow" }!.lnHazard, 0.151, accuracy: 1e-9)
        XCTAssertEqual(c.first { $0.key == "zonesHigh" }!.lnHazard, 0.012, accuracy: 1e-9)
        XCTAssertEqual(c.first { $0.key == "strength" }!.lnHazard, 0.09, accuracy: 1e-9)
        let r = VitalityEngine.compute(.init(chronoAge: 40, zonesLowMin: 0, zonesHighMin: 0, strengthMin: 0))!
        let expectedYears = 1.0 + 0.5 + (0.09 * VitalityEngine.overlapShrink / VitalityEngine.lnHazardPerYear)
        XCTAssertEqual(r.bodyAge, 40 + expectedYears, accuracy: 0.01)
    }

    /// More activity than the break-even reads younger, and each curve stops giving at its ceiling.
    func testActivityBeyondBreakEvenIsProtectiveAndSaturates() {
        let more = VitalityEngine.contributions(.init(chronoAge: 40, zonesLowMin: 300, zonesHighMin: 90, strengthMin: 120))
        XCTAssertLessThan(more.first { $0.key == "zonesLow" }!.lnHazard, 0)
        XCTAssertLessThan(more.first { $0.key == "zonesHigh" }!.lnHazard, 0)
        XCTAssertLessThan(more.first { $0.key == "strength" }!.lnHazard, 0)
        XCTAssertEqual(VitalityEngine.strengthEffect(60), VitalityEngine.strengthEffect(600), accuracy: 1e-12)
        XCTAssertEqual(VitalityEngine.highZoneEffect(120), VitalityEngine.highZoneEffect(900), accuracy: 1e-12)
        XCTAssertEqual(VitalityEngine.lowZoneEffect(600), VitalityEngine.lowZoneEffect(5000), accuracy: 1e-12)
    }

    /// Existing weekly inputs and neutral points remain unchanged; their new year mapping is applied.
    func testExistingInputsUnchangedWithoutActivity() {
        let r = VitalityEngine.compute(.init(
            chronoAge: 40, restingHR: 52, vo2max: 55.5, expectedVO2max: 45,
            sleepHours: 7.5, sleepConsistency: 0.9, rmssd: 54, rmssdNorm: 45, steps: 11000))!
        XCTAssertEqual(r.bodyAge, 34.33, accuracy: 0.1)
        XCTAssertEqual(r.factorsUsed, 6)
    }

    /// The per-factor years add up to the Body Age's distance from the calendar age (apart from the clamp).
    func testFactorYearsSumToTheBodyAge() {
        let inputs = VitalityEngine.Inputs(chronoAge: 40, restingHR: 60, sleepHours: 6, sleepConsistency: 0.7, rmssd: 60, rmssdNorm: 33,
                                           zonesLowMin: 40, zonesHighMin: 0, strengthMin: 30)
        let r = VitalityEngine.compute(inputs)!
        let total = r.contributions.reduce(0) { $0 + VitalityEngine.years(of: $1) }
        XCTAssertEqual(r.bodyAge, 40 + total, accuracy: 1e-9)
    }

    /// Lean body mass keeps its previous positive-age mapping below the existing break-even and maps 90% to -0.5 years.
    func testLeanBodyMass() {
        func years(_ pct: Double) -> Double {
            let c = VitalityEngine.contributions(.init(chronoAge: 40, leanMassPct: pct)).first { $0.key == "leanMass" }!
            return VitalityEngine.years(of: c)
        }
        XCTAssertEqual(years(78), 0, accuracy: 1e-9)
        XCTAssertEqual(years(85), -0.5 * 7.0 / 12.0, accuracy: 1e-9)
        XCTAssertEqual(years(60), 5.5, accuracy: 1e-9)
        XCTAssertEqual(years(60.2), 5.438, accuracy: 0.002)
        XCTAssertEqual(years(60), years(45), accuracy: 1e-9)
        XCTAssertLessThan(years(70), years(65))
    }

    /// The new year mapping hits every requested endpoint while preserving the original neutral points.
    func testRequestedYearMappingAndExistingBreakEvens() {
        func years(_ key: String, _ input: VitalityEngine.Inputs) -> Double {
            let c = VitalityEngine.contributions(input).first { $0.key == key }!
            return VitalityEngine.years(of: c)
        }
        XCTAssertEqual(years("rhr", .init(chronoAge: 40, restingHR: 40)), -4, accuracy: 1e-9)
        XCTAssertEqual(years("rhr", .init(chronoAge: 40, restingHR: 60)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("rhr", .init(chronoAge: 40, restingHR: 80)), 1.5, accuracy: 1e-9)

        XCTAssertEqual(years("vo2max", .init(chronoAge: 40, vo2max: 15, expectedVO2max: 45)), 9, accuracy: 1e-9)
        XCTAssertEqual(years("vo2max", .init(chronoAge: 40, vo2max: 45, expectedVO2max: 45)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("vo2max", .init(chronoAge: 40, vo2max: 70, expectedVO2max: 45)), -9, accuracy: 1e-9)

        XCTAssertEqual(years("leanMass", .init(chronoAge: 40, leanMassPct: 90)), -0.5, accuracy: 1e-9)
        XCTAssertEqual(years("strength", .init(chronoAge: 40, strengthMin: 0)), 1.5, accuracy: 1e-9)
        XCTAssertEqual(years("leanMass", .init(chronoAge: 40, leanMassPct: 78)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("steps", .init(chronoAge: 40, steps: 0)), 2.5, accuracy: 1e-9)
        XCTAssertEqual(years("steps", .init(chronoAge: 40, steps: 7000)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("steps", .init(chronoAge: 40, steps: 16000)), -2.5, accuracy: 1e-9)

        XCTAssertEqual(years("zonesHigh", .init(chronoAge: 40, zonesHighMin: 0)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(years("zonesHigh", .init(chronoAge: 40, zonesHighMin: 10)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("zonesHigh", .init(chronoAge: 40, zonesHighMin: 60)), -2, accuracy: 1e-9)
        XCTAssertEqual(years("zonesLow", .init(chronoAge: 40, zonesLowMin: 0)), 1, accuracy: 1e-9)
        XCTAssertEqual(years("zonesLow", .init(chronoAge: 40, zonesLowMin: 92)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("zonesLow", .init(chronoAge: 40, zonesLowMin: 180)), -2, accuracy: 1e-9)

        XCTAssertEqual(years("sleep", .init(chronoAge: 40, sleepHours: 4)), 2.5, accuracy: 1e-9)
        XCTAssertEqual(years("sleep", .init(chronoAge: 40, sleepHours: 7.5)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("sleep", .init(chronoAge: 40, sleepHours: 9)), -1.5, accuracy: 1e-9)
        XCTAssertEqual(years("consistency", .init(chronoAge: 40, sleepConsistency: 0.4)), 1, accuracy: 1e-9)
        XCTAssertEqual(years("consistency", .init(chronoAge: 40, sleepConsistency: 0.7)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("consistency", .init(chronoAge: 40, sleepConsistency: 1.0)), -1.5, accuracy: 1e-9)

        XCTAssertEqual(years("strength", .init(chronoAge: 40, strengthMin: 45)), 0, accuracy: 1e-9)
        XCTAssertEqual(years("strength", .init(chronoAge: 40, strengthMin: 240)), -2, accuracy: 1e-9)
    }

    /// The VO₂ reference follows the two verified FRIEND medians at ages 25 and 75, by sex, and the clamp holds outside 20 to 80.
    func testExpectedVO2max() {
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 25, sex: "male"), 48.0, accuracy: 1e-9)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 75, sex: "male"), 24.4, accuracy: 1e-9)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 25, sex: "female"), 37.6, accuracy: 1e-9)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 75, sex: "female"), 18.3, accuracy: 1e-9)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 36.6, sex: "male"), 42.5, accuracy: 0.05)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 36.6, sex: "female"), 33.1, accuracy: 0.05)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 36.6, sex: "other"), (42.5 + 33.1) / 2, accuracy: 0.05)
        XCTAssertEqual(VitalityEngine.expectedVO2max(age: 10, sex: "male"), VitalityEngine.expectedVO2max(age: 20, sex: "male"), accuracy: 1e-9)
    }

    /// The WHOOP-week the comparison used builds the inputs the card read: medians and means as described, no HRV, VO₂ against the male reference.
    func testWeeklyInputsFromAWeek() {
        let w = VitalityEngine.WeekData(
            chronoAge: 36.6, sex: "male", restingHRs: [60, 62, 61, 59, 63], sleepNights: [6, 6.1, 6, 6.05],
            storedConsistency: [70, 72, 71], steps: [4900, 5000, 4930], cardioVO2: 36,
            zonesLowMin: 38, zonesHighMin: 0, strengthMin: 34, leanMassPct: 60.2)
        let i = VitalityEngine.weeklyInputs(w)
        XCTAssertEqual(i.restingHR!, 61, accuracy: 1e-9)
        XCTAssertEqual(i.sleepHours!, 6.0375, accuracy: 1e-9)
        XCTAssertEqual(i.sleepConsistency!, 0.71, accuracy: 1e-9)
        // The Sleep tab supplies its already-averaged consistency as one value; do not fall back
        // to sleep-duration regularity merely because that summary contains fewer than three rows.
        let sleepTabConsistency = VitalityEngine.weeklyInputs(.init(
            chronoAge: 40, sex: "male", sleepNights: [6, 8, 6],
            storedConsistency: [78]))
        XCTAssertEqual(sleepTabConsistency.sleepConsistency!, 0.78, accuracy: 1e-9)
        XCTAssertEqual(i.steps!, 4943.333333, accuracy: 1e-3)
        XCTAssertEqual(i.expectedVO2max!, VitalityEngine.expectedVO2max(age: 36.6, sex: "male"), accuracy: 1e-9)
        XCTAssertNil(i.rmssd)
        XCTAssertEqual(i.strengthMin, 34)
        XCTAssertEqual(VitalityEngine.compute(i)!.factorsUsed, 9)
    }

    /// Thin weeks leave inputs out instead of counting them as zero: under three step days, no zones read, and no strength done.
    func testWeeklyInputsLeaveOutWhatIsMissing() {
        let thin = VitalityEngine.weeklyInputs(.init(chronoAge: 40, sex: "female", restingHRs: [60], sleepNights: [7, 7, 7], steps: [5000, 6000]))
        XCTAssertNil(thin.steps)
        XCTAssertNil(thin.zonesLowMin)
        XCTAssertNil(thin.strengthMin)
        XCTAssertNil(thin.vo2max)
        XCTAssertNil(thin.expectedVO2max)
        XCTAssertNil(thin.leanMassPct)
        XCTAssertEqual(thin.sleepConsistency!, 1.0, accuracy: 1e-9)   // from the spread of three equal nights
        // No zones but some strength done: the strength counts; zones read with none done: a zero counts.
        XCTAssertEqual(VitalityEngine.weeklyInputs(.init(chronoAge: 40, sex: "male", strengthMin: 30)).strengthMin, 30)
        XCTAssertEqual(VitalityEngine.weeklyInputs(.init(chronoAge: 40, sex: "male", zonesLowMin: 10, zonesHighMin: 0, strengthMin: 0)).strengthMin, 0)
    }

    func testMedian() {
        XCTAssertNil(VitalityEngine.median([]))
        XCTAssertEqual(VitalityEngine.median([3, 1, 2])!, 2)
        XCTAssertEqual(VitalityEngine.median([4, 1, 2, 3])!, 2.5)
    }

    func testRmssdNormByAge() {
        XCTAssertEqual(VitalityEngine.rmssdNorm(forAge: 20), 47, accuracy: 0.01)
        XCTAssertEqual(VitalityEngine.rmssdNorm(forAge: 40), 33, accuracy: 0.01)
        XCTAssertEqual(VitalityEngine.rmssdNorm(forAge: 45), 31, accuracy: 0.01)   // halfway 33→29
        XCTAssertEqual(VitalityEngine.rmssdNorm(forAge: 90), 20, accuracy: 0.01)   // clamps to last anchor
    }

    /// 7.5 hours is break-even; shorter sleep adds age and the green range reduces age through 9 hours.
    func testSleepDurationBenefitThroughNineHours() {
        func sleepHazard(_ hours: Double) -> Double {
            VitalityEngine.contributions(.init(chronoAge: 40, sleepHours: hours))
                .first { $0.key == "sleep" }!.lnHazard
        }
        XCTAssertEqual(sleepHazard(6.0), 0.165, accuracy: 1e-9)
        XCTAssertGreaterThan(sleepHazard(7.0), 0)
        XCTAssertEqual(sleepHazard(7.5), 0, accuracy: 1e-9)
        XCTAssertLessThan(sleepHazard(8.0), 0)
        XCTAssertLessThan(sleepHazard(8.15), sleepHazard(8.0))
        XCTAssertLessThan(sleepHazard(9.0), sleepHazard(8.15))
        XCTAssertEqual(sleepHazard(9.0), -0.165, accuracy: 1e-9)
        XCTAssertEqual(sleepHazard(9.5), sleepHazard(9.0), accuracy: 1e-9)
    }

    func testSleepConsistency() {
        XCTAssertEqual(VitalityEngine.sleepConsistency(nightlyHours: [7, 7, 7, 7])!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(VitalityEngine.sleepConsistency(nightlyHours: [6, 8, 6, 8])!, 0.857, accuracy: 0.005)
        XCTAssertNil(VitalityEngine.sleepConsistency(nightlyHours: [7, 7]))   // < 3 nights
    }

    /// Contributions carry the right sign: a low resting HR is protective (negative), a high one ages you.
    func testContributionSigns() {
        let lowRHR = VitalityEngine.contributions(.init(chronoAge: 40, restingHR: 50))
            .first { $0.key == "rhr" }!
        XCTAssertLessThan(lowRHR.lnHazard, 0)
        let highRHR = VitalityEngine.contributions(.init(chronoAge: 40, restingHR: 85))
            .first { $0.key == "rhr" }!
        XCTAssertGreaterThan(highRHR.lnHazard, 0)
    }
}
