import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// マニュアルへの質問に合う説明を、端末内の Apple Intelligence に選ばせる入口（仕様書 2-25・2-15）。
///
/// 質問は端末の中だけで使い、外に送らず、保存も計測もしない。
/// 渡す文の組み立てと、返ってきたものの確かめは `ManualAnswerPolicy`、流れは `ManualAnswerer`。
enum ManualAI {
    /// この端末・設定では使えない
    struct UnavailableError: Error {}

    /// AI の部分を出してよいか。iOS 26 以上・対応端末・Apple Intelligence がオン・日本語に対応、のときだけ。
    /// モデルのダウンロード中などで変わるので、画面を出すたびに確かめる
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            return model.isAvailable && model.supportsLocale(Locale(identifier: "ja_JP"))
        }
        #endif
        return false
    }

    /// - Returns: 返事。合う説明も近い説明も無いときは nil
    static func answer(question: String, sections: [ManualFeed.Section]) async throws -> ManualReply? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), isAvailable {
            return try await ManualAnswerer.answer(question: question, sections: sections, model: ManualAppleModel())
        }
        #endif
        throw UnavailableError()
    }

    /// 失敗したときに画面に出す文。やり直しても答えられない失敗なら nil（近い説明か「見つかりませんでした」を出す）
    static func failureMessage(for error: Error) -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let generationError = error as? LanguageModelSession.GenerationError {
            switch generationError {
            case .exceededContextWindowSize, .guardrailViolation, .refusal, .decodingFailure:
                return nil
            case .rateLimited, .concurrentRequests:
                return "混み合っています。少し待ってからお試しください。"
            case .assetsUnavailable:
                return "Apple Intelligence の準備ができていません。しばらくしてからお試しください。"
            case .unsupportedLanguageOrLocale:
                return "この言語では Apple Intelligence を使えません。"
            default:
                break
            }
        }
        #endif
        if error is UnavailableError {
            return "この端末では Apple Intelligence を使えません。設定で Apple Intelligence がオンになっているか確かめてください。"
        }
        return "説明を選べませんでした。もう一度お試しください。"
    }
}

#if canImport(FoundationModels)

@available(iOS 26.0, *)
@Generable
struct GeneratedManualSelection {
    @Guide(description: "質問の答えが書いてありそうな節の id。合う順に最大3つ。無ければ空", .maximumCount(3))
    var ids: [String]
}

@available(iOS 26.0, *)
struct ManualAppleModel: ManualLanguageModel {
    /// 決まった答えがある仕事なので、毎回いちばん確からしい言葉を選ばせ、答えのばらつきを無くす。
    /// 同じ言葉をくり返して止まらなくなることがあるので、長さも決めておく
    private let selectionOptions = Self.options(maximumTokens: 200)

    /// 毎回いちばん確かな言葉を選ばせ、長さにも上限を置く。
    /// `samplingMode` は iOS 26 から使える（Xcode 27 の SDK で、非推奨の `sampling` に代わったもの）
    private static func options(maximumTokens: Int) -> GenerationOptions {
        var options = GenerationOptions()
        options.samplingMode = .greedy
        options.maximumResponseTokens = maximumTokens
        return options
    }

    func selectSectionIDs(instructions: String, prompt: String) async throws -> [String] {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt, generating: GeneratedManualSelection.self, options: selectionOptions)
            .content.ids
    }
}

#endif
