import Foundation

/// 文の中の「量」（数と単位）。AI の答えに、根拠の節に無い量が混ざっていないかを確かめるために使う。
///
/// 算用数字と漢数字を同じ値として比べる（「1時間」と「一時間」）。
/// 「十分に」「一問一答」「もう一度」「一時的に」のような、量ではない言葉は拾わない。
/// Foundation だけに依存し、単体テストできる。
struct ManualQuantity: Hashable {
    /// 値。桁が多すぎて計算できないものは、書いてあるまま
    let value: String
    /// 単位。書いていない・知らない単位なら空
    let unit: String

    /// 答えの量が、どれも根拠の文にあるか
    static func areGrounded(_ text: String, in source: String) -> Bool {
        let known = Set(all(in: source))
        let knownValues = Set(known.map(\.value))
        return all(in: text).allSatisfy { quantity in
            // 単位が分からない数は、値だけで比べる
            quantity.unit.isEmpty ? knownValues.contains(quantity.value) : known.contains(quantity)
        }
    }

    static func all(in text: String) -> [ManualQuantity] {
        let plain = text.precomposedStringWithCompatibilityMapping
            // 箇条書きの番号（行の頭の「1.」）は量ではない。「1.5時間」の「1.」は残す
            .replacingOccurrences(of: #"(?m)^\s*[0-9]+[.)、](?![0-9])\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: idioms, with: " ", options: .regularExpression)
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }

        return regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { match in
            guard let whole = Range(match.range, in: plain), let numberRange = Range(match.range(at: 1), in: plain)
            else { return nil }
            let number = String(plain[numberRange])
            let unit = Range(match.range(at: 2), in: plain).map { String(plain[$0]).lowercased() } ?? ""
            let rest = plain[whole.upperBound...]
            guard isQuantity(number: number, unit: unit, rest: rest) else { return nil }
            return ManualQuantity(value: value(of: number), unit: sameUnits[unit] ?? unit)
        }
    }

    // MARK: - 見つけ方

