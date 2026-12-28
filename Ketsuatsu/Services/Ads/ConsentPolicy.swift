import Foundation

/// 広告の同意と ATT（トラッキングの確認）の順番を決める（仕様書 1-5・1-14）。
///
/// 広告 SDK にも画面にも依存しない。実際に SDK や ATT を呼ぶのは `PrivacyConsentManager`。
/// - 同意画面で選んだ内容が無い・読めないときは、同意画面を出す。選ぶまで広告は始めない。
/// - どちらを選んでも、ATT が未決定なら必ず 1 回要求する。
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
    }

    enum Step: Equatable, Sendable {
        case applyPrivacySettings
        case requestTracking
        case startAds
    }

    /// 端末に保存した値から、選んだ内容を読む。無い・読めないときは nil（同意画面をもう一度出す）。
    static func storedChoice(_ rawValue: String?) -> Choice? {
        rawValue.flatMap(Choice.init(rawValue:))
    }

    static func needsConsentScreen(choice: Choice?) -> Bool { choice == nil }

    /// 選んだあと（選択済みなら起動時）に進める順番。ATT を出すかどうかは、選んだ内容では変わらない。
    static func steps(after choice: Choice, isTrackingUndetermined: Bool) -> [Step] {
        var steps: [Step] = [.applyPrivacySettings]
        if isTrackingUndetermined { steps.append(.requestTracking) }
        steps.append(.startAds)
        return steps
    }
}
