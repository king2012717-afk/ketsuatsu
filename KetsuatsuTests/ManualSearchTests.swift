import XCTest
@testable import Ketsuatsu

/// 「言葉で探す」の合格の決まり（仕様書 2-25）。同梱の控えそのもので確かめる。
/// 基準の値を変えたら `docs/使い方・よくある質問.md` も直す。
final class ManualSearchTests: XCTestCase {

    private func sections() throws -> [ManualFeed.Section] {
        let data = try XCTUnwrap(ManualLibrary.bundledData(), "同梱の控えが無い")
        return try XCTUnwrap(ManualFeed.parse(data, app: ManualStore.app, lang: ManualStore.lang)).sections
    }

    private func ids(_ query: String, in sections: [ManualFeed.Section]) -> [String] {
        ManualSearch.search(query, in: sections).map(\.id)
    }

    func testEveryPhraseFindsItsSection() throws {
        let sections = try sections()
        for section in sections {
            for phrase in section.phrases {
                XCTAssertTrue(ids(phrase, in: sections).contains(section.id), "\(phrase) → \(section.id)")
            }
        }
    }

    func testWordingVariationsFindTheSection() throws {
        let sections = try sections()
        let cases = [
            // 助詞を抜いた
            ("血圧記録したい", "start"), ("脈拍入力したい", "start"), ("過去記録見たい", "history"),
            ("記録削除したい", "data"), ("記録全部消したい", "data"), ("測定通知設定したい", "reminder-setup"),
            ("写真読み取りたい", "record"), ("広告設定変えたい", "ads"), ("広告消せる", "ads"),
            // 空白・記号
            ("記録 削除 したい", "data"), ("血圧の　グラフを見たい！", "history"),
            // 全角・半角、ひらがな・カタカナ、英字の大小
            ("ﾍﾙｽｹｱ", "data"), ("へるすけあ", "data"), ("ぐらふ", "history"), ("csv", "data"), ("ＣＳＶ", "data"),
            ("ａｉに聞きたい", "help"),
            // 言葉だけ
            ("リマインダー", "trouble"), ("カメラ", "record"), ("問い合わせ", "contact"), ("手入力", "app-features"),
            ("通知が来ない", "trouble"), ("数値を読み取れない", "trouble"), ("写真が読めない", "trouble"),
            ("写真読めない", "trouble"),
        ]
        for (query, expected) in cases {
            XCTAssertTrue(ids(query, in: sections).contains(expected), "\(query) → \(ids(query, in: sections))")
        }
    }

    func testUnrelatedWordsFindNothing() throws {
        let sections = try sections()
        for query in ["天気", "株価", "ログイン", "ログインできない", "天気を知りたい", "株価を見たい", "天気予報",
                      "ニュース", "パスワードを忘れた", "地図", "音楽を聴きたい", "電車の時刻", "本棚", "課金",
                      "カレンダー", "サインイン", "アカウント", "翻訳", "レシピ", "頭が痛い", "薬を飲み忘れた"] {
            XCTAssertEqual(ids(query, in: sections), [], query)
        }
    }

    func testEndingsAloneFindNothing() throws {
        let sections = try sections()
        for query in ["したい", "どこ", "はどこ", "たい", "できない", "ない", "です", "した", "の", "何", "教えて",
                      "", "  ", "！？"] {
            XCTAssertEqual(ids(query, in: sections), [], "「\(query)」")
        }
    }

    func testAtMostThreeResults() throws {
        let sections = try sections()
        for query in ["血圧", "記録", "設定", "写真"] {
            let found = ids(query, in: sections)
            XCTAssertTrue((1...3).contains(found.count), "\(query)：\(found)")
        }
    }

    func testTitleOutranksPhraseAndPhraseOutranksBody() {
        let sections = [
            ManualFeed.Section(id: "body", title: "その他", body: "脈拍の話"),
            ManualFeed.Section(id: "phrase", title: "その他", body: "本文", phrases: ["脈拍"]),
            ManualFeed.Section(id: "title", title: "脈拍", body: "本文"),
            ManualFeed.Section(id: "none", title: "その他", body: "本文"),
        ]
        XCTAssertEqual(ids("脈拍", in: sections), ["title", "phrase", "body"])
    }

    func testSameScoreKeepsTableOfContentsOrder() {
        let sections = ["a", "b"].map { ManualFeed.Section(id: $0, title: "通知", body: "本文") }
        XCTAssertEqual(ids("通知", in: sections), ["a", "b"])
    }

    func testKeywordsAreSearched() {
        let sections = [ManualFeed.Section(id: "x", title: "その他", body: "本文", keywords: ["引き継ぎ"])]
        XCTAssertEqual(ids("引き継ぎ", in: sections), ["x"])
    }
}
