import SwiftData
import XCTest
@testable import Ketsuatsu

/// ヘルスケアへの書き出しの UUID を、保存・削除の失敗があっても二重に書き出さない形で扱うこと。
final class RecordServiceHealthKitTests: XCTestCase {

    /// ヘルスケアの代わり。書き出し・削除の回数と、削除を失敗させるかを持つ。
    @MainActor
    private final class FakeHealthKit: HealthKitWriting {
        struct DeleteFailure: Error {}

        var canWrite = true
        var failsDelete = false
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

        XCTAssertEqual(exported, 0)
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
