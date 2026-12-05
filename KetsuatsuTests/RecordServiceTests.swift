import SwiftData
import XCTest
@testable import Ketsuatsu

/// 記録の保存・更新・削除で、端末への保存の失敗を握りつぶさず呼び出し側へ返すこと（仕様書 4-2）。
final class RecordServiceTests: XCTestCase {

    private struct SaveFailure: Error {}

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "record-service-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        MainActor.assumeIsolated {
            RecordService.saveContext = { try $0.save() }
        }
        super.tearDown()
    }

    @MainActor
    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: BPRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func draft(_ systolic: Int, _ diastolic: Int) -> BPDraft {
        var draft = BPDraft(measuredAt: Date(timeIntervalSince1970: 1_800_000_000))
        draft.systolic = systolic
        draft.diastolic = diastolic
        return draft
    }

    @MainActor
    private func failSaving() {
        RecordService.saveContext = { _ in throw SaveFailure() }
    }

    // MARK: - 保存できたとき

    @MainActor
    func testUpdateAndDeleteReportSuccess() async throws {
        let context = try makeContext()
        let settings = AppSettings(defaults: defaults)
        let record = BPRecord(systolic: 130, diastolic: 85)
        context.insert(record)
        try context.save()

        let updated = await RecordService.update(record, with: draft(128, 82), context: context, settings: settings)
        XCTAssertTrue(updated)
        XCTAssertEqual(record.systolic, 128)

        let deleted = await RecordService.delete(record, context: context)
        XCTAssertTrue(deleted)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 0)
    }

    // MARK: - 保存できなかったとき（監査 F05fd8e0c4e・F81565ea467）

    @MainActor
    func testCreateReportsSaveFailure() async throws {
        let context = try makeContext()
        failSaving()

        let result = await RecordService.create(from: draft(128, 82), context: context, settings: AppSettings(defaults: defaults))

        XCTAssertEqual(result?.persisted, false)
    }

    /// 編集の保存に失敗したら false を返す（画面は黙って閉じず、知らせを出す）。
    @MainActor
    func testUpdateReportsSaveFailure() async throws {
        let context = try makeContext()
        let record = BPRecord(systolic: 130, diastolic: 85)
        context.insert(record)
        try context.save()
        failSaving()

        let updated = await RecordService.update(record, with: draft(128, 82), context: context, settings: AppSettings(defaults: defaults))

        XCTAssertFalse(updated)
    }

    @MainActor
    func testDeleteReportsSaveFailure() async throws {
        let context = try makeContext()
        let record = BPRecord(systolic: 130, diastolic: 85)
        context.insert(record)
        try context.save()
        failSaving()

        let deleted = await RecordService.delete(record, context: context)

        XCTAssertFalse(deleted)
    }

    @MainActor
    func testDeleteAllReportsSaveFailure() async throws {
        let context = try makeContext()
        context.insert(BPRecord(systolic: 130, diastolic: 85))
        context.insert(BPRecord(systolic: 120, diastolic: 80))
        try context.save()
        failSaving()

        let deleted = await RecordService.deleteAll(context: context)

        XCTAssertFalse(deleted)
    }

    /// 値が足りない下書きは、保存したことにしない。
    @MainActor
    func testUpdateWithIncompleteDraftReportsFailure() async throws {
        let context = try makeContext()
        let record = BPRecord(systolic: 130, diastolic: 85)
        context.insert(record)
        var incomplete = BPDraft()
        incomplete.systolic = 120

        let updated = await RecordService.update(record, with: incomplete, context: context, settings: AppSettings(defaults: defaults))

        XCTAssertFalse(updated)
        XCTAssertEqual(record.systolic, 130)
    }

    // MARK: - 知らせの文面

    func testSaveFailureMessages() {
        XCTAssertEqual(SaveFailureMessage.edit.title, "変更を保存できませんでした")
        XCTAssertEqual(SaveFailureMessage.delete.title, "削除を保存できませんでした")
        XCTAssertTrue(SaveFailureMessage.batch(unsavedCount: 3).message.hasPrefix("3 件を"))
        for failure in [SaveFailureMessage.create, .edit, .delete, .deleteAll, .batch(unsavedCount: 1)] {
            XCTAssertTrue(failure.message.contains("空き容量"), failure.title)
        }
    }
}
