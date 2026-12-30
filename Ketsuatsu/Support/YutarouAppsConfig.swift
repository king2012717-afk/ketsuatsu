import Foundation

enum YutarouAppsConfig {
    static let endpoint = URL(string: "https://yutaroulabs.com/data/apps.json")!
    static let currentAppID = "ketsuatsu-record"
    /// 公式サイトのサポートのページ。「使い方・よくある質問」の画面（`ManualView`）の「お問い合わせ」からだけ開く。
    static let supportURL = URL(string: "https://yutaroulabs.com/support/ketsuatsu-record/")!
    static let currentCategory = "health"
    static let recommendationCount = 3
    static let sameCategoryCount = 2
    static let cacheLifetime: TimeInterval = 24 * 60 * 60
}
