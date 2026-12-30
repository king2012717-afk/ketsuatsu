import Foundation

/// AI が作った答えと、根拠にした節。根拠が1つも無い答えは作れない（`ManualAnswerPolicy.answer`）
struct ManualAnswer: Equatable {
    let text: String
    /// 1〜3件
    let sections: [ManualFeed.Section]
}

/// AI が返したままの答え。確かめるまで画面に出さない
struct ManualRawAnswer: Equatable {
    var isAnswered: Bool
    var text: String
    var sectionIDs: [String]
}

/// マニュアルへの質問に使う言語モデル。テストでは偽物に差し替える
protocol ManualLanguageModel {
    /// 1段階目：節の一覧から、質問に合う節の id を選ぶ
    func selectSectionIDs(instructions: String, prompt: String) async throws -> [String]
    /// 2段階目：渡した節の本文だけで答える
    func answer(instructions: String, prompt: String) async throws -> ManualRawAnswer
}

/// マニュアルへの質問の2段階の流れ（仕様書 2-25）
enum ManualAnswerer {
    /// - Returns: 答え。マニュアルから答えられないときは nil
    static func answer(question input: String, sections: [ManualFeed.Section],
                       model: some ManualLanguageModel) async throws -> ManualAnswer? {
        guard let question = ManualAnswerPolicy.question(from: input) else { return nil }
        let ids = try await model.selectSectionIDs(
            instructions: ManualAnswerPolicy.selectionInstructions,
            prompt: ManualAnswerPolicy.selectionPrompt(question: question, sections: sections))
        let candidates = ManualAnswerPolicy.existingSections(ids: ids, in: sections)
        guard !candidates.isEmpty else { return nil }
        try Task.checkCancellation()

        let raw = try await model.answer(
            instructions: ManualAnswerPolicy.answerInstructions,
            prompt: ManualAnswerPolicy.answerPrompt(question: question, sections: candidates))
        return ManualAnswerPolicy.answer(from: raw, candidates: candidates)
    }
}

/// マニュアルへの質問で、AI に渡す文を組み立て、返ってきたものを確かめる（仕様書 2-25）。
///
/// AI の出力はそのまま信じない。節の id は実在するものだけを使い、渡した本文に無い画面の名前・数字・URL が
/// 混ざった答えは出さない。健康の判断や助言も出さない。Foundation だけに依存し、単体テストできる。
enum ManualAnswerPolicy {
    static let maximumSections = 3
    /// 質問の長さの上限（文字）
    static let maximumQuestionLength = 200
    /// 1段階目に渡す節の一覧の上限（文字）。超えるなら、よくある言い方を減らす
    static let maximumCatalogLength = 1_500
    /// 2段階目に渡す本文の合計の上限（文字）。端末内のモデルが一度に扱える量（約4,000トークン）に収める
    static let maximumBodyLength = 2_000

    // MARK: - 送る前

    /// AI に渡す質問。空白・記号・数字・語尾だけなど、意味の無い入力なら nil（AI を動かさない）
    static func question(from input: String) -> String? {
        guard let needle = ManualSearch.needle(for: input), needle.contains(where: \.isLetter) else { return nil }
        // 「ああああ」のような同じ字のくり返し
        if needle.count > 1, Set(needle).count == 1 { return nil }
        let line = input.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return String(line.prefix(maximumQuestionLength))
    }

    static let selectionInstructions = """
        あなたは血圧の記録アプリ「うちの血圧記録」の使い方の案内係です。
        節の一覧から、質問の答えが書いてありそうな節を、合う順に最大3つ選び、その id を返してください。
        id は一覧にあるものを、そのまま書いてください。合う節が無ければ、何も選ばないでください。
        アプリの使い方と関係のない質問では、何も選ばないでください。
        血圧の値の良し悪し・病気・治療・薬についての質問でも、何も選ばないでください。
        """

    static func selectionPrompt(question: String, sections: [ManualFeed.Section]) -> String {
        """
        節の一覧（id｜見出し｜よくある言い方）:
        \(catalog(of: sections))

        質問: \(question)
        """
    }

    /// 全部の節の短い一覧。本文は入れない。長すぎるときも節は落とさず、よくある言い方を減らす
    static func catalog(of sections: [ManualFeed.Section]) -> String {
        func lines(phrases count: Int) -> String {
            sections.map { section in
                ([section.id, section.title] + [section.phrases.prefix(count).joined(separator: "、")])
                    .filter { !$0.isEmpty }.joined(separator: "｜")
            }.joined(separator: "\n")
        }
        for count in [6, 3, 1] {
            let text = lines(phrases: count)
            if text.count <= maximumCatalogLength { return text }
        }
        return lines(phrases: 0)
    }

    static let answerInstructions = """
        あなたは血圧の記録アプリ「うちの血圧記録」の使い方の案内係です。
        渡された説明に書いてあることだけを使って、質問に日本語で短く答えてください。
        説明に書いていない操作・画面の名前・数字・理由は書かないでください。推測もしないでください。
        ボタンや画面の名前は、説明のとおりに「」で囲んで書いてください。
        答えに使った説明の id を、必ず返してください。
        血圧の値の良し悪し・病気・治療・薬については、答えないでください。
        説明だけでは答えられないときは、答えられないとし、答えと id は空にしてください。
        """

