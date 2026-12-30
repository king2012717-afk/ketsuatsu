import Combine
import Foundation

/// 「AI に質問する」の進みぐあい。質問も答えも、画面を閉じれば消える（保存しない）
@MainActor
final class ManualAssistant: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working
        case answered(ManualAnswer)
        case notFound
        case failed(String)
    }

    typealias Answerer = (_ question: String, _ sections: [ManualFeed.Section]) async throws -> ManualAnswer?

    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    private let answerer: Answerer

    init(answerer: @escaping Answerer) {
        self.answerer = answerer
    }

    func ask(_ input: String, sections: [ManualFeed.Section]) {
        guard phase != .working, ManualAnswerPolicy.question(from: input) != nil else { return }
        phase = .working
        task = Task { [weak self, answerer] in
            let result: Phase
            do {
                result = try await answerer(input, sections).map(Phase.answered) ?? .notFound
            } catch {
                result = ManualAI.failureMessage(for: error).map(Phase.failed) ?? .notFound
            }
            // 待っている間に言葉が変わった・画面を閉じたときは、前の質問の答えを出さない
            guard !Task.isCancelled else { return }
            self?.phase = result
        }
    }

    /// 言葉が変わった・画面を閉じたとき
    func reset() {
        task?.cancel()
        task = nil
        if phase != .idle { phase = .idle }
    }
}
