import HealthKit
import XCTest
@testable import Ketsuatsu

/// ヘルスケアへ書き出すサンプルの組み立てと、削除する心拍数の選び方（監査 Fd7eefa7df8・F43517bd477）。
final class HealthKitSampleTests: XCTestCase {

    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    /// 心拍数には、一緒に書き出す血圧の UUID を付ける。
    func testHeartRateIsLinkedToCorrelation() throws {
        let samples = HealthKitService.makeSamples(systolic: 128, diastolic: 82, pulse: 64, date: date)

        let heartRate = try XCTUnwrap(samples.heartRate)
        XCTAssertEqual(
            heartRate.metadata?[HealthKitService.correlationUUIDKey] as? String,
            samples.correlation.uuid.uuidString
        )
        XCTAssertEqual(samples.correlation.objects.count, 2)
    }

    /// 脈拍が無い（または心拍数の書き込みが許可されていない）ときは、血圧だけを組み立てる。
    func testNoHeartRateWithoutPulse() {
        let samples = HealthKitService.makeSamples(systolic: 128, diastolic: 82, pulse: nil, date: date)

        XCTAssertNil(samples.heartRate)
        XCTAssertEqual(samples.correlation.objects.count, 2)
    }

    private func legacyHeartRate(at date: Date) -> HKQuantitySample {
        HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 64),
            start: date,
            end: date
        )
    }

    /// 1.5 以前の心拍数（印なし）は、同じ日時のものだけを消す。印のあるもの（ほかの記録のもの）は消さない。
    func testLegacyHeartRatesMatchByDate() throws {
        let target = HealthKitService.makeSamples(systolic: 128, diastolic: 82, pulse: nil, date: date).correlation
        let same = legacyHeartRate(at: date)
        let other = legacyHeartRate(at: date.addingTimeInterval(0.5))
        let linked = try XCTUnwrap(
            HealthKitService.makeSamples(systolic: 120, diastolic: 80, pulse: 70, date: date).heartRate
        )

        let result = HealthKitService.legacyHeartRates(
            for: target,
            heartRates: [same, other, linked],
            correlations: [target]
        )

        XCTAssertEqual(result.map(\.uuid), [same.uuid])
    }

    /// 同じ日時の血圧がほかにもあるときは、どちらの心拍数か分からないので消さない。
    func testLegacyHeartRatesAreKeptWhenAmbiguous() {
        let target = HealthKitService.makeSamples(systolic: 128, diastolic: 82, pulse: nil, date: date).correlation
        let another = HealthKitService.makeSamples(systolic: 120, diastolic: 80, pulse: nil, date: date).correlation

        let result = HealthKitService.legacyHeartRates(
            for: target,
            heartRates: [legacyHeartRate(at: date)],
            correlations: [target, another]
        )

        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - 取り込む心拍数の突き合わせ（監査 Fcc15c9dc7f）

    private func point(_ offset: TimeInterval, _ beatsPerMinute: Double) -> HealthKitService.HeartRatePoint {
        HealthKitService.HeartRatePoint(date: date.addingTimeInterval(offset), beatsPerMinute: beatsPerMinute)
    }

    /// 前後 2 分以内でいちばん近い心拍数を使う。並び順は問わない。
    func testPulseIsNearestWithinTwoMinutes() {
        let heartRates = [point(90, 90), point(-30, 70), point(-300, 50), point(1120, 80), point(2121, 99)]
        let dates = [date, date.addingTimeInterval(1000), date.addingTimeInterval(2000), date.addingTimeInterval(9000)]

        let pulses = HealthKitService.pulses(for: dates, heartRates: heartRates)

        XCTAssertEqual(pulses, [70, 80, nil, nil], "ちょうど 2 分は含み、それより離れたものは使わない")
        XCTAssertEqual(HealthKitService.pulses(for: [date], heartRates: []), [nil])
    }

    /// 近い日時の区間はまとめ、離れた日時は別の区間にする。
    func testHeartRateWindowsAreMerged() {
        let windows = HealthKitService.heartRateWindows(around: [date.addingTimeInterval(5000), date.addingTimeInterval(60), date])

        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows.first?.start, date.addingTimeInterval(-120))
        XCTAssertEqual(windows.first?.end, date.addingTimeInterval(181))
        XCTAssertTrue(HealthKitService.heartRateWindows(around: []).isEmpty)
    }

    /// 血圧 700 件・心拍数 20 万件でも、すぐに終わる。
    func testMatchingManyHeartRatesIsFast() {
        let heartRates = (0..<200_000).map { point(Double($0) * 150, Double(60 + $0 % 40)) }
        let dates = (0..<700).map { date.addingTimeInterval(Double($0) * 42_000) }

        let start = Date()
        let pulses = HealthKitService.pulses(for: dates, heartRates: heartRates)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(pulses.compactMap { $0 }.count, 700)
        XCTAssertEqual(pulses[1], 60, "42,000 秒後は 280 番目の心拍数")
        XCTAssertLessThan(elapsed, 5)
    }
}
