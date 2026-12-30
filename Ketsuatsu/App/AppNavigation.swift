import Observation

/// 画面の外（通知のタップなど）から、表示するタブを切り替えるための窓口。
@MainActor
@Observable
final class AppNavigation {
    static let shared = AppNavigation()

    /// ホームを開く要求の回数。値が変わったら `RootView` がホームへ切り替える。
    private(set) var homeRequest = 0

    func showHome() {
        homeRequest += 1
    }

    /// 「使い方・よくある質問」を開いている数。
    private var openManualCount = 0

    /// 「使い方・よくある質問」を開いているか。開いている間は、上部のバナーを作らない（仕様書 1-7）。
    var isManualOpen: Bool { openManualCount > 0 }

    func manualDidOpen() {
        openManualCount += 1
    }

    func manualDidClose() {
        openManualCount = max(0, openManualCount - 1)
    }
}
