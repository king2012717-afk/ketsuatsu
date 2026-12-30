import Combine
import Foundation

/// マニュアルを用意する係。公式サイトから1日1回まで読んで端末に保存し、
/// 読めないときは保存済みと同梱の控えのうち新しいほうを使う（仕様書 2-25。判断は `ManualStore`）。
@MainActor
final class ManualLibrary: ObservableObject {
    static let shared = ManualLibrary()

    /// いま表示するマニュアル。同梱の控えがあるので、ふつうは nil にならない
    @Published private(set) var feed: ManualFeed?

    private enum Key {
        static let lastAttempt = "manual.lastAttempt.v1"
        static let lastVersion = "manual.lastVersion.v1"
    }

    /// 公式サイトから読む処理。引数はアプリの版。読めなければ nil（テストで差し替えられる）
    typealias Downloader = (_ appVersion: String) async -> Data?

    private let defaults: UserDefaults
    private let savedFileURL: URL
    private let bundledFeed: ManualFeed?
    /// 公式サイトから読んで保存したもの。無い・壊れていて読めないときは nil
    private var savedFeed: ManualFeed?
    private let appVersion: String
    private let download: Downloader
    private var isFetching = false

    init(
        defaults: UserDefaults = .standard,
        savedFileURL: URL = ManualLibrary.defaultSavedFileURL,
        bundled: Data? = ManualLibrary.bundledData(),
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        download: @escaping Downloader = ManualLibrary.downloadFromOfficialSite
    ) {
        self.defaults = defaults
        self.savedFileURL = savedFileURL
        self.appVersion = appVersion
        self.download = download
        bundledFeed = bundled.flatMap(Self.parse)
        savedFeed = (try? Data(contentsOf: savedFileURL)).flatMap(Self.parse)
        feed = ManualStore.newest(saved: savedFeed, bundled: bundledFeed)
    }

    nonisolated static var defaultSavedFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Manual", isDirectory: true)
            .appendingPathComponent("\(ManualStore.lang).json")
    }

    nonisolated static func bundledData() -> Data? {
        Bundle.main.url(forResource: ManualStore.bundledFileName, withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
    }

    nonisolated private static func parse(_ data: Data) -> ManualFeed? {
        ManualFeed.parse(data, app: ManualStore.app, lang: ManualStore.lang)
    }

    /// 起動したとき・前面に戻ったときに呼ぶ。読めなくても何も知らせない（控えで開けるため）。
    func refreshIfNeeded(now: Date = Date()) async {
        guard !isFetching,
              ManualStore.shouldFetch(now: now,
                                      lastAttempt: defaults.object(forKey: Key.lastAttempt) as? Date,
                                      lastVersion: defaults.string(forKey: Key.lastVersion),
                                      currentVersion: appVersion)
        else { return }
        isFetching = true
        defer { isFetching = false }
        defaults.set(now, forKey: Key.lastAttempt)
        defaults.set(appVersion, forKey: Key.lastVersion)

        guard let data = await download(appVersion) else { return }
        adopt(data)
    }

    /// 公式サイトから読んだものを保存する。形が違うもの・保存済みより古いものは捨てる。
    /// - Returns: 使ったら true
    @discardableResult
    func adopt(_ data: Data) -> Bool {
        guard let fetched = Self.parse(data),
              ManualStore.shouldAdopt(fetched: fetched, saved: savedFeed) else { return false }
        try? FileManager.default.createDirectory(at: savedFileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: savedFileURL, options: .atomic)
        savedFeed = fetched
        feed = ManualStore.newest(saved: fetched, bundled: bundledFeed)
        return true
    }

    nonisolated static func downloadFromOfficialSite(appVersion: String) async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: SameSiteRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: ManualStore.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("\(ManualStore.app)/\(appVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(ManualStore.lang, forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              ManualStore.accepts(statusCode: http.statusCode, url: http.url, byteCount: data.count)
        else { return nil }
        return data
    }
}

/// 公式サイトの外へ転送されたら、付いていかない
private final class SameSiteRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(ManualStore.isAllowed(request.url) ? request : nil)
    }
}