    private static let kanjiDigits: [Character: Int] = [
        "〇": 0, "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let smallMultipliers: [Character: Int] = ["十": 10, "百": 100, "千": 1_000]
    private static let largeMultipliers: [Character: Int] = [
        "万": 10_000, "億": 100_000_000, "兆": 1_000_000_000_000,
    ]

    /// 数の字が入っていても、量ではない決まった言い方
    /// 「一万一千円」「十三日月曜日」の途中は当てはめない
    private static let idioms =
        "(?<![〇零一二三四五六七八九十百千万億兆0-9])"
        + "(?:一問一答|一人一人|一人ひとり|四六時中|五分五分|万が一|万一(?![〇零一二三四五六七八九十百千])|三日月(?!曜)|二人三脚)"

    /// 長いものから並べる（「時間」を「時」と読まないため）
    private static let units = [
        "ミリメートル", "センチメートル", "パーセント", "メートル", "ステップ", "ポイント",
        "週間", "時間", "分間", "秒間", "日間", "年間", "段階", "種類", "文字", "ページ", "か月", "ヶ月", "ケ月", "カ月", "ヵ月", "箇月",
        "か所", "ヶ所", "ケ所", "カ所", "ヵ所", "箇所", "ドル", "mmhg", "kg", "mg", "cm", "mm", "km", "kb", "mb", "gb",
        "年", "月", "週", "日", "時", "分", "秒", "回", "度", "件", "枚", "個", "台", "本", "冊", "人", "名", "歳", "才",
        "円", "点", "倍", "割", "問", "桁", "行", "通", "g", "m", "%",
    ]

    /// 同じ意味の単位をそろえる
    private static let sameUnits = [
        "分間": "分", "秒間": "秒", "日間": "日", "年間": "年", "週": "週間", "才": "歳", "名": "人", "%": "パーセント",
        "ヶ月": "か月", "ケ月": "か月", "カ月": "か月", "ヵ月": "か月", "箇月": "か月",
        "ヶ所": "か所", "ケ所": "か所", "カ所": "か所", "ヵ所": "か所", "箇所": "か所",
    ]

    private static let pattern: String = {
        let kanji = "〇零一二三四五六七八九十百千万億兆"
        let digits = #"[0-9][0-9,]*(?:\.[0-9]+)?"#
        // 「数時間」「半年」のような、はっきりしない量も拾う。「回数分」「前半年」のような言葉の途中は拾わない
        let vague = #"(?:(?<!\p{Han})[数半])"#
        let number = "\(vague)?(?:\(digits)(?:[\(kanji)][\(kanji)0-9]*)?|[\(kanji)][\(kanji)0-9]*)|\(vague)"
        // 英字の単位は、別の言葉の頭（「3 minutes」の m）と取り違えない
        let names = units.map { $0.allSatisfy(\.isASCII) && $0 != "%" ? "\($0)(?![a-z])" : $0 }
        return "(\(number))(?:[ \t]*(\(names.joined(separator: "|"))))?"
    }()

    /// 拾ったものが、本当に量か
    private static func isQuantity(number: String, unit: String, rest: Substring) -> Bool {
        func isFollowed(by words: [String]) -> Bool { words.contains { rest.hasPrefix($0) } }
        let isKanji = !number.contains { $0.isASCII }

        // 「2つ」は数え直しただけなので見ない
        if unit.isEmpty, isFollowed(by: ["つ"]) { return false }

        if isKanji {
            // 「一覧」「一緒」「十字」のように、1字で単位が無いものは言葉の一部
            if unit.isEmpty { return number.count > 1 }
            switch (number, unit) {
            case ("半", "分"): return false
            case ("十", "分"):
                // 「十分に」「十分な」は量ではない。時間だと分かる言葉が続くときだけ
                return isFollowed(by: ["後", "前", "以", "未満", "ほど", "程", "くらい", "ぐらい", "位", "おき", "ごと", "毎",
                                       "経", "たつ", "たっ", "たて", "待", "かか", "から", "まで", "過", "あと", "で終"])
            case ("一", "時"):
                // 「一時的に」「一時停止」は量ではない
                return isFollowed(by: ["半", "に", "から", "まで", "過", "ごろ", "頃", "前"])
            default: break
            }
        }
        switch unit {
        case "度":
            // 「もう一度」「一度に」「二度と」
            return value(of: number) != "1" && !isFollowed(by: ["と"])
        case "分": return !isFollowed(by: ["野", "割", "類", "析", "岐", "担"])
        case "時": return !isFollowed(by: ["代", "期"])
        case "通": return !isFollowed(by: ["り", "常"])
        case "回": return !isFollowed(by: ["り"])
        case "本": return !isFollowed(by: ["化"])
        case "個": return !isFollowed(by: ["人"])
        default: return true
        }
    }

    // MARK: - 値

    /// 比べるための値。「一」も「1」も「01」も "1"。計算できないほど大きいものは、書いてあるままにする
    static func value(of number: String) -> String {
        let plain = number.replacingOccurrences(of: ",", with: "")
        if let first = plain.first, first == "数" || first == "半" {
            return plain.count == 1 ? plain : "\(first)\(value(of: String(plain.dropFirst())))"
        }
        return integer(plain).map(String.init) ?? plain
    }

    /// 算用数字・漢数字・その混ざったもの（「3千」「二〇二六」）を整数にする。小数と、桁あふれするものは nil
    private static func integer(_ text: String) -> Int? {
        var total = 0
        var section = 0
        var digits: Int?

        func add(_ lhs: Int, _ rhs: Int) -> Int? {
            let (value, overflow) = lhs.addingReportingOverflow(rhs)
            return overflow ? nil : value
        }
        func multiply(_ lhs: Int, _ rhs: Int) -> Int? {
            let (value, overflow) = lhs.multipliedReportingOverflow(by: rhs)
            return overflow ? nil : value
        }

        for character in text {
            if let digit = kanjiDigits[character] ?? (character.isASCII ? character.wholeNumberValue : nil) {
                guard let shifted = multiply(digits ?? 0, 10), let next = add(shifted, digit) else { return nil }
                digits = next
            } else if let multiplier = smallMultipliers[character] {
                guard let part = multiply(digits ?? 1, multiplier), let next = add(section, part) else { return nil }
                section = next
                digits = nil
            } else if let multiplier = largeMultipliers[character] {
                guard let sum = add(section, digits ?? 0),
                      let part = multiply(section == 0 && digits == nil ? 1 : sum, multiplier),
                      let next = add(total, part) else { return nil }
                total = next
                section = 0
                digits = nil
            } else {
                return nil
            }
        }
        return add(section, digits ?? 0).flatMap { add(total, $0) }
    }
}
