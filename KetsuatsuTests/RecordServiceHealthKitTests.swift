import SwiftData
import XCTest
@testable import Ketsuatsu

/// ヘルスケアへの書き出しの UUID を、保存・削除の失敗があっても二重に書き出さない形で扱うこと。
final class RecordServiceHealthKitTests: XCTestCase {

    /// ヘルスケアの代わり。書き出し・削除の回数と、削除を失敗させるかを持つ。
    @MainActor
    private final class FakeHealthKit: HealthKitAccess {
        struct DeleteFailure: Error {}

        var canWrite = true
        var failsDelete = false
        var readings: [HealthKitService.ImportedReading] = []
        private(set) var saved: [String] = []
        private(set) var deleted: [String] = []
        private var next = 0

        func save(systolic: Int, diastolic: Int, pulse: Int?, date: Date) async throws -> String {
            next += 1
            let uuid = "sample-\(next)"
            saved.append(uuid)
            return uuid
        }

        func delete(uuidString: String) async throws {
            if failsDelete { throw DeleteFailure() }
            deleted.append(uuidString)
        }

        func importReadings(since startDate: Date) async throws -> [HealthKitService.ImportedReading] { readings }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "record-service-healthkit-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        MainActor.assumeIsolated {
            RecordService.healthKit = HealthKitService.shared
            RecordService.saveContext = { try $0.save() }
        }
        super.tearDown()
    }

    @MainActor
    private func setUpService() throws -> (ModelContainer, FakeHealthKit, AppSettings) {
        let container = try ModelContainer(
            for: BPRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let fake = FakeHealthKit()
        RecordService.healthKit = fake
        let settings = AppSettings(defaults: defaults)
        settings.healthKitSyncEnabled = true
        return (container, fake, settings)
    }

    private func draft(_ systolic: Int, _ diastolic: Int) -> BPDraft {
        var draft = BPDraft(measuredAt: Date(timeIntervalSince1970: 1_800_000_000))
        draft.systolic = systolic
        draft.diastolic = diastolic
        return draft
    }

    /// 書き出した UUID が端末に保存され、別のコンテキスト（＝次の起動）から読める（監査 F4424760821）。
    @MainActor
    func testCreatePersistsHealthKitUUID() async throws {
        let (container, fake, settings) = try setUpService()

        let result = await RecordService.create(from: draft(128, 82), context: ModelContext(container), settings: settings)

        XCTAssertEqual(result?.persisted, true)
        XCTAssertEqual(fake.saved, ["sample-1"])
        let reloaded = try ModelContext(container).fetch(FetchDescriptor<BPRecord>())
        XCTAssertEqual(reloaded.map(\.healthKitUUID), ["sample-1"])
    }

    /// 保存済みの UUID がある記録は、「ヘルスケアへ書き出す」でもう一度書き出さない。
    @MainActor
    func testPendingExportSkipsRecordsAlreadyExported() async throws {
        let (container, fake, settings) = try setUpService()
        await RecordService.create(from: draft(128, 82), context: ModelContext(container), settings: settings)

        let exported = await RecordService.exportPendingToHealthKit(context: ModelContext(container), settings: settings)

        XCTAssertEqual(exported, .init(exported: 0, failed: 0))
        XCTAssertEqual(fake.saved.count, 1)
    }

    /// 編集では古いサンプルを消してから書き直し、新しい UUID を保存する。
    @MainActor
    func testUpdateReplacesSampleAndPersistsNewUUID() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        let created = await RecordService.create(from: draft(130, 85), context: context, settings: settings)
        let record = try XCTUnwrap(created?.record)

        let updated = await RecordService.update(record, with: draft(128, 82), context: context, settings: settings)

        XCTAssertTrue(updated)
        XCTAssertEqual(fake.deleted, ["sample-1"])
        XCTAssertEqual(fake.saved, ["sample-1", "sample-2"])
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<BPRecord>()).map(\.healthKitUUID), ["sample-2"])
    }

    /// 古いサンプルを消せなかったときは UUID を残し、新しいサンプルを書かない（ヘルスケアに 2 件並ばない。監査 F81ae12118e）。
    @MainActor
    func testUpdateKeepsUUIDWhenDeletingOldSampleFails() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        let created = await RecordService.create(from: draft(130, 85), context: context, settings: settings)
        let record = try XCTUnwrap(created?.record)
        fake.failsDelete = true

        let updated = await RecordService.update(record, with: draft(128, 82), context: context, settings: settings)

        XCTAssertTrue(updated, "記録そのものの保存はできている")
        XCTAssertEqual(record.healthKitUUID, "sample-1")
        XCTAssertEqual(fake.saved, ["sample-1"], "新しいサンプルは書かない")

        // 次に編集したとき、消せれば書き直す。
        fake.failsDelete = false
        await RecordService.update(record, with: draft(126, 80), context: context, settings: settings)
        XCTAssertEqual(fake.deleted, ["sample-1"])
        XCTAssertEqual(record.healthKitUUID, "sample-2")
    }

    private struct SaveFailure: Error {}

    /// `allowed` 回だけ保存に成功し、そのあとは失敗させる。
    @MainActor
    private func failSaving(after allowed: Int = 0) {
        var remaining = allowed
        RecordService.saveContext = { context in
            guard remaining > 0 else { throw SaveFailure() }
            remaining -= 1
            try context.save()
        }
    }

    // MARK: - まとめて書き出す（監査 F8bab58737b）

    /// 書き出したことを端末に保存できなければ、成功に数えず、書いたサンプルも消す。次に書き出しても二重にならない。
    @MainActor
    func testPendingExportUndoesSampleWhenUUIDCannotBeSaved() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        for systolic in [120, 130, 140] {
            context.insert(BPRecord(measuredAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(systolic)), systolic: systolic, diastolic: 80))
        }
        try context.save()
        failSaving(after: 1)

        let first = await RecordService.exportPendingToHealthKit(context: context, settings: settings)

        XCTAssertEqual(first, .init(exported: 1, failed: 2))
        XCTAssertEqual(fake.saved, ["sample-1", "sample-2"], "保存できなくなったら、そこで止める")
        XCTAssertEqual(fake.deleted, ["sample-2"])

        RecordService.saveContext = { try $0.save() }
        let second = await RecordService.exportPendingToHealthKit(context: context, settings: settings)

        XCTAssertEqual(second, .init(exported: 2, failed: 0))
        XCTAssertEqual(fake.saved.count - fake.deleted.count, 3, "ヘルスケアに残るのは記録と同じ 3 件")
    }

    /// 書き込みが許可されていなければ、書き出せなかった件数として返す。
    @MainActor
    func testPendingExportWithoutPermissionReportsFailure() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        context.insert(BPRecord(systolic: 120, diastolic: 80))
        try context.save()
        fake.canWrite = false

        let summary = await RecordService.exportPendingToHealthKit(context: context, settings: settings)

        XCTAssertEqual(summary, .init(exported: 0, failed: 1))
    }

    // MARK: - 端末に保存できないときは、ヘルスケアに触らない（監査 F81ae12118e）

    @MainActor
    func testFailedDeleteKeepsHealthKitSample() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        let created = await RecordService.create(from: draft(130, 85), context: context, settings: settings)
        let record = try XCTUnwrap(created?.record)
        failSaving()

        let deleted = await RecordService.delete(record, context: context)
        let deletedAll = await RecordService.deleteAll(context: context)

        XCTAssertEqual(deleted, .notSaved)
        XCTAssertEqual(deletedAll, .notSaved)
        XCTAssertTrue(fake.deleted.isEmpty)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<BPRecord>()).map(\.healthKitUUID), ["sample-1"])
    }

    @MainActor
    func testDeleteRemovesHealthKitSampleAfterSaving() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        let created = await RecordService.create(from: draft(130, 85), context: context, settings: settings)

        let deleted = await RecordService.delete(try XCTUnwrap(created?.record), context: context)

        XCTAssertEqual(deleted, .deleted)
        XCTAssertEqual(fake.deleted, ["sample-1"])
    }

    /// 端末の削除はできたがヘルスケアを消せなかったことを、呼び出し側へ返す。
    @MainActor
    func testDeleteReportsRemainingHealthKitSample() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        await RecordService.create(from: draft(130, 85), context: context, settings: settings)
        fake.failsDelete = true

        let deleted = await RecordService.deleteAll(context: context)

        XCTAssertEqual(deleted, .healthKitSampleRemains)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 0)
    }

    /// 追加・編集を端末に保存できなければ、書き出しも書き直しもしない。
    @MainActor
    func testFailedCreateAndUpdateDoNotTouchHealthKit() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        let created = await RecordService.create(from: draft(130, 85), context: context, settings: settings)
        let record = try XCTUnwrap(created?.record)
        failSaving()

        await RecordService.create(from: draft(110, 70), context: context, settings: settings)
        let updated = await RecordService.update(record, with: draft(128, 82), context: context, settings: settings)

        XCTAssertFalse(updated)
        XCTAssertEqual(fake.saved, ["sample-1"])
        XCTAssertTrue(fake.deleted.isEmpty)
        XCTAssertEqual(record.healthKitUUID, "sample-1")
    }

    // MARK: - 取り込み（監査 F3033de5d1a）

    /// 保存できなければ件数を返さずに投げ、取り込みを取り消す。もう一度取り込めば 1 件ずつ入る。
    @MainActor
    func testImportThrowsWhenItCannotBeSaved() async throws {
        let (container, fake, settings) = try setUpService()
        let context = ModelContext(container)
        fake.readings = (0..<2).map { index in
            .init(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 3600), systolic: 120 + index, diastolic: 80, pulse: 60)
        }
        failSaving()

        do {
            _ = try await RecordService.importFromHealthKit(context: context, since: .distantPast, settings: settings)
            XCTFail("保存できないのに成功を返した")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("空き容量"))
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 0)

        RecordService.saveContext = { try $0.save() }
        let summary = try await RecordService.importFromHealthKit(context: context, since: .distantPast, settings: settings)

        XCTAssertEqual(summary, .init(imported: 2, skipped: 0))
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<BPRecord>()), 2)
    }

    /// ヘルスケア連携が無効なら、書き出しも UUID の保存もしない。
    @MainActor
    func testNoExportWhenSyncDisabled() async throws {
        let (container, fake, settings) = try setUpService()
        settings.healthKitSyncEnabled = false

        await RecordService.create(from: draft(128, 82), context: ModelContext(container), settings: settings)

        XCTAssertTrue(fake.saved.isEmpty)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<BPRecord>()).map(\.healthKitUUID), [nil])
    }
}
