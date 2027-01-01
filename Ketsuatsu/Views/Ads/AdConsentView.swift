import SwiftUI

/// 広告の案内。初回起動時（アップデート後の初回を含む）に一度だけ出す（仕様書 1-5・1-14）。
/// ボタンは「次へ」だけにし、ATT の前に「許可する」などのボタンで進ませない（Guideline 5.1.1(iv)）。広告の種類は ATT の答えで決める。
struct AdConsentView: View {
    @Environment(PrivacyConsentManager.self) private var consent
    @State private var isContinuing = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    AppMarkView(size: 64)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 32)

                    Text("広告の表示について")
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("うちの血圧記録は、無料でお使いいただけるよう、画面の上部に広告を表示しています。")
                        Text("広告を興味に合わせるかどうかは、iOS のトラッキングの許可に合わせます。許可しない場合も、アプリの機能はすべて使えます。")
                        Label {
                            Text("記録した血圧・脈拍・メモなどの健康情報が、広告に使われることはありません。")
                        } icon: {
                            Image(systemName: "lock.shield.fill")
                                .foregroundStyle(Theme.brand)
                        }
                        if TrackingNotice.isUndetermined {
                            Text("このあと iOS の確認画面が表示されます。")
                                .fontWeight(.semibold)
                        }
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
            }

            VStack(spacing: 12) {
                Button {
                    Task {
                        guard !isContinuing else { return }
                        isContinuing = true
                        await consent.select(.afterTracking(authorized: await TrackingNotice.requestAuthorization()))
                        isContinuing = false
                    }
                } label: {
                    Text("次へ")
                }
                .buttonStyle(.brand)

                Text("広告の種類は、あとから 設定 →「広告」で変えられます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(isContinuing || consent.isProcessing)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .background(Theme.pageBackground)
        .interactiveDismissDisabled()
    }
}
