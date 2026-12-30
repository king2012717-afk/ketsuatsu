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
            RecordService.requestReview = { ReviewPrompter.requestIfAppropriate(completedEntries: $0) }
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

    // MARK: - 評価のお願い（仕様書 2-20）

    /// まとめて記録で一部でも保存できなかったら、評価のお願いの判定をしない。すべて保存できたら 1 回だけ判定する。
    @MainActor
    func testReviewIsNotRequestedAfterPartialFailure() async throws {
        let context = try makeContext()
        let settings = AppSettings(defaults: defaults)
        var requests = 0
        RecordService.requestReview = { _ in requests += 1 }
        var remaining = 1
        RecordService.saveContext = { context in
            guard remaining > 0 else { throw SaveFailure() }
            remaining -= 1
            try context.save()
        }
        let entries: [(draft: BPDraft, reading: BPParseResult?)] = [(draft(120, 80), nil), (draft(121, 80), nil)]

        let partial = await RecordService.createBatch(from: entries, context: context, settings: settings)
        XCTAssertEqual(partial, [true, false])
        XCTAssertEqual(requests, 0)

        RecordService.saveContext = { try $0.save() }
        let all = await RecordService.createBatch(from: entries, context: context, settings: settings)
        XCTAssertEqual(all, [true, true])
        XCTAssertEqual(requests, 1)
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
        XCTAssertEqual(deleted, .deleted)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 0)
    }

    // MARK: - 保存できなかったとき（監査 F05fd8e0c4e・F81565ea467）

    @MainActor
    func testCreateReportsSaveFailure() async throws {
        let context = try makeContext()
        failSaving()

        let result = await RecordService.create(from: draft(128, 82), context: context, settings: AppSettings(defaults: defaults))

        XCTAssertEqual(result?.persisted, false)
        XCTAssertNil(result?.record)
    }

    /// 保存に失敗したあと、同じ入力でもう一度保存しても、記録は 1 件だけになる（監査 F56a91e8612）。
    @MainActor
    func testRetryingCreateAfterFailureStoresOneRecord() async throws {
        let context = try makeContext()
        let settings = AppSettings(defaults: defaults)
        failSaving()
        await RecordService.create(from: draft(128, 82), context: context, settings: settings)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 0, "保存できなかった記録は残さない")

        RecordService.saveContext = { try $0.save() }
        let retried = await RecordService.create(from: draft(128, 82), context: context, settings: settings)

        XCTAssertEqual(retried?.persisted, true)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 1)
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
        XCTAssertEqual(record.systolic, 130, "記録は変更前に戻す")
        XCTAssertEqual(record.diastolic, 85)

        RecordService.saveContext = { try $0.save() }
        let retried = await RecordService.update(record, with: draft(128, 82), context: context, settings: AppSettings(defaults: defaults))
        XCTAssertTrue(retried, "同じ入力でもう一度保存できる")
        XCTAssertEqual(record.systolic, 128)
    }

    @MainActor
    func testDeleteReportsSaveFailure() async throws {
        let context = try makeContext()
        let record = BPRecord(systolic: 130, diastolic: 85)
        context.insert(record)
        try context.save()
        failSaving()

        let deleted = await RecordService.delete(record, context: context)

        XCTAssertEqual(deleted, .notSaved)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 1, "削除を取り消し、記録を残す")
    }

    @MainActor
    func testDeleteAllReportsSaveFailure() async throws {
        let context = try makeContext()
        context.insert(BPRecord(systolic: 130, diastolic: 85))
        context.insert(BPRecord(systolic: 120, diastolic: 80))
        try context.save()
        failSaving()

        let deleted = await RecordService.deleteAll(context: context)

        XCTAssertEqual(deleted, .notSaved)
    }

    // MARK: - 写真（監査 Fb8bd13917a）

    /// 「写真も保存する」をオフにしたあとメモだけを直しても、残してあった写真は消えない。編集画面で消したときだけ消える。
    @MainActor
    func testEditingKeepsPhotoWhenPhotoSavingIsOff() async throws {
        let context = try makeContext()
        let settings = AppSettings(defaults: defaults)
        settings.savePhotoWithRecord = false
        let photo = Data([1, 2, 3])
        let record = BPRecord(systolic: 130, diastolic: 85, photoData: photo)
        context.insert(record)
        try context.save()

        var edited = BPDraft(record: record)
        edited.note = "散歩のあと"
        await RecordService.update(record, with: edited, context: context, settings: settings)
        XCTAssertEqual(record.note, "散歩のあと")
        XCTAssertEqual(record.photoData, photo)

        edited.photoData = nil
        await RecordService.update(record, with: edited, context: context, settings: settings)
        XCTAssertNil(record.photoData)
    }

    // MARK: - 脈拍の確認（監査 Fb3e2abf3a9）

    func testPulseOutOfRangeCannotBeSaved() {
        var entry = draft(120, 80)
        for pulse in [7, 700] {
            entry.pulse = pulse
            XCTAssertFalse(entry.isValid)
            XCTAssertEqual(entry.validationMessage, "脈拍の値を確認してください。")
        }
        entry.pulse = 70
        XCTAssertTrue(entry.isValid)
        entry.pulse = nil
        XCTAssertTrue(entry.isValid, "脈拍は空欄でも保存できる")
        XCTAssertNil(entry.validationMessage)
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
        XCTAssertNil(RecordService.DeleteOutcome.deleted.failureMessage(notSaved: .delete))
        XCTAssertEqual(RecordService.DeleteOutcome.notSaved.failureMessage(notSaved: .deleteAll), .deleteAll)
        XCTAssertEqual(RecordService.DeleteOutcome.healthKitSampleRemains.failureMessage(notSaved: .delete), .healthKitSampleRemains)
    }
}
