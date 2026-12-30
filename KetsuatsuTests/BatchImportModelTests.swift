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
        MainActor.assumeIsolated {
            RecordService.saveContext = { try $0.save() }
        }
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

    // MARK: - 一部だけ保存できたとき（監査 F02a6e11d15）

    private struct SaveFailure: Error {}

    /// 保存できなかった記録は選んだまま残り、もう一度保存するとその分だけが入る（保存済みの記録は二重にならない）。
    @MainActor
    func testRetrySavesOnlyUnsavedItems() async throws {
        let model = modelWithTwoValidItems()
        let context = try inMemoryContext()
        let settings = AppSettings(defaults: defaults)
        var remaining = 1
        RecordService.saveContext = { context in
            guard remaining > 0 else { throw SaveFailure() }
            remaining -= 1
            try context.save()
        }

        let first = await model.save(context: context, settings: settings)

        XCTAssertEqual(first, .init(selected: 2, saved: 1))
        XCTAssertFalse(model.hasSaved)
        XCTAssertEqual(model.items.map(\.isSaved), [true, false])
        XCTAssertEqual(model.selectedCount, 1)
        model.selectAll()
        XCTAssertEqual(model.selectedCount, 1, "保存済みの記録は選べない")

        RecordService.saveContext = { try $0.save() }
        let second = await model.save(context: context, settings: settings)

        XCTAssertEqual(second, .init(selected: 1, saved: 1))
        XCTAssertTrue(model.hasSaved)
        let systolics = try context.fetch(FetchDescriptor<BPRecord>()).map(\.systolic).sorted()
        XCTAssertEqual(systolics, [120, 121])
    }

    func testUnsavedCount() {
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 3, saved: 1).unsaved, 2)
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 3, saved: 3).unsaved, 0)
        XCTAssertEqual(BatchImportModel.SaveOutcome(selected: 0, saved: 0).unsaved, 0)
    }

    // MARK: - 画像を 1 枚ずつ読む（監査 F967aa42d39）

    /// 読み込みと読み取りの順番を記録する。
    @MainActor
    private final class Recorder {
        var events: [String] = []
        var loading = 0
        var maxLoading = 0
    }

    @MainActor
    private func trackedPhoto(_ number: Int, recorder: Recorder, capturedAt: Date? = nil) -> PickedPhoto {
        let image = smallImage()
        return PickedPhoto {
            await MainActor.run {
                recorder.loading += 1
                recorder.maxLoading = max(recorder.maxLoading, recorder.loading)
                recorder.events.append("読み込み\(number)")
            }
            await Task.yield()
            await MainActor.run { recorder.loading -= 1 }
            return LoadedPhoto(image: image, capturedAt: capturedAt)
        }
    }

    /// 1 枚目の読み取りが終わってから 2 枚目を読み込む。同時に読み込むのは 1 枚だけ。
    @MainActor
    func testLoadsAndRecognizesOnePhotoAtATime() async {
        let recorder = Recorder()
        var recognized = 0
        let model = BatchImportModel(
            photos: (1...3).map { trackedPhoto($0, recorder: recorder) },
            defaultArm: .unspecified,
            recognize: { _ in
                recognized += 1
                recorder.events.append("読み取り\(recognized)")
                return BPParseResult(systolic: 120, diastolic: 80, pulse: 60, confidence: 0.9)
            }
        )

        await model.analyze()

        XCTAssertEqual(recorder.events, ["読み込み1", "読み取り1", "読み込み2", "読み取り2", "読み込み3", "読み取り3"])
        XCTAssertEqual(recorder.maxLoading, 1)
        XCTAssertEqual(model.analyzedCount, 3)
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertTrue(model.items.allSatisfy { $0.photo == nil }, "読み終えた写真の読み込み方は手放す")
        XCTAssertTrue(model.items.allSatisfy { $0.thumbnail != nil && $0.draft.photoData != nil })
        XCTAssertEqual(model.selectedCount, 3)
    }

    /// 撮影日時は、読み込んだときに分かった値を測定日時に使う。
    @MainActor
    func testUsesCaptureDateFoundWhenLoading() async {
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let model = BatchImportModel(
            photos: [trackedPhoto(1, recorder: Recorder(), capturedAt: capturedAt)],
            defaultArm: .unspecified,
            recognize: { _ in nil }
        )

        await model.analyze()

        XCTAssertEqual(model.items[0].draft.measuredAt, capturedAt)
        XCTAssertEqual(model.items[0].capturedAt, capturedAt)
        XCTAssertEqual(model.items[0].draft.slot, MeasurementSlot.inferred(from: capturedAt))
    }

    /// 読み込めなかった写真は「読み取れなかった」として残り、解析は先へ進む（止まらない）。
    @MainActor
    func testPhotoThatCannotBeLoadedIsMarkedFailed() async {
        let model = BatchImportModel(
            photos: [PickedPhoto { nil }, PickedPhoto(image: smallImage(), capturedAt: nil)],
            defaultArm: .unspecified,
            recognize: { _ in BPParseResult(systolic: 120, diastolic: 80, confidence: 0.9) }
        )

        await model.analyze()

        XCTAssertFalse(model.isAnalyzing)
        XCTAssertEqual(model.failedCount, 1)
        XCTAssertEqual(model.selectedCount, 1)
        XCTAssertNil(model.items[0].thumbnail)
        XCTAssertTrue(model.items[0].failedToLoad)
        XCTAssertEqual(model.loadFailureCount, 1)
        XCTAssertNotNil(model.items[0].photo, "もう一度読み込めるように残す")
        XCTAssertNil(model.items[1].photo)
    }

    /// 読み込めなかった写真だけを、もう一度読み込める（監査 Fd2fa6a2bf9）。
    @MainActor
    func testReloadsOnlyFailedPhotos() async {
        let image = smallImage()
        let recorder = Recorder()
        let model = BatchImportModel(
            photos: [
                PickedPhoto { @MainActor in
                    recorder.events.append("1")
                    return recorder.events.count == 1 ? nil : LoadedPhoto(image: image, capturedAt: nil)
                },
                PickedPhoto { @MainActor in
                    recorder.events.append("2")
                    return LoadedPhoto(image: image, capturedAt: nil)
                },
            ],
            defaultArm: .unspecified,
            recognize: { _ in BPParseResult(systolic: 120, diastolic: 80, confidence: 0.9) }
        )
        await model.analyze()
        XCTAssertEqual(model.loadFailureCount, 1)

        model.prepareToReloadFailedPhotos()
        XCTAssertTrue(model.isAnalyzing)
        await model.analyze()

        XCTAssertEqual(recorder.events, ["1", "2", "1"])
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertEqual(model.loadFailureCount, 0)
        XCTAssertNotNil(model.items[0].thumbnail)
        XCTAssertEqual(model.selectedCount, 2)
    }

    /// 画面を閉じたら（Task のキャンセル）、残りの写真は読み込まない（監査 F7613528434）。
    @MainActor
    func testStopsWhenCancelled() async {
        let recorder = Recorder()
        var task: Task<Void, Never>?
        let model = BatchImportModel(
            photos: (1...3).map { trackedPhoto($0, recorder: recorder) },
            defaultArm: .unspecified,
            recognize: { _ in
                recorder.events.append("読み取り")
                task?.cancel()
                return BPParseResult(systolic: 120, diastolic: 80, confidence: 0.9)
            }
        )

        task = Task { await model.analyze() }
        await task?.value

        XCTAssertEqual(recorder.events, ["読み込み1", "読み取り"])
        XCTAssertEqual(model.analyzedCount, 1)
        XCTAssertEqual(model.loadFailureCount, 0, "読み込んでいない写真を失敗にしない")
    }

    /// 画像のデータから、全体をデコードせずに指定の大きさまで縮める。
    func testDownsamplesImageData() throws {
        let large = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            return format
        }()).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let data = try XCTUnwrap(large.jpegData(compressionQuality: 0.8))

        let small = try XCTUnwrap(ImageProcessing.downsampledImage(from: data, maxPixelSize: 100))

        XCTAssertEqual(max(small.size.width * small.scale, small.size.height * small.scale), 100, accuracy: 1)
        XCTAssertNil(ImageProcessing.downsampledImage(from: Data([0, 1, 2]), maxPixelSize: 100))
    }
}
