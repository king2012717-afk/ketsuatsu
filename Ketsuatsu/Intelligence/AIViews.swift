import SwiftUI

// Apple Intelligence を使う画面の部品。`ManualAI.isAvailable` のときだけ出す（呼ぶ側で確かめる）。

/// AI が作ったものだと示す小さな印
struct AIBadge: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "apple.intelligence")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.brand)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.brand.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

/// AI に頼むボタン
struct AIActionButton: View {
    let title: String
    var isWorking = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "apple.intelligence")
                }
                Text(isWorking ? "考えています…" : title)
            }
            .font(.subheadline.weight(.semibold))
        }
        .disabled(isWorking)
    }
}
