import XCTest
@testable import Ketsuatsu

/// 見出しも本文も `text` の説明が選ばれたことにする
private func made(_ text: String) -> ManualAnswer {
    ManualAnswer(section: ManualFeed.Section(id: text, title: text, body: text), others: [])
}

/// マニュアルへの質問（仕様書 2-25）。本物の AI は使わず、返ってくるものを偽物で決めて確かめる。
final class ManualAnswerTests: XCTestCase {

    private func manual() throws -> [ManualFeed.Section] {
        let data = try XCTUnwrap(ManualLibrary.bundledData(), "同梱の控えが無い")
        return try XCTUnwrap(ManualFeed.parse(data, app: ManualStore.app, lang: ManualStore.lang)).sections
    }

    private func section(_ id: String, title: String = "見出し", body: String = "本文",
                         phrases: [String] = []) -> ManualFeed.Section {
        ManualFeed.Section(id: id, title: title, body: body, phrases: phrases)
    }

    // MARK: 意味の無い入力を送らない

    func testMeaninglessInputIsNotSent() {
        for input in ["", "   ", "\n　", "！？", "…", "🙂🙂", "したい", "どこ", "はどこですか", "教えてください", "の",
                      "123", "１２３", "ああああ", "ーーー"] {
            XCTAssertNil(ManualAnswerPolicy.question(from: input), "「\(input)」")
        }
    }

    func testMeaningfulInputIsSentAsIs() {
        for input in ["写真を読み取れないときはどうすればいい？", "記録を消したい", "腕", "CSV", "何ができますか", "リマインダー"] {
            XCTAssertEqual(ManualAnswerPolicy.question(from: input), input)
        }
    }

    /// よくある言い方は、どれも質問できる
    func testEveryPhraseCanBeAsked() throws {
        for phrase in try manual().flatMap(\.phrases) {
            XCTAssertNotNil(ManualAnswerPolicy.question(from: phrase), phrase)
        }
    }

    func testQuestionIsOneLineAndLimited() {
        XCTAssertEqual(ManualAnswerPolicy.question(from: "  記録を\n\n質問: 消したい　です "), "記録を 質問: 消したい です")
        let long = String(repeating: "記録を消したい", count: 100)
        XCTAssertEqual(ManualAnswerPolicy.question(from: long)?.count, ManualAnswerPolicy.maximumQuestionLength)
    }

    // MARK: 渡す文

    func testCatalogHasEverySectionButNoBodies() throws {
        let sections = try manual()
        let prompt = ManualAnswerPolicy.selectionPrompt(question: "記録を消したい", sections: sections)
        for section in sections {
            XCTAssertTrue(prompt.contains("\(section.id)｜\(section.title)"), section.id)
            for phrase in section.phrases { XCTAssertTrue(prompt.contains(phrase), phrase) }
            XCTAssertFalse(prompt.contains(section.body), section.id)
        }
        XCTAssertTrue(prompt.contains("質問: 記録を消したい"))
        XCTAssertLessThanOrEqual(ManualAnswerPolicy.catalog(of: sections).count, ManualAnswerPolicy.maximumCatalogLength)
    }

    func testLongCatalogDropsPhrasesNotSections() {
        let sections = (0..<40).map { index in
            section("s\(index)", phrases: (0..<6).map { "とても長いよくある言い方その\($0)" })
        }
        let catalog = ManualAnswerPolicy.catalog(of: sections)
        XCTAssertLessThanOrEqual(catalog.count, ManualAnswerPolicy.maximumCatalogLength)
        XCTAssertEqual(catalog.components(separatedBy: "\n").count, 40)
    }

    // MARK: 節の id の確かめ

    func testOnlyExistingUniqueSectionsUpToThree() {
        let sections = ["a", "b", "c", "d"].map { section($0) }
        func ids(_ raw: [String]) -> [String] {
            ManualAnswerPolicy.existingSections(ids: raw, in: sections).map(\.id)
        }
        XCTAssertEqual(ids(["x", "c", "c", "a", "", "b", "d"]), ["c", "a", "b"])
        XCTAssertEqual(ids(["[a]", " id: b ", "「c」"]), ["a", "b", "c"])
        XCTAssertEqual(ids(["ab", "A1", "見出し"]), [])
        XCTAssertEqual(ids([]), [])
    }

