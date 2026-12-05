import Foundation

/// SwiftUI の更新処理（`.task` の最初の部分や `.onAppear`）から抜けてから、広告 SDK を呼ぶ。
/// 抜けずに呼ぶと、iOS 26 以降で起動中に固まることがある（仕様書 1-13）。
///
/// メインキューの次の順番まで待つので、いま実行中の画面更新が終わってから続きが動く。
/// `Task.yield()` は抜けられる保証が無いので使わない。
@MainActor
func leaveSwiftUIUpdate() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.async {
            continuation.resume()
        }
    }
}
