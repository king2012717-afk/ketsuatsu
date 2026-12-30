import Foundation
import Observation
import SwiftData
import UIKit

/// 複数の写真をまとめて読み取り、確認してから一括保存するための状態。
///
/// 写真は 1 枚ずつ順番に解析する（Vision は重いので同時に走らせない）。
/// 解析が終わった写真から一覧に反映されるので、待っている間も内容を確認できる。
@MainActor
@Observable
final class BatchImportModel {

    struct Item: Identifiable {
        let id = UUID()
        /// 写真の読み込み方。画像そのものは持たず、読み取る直前に 1 枚ずつ読み込む。
        /// 読み込めたら手放す。読み込めなかったときは、もう一度読み込めるように残す。
        var photo: PickedPhoto?
        var thumbnail: UIImage?
        var draft: BPDraft
        var result: BPParseResult?
        /// 一括保存の対象にするか。
        var isIncluded = false
        var isAnalyzed = false
        /// 写真そのものを読み込めなかったか（iCloud にしかない写真をオフラインで選んだときなど）。
        var failedToLoad = false
        /// 端末に保存済みか（一部だけ保存できたときに、もう一度保存しても二重にしないため）。
        var isSaved = false

        var capturedAt: Date? { draft.usesPhotoCaptureDate ? draft.measuredAt : nil }
        var canSave: Bool { draft.isValid && !isSaved }
        /// 写真を読み込めず、値も手で入れていない（もう一度読み込む対象）。
        var needsReload: Bool { failedToLoad && !draft.isValid }
    }

    private(set) var items: [Item]
    private(set) var analyzedCount = 0
    private(set) var isSaving = false
    /// 選んだ記録をすべて保存し終えたか。そのあとは保存しない（連打で同じ記録を二重に保存しないため）。
    private(set) var hasSaved = false
    private var isRunningAnalysis = false

    private let defaultArm: MeasurementArm
    /// 1 枚の画像を読み取る処理。テストで差し替えられる。
    private let recognize: (UIImage) async -> BPParseResult?

    init(
        photos: [PickedPhoto],
        defaultArm: MeasurementArm,
        recognize: @escaping (UIImage) async -> BPParseResult? = { try? await BPImageRecognizer.recognize(image: $0).result }
    ) {
        self.defaultArm = defaultArm
        self.recognize = recognize
        self.items = photos.map { photo in
            var draft = BPDraft(measuredAt: Date(), arm: defaultArm)
            draft.source = .photo
            return Item(photo: photo, draft: draft)
        }
    }

    var totalCount: Int { items.count }
    var isAnalyzing: Bool { analyzedCount < items.count }
    var progress: Double { totalCount == 0 ? 1 : Double(analyzedCount) / Double(totalCount) }

    var selectedCount: Int { items.filter { $0.isIncluded && $0.canSave }.count }
    var failedCount: Int { items.filter { $0.isAnalyzed && !$0.draft.isValid }.count }
    /// 写真を読み込めなかった枚数（手で値を入れたものを除く）。
    var loadFailureCount: Int { items.filter(\.needsReload).count }

    // MARK: - 解析

    /// 写真を 1 枚ずつ「読み込む → 読み取る → 手放す」。同時に持つ大きな画像は 1 枚だけ（監査 F967aa42d39）。
    /// 画面が閉じられたら（Task がキャンセルされたら）、残りの写真は読み込まない（監査 F7613528434）。
    func analyze() async {
        // 二重に走らせない（同じ写真の読み込み方を、片方が手放したあとで読もうとしないため）。
        guard !isRunningAnalysis else { return }
        isRunningAnalysis = true
        defer { isRunningAnalysis = false }

        for index in items.indices where !items[index].isAnalyzed {
            guard !Task.isCancelled else { return }
            let photo = items[index].photo
            let loaded = await photo?.load()
            // 読み込みの途中で閉じられたときは「読み込めなかった」にしない。
            guard !Task.isCancelled else { return }

            var draft = items[index].draft
            items[index].failedToLoad = loaded == nil
            if let loaded {
                // 読み込めたら読み込み方を手放す（写真ライブラリの参照を持ち続けないため）。
                items[index].photo = nil
                // 撮影日時が取れた写真は、その日時を測定日時として使う。
                if let capturedAt = loaded.capturedAt {
                    draft.measuredAt = capturedAt
                    draft.slot = MeasurementSlot.inferred(from: capturedAt)
                    draft.usesPhotoCaptureDate = true
                }
                items[index].thumbnail = ImageProcessing.thumbnail(from: loaded.image)
                draft.photoData = ImageProcessing.jpegData(from: loaded.image)
                let result = await recognize(loaded.image)
                if let result {
                    draft.systolic = result.systolic
                    draft.diastolic = result.diastolic
                    draft.pulse = result.pulse
                }
                items[index].result = result
            }

            items[index].draft = draft
            items[index].isAnalyzed = true
            items[index].isIncluded = draft.isValid
            analyzedCount += 1
        }
    }

    /// 読み込めなかった写真を、もう一度読み込む対象に戻す。このあと `analyze()` を呼ぶ。
    func prepareToReloadFailedPhotos() {
        guard !isAnalyzing, !isSaving else { return }
        for index in items.indices where items[index].needsReload {
            items[index].failedToLoad = false
            items[index].isAnalyzed = false
            analyzedCount -= 1
        }
    }

    // MARK: - 編集

    func update(_ draft: BPDraft, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard !items[index].isSaved else { return }
        items[index].draft = draft
        if draft.isValid {
            items[index].isIncluded = true
        }
    }

    func setIncluded(_ isIncluded: Bool, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard !isIncluded || items[index].canSave else { return }
        items[index].isIncluded = isIncluded
    }

    func toggleIncluded(for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        setIncluded(!items[index].isIncluded, for: id)
    }

    func selectAll() {
        for index in items.indices where items[index].canSave {
            items[index].isIncluded = true
        }
    }

    func deselectAll() {
        for index in items.indices {
            items[index].isIncluded = false
        }
    }

    // MARK: - 保存

    /// まとめて記録の保存の結果。
    struct SaveOutcome: Equatable {
        /// 保存しようとした件数（選ばれていた件数）
        var selected: Int
        /// 端末に保存できた件数
        var saved: Int
        /// 保存できなかった件数（0 なら画面を閉じてよい）
        var unsaved: Int { max(0, selected - saved) }
    }

    /// 選ばれている記録をまとめて保存する。
    /// - Returns: 選んだ件数と保存できた件数。保存中・保存済みのとき（連打の 2 回目以降）は nil で、何もしない。
    ///   保存できなかった記録は選んだまま残り、もう一度呼ぶとその分だけを保存する（監査 F02a6e11d15）。
    @discardableResult
    func save(context: ModelContext, settings: AppSettings) async -> SaveOutcome? {
        guard !isSaving, !hasSaved else { return nil }
        isSaving = true
        defer { isSaving = false }

        let selected = items.filter { $0.isIncluded && $0.canSave }
        let persisted = await RecordService.createBatch(
            from: selected.map { (draft: $0.draft, reading: $0.result) },
            context: context,
            settings: settings
        )
        for (item, isPersisted) in zip(selected, persisted) where isPersisted {
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { continue }
            items[index].isSaved = true
            items[index].isIncluded = false
        }
        let outcome = SaveOutcome(selected: selected.count, saved: persisted.filter { $0 }.count)
        hasSaved = outcome.unsaved == 0
        return outcome
    }
}
