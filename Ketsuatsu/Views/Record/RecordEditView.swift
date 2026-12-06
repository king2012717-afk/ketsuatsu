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
    /// 端末に保存できなかったときに出す知らせ。OK で画面を閉じる。
    @State private var saveFailure: SaveFailureMessage?

    init(mode: Mode, ocrResult: BPParseResult? = nil, recognizedLines: [String] = []) {
        self.mode = mode
        self.ocrResult = ocrResult
        self.recognizedLines = recognizedLines
        switch mode {
        case .create(let draft):
            _draft = State(initialValue: draft)
        case .edit(let record):
            _draft = State(initialValue: BPDraft(record: record))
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
                    Button("保存", action: save)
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
            ) { _ in
                Button("OK") { dismiss() }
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

    private func save() {
        guard draft.isValid, !isSaving else { return }
        isSaving = true
        Task {
            switch mode {
            case .create:
                let result = await RecordService.create(from: draft, reading: ocrResult, context: modelContext, settings: settings)
                if let result, !result.persisted {
                    isSaving = false
                    saveFailure = .create
                    return
                }
            case .edit(let record):
                let saved = await RecordService.update(record, with: draft, context: modelContext, settings: settings)
                if !saved {
                    isSaving = false
                    saveFailure = .edit
                    return
                }
            }
            isSaving = false
            dismiss()
        }
    }

    private func delete() {
        guard case .edit(let record) = mode else { return }
        Task {
            if await RecordService.delete(record, context: modelContext) {
                dismiss()
            } else {
                saveFailure = .delete
            }
        }
    }
}
