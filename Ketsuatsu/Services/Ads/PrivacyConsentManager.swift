import AppTrackingTransparency
import Foundation
import IronSource
import Observation
import UIKit

/// 広告の同意と ATT（トラッキングの確認）を管理し、終わってから広告 SDK を起動する（仕様書 1-5）。
///
/// 順序は「同意画面での選択 → LevelPlay のプライバシー設定 → ATT → SDK 初期化」。判断は `ConsentPolicy` が行う。
/// - ATT は同意画面でどちらを選んでも、未決定なら必ず出す（2026-09-22 美術館の審査差し戻しの再発防止）。
///   パーソナライズするかどうかは LevelPlay 側の同意設定で決まるので、
///   「興味に合わせない」を選んだ人が ATT で許可しても、広告はパーソナライズされない。
/// - ATT は前面にいるときに要求する。未決定のまま戻ったら 1 回だけ出し直し、それでも未決定なら広告 SDK を起動せず、
///   次に前面へ戻ったときに ATT からやり直す。その間もアプリの機能はすべて使える。
/// - 選択と ATT が済むまで広告 SDK を起動せず、バナーも作らない。
/// - SDK を呼ぶ入口（同意画面で選んだとき・前面に戻ったとき・設定で選び直したとき）では、どれも最初に
///   `leaveSwiftUIUpdate()` で SwiftUI の更新処理から抜けてから SDK を呼ぶ（仕様書 1-13）。
@MainActor
@Observable
final class PrivacyConsentManager {

    typealias Choice = ConsentPolicy.Choice

    static let shared = PrivacyConsentManager()

    private static let choiceKey = "ads.consent.choice.v1"

    /// 同意画面で選んだ内容。まだ選んでいなければ nil。
    private(set) var choice: Choice?

    /// 同意と ATT の確認が終わり、広告を読み込んでよい状態か。
    private(set) var canRequestAds = false

    /// 同意画面での選択、または起動時の再開の処理中か（二重に進めないため）。
    private(set) var isProcessing = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.choice = ConsentPolicy.storedChoice(defaults.string(forKey: Self.choiceKey))
    }

    /// 同意画面を出す必要があるか。
    var needsConsent: Bool { ConsentPolicy.needsConsentScreen(choice: choice) }

    /// 同意画面で選んだとき。ATT は同意画面を閉じる前に出す（画面の切り替え中だと表示されないことがあるため）。
    func select(_ choice: Choice) async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        await leaveSwiftUIUpdate()
        await proceed(with: choice)
    }

    /// アプリが前面に出たときに呼ぶ。同意済みなら、ATT（未決定のときだけ）→ SDK 初期化へ進む。
    /// 前回 ATT が未決定のまま止まっていたときも、ここから ATT をやり直す。
    func resumeIfConsented() async {
        // 前面に戻ったとき（起動直後を含む）は、SwiftUI の画面更新の途中で呼ばれる。先に抜けてから SDK を呼ぶ。
        await leaveSwiftUIUpdate()
        if canRequestAds {
            // 同意と ATT は済んでいる。SDK の初期化に失敗していたときだけ、ここで再初期化を試す（仕様書 1-10）。
            LevelPlayBannerController.shared.retryIfInitializationFailed()
            return
        }
        guard let choice, !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        await proceed(with: choice)
    }

    /// 設定画面で選び直したとき。SDK の起動後でも反映できる GDPR／CCPA の設定だけを更新する。
    /// 画面のスイッチの表示はすぐに変え、SDK への反映は SwiftUI の更新処理から抜けてから行う（仕様書 1-13）。
    func change(to choice: Choice) {
        self.choice = choice
        defaults.set(choice.rawValue, forKey: Self.choiceKey)
        Task { @MainActor [weak self] in
            await leaveSwiftUIUpdate()
            // 待っている間にもう一度選び直されていたら、最後の選択だけを反映する。
            guard let self, self.choice == choice else { return }
            self.applyPrivacySettings(for: choice, beforeInitialization: false)
        }
    }

    // MARK: - 内部

    private func proceed(with choice: Choice) async {
        await ConsentFlow(
            applyPrivacySettings: { self.applyPrivacySettings(for: choice, beforeInitialization: true) },
            isTrackingUndetermined: { ATTrackingManager.trackingAuthorizationStatus == .notDetermined },
            isAppActive: { UIApplication.shared.applicationState == .active },
            waitUntilActive: Self.waitUntilActive,
            requestTracking: { _ = await ATTrackingManager.requestTrackingAuthorization() },
            pauseBeforeRetry: { try? await Task.sleep(for: .seconds(1)) },
            saveChoice: { self.saveIfNeeded(choice) },
            startAds: { self.startAds() }
        ).run()
    }

    /// アプリが前面に戻るまで待つ。
    private static func waitUntilActive() async {
        while UIApplication.shared.applicationState != .active {
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
        }
    }

    /// 同意画面で選んだ内容を保存する。ATT のあとに呼ぶ（保存すると同意画面が閉じるため）。
    /// 選択済みで再開したときは、待っている間に設定で選び直された内容を上書きしない。
    private func saveIfNeeded(_ choice: Choice) {
        guard self.choice == nil else { return }
        self.choice = choice
        defaults.set(choice.rawValue, forKey: Self.choiceKey)
    }

    private func applyPrivacySettings(for choice: Choice, beforeInitialization: Bool) {
        if beforeInitialization {
            // 子ども向けのアプリではない。COPPA の設定は SDK の初期化前にしか効かない。
            LPMPrivacySettings.setCOPPA(false)
        }
        LPMPrivacySettings.setGDPRConsent(choice.gdprConsent)
        // 「興味に合わせない」を選んだ人は、個人情報の販売・共有を拒否したものとして扱う。
        LPMPrivacySettings.setCCPA(choice.ccpaOptOut)
    }

    private func startAds() {
        canRequestAds = true
        LevelPlayBannerController.shared.start()
    }
}

/// 初回の案内（「次へ」だけの画面）から出す、iOS のトラッキングの確認（ATT）。
///
/// ATT の前に「許可する」などのボタンで進ませると、Guideline 5.1.1(iv) で差し戻される（2026-12 うちの簿記2級・3級）。
/// そのため案内のボタンは「次へ」だけにし、広告の種類は ATT の答えで決める。あとから設定で変えられる。
@MainActor
enum TrackingNotice {
    /// まだ答えていないか（このあと iOS の確認画面が出るか）
    static var isUndetermined: Bool { ATTrackingManager.trackingAuthorizationStatus == .notDetermined }

    /// 未決定なら ATT を出し、許可されているかを返す。案内の画面を出したまま呼ぶ（閉じる途中だと表示されないことがある）。
    /// 表示されずに未決定のまま戻ったときは false。そのときは、このあとの流れがもう一度 ATT を要求する。
    static func requestAuthorization() async -> Bool {
        if isUndetermined {
            _ = await ATTrackingManager.requestTrackingAuthorization()
        }
        return ATTrackingManager.trackingAuthorizationStatus == .authorized
    }
}
