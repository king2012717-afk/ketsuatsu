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
        let answer = answered(try await ManualAnswerer.answer(question: "記録を全部消したい", sections: sections, model: model))
        XCTAssertEqual(answer?.sections.map(\.id), ["data"])
        XCTAssertEqual(model.prompts.count, 2)
        for section in sections {
            XCTAssertEqual(model.prompts[1].contains(section.body), ["data", "trouble"].contains(section.id), section.id)
        }
    }

    func testNoExistingSectionStopsBeforeSecondStage() async throws {
        for ids in [[], ["no-such-section"]] {
            let model = FakeModel(ids: ids, raw: deletion)
            let answer = answered(try await ManualAnswerer.answer(question: "天気を知りたい", sections: try manual(), model: model))
            XCTAssertNil(answer)
            XCTAssertEqual(model.prompts.count, 1)
        }
    }

    func testMeaninglessQuestionNeverReachesModel() async throws {
        let model = FakeModel(ids: ["data"], raw: deletion)
        let answer = answered(try await ManualAnswerer.answer(question: "したい", sections: try manual(), model: model))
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
            return .answered(ManualAnswer(text: question, sections: []))
        }
        assistant.ask("前の質問", sections: [])
        assistant.reset()
        XCTAssertEqual(assistant.phase, .idle)
        assistant.ask("次の質問", sections: [])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(assistant.phase, .answered(ManualAnswer(text: "次の質問", sections: [])))
    }

    /// 返事のうち、AI の答え。近い説明・見つからないときは nil
    private func answered(_ reply: ManualReply?) -> ManualAnswer? {
        if case .answered(let answer) = reply { return answer }
        return nil
    }

    // MARK: 取りこぼしを減らす（2026-12-31）

    /// 決めた順に答えを返す偽物
    private final class ScriptedModel: ManualLanguageModel {
        private let ids: [String]
        private var answers: [ManualRawAnswer]
        private(set) var answerPrompts: [String] = []

        init(ids: [String], answers: [ManualRawAnswer]) {
            self.ids = ids
            self.answers = answers
        }

        func selectSectionIDs(instructions: String, prompt: String) async throws -> [String] { ids }

        func answer(instructions: String, prompt: String) async throws -> ManualRawAnswer {
            answerPrompts.append(prompt)
            return answers.removeFirst()
        }
    }

    private var sampleSections: [ManualFeed.Section] {
        [section("top", title: "はじめかた", body: "「開始」を押します。", phrases: ["遊び方を見たい"]),
         section("ads", title: "広告", body: "広告を消す機能はありません。", phrases: ["広告を消したい"]),
         section("mock", title: "模擬試験", body: "模試は「模試」から始めます。", phrases: ["本番の練習がしたい"])]
    }

    private let declined = ManualRawAnswer(isAnswered: false, text: "", sectionIDs: [])
    private let goodAds = ManualRawAnswer(isAnswered: true, text: "広告を消す機能はありません。", sectionIDs: ["ads"])
    private let inventedAds = ManualRawAnswer(isAnswered: true, text: "「広告オフ」を押します。", sectionIDs: ["ads"])

    /// AI が節を選べなくても、「言葉で探す」で見つかる節で答える
    func testSearchResultIsUsedWhenModelSelectsNothing() async throws {
        let model = ScriptedModel(ids: [], answers: [goodAds])
        let reply = try await ManualAnswerer.answer(question: "広告を消したい", sections: sampleSections, model: model)
        guard case .answered(let answer) = reply else { return XCTFail("\(String(describing: reply))") }
        XCTAssertEqual(answer.sections.map(\.id), ["ads"])
        XCTAssertEqual(model.answerPrompts.count, 1)
    }

    /// AI も「言葉で探す」も外れたときは、質問の漢字・カタカナの言葉で探した節を見せる
    func testRelatedSectionsAreUsedOnlyAsLastResort() {
        let sections = sampleSections
        XCTAssertEqual(ManualAnswerPolicy.relatedSections(to: "模試は何問？", in: sections).map(\.id), ["mock"])
        for question in ["明日の天気は？", "月額いくら？", "株価を教えて", "いくら？"] {
            XCTAssertEqual(ManualAnswerPolicy.relatedSections(to: question, in: sections), [], question)
        }
        XCTAssertEqual(ManualAnswerPolicy.candidates(selected: [sections[0]], found: [sections[1]], question: "模試は何問？",
                                                     in: sections).map(\.id), ["top", "ads"])
    }

    /// 確かめで止まったら、1回だけ作り直す。直れば出す
    func testBlockedAnswerIsRetriedOnce() async throws {
        let fixed = ScriptedModel(ids: ["ads"], answers: [inventedAds, goodAds])
        let reply = try await ManualAnswerer.answer(question: "広告を消したい", sections: sampleSections, model: fixed)
        guard case .answered(let answer) = reply else { return XCTFail("\(String(describing: reply))") }
        XCTAssertEqual(answer.text, goodAds.text)
        XCTAssertEqual(fixed.answerPrompts.count, 2)
        XCTAssertTrue(fixed.answerPrompts[1].hasPrefix(fixed.answerPrompts[0]), "説明と質問は同じものを渡す")
        XCTAssertFalse(fixed.answerPrompts[1].contains("広告オフ"), "止めた答えを渡さない")
    }

    /// 作り直しても通らない答えは出さず、近い説明だけを出す
    func testUngroundedAnswerNeverAppears() async throws {
        let model = ScriptedModel(ids: ["ads"], answers: [inventedAds, inventedAds])
        let reply = try await ManualAnswerer.answer(question: "広告を消したい", sections: sampleSections, model: model)
        XCTAssertEqual(reply, .nearby([sampleSections[1]]))
        XCTAssertEqual(model.answerPrompts.count, 2)
    }

    /// 答えられないと2回返ってきても、「言葉で探す」で見つかる説明は出す
    func testDeclinedAnswerFallsBackToSearch() async throws {
        let model = ScriptedModel(ids: ["top"], answers: [declined, declined])
        let reply = try await ManualAnswerer.answer(question: "広告を消したい", sections: sampleSections, model: model)
        XCTAssertEqual(reply, .nearby([sampleSections[1]]))
    }

    /// 使い方と関係の無い質問には、近い説明も出さない
    func testUnrelatedQuestionIsNotFound() async throws {
        let none = ScriptedModel(ids: [], answers: [])
        let nothing = try await ManualAnswerer.answer(question: "明日の天気は？", sections: sampleSections, model: none)
        XCTAssertNil(nothing)
        XCTAssertTrue(none.answerPrompts.isEmpty)

        // AI が関係の無い節を選んでも、答えられないと言えば、やり直さずに終わる
        let wrong = ScriptedModel(ids: ["top"], answers: [declined])
        let refused = try await ManualAnswerer.answer(question: "明日の天気は？", sections: sampleSections, model: wrong)
        XCTAssertNil(refused)
        XCTAssertEqual(wrong.answerPrompts.count, 1)
    }

    /// AI に渡した id の写しは除く。除けなければ出さない
    func testSectionIDDoesNotAppearInAnswer() {
        for text in ["「開始」を押します（説明 id: top）。", "「開始」を押します(id: top)。", "「開始」を押します[id:top]。"] {
            XCTAssertEqual(ManualAnswerPolicy.cleaned(text), "「開始」を押します。", text)
        }
        XCTAssertEqual(ManualAnswerPolicy.cleaned("「設定」"), "「設定」")
        XCTAssertEqual(ManualAnswerPolicy.cleaned("「動画広告を最後まで見るとヒントを追加できます」"), "動画広告を最後まで見るとヒントを追加できます")
        XCTAssertEqual(ManualAnswerPolicy.cleaned("「開始」を押し、次に「設定」を開いてから「終了」"), "「開始」を押し、次に「設定」を開いてから「終了」")
        for text in ["「開始」を押します。id: top", "top にあるとおり、「開始」を押します。"] {
            let raw = ManualRawAnswer(isAnswered: true, text: text, sectionIDs: ["top"])
            XCTAssertEqual(ManualAnswerPolicy.verdict(on: raw, candidates: sampleSections, question: ""), .blocked(sources: [sampleSections[0]]), text)
        }
    }

    /// 返ってこないときは、時間で打ち切って近い説明を出す。あとから答えが来ても出さない
    @MainActor
    func testSlowModelIsCutOff() async throws {
        for (question, expected) in [("広告を消したい", ManualAssistant.Phase.nearby([sampleSections[1]])),
                                     ("明日の天気は？", .failed("時間がかかっています。もう一度お試しください。"))] {
            let slow = ManualAssistant(timeLimit: 0.05) { _, _ in
                // 止められても、最後まで動いてしまうモデル
                await withCheckedContinuation { done in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done.resume() }
                }
                return .answered(ManualAnswer(text: "遅い答え", sections: []))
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
        let answer = ManualAnswer(text: "答え", sections: [])
        let quick = ManualAssistant(timeLimit: 0.1) { _, _ in .answered(answer) }
        quick.ask("広告を消したい", sections: sampleSections)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(quick.phase, .answered(answer))
    }

    /// 画面の名前や言葉は本文にあっても、つなぎ方が違う答えは出さない（どれも 2026-12-31 に本物の AI が返した答え）
    func testMisassembledAnswersAreNotConsistent() {
        func check(_ body: String, _ text: String, _ question: String = "使い方は？") -> Bool {
            ManualAnswerPolicy.isConsistent(text, question: question, in: [ManualFeed.Section(id: "a", title: "見出し", body: body)])
        }
        let resume = "1. 再開したいときは、ホームの「つづきから」を選びます。残せる途中の盤面は1つです。「破棄して始める」を選ぶと途中の盤面は消えます。残したいときは「つづきから遊ぶ」か「やめる」を選びます。"
        XCTAssertFalse(check(resume, "「つづきから」を選ぶと途中の盤面は消えます。"))
        XCTAssertTrue(check(resume, "「破棄して始める」を選ぶと途中の盤面は消えます。残したいときは「つづきから遊ぶ」か「やめる」を選びます。"))

        let audit = "「新しく監査する」で、リポジトリを選びます。\n\nいちばん上の「次にやること」には、いまの段階で次にすることが出ます。\n\n始める前に見積もりが出ます。\n\n「監査を始める」を押すと、コードを取り込みます。"
        XCTAssertFalse(check(audit, "次に「次にやること」のリストから、次のステップを選択します。"))
        XCTAssertTrue(check(audit, "「新しく監査する」でリポジトリを選び、見積もりを確認して「監査を始める」を押します。"))

        let swap = "「おねがいする」で、代わってほしい家事・相手を入れて送ります。\nポイントは多く出せません。\nお願いは、相手の端末のあそぶタブに出ます。"
        XCTAssertFalse(check(swap, "使いやすい端末で「おねがいする」を選び、代わってほしい家事・相手を入れて送ります。"))

        XCTAssertFalse(check("「設定アプリを開く」を押します。", "「設定」アプリを開く」を押します。"), "「」の数が合わない")
        XCTAssertTrue(check("動画を最後まで見ると、そこから1時間バナー広告が非表示になります。", "動画を最後まで見ると1時間広告が非表示になります。"))
        XCTAssertTrue(check("This app has no ads.", "There are no ads."), "日本語でない答えは見ない")
    }

    /// 「言葉で探す」で見つからない言い方でも、AI に渡した節に質問の言葉があれば近い説明にする
    func testRelatedSectionsAndMissingSourceID() {
        let ads = ManualFeed.Section(id: "ads", title: "広告", body: "広告を消す機能はありません。"), diary = ManualFeed.Section(id: "diary", title: "日記", body: "昨日の日記は直せます。"), help = ManualFeed.Section(id: "help", title: "使い方の見方", body: "「広告を消したい」のように入れます。")
        func ids(_ question: String) -> [String] { ManualAnswerPolicy.related([ads, diary], to: question).map(\.id) }
        XCTAssertEqual(ids("広告だけ消せる？"), ["ads"])
        XCTAssertEqual(ids("前に書いた日記は直せる？"), ["diary"])
        XCTAssertEqual(ids("明日の天気は？"), [])
        XCTAssertEqual(ids("株価を教えて"), [])

        XCTAssertEqual(ManualAnswerPolicy.sourceID(for: "広告を消す機能はありません。", in: [diary, ads]), "ads")
        XCTAssertNil(ManualAnswerPolicy.sourceID(for: "広告は1日で消えます。", in: [diary, ads]))
        XCTAssertNil(ManualAnswerPolicy.sourceID(for: "", in: [diary, ads]))

        XCTAssertEqual(ManualAnswerPolicy.withoutHelp([ads, help]).map(\.id), ["ads"])
        XCTAssertEqual(ManualAnswerPolicy.withoutHelp([help, ads]).map(\.id), ["help", "ads"], "使い方の画面についての質問では残す")
    }
}
