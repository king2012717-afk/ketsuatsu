import XCTest
@testable import Ketsuatsu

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

    func testAnswerPromptHasOnlyGivenBodies() throws {
        let sections = try manual()
        let chosen = sections.filter { ["start", "data", "trouble"].contains($0.id) }
        let prompt = ManualAnswerPolicy.answerPrompt(question: "記録を消したい", sections: chosen)
        for section in sections {
            XCTAssertEqual(prompt.contains(section.body), chosen.contains(section), section.id)
        }
    }

    func testLongBodiesAreCutAtLineEnds() {
        let line = String(repeating: "あ", count: 99)
        let long = Array(repeating: line, count: 50).joined(separator: "\n")
        let prompt = ManualAnswerPolicy.answerPrompt(question: "質問", sections: [
            section("short", body: "短い"), section("a", body: long), section("b", body: long),
        ])
        XCTAssertLessThan(prompt.count, ManualAnswerPolicy.maximumBodyLength + 200)
        XCTAssertGreaterThan(prompt.count, ManualAnswerPolicy.maximumBodyLength - 300, "余った分を使えていない")
        for part in prompt.components(separatedBy: "\n") where part.hasPrefix("あ") { XCTAssertEqual(part, line) }
        XCTAssertTrue(prompt.contains("id: b"))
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

    // MARK: 根拠の無い答えを止める

    private func check(_ text: String, ids: [String] = ["data"], isAnswered: Bool = true) throws -> ManualAnswer? {
        let candidates = try manual().filter { ["data", "start"].contains($0.id) }
        return ManualAnswerPolicy.answer(
            from: ManualRawAnswer(isAnswered: isAnswered, text: text, sectionIDs: ids), candidates: candidates)
    }

    func testGroundedAnswerIsShownWithItsSections() throws {
        let answer = try XCTUnwrap(check(" **「設定」**の「CSV で書き出す」を押し、共有画面で保存先を選びます。\n"))
        XCTAssertEqual(answer.text, "「設定」の「CSV で書き出す」を押し、共有画面で保存先を選びます。")
        XCTAssertEqual(answer.sections.map(\.id), ["data"])
        XCTAssertNotNil(try check("次の2つを行います。\n1. 書き出す\n2. 読み込む\n3. 見比べる\n4. 消す"))
        XCTAssertNotNil(try check("iPhone のヘルスケアから、過去1年分を取り込みます。"))
    }

    func testAnswerWithoutSourcesIsBlocked() throws {
        let text = "「設定」を開きます。"
        XCTAssertNotNil(try check(text))
        XCTAssertNil(try check(text, ids: []))
        XCTAssertNil(try check(text, ids: ["no-such-section"]))
        // マニュアルにはあるが、渡していない節
        XCTAssertNil(try check(text, ids: ["trouble"]))
    }

    func testEmptyOrDecliningAnswerIsBlocked() throws {
        for text in ["", " \n", "。", "**", "その操作は説明に書かれていません。", "申し訳ありませんが、お答えできません。"] {
            XCTAssertNil(try check(text), "「\(text)」")
        }
        XCTAssertNil(try check("「設定」を開きます。", isAnswered: false))
    }

    func testInventedNamesNumbersAndLinksAreBlocked() throws {
        XCTAssertNil(try check("「クラウド同期」を押します。"))
        XCTAssertNil(try check("月額500円で使えます。"))
        XCTAssertNil(try check("１２０件まで登録できます。"))
        XCTAssertNil(try check("https://example.com/help を開いてください。"))
        // 別の節には書いてあっても、根拠にした節に無ければ出さない
        XCTAssertNil(try check("「手で入力する」を選びます。", ids: ["data"]))
        XCTAssertNotNil(try check("「手で入力する」を選びます。", ids: ["start"]))
    }

    func testInventedLatinNamesAreBlocked() throws {
        XCTAssertNil(try check("Dropbox に保存できます。"))
        XCTAssertNil(try check("Ｂｌｕｅｔｏｏｔｈ でつなぎます。"))
        XCTAssertNotNil(try check("csv に保存できます。"))
    }

    /// 健康の判断や助言は出さない
    func testInventedMedicalAdviceIsBlocked() throws {
        for text in ["その値は高血圧です。", "すぐに病院へ行ってください。", "塩分を控えてください。", "正常な範囲です。",
                     "血圧が高いので安静にしてください。", "心配なら医療機関に相談してください。", "少し低めの値です。"] {
            XCTAssertNil(try check(text), text)
        }
        XCTAssertTrue(ManualAnswerPolicy.selectionInstructions.contains("病気"))
        XCTAssertTrue(ManualAnswerPolicy.answerInstructions.contains("病気"))
        // 節に書いてある言葉は使える
        let history = try manual().filter { $0.id == "history" }
        let raw = ManualRawAnswer(isAnswered: true, text: "グラフは診断する機能ではありません。", sectionIDs: ["history"])
        XCTAssertNotNil(ManualAnswerPolicy.answer(from: raw, candidates: history))
    }

    /// 今のマニュアルなら、どの3節を選ばれても本文が途中で切れない
    func testLongestSectionsAreNotCut() throws {
        let longest = try manual().sorted { $0.body.count > $1.body.count }.prefix(3)
        let prompt = ManualAnswerPolicy.answerPrompt(question: "質問", sections: Array(longest))
        for section in longest { XCTAssertTrue(prompt.contains(section.body), section.id) }
    }

    // MARK: 2段階の流れ

    private final class FakeModel: ManualLanguageModel {
        var ids: [String]
        var raw: ManualRawAnswer
        private(set) var prompts: [String] = []

        init(ids: [String], raw: ManualRawAnswer) {
            self.ids = ids
            self.raw = raw
        }

        func selectSectionIDs(instructions: String, prompt: String) async throws -> [String] {
            prompts.append(prompt)
            return ids
        }

        func answer(instructions: String, prompt: String) async throws -> ManualRawAnswer {
            prompts.append(prompt)
            return raw
        }
    }

    private let deletion = ManualRawAnswer(isAnswered: true, text: "「すべての記録を削除」を押します。", sectionIDs: ["data"])

    func testOnlySelectedBodiesReachSecondStage() async throws {
        let sections = try manual()
        let model = FakeModel(ids: ["data", "nothing", "trouble"], raw: deletion)
        let answer = try await ManualAnswerer.answer(question: "記録を全部消したい", sections: sections, model: model)
        XCTAssertEqual(answer?.sections.map(\.id), ["data"])
        XCTAssertEqual(model.prompts.count, 2)
        for section in sections {
            XCTAssertEqual(model.prompts[1].contains(section.body), ["data", "trouble"].contains(section.id), section.id)
        }
    }

    func testNoExistingSectionStopsBeforeSecondStage() async throws {
        for ids in [[], ["no-such-section"]] {
            let model = FakeModel(ids: ids, raw: deletion)
            let answer = try await ManualAnswerer.answer(question: "天気を知りたい", sections: try manual(), model: model)
            XCTAssertNil(answer)
            XCTAssertEqual(model.prompts.count, 1)
        }
    }

    func testMeaninglessQuestionNeverReachesModel() async throws {
        let model = FakeModel(ids: ["data"], raw: deletion)
        let answer = try await ManualAnswerer.answer(question: "したい", sections: try manual(), model: model)
        XCTAssertNil(answer)
        XCTAssertTrue(model.prompts.isEmpty)
    }

    // MARK: 画面の進みぐあい

    @MainActor
    private func waitUntilDone(_ assistant: ManualAssistant) async throws {
        for _ in 0..<200 where assistant.phase == .working { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @MainActor
    func testAssistantShowsAnswerNotFoundAndFailure() async throws {
        let expected = ManualAnswer(text: "答え", sections: [section("a")])
        let found = ManualAssistant { _, _ in expected }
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
            return ManualAnswer(text: question, sections: [])
        }
        assistant.ask("前の質問", sections: [])
        assistant.reset()
        XCTAssertEqual(assistant.phase, .idle)
        assistant.ask("次の質問", sections: [])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(assistant.phase, .answered(ManualAnswer(text: "次の質問", sections: [])))
    }
}
