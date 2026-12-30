import XCTest
@testable import Ketsuatsu

/// AI の答えの中の量（算用数字・漢数字）の確かめ（仕様書 2-25）
final class ManualQuantityTests: XCTestCase {

    private func isGrounded(_ text: String, in body: String) -> Bool {
        ManualAnswerPolicy.isGrounded(text, in: [ManualFeed.Section(id: "a", title: "見出し", body: body)])
    }

    func testInventedQuantitiesAreBlocked() {
        for text in ["三時間かかります。", "十分間待ちます。", "十分後に押します。", "二十分かかります。", "五百円で使えます。",
                     "一時間待ちます。", "午後一時に届きます。", "十分ほど待ちます。", "一万一千円です。", "十三日月曜日です。",
                     "百二十件まで入ります。", "三か月分です。", "数分で終わります。", "数十件まで入ります。", "半年残ります。",
                     "二回押します。", "1.5時間かかります。", "１２０件です。", "5,000円です。", "過去三年分です。", "最大9件です。"] {
            XCTAssertFalse(isGrounded(text, in: "画面を開きます。"), text)
        }
    }

    func testSameValueInKanjiAndDigitsIsAccepted() {
        for (text, body) in [("一時間", "1時間"), ("1時間", "一時間"), ("二十分", "20 分"), ("十分間", "10分"), ("10分後", "十分後"),
                             ("五百円", "500円"), ("5000円", "5,000円"), ("３千件", "三千件"), ("過去一年分", "過去1年分"),
                             ("二〇二六年", "2026年"), ("三ヶ月", "3か月"), ("1万2千円", "一万二千円"), ("3日", "三日間")] {
            XCTAssertTrue(isGrounded("\(text)です。", in: "\(body)です。"), "\(text) と \(body)")
        }
    }

    /// 数だけ同じでも、単位が違えば別の量
    func testDifferentUnitIsBlocked() {
        XCTAssertFalse(isGrounded("1時間待ちます。", in: "1日1回まで読みます。"))
        XCTAssertFalse(isGrounded("二十円です。", in: "20枚まで選べます。"))
        XCTAssertTrue(isGrounded("一日一回まで読みます。", in: "1日1回まで読みます。"))
        // 単位が分からない数は、値だけで比べる
        XCTAssertTrue(isGrounded("iOS 26 で使えます。", in: "iOS 26 以上"))
        XCTAssertFalse(isGrounded("iOS 27 で使えます。", in: "iOS 26 以上"))
    }

    func testWordsThatAreNotQuantitiesAreAccepted() {
        for text in ["十分に確かめてください。", "十分な空き容量が必要です。", "それで十分です。", "一問一答で練習します。",
                     "もう一度押します。", "一度に選べます。", "もう1度押します。", "一時的に隠れます。", "一時停止します。",
                     "一時保存されます。", "一覧から選びます。", "一緒に消えます。", "一部だけ消えます。", "一番上です。",
                     "万一のときに備えます。", "万が一のときに備えます。", "一通り見ます。", "一人一人違います。", "半分だけです。",
                     "回数分だけ押します。", "二度と戻せません。", "2つあります。", "三つあります。", "1. 開く\n2. 押す"] {
            XCTAssertTrue(isGrounded(text, in: "画面を開きます。"), text)
        }
    }

    func testValues() {
        for (number, expected) in [("一", "1"), ("十", "10"), ("二十", "20"), ("百二十三", "123"), ("千五百", "1500"),
                                   ("一万一千", "11000"), ("三億二千万", "320000000"), ("万", "10000"), ("二〇二六", "2026"),
                                   ("007", "7"), ("5,000", "5000"), ("3千", "3000"), ("1.5", "1.5"), ("数十", "数10")] {
            XCTAssertEqual(ManualQuantity.value(of: number), expected, number)
        }
    }

    /// 長い並びでも、桁あふれして落ちない
    func testVeryLongNumbersDoNotCrash() {
        for unit in ["九", "9", "十", "千", "兆", "九兆", "九千"] {
            let long = String(repeating: unit, count: 5_000)
            XCTAssertFalse(ManualQuantity.value(of: long).isEmpty)
            XCTAssertFalse(isGrounded("\(long)円です。", in: "画面を開きます。"), unit)
            XCTAssertTrue(isGrounded("\(long)円です。", in: "\(long)円です。"), unit)
        }
        XCTAssertEqual(ManualQuantity.value(of: "九百二十二京"), "九百二十二京")
    }
}