    static func answerPrompt(question: String, sections: [ManualFeed.Section]) -> String {
        var remaining = maximumBodyLength
        var parts: [String] = []
        for (index, section) in sections.enumerated() {
            // 短い節で余った分は、後ろの節に回す
            let body = shortened(section.body, to: remaining / (sections.count - index))
            remaining -= body.count
            parts.append("id: \(section.id)\n見出し: \(section.title)\n\(body)")
        }
        return "説明:\n" + parts.joined(separator: "\n\n") + "\n\n質問: \(question)"
    }

    /// 長い本文は、手順の途中で切れないように行の区切りで切る
    private static func shortened(_ body: String, to limit: Int) -> String {
        guard body.count > limit else { return body }
        let head = body.prefix(limit)
        guard let lineEnd = head.lastIndex(of: "\n") else { return String(head) }
        return String(head[..<lineEnd])
    }

    // MARK: - 返ってきたあと

    /// AI が返した id のうち、実在する節だけを、重なりを除いて最大3件
    static func existingSections(ids: [String], in sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        var result: [ManualFeed.Section] = []
        for raw in ids {
            // 「[start]」「id: start」のように、余計な字が付いて返ることがある
            let id = raw.replacingOccurrences(of: #"^\s*id\s*[:：]"#, with: "",
                                              options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r　「」『』[]（）()\"'`｜|,、。"))
            guard let section = sections.first(where: { $0.id == id }),
                  !result.contains(where: { $0.id == id }) else { continue }
            result.append(section)
            if result.count == maximumSections { break }
        }
        return result
    }

    /// 画面に出してよい答えだけを返す。次のどれかなら nil。
    /// - 答えられないと言っている・空
    /// - 根拠の節が、渡した節の中に1つも無い
    /// - 根拠の節に無い画面の名前（「」の中）・数字・URL・英字の名前が入っている
    /// - 根拠の節に無い、体や病気についての言葉が入っている
    static func answer(from raw: ManualRawAnswer, candidates: [ManualFeed.Section]) -> ManualAnswer? {
        let text = raw.text.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.isAnswered, ManualSearch.normalized(text).contains(where: \.isLetter),
              !refusals.contains(where: text.contains) else { return nil }
        let sources = existingSections(ids: raw.sectionIDs, in: candidates)
        guard !sources.isEmpty, isGrounded(text, in: sources) else { return nil }
        return ManualAnswer(text: text, sections: sources)
    }

    /// 「答えられる」としながら、答えられないと書いてくることがある
    private static let refusals = [
        "書かれていません", "書かれていない", "書いてありません", "記載されていません", "記載されていない",
        "記載がありません", "記載はありません", "載っていません", "情報がありません", "情報はありません",
        "お答えできません", "答えられません",
    ]

    static func isGrounded(_ text: String, in sections: [ManualFeed.Section]) -> Bool {
        let source = sections.map { $0.title + "\n" + $0.body }.joined(separator: "\n")
        let comparable = comparable(source)
        let names = matches(of: "[「『]([^「」『』]+)[」』]", in: text).map(Self.comparable)
        guard names.allSatisfy({ $0.isEmpty || comparable.contains($0) }) else { return false }

        let knownNumbers = Set(numbers(in: source))
        guard numbers(in: text).allSatisfy(knownNumbers.contains) else { return false }

        // 「」で囲まない英字の名前（ほかのアプリ・機器・サイト）
        let knownWords = Set(latinWords(in: source)).union(commonWords)
        guard latinWords(in: text).allSatisfy(knownWords.contains) else { return false }

        // このアプリは診断も助言もしない。AI が書き足した体の話を止める
        guard medicalWords.allSatisfy({ !text.contains($0) || source.contains($0) }) else { return false }

        return matches(of: #"(https?://[A-Za-z0-9./_?=&%#-]+)"#, in: text).allSatisfy(source.contains)
    }

    /// 端末やアプリを指すだけの、根拠に無くてもよい英字
    private static let commonWords: Set<String> = ["app", "iphone", "ios"]

    private static let medicalWords = [
        "病院", "受診", "医師", "医者", "主治医", "診断", "治療", "症状", "病気", "薬", "高血圧", "低血圧",
        "正常", "異常", "危険", "減塩", "塩分", "食事", "運動", "睡眠", "安静",
        "医療", "体調", "高い", "高め", "高すぎ", "低い", "低め", "低すぎ",
    ]

    private static func latinWords(in text: String) -> [String] {
        matches(of: "([A-Za-z]{2,})", in: text.precomposedStringWithCompatibilityMapping).map { $0.lowercased() }
    }

    private static func comparable(_ text: String) -> String {
        String(ManualSearch.normalized(text).map(ManualSearch.folded))
    }

    /// 文の中の数字。箇条書きの番号（行の頭の「1.」）と、数え直しただけの「2つ」は除く
    private static func numbers(in text: String) -> [String] {
        let plain = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"(?m)^\s*\d+[.)、]\s*"#, with: "", options: .regularExpression)
        return matches(of: #"(\d+)(?![\dつ])"#, in: plain)
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
