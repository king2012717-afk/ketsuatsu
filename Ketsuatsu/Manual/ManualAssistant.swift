import Combine
import Foundation

/// 「AI に質問する」の進みぐあい。質問も答えも、画面を閉じれば消える（保存しない）
@MainActor
final class ManualAssistant: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working
        case answered(ManualAnswer)
        /// 答えは作れなかったが、近い説明がある
        case nearby([ManualFeed.Section])
        case notFound
        case failed(String)
    }

    typealias Answerer = (_ question: String, _ sections: [ManualFeed.Section]) async throws -> ManualReply?

    /// 待つ時間の上限（秒）。ふつうは3〜7秒で返る。まれに1分以上返らないことがあった（2026-12-31 のシミュレーターの確認）
    nonisolated static let defaultTimeLimit: TimeInterval = 20

    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private let timeLimit: TimeInterval
    private let answerer: Answerer

    init(timeLimit: TimeInterval = ManualAssistant.defaultTimeLimit, answerer: @escaping Answerer) {
        self.timeLimit = timeLimit
        self.answerer = answerer
    }

    func ask(_ input: String, sections: [ManualFeed.Section]) {
        guard phase != .working, let question = ManualAnswerPolicy.question(from: input) else { return }
        phase = .working
        task = Task { [weak self, answerer] in
            let result: Phase
            do {
                switch try await answerer(input, sections) {
                case .answered(let answer): result = .answered(answer)
                case .nearby(let sections): result = .nearby(sections)
                case nil: result = .notFound
                }
            } catch {
                result = Self.phase(for: ManualAI.failureMessage(for: error), question: question, sections: sections)
            }
            // 待っている間に言葉が変わった・画面を閉じた・時間切れになったときは、前の質問の答えを出さない
            guard !Task.isCancelled else { return }
            self?.finish(result)
        }
        timer = Task { [weak self, timeLimit] in
            try? await Task.sleep(nanoseconds: UInt64(timeLimit * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // 止めても返ってこないモデルを待たないよう、先に画面を進める
            self?.task?.cancel()
            let near = ManualSearch.search(question, in: sections)
            self?.finish(near.isEmpty ? .failed("時間がかかっています。もう一度お試しください。") : .nearby(near))
        }
    }

    /// 言葉が変わった・画面を閉じたとき
    func reset() {
        task?.cancel()
        finish(.idle)
    }

    private func finish(_ result: Phase) {
        timer?.cancel()
        timer = nil
        task = nil
        if phase != result { phase = result }
    }

    /// 失敗したとき。やり直しても答えられない失敗（message が nil）なら、「言葉で探す」で見つかる説明を出す
    private static func phase(for message: String?, question: String, sections: [ManualFeed.Section]) -> Phase {
        if let message { return .failed(message) }
        let near = ManualSearch.search(question, in: sections)
        return near.isEmpty ? .notFound : .nearby(near)
    }
}
