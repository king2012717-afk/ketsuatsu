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
}
