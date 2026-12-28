import Foundation
import HealthKit

/// ヘルスケア（HealthKit）との読み書きをまとめる。
///
/// 書き出しは血圧の相関サンプル（収縮期 + 拡張期）と心拍数サンプル。
/// 取り込みでは自アプリが書いたサンプルを除外して、往復による重複を防ぐ。
@MainActor
final class HealthKitService {
    static let shared = HealthKitService()

    private let store = HKHealthStore()
    private let bundleIdentifier = Bundle.main.bundleIdentifier

    private init() {}

    /// ヘルスケアから取り込んだ 1 件ぶんの測定値。
    struct ImportedReading: Identifiable, Hashable, Sendable {
        var id: UUID
        var date: Date
        var systolic: Int
        var diastolic: Int
        var pulse: Int?
    }

    enum HealthKitError: LocalizedError {
        case unavailable
        case notAuthorized

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "この端末ではヘルスケアを利用できません。"
            case .notAuthorized:
                return "ヘルスケアへのアクセスが許可されていません。設定 App のプライバシーから許可してください。"
            }
        }
    }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var systolicType: HKQuantityType { HKQuantityType(.bloodPressureSystolic) }
    private var diastolicType: HKQuantityType { HKQuantityType(.bloodPressureDiastolic) }
    private var heartRateType: HKQuantityType { HKQuantityType(.heartRate) }
    private var correlationType: HKCorrelationType { HKCorrelationType(.bloodPressure) }

    private var pressureUnit: HKUnit { .millimeterOfMercury() }
    private var heartRateUnit: HKUnit { HKUnit.count().unitDivided(by: .minute()) }

    /// 血圧の書き出しが許可されているか（読み取りの可否は仕様上わからない）。
    /// 許可画面では種類ごとにオン・オフできるので、収縮期と拡張期の両方を確かめる。
    var canWrite: Bool {
        guard isAvailable else { return false }
        return isSharingAuthorized(systolicType) && isSharingAuthorized(diastolicType)
    }

    private func isSharingAuthorized(_ type: HKObjectType) -> Bool {
        store.authorizationStatus(for: type) == .sharingAuthorized
    }

    func requestAuthorization() async throws {
        guard isAvailable else { throw HealthKitError.unavailable }
        let types: Set<HKSampleType> = [systolicType, diastolicType, heartRateType]
        try await store.requestAuthorization(toShare: types, read: types)
    }

    // MARK: - 書き出し

    /// 心拍数サンプルに付ける、一緒に書き出した血圧（相関サンプル）の UUID。記録を消すときに心拍数も探して消すために使う。
    nonisolated static let correlationUUIDKey = "KetsuatsuCorrelationUUID"

    /// 記録をヘルスケアへ保存し、削除時に使う UUID を返す。
    /// 心拍数だけ許可されていないときは、血圧だけを書き出す（まとめて渡すと、血圧も含めて全体が失敗する。監査 F43517bd477）。
    @discardableResult
    func save(
        systolic: Int,
        diastolic: Int,
        pulse: Int?,
        date: Date
    ) async throws -> String {
        guard isAvailable else { throw HealthKitError.unavailable }
        guard canWrite else { throw HealthKitError.notAuthorized }

        let samples = Self.makeSamples(
            systolic: systolic,
            diastolic: diastolic,
            pulse: isSharingAuthorized(heartRateType) ? pulse : nil,
            date: date
        )
        var objects: [HKObject] = [samples.correlation]
        if let heartRate = samples.heartRate {
            objects.append(heartRate)
        }
        try await store.save(objects)
        return samples.correlation.uuid.uuidString
    }

    /// 書き出すサンプルを組み立てる。心拍数は相関に含められないので別のサンプルにし、相関の UUID を付けておく。
    nonisolated static func makeSamples(
        systolic: Int,
        diastolic: Int,
        pulse: Int?,
        date: Date
    ) -> (correlation: HKCorrelation, heartRate: HKQuantitySample?) {
        let pressureUnit = HKUnit.millimeterOfMercury()
        let metadata: [String: Any] = [HKMetadataKeyWasUserEntered: true]
        let systolicSample = HKQuantitySample(
            type: HKQuantityType(.bloodPressureSystolic),
            quantity: HKQuantity(unit: pressureUnit, doubleValue: Double(systolic)),
            start: date,
            end: date,
            metadata: metadata
        )
        let diastolicSample = HKQuantitySample(
            type: HKQuantityType(.bloodPressureDiastolic),
            quantity: HKQuantity(unit: pressureUnit, doubleValue: Double(diastolic)),
            start: date,
            end: date,
            metadata: metadata
        )
        let correlation = HKCorrelation(
            type: HKCorrelationType(.bloodPressure),
            start: date,
            end: date,
            objects: [systolicSample, diastolicSample],
            metadata: metadata
        )

        guard let pulse, BPValueRange.pulse.contains(pulse) else { return (correlation, nil) }
        let heartRate = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: Double(pulse)),
            start: date,
            end: date,
            metadata: [
                HKMetadataKeyWasUserEntered: true,
                correlationUUIDKey: correlation.uuid.uuidString
            ]
        )
        return (correlation, heartRate)
    }

    /// 記録の削除に合わせて、このアプリが書き出した血圧と心拍数のサンプルを消す（監査 Fd7eefa7df8）。
    /// すでに無いとき・ほかのアプリのサンプルのときは何もしない。
    /// 消せなかったときは投げる（呼び出し側が UUID を残して、二重に書き出さないようにするため）。
    func delete(uuidString: String) async throws {
        guard isAvailable else { throw HealthKitError.unavailable }
        guard let uuid = UUID(uuidString: uuidString) else { return }

        let own = HKQuery.predicateForObjects(from: HKSource.default())
        let target = NSCompoundPredicate(andPredicateWithSubpredicates: [own, HKQuery.predicateForObject(with: uuid)])
        let correlation = try await fetch(type: correlationType, predicate: target).first

        // 心拍数を先に消す。途中で失敗しても血圧の UUID が残っているので、次に消すときにやり直せる。
        // 心拍数の書き込みの許可が無いと消せないので、そのときは血圧だけを消す。
        if isSharingAuthorized(heartRateType) {
            let heartRates = try await heartRatesToDelete(uuid: uuid, correlation: correlation, own: own)
            if !heartRates.isEmpty {
                try await store.delete(heartRates)
            }
        }
        if correlation != nil {
            _ = try await store.deleteObjects(of: correlationType, predicate: target)
        }
    }

    private func heartRatesToDelete(uuid: UUID, correlation: HKSample?, own: NSPredicate) async throws -> [HKSample] {
        let linked = HKQuery.predicateForObjects(
            withMetadataKey: Self.correlationUUIDKey,
            allowedValues: [uuid.uuidString]
        )
        let linkedSamples = try await fetch(
            type: heartRateType,
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [own, linked])
        )
        guard linkedSamples.isEmpty, let correlation else { return linkedSamples }

        // 1.5 以前に書き出した心拍数には相関の UUID が付いていないので、同じ日時のものを探す。
        let window = HKQuery.predicateForSamples(
            withStart: correlation.startDate.addingTimeInterval(-1),
            end: correlation.startDate.addingTimeInterval(1),
            options: []
        )
        let nearby = NSCompoundPredicate(andPredicateWithSubpredicates: [own, window])
        return Self.legacyHeartRates(
            for: correlation,
            heartRates: try await fetch(type: heartRateType, predicate: nearby),
            correlations: try await fetch(type: correlationType, predicate: nearby)
        )
    }

    /// 1.5 以前に書き出した心拍数のうち、この血圧と一緒に書き出したとみなせるもの。
    /// 同じ日時の血圧がほかにもあるときは、どちらの心拍数か分からないので消さない。
    nonisolated static func legacyHeartRates(
        for correlation: HKSample,
        heartRates: [HKSample],
        correlations: [HKSample]
    ) -> [HKSample] {
        func isSameTime(_ sample: HKSample) -> Bool {
            abs(sample.startDate.timeIntervalSince(correlation.startDate)) < 0.001
        }
        guard !correlations.contains(where: { $0.uuid != correlation.uuid && isSameTime($0) }) else { return [] }
        return heartRates.filter { isSameTime($0) && $0.metadata?[correlationUUIDKey] == nil }
    }

    // MARK: - 取り込み

    /// 指定日以降の血圧データを取り込む。自アプリが書いたサンプルは除外する。
    func importReadings(since startDate: Date) async throws -> [ImportedReading] {
        guard isAvailable else { throw HealthKitError.unavailable }

        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: nil, options: [.strictStartDate])
        let correlations = try await fetch(type: correlationType, predicate: predicate)
            .compactMap { $0 as? HKCorrelation }
            .filter { $0.sourceRevision.source.bundleIdentifier != bundleIdentifier }

        let heartRates = try await fetch(type: heartRateType, predicate: predicate)
            .compactMap { $0 as? HKQuantitySample }

        return correlations.compactMap { correlation in
            guard let systolic = correlation.objects(for: systolicType).first as? HKQuantitySample,
                  let diastolic = correlation.objects(for: diastolicType).first as? HKQuantitySample else {
                return nil
            }
            let date = correlation.startDate
            // 同じタイミング（前後 2 分以内）で記録された心拍数を脈拍として扱う。
            let pulse = heartRates
                .filter { abs($0.startDate.timeIntervalSince(date)) <= 120 }
                .min { abs($0.startDate.timeIntervalSince(date)) < abs($1.startDate.timeIntervalSince(date)) }
                .map { Int($0.quantity.doubleValue(for: heartRateUnit).rounded()) }

            return ImportedReading(
                id: correlation.uuid,
                date: date,
                systolic: Int(systolic.quantity.doubleValue(for: pressureUnit).rounded()),
                diastolic: Int(diastolic.quantity.doubleValue(for: pressureUnit).rounded()),
                pulse: pulse
            )
        }
        .sorted { $0.date < $1.date }
    }

    private func fetch(type: HKSampleType, predicate: NSPredicate) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: samples ?? [])
                }
            }
            store.execute(query)
        }
    }
}

/// 記録の書き出し・削除・取り込みで使うヘルスケアの操作。テストで差し替えるために切り出している。
@MainActor
protocol HealthKitAccess: AnyObject {
    var canWrite: Bool { get }
    func save(systolic: Int, diastolic: Int, pulse: Int?, date: Date) async throws -> String
    func delete(uuidString: String) async throws
    func importReadings(since startDate: Date) async throws -> [HealthKitService.ImportedReading]
}

extension HealthKitService: HealthKitAccess {}
