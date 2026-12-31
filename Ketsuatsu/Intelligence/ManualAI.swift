import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// マニュアルへの質問に、端末内の Apple Intelligence で答える入口（仕様書 2-25・2-15）。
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

    /// - Returns: 返事。答えも近い説明も無いときは nil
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
        return "答えを作れませんでした。もう一度お試しください。"
    }
}

#if canImport(FoundationModels)

@available(iOS 26.0, *)
@Generable(description: "質問の答えが書いてありそうな節")
struct GeneratedManualSelection {
    @Guide(description: "節の一覧にある id。合う順に最大3つ。合う節が無ければ空", .maximumCount(3))
    var sectionIDs: [String]
}

@available(iOS 26.0, *)
@Generable(description: "渡された説明だけを使った、質問への答え")
struct GeneratedManualAnswer {
    // 上から順に作られる。根拠を選び、答えを書いてから、答えられたかを決めさせる
    @Guide(description: "答えに使った説明の id。答えられなければ空", .maximumCount(3))
    var sectionIDs: [String]

    @Guide(description: "質問への答え。200文字以内の日本語。説明に書いてあることだけを使う。答えられなければ空")
    var answer: String

    @Guide(description: "渡された説明だけで答えられるなら true。書いていなければ false")
    var isAnswered: Bool
}

@available(iOS 26.0, *)
struct ManualAppleModel: ManualLanguageModel {
    /// 決まった答えがある仕事なので、毎回いちばん確からしい言葉を選ばせ、答えのばらつきを無くす。
    /// 同じ言葉をくり返して止まらなくなることがあるので、長さも決めておく
    private let selectionOptions = Self.options(maximumTokens: 200)
    private let answerOptions = Self.options(maximumTokens: 800)

    /// 毎回いちばん確かな言葉を選ばせ、長さにも上限を置く。
    /// `samplingMode` は iOS 26 から使える（Xcode 27 の SDK で、非推奨の `sampling` に代わったもの）
    private static func options(maximumTokens: Int) -> GenerationOptions {
        var options = GenerationOptions()
        options.samplingMode = .greedy
        options.maximumResponseTokens = maximumTokens
        return options
    }

    // 段階ごとに新しいセッションにして、前の段階の文で一度に扱える量を使わないようにする

    func selectSectionIDs(instructions: String, prompt: String) async throws -> [String] {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt, generating: GeneratedManualSelection.self, options: selectionOptions)
            .content.sectionIDs
    }

    func answer(instructions: String, prompt: String) async throws -> ManualRawAnswer {
        let session = LanguageModelSession(instructions: instructions)
        let content = try await session.respond(to: prompt, generating: GeneratedManualAnswer.self, options: answerOptions)
            .content
        return ManualRawAnswer(isAnswered: content.isAnswered, text: content.answer, sectionIDs: content.sectionIDs)
    }
}

#endif
