import Foundation

/// 「プライバシー設定 → ATT → 選んだ内容の保存 → 広告 SDK の初期化」を順に進める（仕様書 1-5・1-14）。
///
/// SDK・ATT・画面の状態は外から渡す（単体テストで順番を確かめるため）。次に何をするかは `ConsentPolicy` が決める。
@MainActor
struct ConsentFlow {
    var applyPrivacySettings: () -> Void
    /// ATT がいま未決定か。要求の戻り値ではなく、毎回いまの状態を見る。
    var isTrackingUndetermined: () -> Bool
    var isAppActive: () -> Bool
    var waitUntilActive: () async -> Void
    var requestTracking: () async -> Void
    /// ATT を出し直す前に少し待つ。
    var pauseBeforeRetry: () async -> Void
    /// 選んだ内容を保存する（同意画面が閉じる）。ATT が決まらなくても必ず呼び、アプリを使えるようにする。
    var saveChoice: () -> Void
    var startAds: () -> Void

    func run() async {
        applyPrivacySettings()
        let isSettled = await settleTracking()
        saveChoice()
        if isSettled { startAds() }
    }

    /// ATT が決まれば true。未決定のまま止めるときは false（次に前面へ戻ったときに、最初からやり直す）。
    private func settleTracking() async -> Bool {
        var requestCount = 0
        while true {
            switch nextAction(requestCount) {
            case .settled:
                return true
            case .stopUntilNextForeground:
                return false
            case .waitForForeground:
                await waitUntilActive()
                if Task.isCancelled { return false }
            case .request:
                await requestTracking()
                requestCount += 1
                if nextAction(requestCount) == .request { await pauseBeforeRetry() }
            }
        }
    }

    private func nextAction(_ requestCount: Int) -> ConsentPolicy.TrackingAction {
        ConsentPolicy.trackingAction(
            isUndetermined: isTrackingUndetermined(),
            isAppActive: isAppActive(),
            requestCount: requestCount
        )
    }
}
