import Foundation

/// 公式サイトのマニュアル（`https://yutaroulabs.com/data/manuals/ketsuatsu-record/ja.json`、schema `yl-manual-1`）。
///
/// 原本は公式サイトのリポジトリにだけあり、アプリには置かない（仕様書 2-25）。
/// JSON の `firstVersion`・`since` は使わない（マニュアルはいつも最新の版の説明。版で節を選び分けない）。
/// Foundation だけに依存し、単体テストできる。
struct ManualFeed: Decodable, Equatable {
    static let schema = "yl-manual-1"

    struct Section: Decodable, Equatable, Identifiable {
        let id: String
        let title: String
        let body: String
        /// よくある言い方。「言葉で探す」で使う
        let phrases: [String]
        /// 本文に無い言い方でも見つけるための言葉
        let keywords: [String]

        init(id: String, title: String, body: String, phrases: [String] = [], keywords: [String] = []) {
            self.id = id
            self.title = title
            self.body = body
            self.phrases = phrases
            self.keywords = keywords
        }

        private enum CodingKeys: String, CodingKey { case id, title, body, phrases, keywords }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            title = try values.decode(String.self, forKey: .title)
            body = try values.decode(String.self, forKey: .body)
            phrases = try values.decodeIfPresent([String].self, forKey: .phrases) ?? []
            keywords = try values.decodeIfPresent([String].self, forKey: .keywords) ?? []
        }
    }

    let schema: String
    let app: String
    let lang: String
    /// `2026-12-20` の形。文字の大小の比べ方がそのまま日付の新しさになる
    let updatedAt: String
    let sections: [Section]

    func section(id: String) -> Section? { sections.first { $0.id == id } }

    /// 読み取る。形が違う・別のアプリのもの・節が無い・id が重なるものは nil（保存済みか同梱の控えを使う）。
    static func parse(_ data: Data, app: String, lang: String) -> ManualFeed? {
        guard let feed = try? JSONDecoder().decode(ManualFeed.self, from: data),
              feed.schema == schema, feed.app == app, feed.lang == lang,
              feed.updatedAt.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              !feed.sections.isEmpty,
              Set(feed.sections.map(\.id)).count == feed.sections.count,
              feed.sections.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty && !$0.body.isEmpty })
        else { return nil }
        return feed
    }
}

/// マニュアルの本文（Markdown）を、画面に並べる単位に分ける。使うのは公式サイトの決まりにある書き方だけ。
enum ManualBlock: Equatable {
    case heading(String)
    case paragraph(String)
    case bullet(String)
    case numbered(String, String)

    static func blocks(from body: String) -> [ManualBlock] {
        var blocks: [ManualBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for rawLine in body.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if let range = line.range(of: "^#{1,6} +", options: .regularExpression) {
                flush()
                blocks.append(.heading(String(line[range.upperBound...])))
            } else if let range = line.range(of: "^[-*] +", options: .regularExpression) {
                flush()
                blocks.append(.bullet(String(line[range.upperBound...])))
            } else if let range = line.range(of: #"^\d+\. +"#, options: .regularExpression) {
                flush()
                let number = line[..<range.upperBound].trimmingCharacters(in: .whitespaces)
                blocks.append(.numbered(number, String(line[range.upperBound...])))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}