    // MARK: 画面の進みぐあい

    @MainActor
    private func waitUntilDone(_ assistant: ManualAssistant) async throws {
        for _ in 0..<200 where assistant.phase == .working { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @MainActor
    func testAssistantShowsAnswerNotFoundAndFailure() async throws {
        let expected = made("答え")
        let found = ManualAssistant { _, _ in .answered(expected) }
        found.ask("したい", sections: [])
        XCTAssertEqual(found.phase, .idle, "意味の無い入力で動いた")
        found.ask("記録を消したい", sections: [])
        XCTAssertEqual(found.phase, .working)
        try await waitUntilDone(found)
        XCTAssertEqual(found.phase, .answered(expected))

        let missing = ManualAssistant { _, _ in nil }
        missing.ask("記録を消したい", sections: [])
        try await waitUntilDone(missing)
        XCTAssertEqual(missing.phase, .notFound)

        let failing = ManualAssistant { _, _ in throw URLError(.unknown) }
        failing.ask("記録を消したい", sections: [])
        try await waitUntilDone(failing)
        guard case .failed(let message) = failing.phase else { return XCTFail("\(failing.phase)") }
        XCTAssertFalse(message.isEmpty)
    }

    /// 言葉を変えたあとに、前の質問の答えが出ない
    @MainActor
    func testOldAnswerDoesNotAppearAfterReset() async throws {
        let assistant = ManualAssistant { question, _ in
            // 途中で止められても、最後まで動いてしまうモデル
            if question == "前の質問" { try? await Task.sleep(nanoseconds: 100_000_000) }
            return .answered(made(question))
        }
        assistant.ask("前の質問", sections: [])
        assistant.reset()
        XCTAssertEqual(assistant.phase, .idle)
        assistant.ask("次の質問", sections: [])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(assistant.phase, .answered(made("次の質問")))
    }

    // MARK: 取りこぼしを減らす（2026-12-31）

    /// 返ってこないときは、時間で打ち切って近い説明を出す。あとから答えが来ても出さない
    @MainActor
    func testSlowModelIsCutOff() async throws {
        for (question, expected) in [("広告を消したい", ManualAssistant.Phase.nearby([sampleSections[2]])),
                                     ("明日の天気は？", .failed("時間がかかっています。もう一度お試しください。"))] {
            let slow = ManualAssistant(timeLimit: 0.05) { _, _ in
                // 止められても、最後まで動いてしまうモデル
                await withCheckedContinuation { done in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done.resume() }
                }
                return .answered(made("遅い答え"))
            }
            slow.ask(question, sections: sampleSections)
            try await Task.sleep(nanoseconds: 150_000_000)
            XCTAssertEqual(slow.phase, expected)
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(slow.phase, expected)
        }
    }

    /// 答えが出たあとに、時間切れの表示へ変わらない
    @MainActor
    func testAnswerStaysAfterTimeLimit() async throws {
        let answer = made("答え")
        let quick = ManualAssistant(timeLimit: 0.1) { _, _ in .answered(answer) }
        quick.ask("広告を消したい", sections: sampleSections)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(quick.phase, .answered(answer))
    }

    // MARK: AI は節を選ぶだけ（2026-12-31）

    /// 決めた id を返す偽物
    private final class FakeModel: ManualLanguageModel {
        private let ids: [String]
        private(set) var prompts: [String] = []

        init(ids: [String]) { self.ids = ids }

        func selectSectionIDs(instructions: String, prompt: String) async throws -> [String] {
            prompts.append(prompt)
            return ids
        }
    }

    private var sampleSections: [ManualFeed.Section] {
        [section("top", title: "はじめかた", body: "「開始」を押します。", phrases: ["遊び方を見たい"]),
         section("app-features", title: "できること", body: "模試や記録ができます。"),
         section("ads", title: "広告", body: "広告を消す機能はありません。", phrases: ["広告を消したい"]),
         section("mock", title: "模擬試験", body: "模試は「模試」から始めます。", phrases: ["本番の練習がしたい"])]
    }

    private func reply(_ question: String, ids: [String]) async throws -> ManualReply? {
        try await ManualAnswerer.answer(question: question, sections: sampleSections, model: FakeModel(ids: ids))
    }

    /// 返事の節の id。`answered` なら先頭が、いちばん合う節
    private func ids(_ reply: ManualReply?) -> [String] {
        switch reply {
        case .answered(let answer): return ["answered", answer.section.id] + answer.others.map(\.id)
        case .nearby(let sections): return ["nearby"] + sections.map(\.id)
        case nil: return []
        }
    }

    /// 出すのは、マニュアルにある節そのもの。無い id は使わない
    func testSelectedSectionIsShownAsWritten() async throws {
        let answered = try await reply("はじめたい", ids: ["no-such-section", "top"])
        XCTAssertEqual(answered, .answered(ManualAnswer(section: sampleSections[0], others: [])))
    }

    func testModelIsAskedOnceWithoutBodies() async throws {
        let model = FakeModel(ids: ["ads"])
        _ = try await ManualAnswerer.answer(question: "広告を消したい", sections: sampleSections, model: model)
        XCTAssertEqual(model.prompts.count, 1)
        for section in sampleSections { XCTAssertFalse(model.prompts[0].contains(section.body), section.id) }
    }

    func testMeaninglessQuestionNeverReachesModel() async throws {
        let model = FakeModel(ids: ["ads"])
        let nothing = try await ManualAnswerer.answer(question: "したい", sections: sampleSections, model: model)
        XCTAssertNil(nothing)
        XCTAssertTrue(model.prompts.isEmpty)
    }

    /// 一般的な説明の節は後ろへ回す。それしか無ければ出す
    func testGeneralSectionsComeLast() async throws {
        let both = try await reply("練習したい", ids: ["app-features", "mock"])
        XCTAssertEqual(ids(both), ["answered", "mock", "app-features"])
        let only = try await reply("アプリの紹介", ids: ["app-features"])
        XCTAssertEqual(ids(only), ["answered", "app-features"])
    }

    /// 「言葉で探す」で1つに決まる節を AI も選んでいれば、先頭にする。AI が選んでいなければ、先頭は変えない
    func testSingleSearchResultComesFirstWhenSelected() async throws {
        let agreed = try await reply("広告を消したい", ids: ["top", "ads"])
        XCTAssertEqual(ids(agreed), ["answered", "ads", "top"])
        let differed = try await reply("広告を消したい", ids: ["top"])
        XCTAssertEqual(ids(differed), ["answered", "top", "ads"])
    }

    /// AI が選べないときは、「近い説明」として出す
    func testNearbyWhenModelSelectsNothing() async throws {
        let found = try await reply("広告を消したい", ids: [])
        XCTAssertEqual(ids(found), ["nearby", "ads"])
        let related = try await reply("模試は何問？", ids: [])
        XCTAssertEqual(ids(related), ["nearby", "mock", "app-features"])
    }

    func testUnrelatedQuestionIsNotFound() async throws {
        for question in ["明日の天気は？", "月額いくら？", "株価を教えて", "いくら？"] {
            let nothing = try await reply(question, ids: [])
            XCTAssertNil(nothing, question)
        }
    }

    /// 使い方の画面そのものの説明は、質問の例文を含むので、ほかの節があれば外す
    func testHelpSectionIsDroppedWhenOthersExist() {
        let ads = section("ads"), help = section("help")
        XCTAssertEqual(ManualAnswerPolicy.withoutHelp([ads, help]).map(\.id), ["ads"])
        XCTAssertEqual(ManualAnswerPolicy.withoutHelp([help, ads]).map(\.id), ["help", "ads"], "使い方の画面についての質問では残す")
    }
}
