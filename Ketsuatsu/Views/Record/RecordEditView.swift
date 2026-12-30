import SwiftData
import SwiftUI
import UIKit

/// 記録の新規作成・編集フォーム。写真から読み取った場合はその結果も表示する。
struct RecordEditView: View {
    enum Mode {
        case create(BPDraft)
        case edit(BPRecord)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppSettings.self) private var settings

    private let mode: Mode
    private let ocrResult: BPParseResult?
    private let recognizedLines: [String]

    @State private var draft: BPDraft
    @State private var showsDeleteConfirmation = false
    @FocusState private var focus: RecordFormSections.Field?
    @State private var showsRecognizedText = false
    @State private var isSaving = false
    /// 端末に保存できなかったときに出す知らせ。保存の失敗では、入力した内容を残してこの画面に戻る。
    @State private var saveFailure: SaveFailureMessage?

    init(mode: Mode, ocrResult: BPParseResult? = nil, recognizedLines: [String] = []) {
        self.mode = mode
        self.ocrResult = ocrResult
        self.recognizedLines = recognizedLines
        switch mode {
        case .create(let draft):
            _draft = State(initialValue: draft)
        case .edit(let record):
            // 削除した直後（ヘルスケアのサンプルを消している間）にも、親の画面の更新でここが呼ばれる。
            // 消えた記録の値を読むと落ちることがあるので、読まない。
            _draft = State(initialValue: record.isGone ? BPDraft() : BPDraft(record: record))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let ocrResult {
                    ocrSection(ocrResult)
                }
                RecordFormSections(draft: $draft, standard: settings.standard, focus: $focus)
                if let photoData = draft.photoData, let image = UIImage(data: photoData) {
                    photoSection(image)
                }
                if isEditing {
                    deleteSection
                }
            }
            .numberPadToolbar(focus: $focus)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isEditing ? "記録を編集" : "血圧を記録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!draft.isValid || isSaving)
                        .fontWeight(.semibold)
                }
            }
            .confirmationDialog("この記録を削除しますか？", isPresented: $showsDeleteConfirmation, titleVisibility: .visible) {
                Button("削除", role: .destructive, action: delete)
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("削除すると元に戻せません。")
            }
            // 端末に保存できなかったときは、黙って閉じずに知らせる（仕様書 4-2）。
            .alert(
                saveFailure?.title ?? "",
                isPresented: Binding(get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } }),
                presenting: saveFailure
            ) { failure in
                switch failure {
                case .create, .edit:
                    Button("もう一度保存") { save(afterAlert: true) }
                    Button("入力に戻る", role: .cancel) {}
                default:
                    Button("OK") { dismiss() }
                }
            } message: { failure in
                Text(failure.message)
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    // MARK: - セクション

    @ViewBuilder
    private func ocrSection(_ result: BPParseResult) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: result.hasBloodPressure ? "text.viewfinder" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(result.hasBloodPressure ? Theme.brand : Theme.categoryHigh)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.hasBloodPressure ? "写真から読み取りました" : "うまく読み取れませんでした")
                        .font(.subheadline.weight(.semibold))
                    Text(result.hasBloodPressure
                         ? "\(result.explanation)（確度 \(AppFormatter.percent(result.confidence))）"
                         : "お手数ですが手で入力してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if result.confidence < 0.85 && result.hasBloodPressure {
                Label("値が正しいか確認してください。", systemImage: "eye")
                    .font(.caption)
                    .foregroundStyle(Theme.categoryHigh)
            }

            if !recognizedLines.isEmpty {
                DisclosureGroup("読み取った文字を見る", isExpanded: $showsRecognizedText) {
                    Text(recognizedLines.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .font(.caption)
            }
        }
    }

    private func photoSection(_ image: UIImage) -> some View {
        Section("読み取りに使った写真") {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: Theme.photoCornerRadius))
            Button(role: .destructive) {
                draft.photoData = nil
            } label: {
                Label("写真を削除", systemImage: "trash")
            }
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showsDeleteConfirmation = true
            } label: {
                Label("この記録を削除", systemImage: "trash")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    // MARK: - 操作

    /// - Parameter afterAlert: 知らせの「もう一度保存」から呼んだか。知らせが閉じる途中で次の知らせを出すと
    ///   表示されないので、閉じるのを待ってから保存する（仕様書 2-23）。
    private func save(afterAlert: Bool = false) {
        guard draft.isValid, !isSaving else { return }
        isSaving = true
        Task {
            if afterAlert { try? await Task.sleep(for: SaveFailureMessage.alertDismissalDelay) }
            let failure = await saveDraft()
            // 保存できたら isSaving は true のままにする。画面が閉じる途中の連打で、同じ記録を 2 件作らないため（監査 Fd30c16fcca）。
            if let failure {
                isSaving = false
                saveFailure = failure
            } else {
                dismiss()
            }
        }
    }

    /// 入力した内容を保存する。保存できなかったときは、出す知らせを返す。
    private func saveDraft() async -> SaveFailureMessage? {
        switch mode {
        case .create:
            let result = await RecordService.create(from: draft, reading: ocrResult, context: modelContext, settings: settings)
            return result?.persisted == true ? nil : .create
        case .edit(let record):
            let saved = await RecordService.update(record, with: draft, context: modelContext, settings: settings)
            return saved ? nil : .edit
        }
    }

    private func delete() {
        guard case .edit(let record) = mode, !isSaving else { return }
        isSaving = true
        Task {
            // 削除のあとは、知らせを出したときも必ず画面を閉じるので、isSaving は true のままにする（監査 Fd30c16fcca）。
            let outcome = await RecordService.delete(record, context: modelContext)
            if let failure = outcome.failureMessage(notSaved: .delete) {
                saveFailure = failure
            } else {
                dismiss()
            }
        }
    }
}
