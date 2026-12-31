import Foundation

/// AI が選んだ説明。画面には説明の文をそのまま出し、AI に文は書かせない
struct ManualAnswer: Equatable {
    /// いちばん合う節
    let section: ManualFeed.Section
    /// ほかに合いそうな節（0〜2件）
    let others: [ManualFeed.Section]
}

/// マニュアルへの質問に使う言語モデル。テストでは偽物に差し替える
protocol ManualLanguageModel {
    /// 節の一覧から、質問に合う節の id を選ぶ
    func selectSectionIDs(instructions: String, prompt: String) async throws -> [String]
}

/// 質問への返事。何も出せないときは nil（「見つかりませんでした」にする）
enum ManualReply: Equatable {
    case answered(ManualAnswer)
    /// AI は選べなかったが、近い説明がある（1〜3件）
    case nearby([ManualFeed.Section])
}

/// マニュアルへの質問の流れ（仕様書 2-25）
enum ManualAnswerer {
    /// - Returns: 返事。合う説明も近い説明も無いときは nil
    static func answer(question input: String, sections: [ManualFeed.Section],
                       model: some ManualLanguageModel) async throws -> ManualReply? {
        guard let question = ManualAnswerPolicy.question(from: input) else { return nil }
        let ids = try await model.selectSectionIDs(
            instructions: ManualAnswerPolicy.selectionInstructions,
            prompt: ManualAnswerPolicy.selectionPrompt(question: question, sections: sections))
        return ManualAnswerPolicy.reply(selected: ManualAnswerPolicy.existingSections(ids: ids, in: sections),
                                        found: ManualSearch.search(question, in: sections),
                                        question: question, in: sections)
    }
}

/// マニュアルへの質問で、AI に渡す文を組み立て、選ばれた節を確かめて並べる（仕様書 2-25）。
///
/// AI にさせるのは節を選ぶことだけ。選んだ id は実在するものだけを使う。
/// Foundation だけに依存し、単体テストできる。
enum ManualAnswerPolicy {
    static let maximumSections = 3
    /// 質問の長さの上限（文字）
    static let maximumQuestionLength = 200
    /// 渡す節の一覧の上限（文字）。超えるなら、よくある言い方を減らす
    static let maximumCatalogLength = 1_500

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
        あなたはアプリ「うちの血圧記録」の使い方の案内係です。
        節の一覧から、質問の答えが書いてありそうな節を、合う順に最大3つ選び、その id を返してください。
        id は一覧にあるものを、そのまま書いてください。合う節が無ければ、何も選ばないでください。
        アプリの使い方と関係のない質問では、何も選ばないでください。
        質問と言葉が違っていても、意味が近い節を選んでください。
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

    /// AI が選んだ節と「言葉で探す」で見つかった節から、画面に出すものを決める
    static func reply(selected: [ManualFeed.Section], found: [ManualFeed.Section], question: String,
                      in sections: [ManualFeed.Section]) -> ManualReply? {
        var list = ordered(candidates(selected: selected, found: found, question: question, in: sections))
        // 「言葉で探す」でも1つに決まる節を AI も選んでいれば、それを先頭にする
        if found.count == 1, let only = found.first, selected.contains(only), !generalIDs.contains(only.id) {
            list = merged([[only], list])
        }
        guard let first = list.first else { return nil }
        return selected.isEmpty ? .nearby(list) : .answered(ManualAnswer(section: first, others: Array(list.dropFirst())))
    }

    /// どのアプリにもある、一般的な説明の節。手順が書いてある節より先に出さない
    private static let generalIDs: Set<String> = [
        "app-features", "app-overview", "about", "purpose", "help", "manual-help", "in-app-help", "contact",
    ]

    /// 一般的な説明の節を後ろへ回す。ほかの順番は変えない
    static func ordered(_ sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        sections.filter { !generalIDs.contains($0.id) } + sections.filter { generalIDs.contains($0.id) }
    }

    /// AI が選んだ節と「言葉で探す」で見つかった節を、交互に最大3件。
    /// どちらも無いときだけ、質問の漢字・カタカナの言葉が入っている節を使う
    static func candidates(selected: [ManualFeed.Section], found: [ManualFeed.Section], question: String,
                           in sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        let both = (0..<maximumSections).flatMap { index in
            [selected, found].compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
        return both.isEmpty ? relatedSections(to: question, in: sections) : merged([withoutHelp(both)])
    }

    /// 重なりを除いて、前から最大3件
    static func merged(_ groups: [[ManualFeed.Section]]) -> [ManualFeed.Section] {
        var result: [ManualFeed.Section] = []
        for section in groups.joined() where result.count < maximumSections && !result.contains(where: { $0.id == section.id }) {
            result.append(section)
        }
        return result
    }

    /// 質問の漢字・カタカナの言葉を、文字数で7割以上含む節。質問と長く重なる順に最大3件
    static func relatedSections(to question: String, in sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        let words = Set(matchedWords(in: question).filter { !$0.hasPrefix("何") && !frequentWords.contains($0) })
        let total = words.reduce(0) { $0 + $1.count }
        guard total > 1 else { return [] }
        let scored = sections.enumerated().compactMap { order, section -> (order: Int, overlap: Int, section: ManualFeed.Section)? in
            let text = ([section.title, section.body] + section.phrases + section.keywords).joined(separator: "\n")
                .precomposedStringWithCompatibilityMapping
            let length = words.filter(text.contains).reduce(0) { $0 + $1.count }
            return length * 10 >= total * 7 ? (order, longestOverlap(of: question, in: text), section) : nil
        }
        return scored.sorted { $0.overlap == $1.overlap ? $0.order < $1.order : $0.overlap > $1.overlap }
            .prefix(maximumSections).map(\.section)
    }

    /// どの節にも出てくる言葉
    private static let frequentWords: Set<String> = ["方法", "場合", "時", "教"]

    /// 質問の続いた文字が、そのまま入っている長さ（最も長いもの）
    private static func longestOverlap(of question: String, in text: String) -> Int {
        let characters = Array(question.precomposedStringWithCompatibilityMapping)
        var best = 0
        for start in characters.indices {
            while start + best < characters.count, text.contains(String(characters[start...(start + best)])) { best += 1 }
        }
        return best
    }

    /// 続いた漢字、または2文字以上続いたカタカナ
    private static func matchedWords(in text: String) -> [String] {
        let plain = text.precomposedStringWithCompatibilityMapping
        guard let regex = try? NSRegularExpression(pattern: "[\\u4E00-\\u9FFF々]+|[ァ-ヺー]{2,}") else { return [] }
        return regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { match in
            Range(match.range, in: plain).map { String(plain[$0]) }
        }
    }

    /// 使い方の画面そのものの説明は、質問の例文（「広告を消したい」など）を含むので、ほかの節があれば外す
    static func withoutHelp(_ sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        let help: Set<String> = ["help", "help-ai", "in-app-help", "manual-help"]
        guard let first = sections.first, !help.contains(first.id) else { return sections }
        return sections.filter { !help.contains($0.id) }
    }
}
