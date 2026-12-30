import Foundation

/// 「使い方・よくある質問」の「言葉で探す」（仕様書 2-25）。
///
/// 入れた言葉と節の両方を同じように正規化し、見出し・よくある言い方・本文の順の重みで点を付ける。
/// 基準の値と理由は `docs/使い方・よくある質問.md`。入れた言葉は端末の外に送らず、保存もしない。
/// Foundation だけに依存し、単体テストできる。
enum ManualSearch {
    static let titleWeight = 3.0
    static let phraseWeight = 2.0
    static let bodyWeight = 1.0
    static let maximumResults = 3
    /// 2つ組の重なりが、見出し・言い方でこの割合に届かなければ 0 点にする。
    /// 0.5 だと「カレンダー」「サインイン」が「リマインダー」とちょうど半分重なって当たる
    static let minimumOverlap = 0.55
    /// 本文は長く、たまたま重なりやすいので厳しくする。
    /// 0.75 だと「サインイン」が「ください」と「リマインダー」を合わせて当たる
    static let minimumBodyOverlap = 0.8
    /// ひらがなだけの2つ組（「した」「から」など）は、どの節にも出てくるので軽くする
    static let hiraganaPairWeight = 0.2
    /// 片方だけひらがなの2つ組（「書き」「移し」など）。送りがなは「書く」「書き」と変わるので半分にする
    static let mixedPairWeight = 0.5

    static func search(_ query: String, in sections: [ManualFeed.Section]) -> [ManualFeed.Section] {
        guard let needle = needle(for: query) else { return [] }

        var hits: [(order: Int, section: ManualFeed.Section, score: Double)] = []
        for (order, section) in sections.enumerated() {
            let value = score(needle, section)
            if value > 0 { hits.append((order, section, value)) }
        }
        // 点の高い順。同じ点なら目次の順
        hits.sort { lhs, rhs in
            lhs.score == rhs.score ? lhs.order < rhs.order : lhs.score > rhs.score
        }
        return hits.prefix(maximumResults).map { $0.section }
    }

    /// 探すための言葉。空白・記号・語尾だけなど、何を探しているか決められないものは nil
    static func needle(for query: String) -> [Character]? {
        let needle = strippingParticles(strippingEndings(normalized(query)))
        guard !needle.isEmpty else { return nil }
        // ひらがなだけの1〜2文字（「の」「した」など）では決められない
        if needle.count <= 2, needle.allSatisfy(isHiragana) { return nil }
        return needle
    }

    // MARK: - 正規化

    /// NFKC（全角・半角）→ 英字を小文字に → 空白と記号を除く。
    /// カタカナにそろえるのは比べるとき（`folded`）。ひらがなだけの2つ組を見分けるため、ここでは残す。
    static func normalized(_ text: String) -> [Character] {
        text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber }
            .map { $0 }
    }

    /// ひらがなをカタカナにそろえる
    static func folded(_ character: Character) -> Character {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first,
              (0x3041...0x3096).contains(scalar.value),
              let katakana = Unicode.Scalar(scalar.value + 0x60) else { return character }
        return Character(katakana)
    }

    /// 言葉の終わりに付く、どの節にも合ってしまう言い方。長いものから順に外す。
    private static let endings: [[Character]] = [
        "を教えてください", "を教えて", "教えてください", "教えて", "が分からない", "がわからない", "わからない", "分からない",
        "を知りたい", "が知りたい", "知りたい", "を見たい", "が見たい", "見たい", "にしたい", "をしたい", "したい", "たい",
        "ができません", "ができない", "できません", "できない", "ません", "しない", "ない",
        "はどこですか", "はどこ", "どこですか", "どこ", "とは何ですか", "とは何", "は何ですか", "何ですか", "とは", "何",
        "ですか", "ますか", "ください", "について", "です", "ます", "する", "には", "は", "を", "が", "に", "の", "で", "も",
    ].map(Array.init).sorted { $0.count > $1.count }

    /// 語尾を外す。語尾だけの言葉なら空になる
    static func strippingEndings(_ text: [Character]) -> [Character] {
        var rest = text
        while let ending = endings.first(where: { rest.count >= $0.count && Array(rest.suffix($0.count)) == $0 }) {
            rest.removeLast(ending.count)
        }
        return rest
    }

    /// 言葉のすぐ後ろに付いた助詞を外す。「棚移したい」と「棚を移したい」を同じものとして比べるため。
    /// ひらがなの後ろの字は、言葉の一部かもしれないので外さない。
    static func strippingParticles(_ text: [Character]) -> [Character] {
        var result: [Character] = []
        for (index, character) in text.enumerated() {
            if index > 0, particles.contains(character), !isHiragana(text[index - 1]) { continue }
            result.append(character)
        }
        return result
    }

    private static let particles: Set<Character> = ["を", "は", "が", "に", "で", "の", "も", "と", "へ"]

    // MARK: - 点

    private static func score(_ needle: [Character], _ section: ManualFeed.Section) -> Double {
        let title = points(needle, in: section.title, minimumOverlap: minimumOverlap)
        // 言い方は、最も合うものだけを使う。keywords も言い方と同じ重みで見る
        let phrase = (section.phrases + section.keywords)
            .map { points(needle, in: $0, minimumOverlap: minimumOverlap) }.max() ?? 0
        let body = points(needle, in: section.body, minimumOverlap: minimumBodyOverlap)
        return title * titleWeight + phrase * phraseWeight + body * bodyWeight
    }

    /// 「含まれるか」（1 か 0）＋「2つ組の重なり」（0〜1）
    private static func points(_ needle: [Character], in text: String, minimumOverlap: Double) -> Double {
        let haystack = strippingParticles(normalized(text)).map(folded)
        let target = needle.map(folded)
        let contained = contains(haystack, target) ? 1.0 : 0.0
        guard needle.count > 1 else { return contained }

        let haystackPairs = Set(zip(haystack, haystack.dropFirst()).map { Pair(first: $0, second: $1) })
        var total = 0.0
        var matched = 0.0
        for index in 0..<(needle.count - 1) {
            let weight: Double
            switch (isHiragana(needle[index]), isHiragana(needle[index + 1])) {
            case (true, true): weight = hiraganaPairWeight
            case (false, false): weight = 1
            default: weight = mixedPairWeight
            }
            total += weight
            if haystackPairs.contains(Pair(first: target[index], second: target[index + 1])) { matched += weight }
        }
        let overlap = matched / total
        return contained + (overlap >= minimumOverlap ? overlap : 0)
    }

    private struct Pair: Hashable {
        let first: Character
        let second: Character
    }

    private static func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) }
    }

    private static func contains(_ haystack: [Character], _ needle: [Character]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return (0...(haystack.count - needle.count)).contains { start in
            haystack[start..<(start + needle.count)].elementsEqual(needle)
        }
    }
}
