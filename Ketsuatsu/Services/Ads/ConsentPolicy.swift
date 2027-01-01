import Foundation

/// 広告の同意と ATT（トラッキングの確認）の順番を決める（仕様書 1-5・1-14）。
///
/// 広告 SDK にも画面にも依存しない。順に進めるのは `ConsentFlow`、実際に SDK や ATT を呼ぶのは `PrivacyConsentManager`。
/// - 同意画面で選んだ内容が無い・読めないときは、同意画面を出す。選ぶまで広告は始めない。
/// - どちらを選んでも、ATT が未決定なら必ず要求する。未決定のままなら広告は始めない。
enum ConsentPolicy {

    enum Choice: String, CaseIterable, Sendable {
        /// 興味に合わせた広告を表示する
        case personalized
        /// 興味に合わせない広告にする
        case nonPersonalized

        /// LevelPlay の GDPR の設定に渡す値（同意したか）。
        var gdprConsent: Bool { self == .personalized }
        /// LevelPlay の CCPA の設定に渡す値（個人情報の販売・共有を拒否するか）。
        var ccpaOptOut: Bool { self == .nonPersonalized }

        /// 初回の案内のあと、ATT の答えから決める選択。許可されたときだけ、興味に合わせた広告にする（Guideline 5.1.1(iv)）。
        static func afterTracking(authorized: Bool) -> Choice {
            authorized ? .personalized : .nonPersonalized
        }
    }

    /// ATT について、次にすること。
    enum TrackingAction: Equatable, Sendable {
        /// 決まっている（許可・拒否・制限）。広告 SDK の初期化へ進む
        case settled
        /// 前面に戻るまで待つ（前面にいないと iOS は確認画面を出さない）
        case waitForForeground
        /// ATT を要求する
        case request
        /// 今回はここで止める。広告 SDK は初期化せず、次に前面へ戻ったときに最初からやり直す
        case stopUntilNextForeground
    }

    /// 1 回の流れで ATT を要求してよい回数（最初の 1 回と、出し直しの 1 回）。
    static let maximumTrackingRequests = 2

    /// 端末に保存した値から、選んだ内容を読む。無い・読めないときは nil（同意画面をもう一度出す）。
    static func storedChoice(_ rawValue: String?) -> Choice? {
        rawValue.flatMap(Choice.init(rawValue:))
    }

    static func needsConsentScreen(choice: Choice?) -> Bool { choice == nil }

    /// ATT が未決定の間は、広告 SDK の初期化へ進まない。
    ///
    /// 要求しても、途中で前面でなくなるなどして、画面が出ずに未決定のまま戻ることがある。
    /// そのときは前面にいる間に 1 回だけ出し直し、それでも未決定なら次に前面へ戻るまで止める。
    /// 同意画面で選んだ内容は受け取らない（どちらを選んでも同じように要求する）。
    static func trackingAction(isUndetermined: Bool, isAppActive: Bool, requestCount: Int) -> TrackingAction {
        guard isUndetermined else { return .settled }
        guard requestCount < maximumTrackingRequests else { return .stopUntilNextForeground }
        if isAppActive { return .request }
        return requestCount == 0 ? .waitForForeground : .stopUntilNextForeground
    }
}
