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
    /// - Returns: 心拍数の書き込みの許可が無く、心拍数だけを消せなかったときは `.heartRateRemains`（監査 Fa350d9fd69）。
    @discardableResult
    func delete(uuidString: String) async throws -> HealthKitDeletion {
        guard isAvailable else { throw HealthKitError.unavailable }
        guard let uuid = UUID(uuidString: uuidString) else { return .deleted }

        let own = HKQuery.predicateForObjects(from: HKSource.default())
        let target = NSCompoundPredicate(andPredicateWithSubpredicates: [own, HKQuery.predicateForObject(with: uuid)])
        let correlation = try await fetch(type: correlationType, predicate: target).first

        // 心拍数を先に消す。途中で失敗しても血圧の UUID が残っているので、次に消すときにやり直せる。
        // 心拍数の書き込みの許可が無いと消せないので、そのときは血圧だけを消し、心拍数が残ったことを返す。
        var heartRateRemains = false
        if isSharingAuthorized(heartRateType) {
            let heartRates = try await heartRatesToDelete(uuid: uuid, correlation: correlation, own: own)
            if !heartRates.isEmpty {
                try await store.delete(heartRates)
            }
        } else {
            // 調べられなくても、血圧の削除は止めない。
            let heartRates = try? await heartRatesToDelete(uuid: uuid, correlation: correlation, own: own)
            heartRateRemains = heartRates?.isEmpty == false
        }
        if let correlation {
            _ = try await store.deleteObjects(of: correlationType, predicate: target)
            try await deleteRemainingPressures(of: correlation, own: own)
        }
        return heartRateRemains ? .heartRateRemains : .deleted
    }

    /// 相関を消しても、中の収縮期・拡張期のサンプルが残っていれば消す（監査 Fd610856fe6）。
    /// 一緒に消えるかどうかは Apple の文書に書かれていないので、残っているかをその場で調べる。
    /// 消すのは、その相関に入っていた、このアプリのサンプルだけ。
    private func deleteRemainingPressures(of correlation: HKSample, own: NSPredicate) async throws {
        guard let correlation = correlation as? HKCorrelation else { return }
        let contained = HKQuery.predicateForObjects(with: Set(correlation.objects.map(\.uuid)))
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [own, contained])
        var remaining = try await fetch(type: systolicType, predicate: predicate)
        remaining += try await fetch(type: diastolicType, predicate: predicate)
        if !remaining.isEmpty {
            try await store.delete(remaining)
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

    /// 突き合わせに使う心拍数 1 件。
    struct HeartRatePoint: Sendable {
        var date: Date
        var beatsPerMinute: Double
    }

    /// 血圧と同じタイミングとみなす、前後の時間（秒）。
    nonisolated static let pulseTolerance: TimeInterval = 120
    /// 1 回の問い合わせにまとめる区間の数。条件が長くなりすぎず、問い合わせの回数も増えすぎないようにする。
    private static let heartRateWindowsPerQuery = 50

    /// 指定日以降の血圧データを取り込む。自アプリが書いたサンプルは除外する。
    /// 心拍数は血圧の前後だけを読み、突き合わせはメインスレッドの外で行う（監査 Fcc15c9dc7f）。
    func importReadings(since startDate: Date) async throws -> [ImportedReading] {
        guard isAvailable else { throw HealthKitError.unavailable }

        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: nil, options: [.strictStartDate])
        let correlations = try await fetch(type: correlationType, predicate: predicate)
            .compactMap { $0 as? HKCorrelation }
            .filter { $0.sourceRevision.source.bundleIdentifier != bundleIdentifier }

        guard !correlations.isEmpty else { return [] }

        let dates = correlations.map(\.startDate)
        let heartRates = try await fetchHeartRates(around: dates)
        let pulses = await Task.detached(priority: .userInitiated) {
            HealthKitService.pulses(for: dates, heartRates: heartRates)
        }.value

        return zip(correlations, pulses).compactMap { correlation, pulse -> ImportedReading? in
            guard let systolic = correlation.objects(for: systolicType).first as? HKQuantitySample,
                  let diastolic = correlation.objects(for: diastolicType).first as? HKQuantitySample else {
                return nil
            }
            return ImportedReading(
                id: correlation.uuid,
                date: correlation.startDate,
                systolic: Int(systolic.quantity.doubleValue(for: pressureUnit).rounded()),
                diastolic: Int(diastolic.quantity.doubleValue(for: pressureUnit).rounded()),
                pulse: pulse
            )
        }
        .sorted { $0.date < $1.date }
    }

    /// 血圧の日時の前後にある心拍数だけを読む。
    private func fetchHeartRates(around dates: [Date]) async throws -> [HeartRatePoint] {
        let windows = Self.heartRateWindows(around: dates)
        let unit = heartRateUnit
        var points: [HeartRatePoint] = []
        for start in stride(from: 0, to: windows.count, by: Self.heartRateWindowsPerQuery) {
            let end = min(start + Self.heartRateWindowsPerQuery, windows.count)
            let predicates = windows[start..<end].map { window in
                HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [.strictStartDate])
            }
            let samples = try await fetch(
                type: heartRateType,
                predicate: NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
            )
            points += samples.compactMap { sample -> HeartRatePoint? in
                guard let sample = sample as? HKQuantitySample else { return nil }
                return HeartRatePoint(date: sample.startDate, beatsPerMinute: sample.quantity.doubleValue(for: unit))
            }
        }
        return points
    }

    /// 心拍数を読む区間。血圧の日時の前後を古い順に並べ、重なる区間は 1 つにまとめる（同じ心拍数を二度読まないため）。
    nonisolated static func heartRateWindows(around dates: [Date]) -> [DateInterval] {
        var windows: [DateInterval] = []
        for date in dates.sorted() {
            // 終わりは「その時刻より前」になるので、ちょうど 2 分後の心拍数も入るように 1 秒広げる。
            let start = date.addingTimeInterval(-pulseTolerance)
            let end = date.addingTimeInterval(pulseTolerance + 1)
            if let last = windows.last, start <= last.end {
                windows[windows.count - 1] = DateInterval(start: last.start, end: end)
            } else {
                windows.append(DateInterval(start: start, end: end))
            }
        }
        return windows
    }

    /// それぞれの日時に、前後 2 分以内でいちばん近い心拍数を割り当てる（無ければ nil）。`dates` と同じ順で返す。
    /// 日時順に並べて二分探索するので、心拍数が多くても時間がかからない。
    nonisolated static func pulses(for dates: [Date], heartRates: [HeartRatePoint]) -> [Int?] {
        let sorted = heartRates.sorted { $0.date < $1.date }
        return dates.map { date in
            // `date` 以降で最初の心拍数の位置を探す。いちばん近いのは、それか 1 つ前。
            var low = 0
            var high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle].date < date {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            var nearest: HeartRatePoint?
            var nearestDistance = pulseTolerance
            for index in [low, low - 1] where sorted.indices.contains(index) {
                let distance = abs(sorted[index].date.timeIntervalSince(date))
                if distance < nearestDistance || (nearest == nil && distance == nearestDistance) {
                    nearest = sorted[index]
                    nearestDistance = distance
                }
            }
            return nearest.map { Int($0.beatsPerMinute.rounded()) }
        }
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

/// ヘルスケアのサンプルを消した結果（消せなかったときは投げる）。
enum HealthKitDeletion: Equatable, Sendable {
    /// このアプリのサンプルは残っていない
    case deleted
    /// 血圧は消したが、心拍数の書き込みの許可が無く、心拍数が残っている
    case heartRateRemains
}

/// 記録の書き出し・削除・取り込みで使うヘルスケアの操作。テストで差し替えるために切り出している。
@MainActor
protocol HealthKitAccess: AnyObject {
    var canWrite: Bool { get }
    func save(systolic: Int, diastolic: Int, pulse: Int?, date: Date) async throws -> String
    @discardableResult
    func delete(uuidString: String) async throws -> HealthKitDeletion
    func importReadings(since startDate: Date) async throws -> [HealthKitService.ImportedReading]
}

extension HealthKitService: HealthKitAccess {}
