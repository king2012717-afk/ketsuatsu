import XCTest
@testable import Ketsuatsu

/// マニュアルの読み取り・控えの選び方・読み直しの間隔（仕様書 2-25）
final class ManualStoreTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 60 * 60

    private func json(app: String = "ketsuatsu-record", schema: String = "yl-manual-1", updatedAt: String = "2026-12-20",
                      title: String = "はじめかた", ids: [String] = ["start"], extra: [String: Any] = [:]) throws -> Data {
        let sections = ids.map { id -> [String: Any] in
            ["id": id, "title": title, "body": "本文"].merging(extra) { $1 }
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema": schema, "app": app, "lang": "ja", "updatedAt": updatedAt, "sections": sections,
        ])
    }

    private func feed(updatedAt: String, title: String = "はじめかた") throws -> ManualFeed {
        try XCTUnwrap(ManualFeed.parse(json(updatedAt: updatedAt, title: title), app: "ketsuatsu-record", lang: "ja"))
    }

    // MARK: 読み取り

    func testBundledCopyIsReadableAndHasPhrases() throws {
        let data = try XCTUnwrap(ManualLibrary.bundledData(), "同梱の控えが無い")
        let feed = try XCTUnwrap(ManualFeed.parse(data, app: ManualStore.app, lang: ManualStore.lang))
        for section in feed.sections {
            XCTAssertTrue((3...6).contains(section.phrases.count), section.id)
        }
        // アプリの中から直接開く節
        for id in ["start", "trouble"] { XCTAssertNotNil(feed.section(id: id), id) }
    }

    /// 公式サイトがあとで firstVersion・since を消しても、今のまま残っていても読める
    func testVersionFieldsAreIgnored() throws {
        XCTAssertNotNil(ManualFeed.parse(try json(), app: "ketsuatsu-record", lang: "ja"))
        XCTAssertNotNil(ManualFeed.parse(try json(extra: ["since": "9.9"]), app: "ketsuatsu-record", lang: "ja"))
    }

    func testWrongShapesAreRejected() throws {
        let broken: [Data] = [
            Data(), Data("<html></html>".utf8),
            try json(app: "neko-manager"), try json(schema: "yl-manual-2"), try json(updatedAt: "昨日"),
            try json(ids: []), try json(ids: ["a", "a"]), try json(title: ""),
        ]
        for data in broken { XCTAssertNil(ManualFeed.parse(data, app: "ketsuatsu-record", lang: "ja")) }
    }

    func testBlocks() {
        let body = "はじめの文\n続き\n\n### 小見出し\n1. 一つ目\n2. 二つ目\n- **太字**：説明\n終わり"
        XCTAssertEqual(ManualBlock.blocks(from: body), [
            .paragraph("はじめの文\n続き"), .heading("小見出し"), .numbered("1.", "一つ目"), .numbered("2.", "二つ目"),
            .bullet("**太字**：説明"), .paragraph("終わり"),
        ])
    }

    // MARK: 控えの選び方

    func testNewerOfSavedAndBundledIsUsed() throws {
        let old = try feed(updatedAt: "2026-12-20")
        let new = try feed(updatedAt: "2027-01-05")
        XCTAssertEqual(ManualStore.newest(saved: old, bundled: new), new)
        XCTAssertEqual(ManualStore.newest(saved: new, bundled: old), new)
        XCTAssertEqual(ManualStore.newest(saved: nil, bundled: old), old)
        XCTAssertEqual(ManualStore.newest(saved: old, bundled: nil), old)
        XCTAssertNil(ManualStore.newest(saved: nil, bundled: nil))
    }

    func testSavedWinsOnSameDate() throws {
        let saved = try feed(updatedAt: "2026-12-20", title: "保存済み")
        let bundled = try feed(updatedAt: "2026-12-20", title: "同梱")
        XCTAssertEqual(ManualStore.newest(saved: saved, bundled: bundled), saved)
    }

    func testOnlySameOrNewerFeedIsAdopted() throws {
        let saved = try feed(updatedAt: "2027-01-05")
        XCTAssertFalse(ManualStore.shouldAdopt(fetched: try feed(updatedAt: "2027-01-04"), saved: saved))
        XCTAssertTrue(ManualStore.shouldAdopt(fetched: try feed(updatedAt: "2027-01-05"), saved: saved))
        XCTAssertTrue(ManualStore.shouldAdopt(fetched: try feed(updatedAt: "2027-01-06"), saved: saved))
        XCTAssertTrue(ManualStore.shouldAdopt(fetched: saved, saved: nil))
    }

    // MARK: 読み直しの間隔

    private func shouldFetch(after interval: TimeInterval, lastVersion: String? = "1.6") -> Bool {
        ManualStore.shouldFetch(now: start.addingTimeInterval(interval), lastAttempt: start,
                                lastVersion: lastVersion, currentVersion: "1.6")
    }

    func testFetchesOnceADay() {
        XCTAssertTrue(ManualStore.shouldFetch(now: start, lastAttempt: nil, lastVersion: nil, currentVersion: "1.6"))
        XCTAssertFalse(shouldFetch(after: 0))
        XCTAssertFalse(shouldFetch(after: 23 * hour))
        XCTAssertTrue(shouldFetch(after: 24 * hour))
    }

    func testFetchesRightAwayAfterAppUpdate() {
        XCTAssertTrue(shouldFetch(after: 1, lastVersion: "1.5"))
    }

    func testFetchesWhenClockWasSetBack() {
        XCTAssertTrue(shouldFetch(after: -48 * hour))
    }

    func testOnlyOfficialSiteIsAccepted() {
        XCTAssertTrue(ManualStore.accepts(statusCode: 200, url: ManualStore.feedURL, byteCount: 100))
        XCTAssertFalse(ManualStore.accepts(statusCode: 404, url: ManualStore.feedURL, byteCount: 100))
        XCTAssertFalse(ManualStore.accepts(statusCode: 200, url: ManualStore.feedURL, byteCount: 0))
        XCTAssertFalse(ManualStore.accepts(statusCode: 200, url: ManualStore.feedURL, byteCount: 5_000_000))
        for other in ["http://yutaroulabs.com/a.json", "https://example.com/a.json",
                      "https://yutaroulabs.com.example.com/a.json"] {
            XCTAssertFalse(ManualStore.accepts(statusCode: 200, url: URL(string: other), byteCount: 100), other)
        }
    }

    /// サポートのページは「お問い合わせ」のボタンからだけ開く
    func testBodyLinksCannotOpenSupportPage() throws {
        for blocked in ["https://yutaroulabs.com/support/ketsuatsu-record/", "https://yutaroulabs.com/support",
                        "https://YutarouLabs.com/Support/", "https://www.yutaroulabs.com/support/",
                        "https://yutaroulabs.com//support/", "http://example.com/", "tel:0000", "/support/"] {
            XCTAssertFalse(ManualStore.canOpenFromBody(try XCTUnwrap(URL(string: blocked))), blocked)
        }
        for allowed in ["https://yutaroulabs.com/privacy/ketsuatsu-record/", "https://support.apple.com/ja-jp"] {
            XCTAssertTrue(ManualStore.canOpenFromBody(try XCTUnwrap(URL(string: allowed))), allowed)
        }
    }

    func testBundledCopyHasNoSupportPageLink() throws {
        let data = try XCTUnwrap(ManualLibrary.bundledData(), "同梱の控えが無い")
        let feed = try XCTUnwrap(ManualFeed.parse(data, app: ManualStore.app, lang: ManualStore.lang))
        for section in feed.sections { XCTAssertFalse(section.body.contains("/support"), section.id) }
        XCTAssertEqual(feed.section(id: "contact")?.body.contains("この画面の「お問い合わせ」から"), true)
    }

    // MARK: 保存

    /// サイトが前の内容に戻っても、保存済みの新しいものを消さない
    @MainActor
    func testOlderFeedDoesNotReplaceSavedCopy() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ManualStoreTests-\(UUID().uuidString)/ja.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let bundled = try json(updatedAt: "2026-12-30", title: "同梱")
        let saved = try json(updatedAt: "2027-01-05", title: "保存済み")
        let older = try json(updatedAt: "2027-01-01", title: "古い")
        XCTAssertTrue(ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6").adopt(saved))

        // 起動し直しながら2回届いても同じ
        for _ in 0..<2 {
            let library = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
            XCTAssertEqual(library.feed?.updatedAt, "2027-01-05")
            XCTAssertFalse(library.adopt(older))
            XCTAssertEqual(library.feed?.sections.first?.title, "保存済み")
            XCTAssertEqual(try Data(contentsOf: file), saved)
        }

        let library = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
        XCTAssertTrue(library.adopt(try json(updatedAt: "2027-01-05", title: "同じ日の直し")))
        XCTAssertEqual(library.feed?.sections.first?.title, "同じ日の直し")
        let next = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
        XCTAssertEqual(next.feed?.sections.first?.title, "同じ日の直し")
    }

    @MainActor
    func testBrokenSavedCopyIsReplaced() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ManualStoreTests-\(UUID().uuidString)/ja.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"updatedAt\": \"2099-01-01\"".utf8).write(to: file)
        let bundled = try json(updatedAt: "2026-12-30", title: "同梱")
        let site = try json(updatedAt: "2027-01-01", title: "公式サイト")

        let library = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
        XCTAssertEqual(library.feed?.sections.first?.title, "同梱")
        XCTAssertTrue(library.adopt(site))
        XCTAssertEqual(library.feed?.sections.first?.title, "公式サイト")
        XCTAssertEqual(try Data(contentsOf: file), site)
    }

    @MainActor
    func testFetchedManualIsSavedAndUsedNextLaunch() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ManualStoreTests-\(UUID().uuidString)/ja.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let bundled = try json(updatedAt: "2026-12-20", title: "同梱")

        let first = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
        XCTAssertEqual(first.feed?.sections.first?.title, "同梱")
        XCTAssertFalse(first.adopt(Data("<html></html>".utf8)))
        XCTAssertEqual(first.feed?.sections.first?.title, "同梱")
        XCTAssertTrue(first.adopt(try json(updatedAt: "2027-01-05", title: "公式サイト")))
        XCTAssertEqual(first.feed?.sections.first?.title, "公式サイト")

        let next = ManualLibrary(savedFileURL: file, bundled: bundled, appVersion: "1.6")
        XCTAssertEqual(next.feed?.sections.first?.title, "公式サイト")
    }

    // MARK: 公式サイトからの取得

    @MainActor
    private func makeLibrary(bundled: Data, version: String = "1.6", defaults: UserDefaults, file: URL,
                             download: @escaping ManualLibrary.Downloader) -> ManualLibrary {
        ManualLibrary(defaults: defaults, savedFileURL: file, bundled: bundled, appVersion: version, download: download)
    }

    /// 読めない・形が違うときは、控えのまま使える。失敗も1日1回に数える
    @MainActor
    func testFailedDownloadKeepsCopyAndWaitsADay() async throws {
        let suite = "ManualStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)/ja.json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let bundled = try json(updatedAt: "2026-12-30", title: "同梱")
        var replies: [Data?] = [nil, Data("<html></html>".utf8), try json(app: "hondana", updatedAt: "2027-02-01"),
                                try json(updatedAt: "2027-01-05", title: "公式サイト")]
        var versions: [String] = []
        let library = makeLibrary(bundled: bundled, defaults: defaults, file: file) { version in
            versions.append(version)
            return replies.removeFirst()
        }

        for day in 0..<3 {
            let now = start.addingTimeInterval(Double(day) * 24 * hour)
            await library.refreshIfNeeded(now: now)
            await library.refreshIfNeeded(now: now.addingTimeInterval(hour))
            XCTAssertEqual(versions.count, day + 1, "1日に2回読みに行った")
            XCTAssertEqual(library.feed?.sections.first?.title, "同梱")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "使えないものを保存した")
        }

        await library.refreshIfNeeded(now: start.addingTimeInterval(72 * hour))
        XCTAssertEqual(library.feed?.sections.first?.title, "公式サイト")
        XCTAssertEqual(versions, ["1.6", "1.6", "1.6", "1.6"])
    }

    /// 版が変わった最初の起動では、1日待たずに読む。読めなくても、前に保存したものが残る
    @MainActor
    func testAppUpdateFetchesRightAwayAndFailureKeepsSavedCopy() async throws {
        let suite = "ManualStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)/ja.json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let bundled = try json(updatedAt: "2026-12-30", title: "同梱")
        let site = try json(updatedAt: "2027-01-05", title: "公式サイト")
        await makeLibrary(bundled: bundled, defaults: defaults, file: file) { _ in site }.refreshIfNeeded(now: start)

        var count = 0
        let updated = makeLibrary(bundled: bundled, version: "1.7", defaults: defaults, file: file) { _ in
            count += 1
            return nil
        }
        await updated.refreshIfNeeded(now: start.addingTimeInterval(60))
        XCTAssertEqual(count, 1)
        XCTAssertEqual(updated.feed?.sections.first?.title, "公式サイト")
    }
}
