import Observation
import SwiftData

/// 記録の保存先（SwiftData のストア）を開き、開けたかどうかを持つ。
///
/// ストアを開けないとき（移行の失敗・空き容量の不足・ファイルの破損など）に、黙ってメモリ上のストアで
/// 動かすと、記録が保存できたように見えて終了時にすべて消える。既存の記録も 0 件に見える。
/// そのため、開けなかったときは `container` を nil にし、アプリ側で「記録を開けない」画面だけを出して
/// 記録の入力・計測の送信をさせない（仕様書 4-2・4-7）。**既存のストアのファイルは消さない。**
@MainActor
@Observable
final class DataStore {
    /// 画面に渡すコンテナ。開けなかったときは nil（代わりのコンテナは作らない）。
    private(set) var container: ModelContainer?
    /// 永続ストアを開けたか。
    var isPersistent: Bool { container != nil }
    /// 開けなかった理由（問い合わせのときに伝えてもらうための表示用）。
    private(set) var failureDescription: String?

    private let open: () throws -> ModelContainer

    /// - Parameter open: 永続ストアを開く処理（テストで失敗を再現するために差し替えられる）。
    init(open: @escaping () throws -> ModelContainer = { try ModelContainer(for: BPRecord.self) }) {
        self.open = open
        do {
            container = try open()
        } catch {
            failureDescription = error.localizedDescription
        }
    }

    /// もう一度開いてみる（空き容量を空けたあとなど）。開けたら通常の画面に戻る。
    func retry() {
        guard !isPersistent else { return }
        do {
            container = try open()
            failureDescription = nil
        } catch {
            failureDescription = error.localizedDescription
        }
    }
}
