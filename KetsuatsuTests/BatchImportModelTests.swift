import SwiftData
import UIKit
import XCTest
@testable import Ketsuatsu

final class BatchImportModelTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "batch-import-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func smallImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func validDraft(_ systolic: Int, _ diastolic: Int) -> BPDraft {
        var draft = BPDraft(measuredAt: Date(timeIntervalSince1970: 1_800_000_000))
        draft.systolic = systolic
        draft.diastolic = diastolic
        draft.source = .photo
        return draft
    }

    /// 写真 2 枚ぶんの、保存できる状態のモデル。
    @MainActor
    private func modelWithTwoValidItems() -> BatchImportModel {
        let model = BatchImportModel(
            photos: [PickedPhoto(image: smallImage(), capturedAt: nil), PickedPhoto(image: smallImage(), capturedAt: nil)],
            defaultArm: .unspecified
        )
        for (index, item) in model.items.enumerated() {
            model.update(validDraft(120 + index, 80), for: item.id)
        }
        return model
    }

    @MainActor
    private func inMemoryContext() throws -> ModelContext {
        ModelContext(try ModelContainer(for: BPRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }

    // MARK: - 連打（監査 F54000b077c）

    /// 保存は 1 回だけ。2 回目は nil で何もせず、「保存できなかった」と誤って数えない。
    @MainActor
    func testSecondSaveDoesNothing() async throws {
        let model = modelWithTwoValidItems()
        let context = try inMemoryContext()
        let settings = AppSettings(defaults: defaults)

        let first = await model.save(context: context, settings: settings)
        let second = await model.save(context: context, settings: settings)

        XCTAssertEqual(first, .init(selected: 2, saved: 2))
        XCTAssertEqual(first?.unsaved, 0)
        XCTAssertNil(second)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 2, "二重に保存しない")
        XCTAssertTrue(model.hasSaved)
    }

    /// 同時に 2 回呼ばれても（ボタンの連打）、保存されるのは 1 回ぶんだけ。
    @MainActor
    func testConcurrentSavesStoreOnce() async throws {
        let model = modelWithTwoValidItems()
        let context = try inMemoryContext()
        let settings = AppSettings(defaults: defaults)

        async let first = model.save(context: context, settings: settings)
        async let second = model.save(context: context, settings: settings)
        let outcomes = await [first, second]

        XCTAssertEqual(outcomes.compactMap { $0 }.count, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BPRecord>()), 2)
    }

    func testUnsavedCount() {
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 3, saved: 1).unsaved, 2)
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 3, saved: 3).unsaved, 0)
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 0, saved: 0).unsaved, 0)
    }
}
