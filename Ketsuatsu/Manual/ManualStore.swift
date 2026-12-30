import Foundation

/// どのマニュアルを使うか・いつ読み直すかの判断（仕様書 2-25）。Foundation だけに依存し、単体テストできる。
enum ManualStore {
    static let app = "ketsuatsu-record"
    static let lang = "ja"
    /// 読みに行く先はここだけ。送るのはアプリの slug・言語（URL）と版（User-Agent）だけ
    static let feedURL = URL(string: "https://yutaroulabs.com/data/manuals/ketsuatsu-record/ja.json")!
    static let bundledFileName = "manual-ketsuatsu-record-ja"
    static let minimumInterval: TimeInterval = 24 * 60 * 60
    static let maximumBytes = 1_000_000

    /// 読み直してよいか。1日1回まで。ただし、アプリの版が変わった最初の起動では1日待たない。
    /// - Parameters:
    ///   - lastAttempt: 前に読みに行った時刻（失敗したときも含む）。まだなら nil
    ///   - lastVersion: そのときのアプリの版
    static func shouldFetch(now: Date, lastAttempt: Date?, lastVersion: String?, currentVersion: String) -> Bool {
        guard let lastAttempt, lastVersion == currentVersion else { return true }
        // 端末の時計が戻されて「前回」が未来になっているときは、いつまでも読まなくなるので読み直す
        return lastAttempt > now || now.timeIntervalSince(lastAttempt) >= minimumInterval
    }

    /// 保存済みと同梱の控えのうち、`updatedAt` が新しいほう。同じ日付なら保存済み
    /// （同じ日にサイトで直したものは、公式サイトから読んだほうが新しいため）。
    static func newest(saved: ManualFeed?, bundled: ManualFeed?) -> ManualFeed? {
        guard let saved else { return bundled }
        guard let bundled else { return saved }
        return bundled.updatedAt > saved.updatedAt ? bundled : saved
    }

    /// 公式サイトから届いたものを、保存済みと取り替えてよいか。サイトが前の内容に戻ったときなど、
    /// 保存済みより古いものでは取り替えない。同じ日付なら、同じ日に直したものかもしれないので取り替える。
    /// - Parameter saved: 無い・壊れていて読めないときは nil
    static func shouldAdopt(fetched: ManualFeed, saved: ManualFeed?) -> Bool {
        guard let saved else { return true }
        return fetched.updatedAt >= saved.updatedAt
    }

    /// 公式サイトの返事を受け取ってよいか。転送された先が別の場所なら使わない
    static func accepts(statusCode: Int, url: URL?, byteCount: Int) -> Bool {
        statusCode == 200 && isAllowed(url) && byteCount > 0 && byteCount <= maximumBytes
    }

    static func isAllowed(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == feedURL.host
    }

    /// 本文のリンクを開いてよいか。https だけ。
    /// サポートのページは「お問い合わせ」のボタンからだけ開くので、本文からは開かない
    static func canOpenFromBody(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        let isOfficialSite = host == feedURL.host || host == "www.yutaroulabs.com"
        return !(isOfficialSite && url.pathComponents.dropFirst().first?.lowercased() == "support")
    }
}
