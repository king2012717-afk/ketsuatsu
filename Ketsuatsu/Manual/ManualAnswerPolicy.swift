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

/// 質問への返事。何も出せないときは nil（「見つかりませんでした」にする）
enum ManualReply: Equatable {
    case answered(ManualAnswer)
    /// 答えは作れなかったが、近い説明がある（1〜3件）。AI が書いた文は入れない
    case nearby([ManualFeed.Section])
}

/// マニュアルへの質問の2段階の流れ（仕様書 2-25）
enum ManualAnswerer {
    /// - Returns: 返事。答えも近い説明も無いときは nil
    static func answer(question input: String, sections: [ManualFeed.Section],
                       model: some ManualLanguageModel) async throws -> ManualReply? {
        guard let question = ManualAnswerPolicy.question(from: input) else { return nil }
        let ids = try await model.selectSectionIDs(
            instructions: ManualAnswerPolicy.selectionInstructions + "\n" + ManualAnswerPolicy.selectionRules,
            prompt: ManualAnswerPolicy.selectionPrompt(question: question, sections: sections))
        let selected = ManualAnswerPolicy.existingSections(ids: ids, in: sections)
        let found = ManualSearch.search(question, in: sections)
        let candidates = ManualAnswerPolicy.candidates(selected: selected, found: found, question: question, in: sections)
        guard !candidates.isEmpty else { return nil }
        try Task.checkCancellation()

        let instructions = ManualAnswerPolicy.answerInstructions + "\n" + ManualAnswerPolicy.answerRules
        let prompt = ManualAnswerPolicy.answerPrompt(question: question, sections: candidates)
        let related = ManualAnswerPolicy.related(candidates, to: question)
        let first = ManualAnswerPolicy.verdict(on: try await model.answer(instructions: instructions, prompt: prompt),
                                               candidates: candidates, question: question)
        if case .accepted(let answer) = first { return .answered(answer) }
        // AI が答えられないと言い、「言葉で探す」でも見つからない：使い方の質問ではない
        if first == .declined, found.isEmpty, related.isEmpty { return nil }
        try Task.checkCancellation()

        // 作り直しは1回だけ。確かめる基準は同じ
        let second = ManualAnswerPolicy.verdict(
            on: try await model.answer(instructions: instructions, prompt: prompt + "\n\n" + ManualAnswerPolicy.retryNote(for: first)),
            candidates: candidates, question: question)
        if case .accepted(let answer) = second { return .answered(answer) }

        let nearby = ManualAnswerPolicy.merged([ManualAnswerPolicy.withoutHelp(found + first.sources + second.sources + related)])
        return nearby.isEmpty ? nil : .nearby(nearby)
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
    /// - 根拠の節に無い画面の名前（「」の中）・量や数字・URL・英字の名前が入っている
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

        // 漢数字の量（「三時間」）も見る
        guard ManualQuantity.areGrounded(text, in: source) else { return false }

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

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: - 取りこぼしを減らす（2026-12-31。元の確かめは緩めない）

    static let selectionRules = """
        質問と言葉が違っていても、意味が近い節を選んでください。
        """

    static let answerRules = """
        手順は、最初に開く画面から、説明に書かれた順番のまま、途中を省かずに書いてください。
        質問と言葉が違っていても、同じ意味のことが説明にあれば答えてください。
        「できない」「その機能はない」と説明にあるときは、そのことを最初に答えてください。
        手順は、最後まで見る・確認の画面で決める、のような最後の操作まで書いてください。
        id は、答えの文には書かないでください。
        """

    /// 作り直すときに足す文
    static func retryNote(for verdict: Verdict) -> String {
        if case .declined = verdict {
            return "注意: 説明をもう一度よく読んでください。質問の答えになる文があれば、その文の言葉で答えてください。"
                + "本当に無ければ、答えられないとしてください。"
        }
        return "注意: 前の答えは、説明に無い言葉が混ざっていたため使えませんでした。説明の文の言葉を、できるだけそのまま使って答えてください。"
    }

    /// 2段階目に渡す節。AI が選んだ節と「言葉で探す」で見つかった節を、交互に最大3件。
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

    /// 質問の漢字・カタカナの言葉を、文字数で7割以上含む節。質問と長く重なる順に最大3件。
    /// 言い方が離れた質問（「模試は何問？」など）を AI に見せるためだけに使い、近い説明としては画面に出さない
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

    /// 返ってきた答えの判定
    enum Verdict: Equatable {
        case accepted(ManualAnswer)
        /// 答えられないと言っている・空
        case declined
        /// 根拠の節に無いものが混ざっている。`sources` は、AI が根拠に挙げた節のうち実在するもの
        case blocked(sources: [ManualFeed.Section])

        var sources: [ManualFeed.Section] {
            if case .blocked(let sources) = self { return sources }
            return []
        }
    }

    /// `answer(from:candidates:)` の確かめに通ったものだけを `accepted` にする
    static func verdict(on raw: ManualRawAnswer, candidates: [ManualFeed.Section], question: String) -> Verdict {
        var raw = raw
        raw.text = cleaned(raw.text)
        var sources = existingSections(ids: raw.sectionIDs, in: candidates)
        if sources.isEmpty, let id = sourceID(for: raw.text, in: candidates) {
            raw.sectionIDs = [id]
            sources = existingSections(ids: [id], in: candidates)
        }
        if !showsID(raw.text, sources: sources), isConsistent(raw.text, question: question, in: sources),
           let answer = answer(from: raw, candidates: candidates) { return .accepted(answer) }
        let hasLetters = ManualSearch.normalized(raw.text).contains(where: \.isLetter)
        guard raw.isAnswered, hasLetters, !refusals.contains(where: raw.text.contains) else { return .declined }
        return .blocked(sources: sources)
    }

    // MARK: 文ごとの確かめ（2026-12-31。確かめる基準を足した）

    /// 画面の名前だけ合っていて中身が違う答え（「つづきから」を選ぶと盤面が消える、など）を止める。
    /// - 「」の数が合わない
    /// - 1 文に出てくる漢字・カタカナ・英字の言葉と数字が、根拠の節の続いた数文の中にそろっていない
    ///   （別の段落をつないだ手順・本文に無い言葉）。「」が多い文は、手順をまとめているので広く見る
    /// - 「X」を押すと Y：X の出てくる文と次の文に、Y の言葉がそろっていない
    /// 日本語でない答えは見ない
    static func isConsistent(_ text: String, question: String, in sections: [ManualFeed.Section]) -> Bool {
        guard text.filter({ $0 == "「" }).count == text.filter({ $0 == "」" }).count else { return false }
        guard text.range(of: "[ぁ-んァ-ヺ]", options: .regularExpression) != nil else { return true }
        let sources = sections.map { (title: plainText($0.title), lines: sentences(in: $0.body)) }
        let asked = plainText(question)

        return sentences(in: text).allSatisfy { sentence in
            let words = Set(contentWords(in: sentence)).subtracting(operationWords)
            let names = sentence.filter { $0 == "「" }.count
            let isWritten = words.isEmpty || sources.contains { source in
                windows(of: source.lines, length: max(2, names + 1)).contains { window in
                    let written = source.title + "\n" + asked + "\n" + window
                    return words.allSatisfy { isWord($0, in: written) }
                }
            }
            guard isWritten else { return false }

            guard let (name, result) = operation(in: sentence) else { return true }
            let results = contentWords(in: result).filter { $0 != "場合" && $0 != "時" }
            return sources.contains { source in
                source.lines.indices.contains { index in
                    guard source.lines[index].contains(name) else { return false }
                    let written = source.lines[index..<min(index + 2, source.lines.count)].joined(separator: "\n")
                    return results.allSatisfy { isWord($0, in: written) }
                }
            }
        }
    }

    /// 操作の説明のどこにでも出てくるので、離れていても気にしない言葉
    private static let operationWords: Set<String> = [
        "場合", "時", "方法", "必要", "確認", "選択", "後", "次", "前", "中", "上", "下", "右", "左", "対象", "内容",
        "押", "出", "開", "使", "入", "選", "行", "見", "書", "続", "表示", "操作", "手順", "画面", "質問", "可能", "際",
        "自分", "最後", "最初", "機能", "説明", "入力", "作成", "iphone", "アプリ", "タブ", "ボタン", "タップ",
    ]

    private static func plainText(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").precomposedStringWithCompatibilityMapping.lowercased()
    }

    private static func sentences(in text: String) -> [String] {
        plainText(text).components(separatedBy: CharacterSet(charactersIn: "。\n"))
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 続いた `length` 文ずつ
    private static func windows(of lines: [String], length: Int) -> [String] {
        lines.indices.map { lines[$0..<min($0 + length, lines.count)].joined(separator: "\n") }
    }

    /// 続いた漢字、2 文字以上続いたカタカナ・英字、数字
    private static func contentWords(in text: String) -> [String] {
        captures("([\\u4E00-\\u9FFF々]+|[ァ-ヺー]{2,}|[a-z]{2,}|[0-9]+)", in: text).map { $0[0] }
    }

    /// 本文にある言葉か。続いた漢字は、2 文字以上に分けたどれもが本文にあればよい（「時間広告」は「時間」と「広告」）。
    /// 最後の 1 文字は、操作の言葉でもよい（「24時間使えます」の「使」）
    private static func isWord(_ word: String, in text: String) -> Bool {
        if text.contains(word) { return true }
        guard word.count >= 3, word.range(of: "^[\\u4E00-\\u9FFF々]", options: .regularExpression) != nil else { return false }
        return (2..<word.count).contains { length in
            let rest = String(word.dropFirst(length))
            return text.contains(word.prefix(length)) && (rest.count == 1 && operationWords.contains(rest) || isWord(rest, in: text))
        }
    }

    /// 「X」を押すと Y：X と Y
    private static func operation(in sentence: String) -> (name: String, result: String)? {
        captures("「([^「」]+)」を?(?:選ぶ|押す|開く|選択する|タップする)と、?(.+)$", in: sentence).first.map { ($0[0], $0[1]) }
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
    }

    /// AI が根拠の id を書き忘れたとき、答えの文がそのまま書いてある節を根拠にする。無ければ nil
    static func sourceID(for text: String, in sections: [ManualFeed.Section]) -> String? {
        guard text.contains(where: \.isLetter) else { return nil }
        return sections.first { isConsistent(text, question: "", in: [$0]) }?.id
    }

    /// AI に渡した節のうち、質問の言葉（2 文字以上の漢字・カタカナ）を半分以上含むもの。
    /// 「言葉で探す」で見つからない言い方でも、近い説明として出してよい節
    static func related(_ sections: [ManualFeed.Section], to question: String) -> [ManualFeed.Section] {
        let words = Set(contentWords(in: plainText(question)).filter {
            $0.count >= 2 && !$0.hasPrefix("何") && $0.range(of: "^[a-z0-9]", options: .regularExpression) == nil
        }).subtracting(["方法", "場合", "手順", "明日", "今日", "昨日", "天気"])
        let total = words.reduce(0) { $0 + $1.count }
        guard total > 0 else { return [] }
        return sections.filter { section in
            let text = plainText(([section.title, section.body] + section.phrases).joined(separator: "\n"))
            return words.filter(text.contains).reduce(0) { $0 + $1.count } * 2 >= total
        }
    }

    /// 使い方の画面そのものの説明は、質問の例文（「広告を消したい」など）を含むので、ほかの節があれば外す
    static func withoutHelp(_ sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        let help: Set<String> = ["help", "help-ai", "in-app-help", "manual-help"]
        guard let first = sections.first, !help.contains(first.id) else { return sections }
        return sections.filter { !help.contains($0.id) }
    }

    /// 「（説明 id: data）」のような、AI に渡した印の写しを除く。文の全体を囲む「」も外す
    static func cleaned(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: #"\s*[（(\[［【]\s*(?:説明|節|根拠)?(?:の)?\s*id\s*[:：]?\s*[A-Za-z0-9_、,\s-]*[）)\]］】]"#, with: "",
            options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespacesAndNewlines)
        let inner = result.dropFirst().dropLast()
        // 画面の名前だけの短い答え（「設定」など）の「」は残す
        if result.hasPrefix("「"), result.hasSuffix("」"), inner.count > 15, !inner.contains(where: { "「」".contains($0) }) {
            result = String(inner)
        }
        return result
    }

    /// 答えの文に、節の id が残っているか。本文にも出てくる英字なら、id とはみなさない
    private static func showsID(_ text: String, sources: [ManualFeed.Section]) -> Bool {
        if text.range(of: #"(?<![A-Za-z])id\s*[:：]"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return sources.contains { section in
            let pattern = "(?<![A-Za-z0-9-])" + NSRegularExpression.escapedPattern(for: section.id) + "(?![A-Za-z0-9-])"
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                && section.body.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil
        }
    }
}
