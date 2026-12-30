import Foundation

/// 広告 SDK の返事を待っている間の状態（バナーの読み込みと、SDK の初期化で使う。仕様書 1-10）。
///
/// 同時に進めるのは 1 件まで。SDK が成功も失敗も返さないときは、`timeout` 秒で待つのをやめて失敗として扱う。
struct AdLoadState: Equatable, Sendable {
    /// 返事を待つ上限（秒）。
    static let timeout: TimeInterval = 60

    private enum Phase: Equatable, Sendable {
        case idle
        case loading
        /// 待つのをやめた（再試行の扱いは済んでいる）
        case timedOut
    }

    private var phase: Phase = .idle
    /// 何回目に始めたものか。前の回の時間切れが、次の回を止めないようにする。
    private var generation = 0

    var isLoading: Bool { phase == .loading }

    /// 始めてよければ、その回の番号を返す。進行中なら nil。
    mutating func begin() -> Int? {
        guard !isLoading else { return nil }
        phase = .loading
        generation += 1
        return generation
    }

    mutating func succeed() {
        phase = .idle
    }

    /// 失敗の通知を受けたとき。再試行へ進むなら true。
    /// 時間切れのあとに遅れて届いた失敗は、すでに再試行の扱いが済んでいるので数えない。
    mutating func fail() -> Bool {
        guard phase != .timedOut else { return false }
        phase = .idle
        return true
    }

    /// 待つ上限の時間が来たとき。その回がまだ進行中なら待つのをやめ、true（失敗として扱う）を返す。
    mutating func expire(_ generation: Int) -> Bool {
        guard isLoading, generation == self.generation else { return false }
        phase = .timedOut
        return true
    }
}
