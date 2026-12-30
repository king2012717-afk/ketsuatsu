import XCTest
@testable import Ketsuatsu

/// YutarouLabs 共通の部品に必要な設定キー・ファイル・イベントが欠けていないか（仕様書 4-9）。
final class CommonComponentTests: XCTestCase {

    private var events: [(name: String, parameters: [String: Any])] = []

    override func setUp() {
        super.setUp()
        events = []
        AnalyticsService.send = { [weak self] name, parameters in
            self?.events.append((name, parameters))
        }
    }

    override func tearDown() {
        AnalyticsService.send = AnalyticsService.sendToFirebase
        super.tearDown()
    }

    func testInfoPlistHasRequiredKeys() {
        let info = Bundle.main.infoDictionary ?? [:]
        for key in ["LevelPlayAppKey", "LevelPlayBannerAdUnitID", "NSUserTrackingUsageDescription"] {
            XCTAssertFalse((info[key] as? String ?? "").isEmpty, key)
        }
        XCTAssertFalse((info["SKAdNetworkItems"] as? [Any] ?? []).isEmpty)
        XCTAssertEqual(info["ITSAppUsesNonExemptEncryption"] as? Bool, false)
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "うちの血圧記録")
        XCTAssertNil(info["GADApplicationIdentifier"], "AdMob の設定を戻さない（仕様書 1-11）")
    }

    func testPrivacyManifestIsBundled() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        let types = manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
        let tracking = types
            .filter { $0["NSPrivacyCollectedDataTypeTracking"] as? Bool == true }
            .compactMap { $0["NSPrivacyCollectedDataType"] as? String }
        XCTAssertEqual(
            Set(tracking),
            ["NSPrivacyCollectedDataTypeDeviceID", "NSPrivacyCollectedDataTypeAdvertisingData"]
        )
    }

    /// おすすめアプリは、表示とクリックの両方を同じパラメータで送る（仕様書 4-8）。
    func testRecommendedAppEvents() {
        AnalyticsService.recommendedAppImpression(destinationApp: "book", placement: "p", campaign: "c")
        AnalyticsService.recommendedAppClick(destinationApp: "book", placement: "p", campaign: "c")

        XCTAssertEqual(events.map(\.name), ["recommended_app_impression", "recommended_app_click"])
        for event in events {
            XCTAssertEqual(event.parameters as? [String: String], [
                "source_app": "ketsuatsu-record",
                "destination_app": "book",
                "placement": "p",
                "campaign": "c",
            ])
        }
    }

    /// 記録の完了では共通イベントも送る。送るのは記録方法と件数だけ。
    func testEntryCompletedEvents() {
        AppAnalytics.entryCompleted(.photoBatch, recordCount: 3)

        XCTAssertEqual(events.map(\.name), ["blood_pressure_entry_completed", "main_action_complete"])
        XCTAssertEqual(Set(events[0].parameters.keys), ["entry_method", "record_count"])
        XCTAssertEqual(events[1].parameters as? [String: String], ["action": "blood_pressure_entry"])
    }

    /// 「使い方・よくある質問」の「お問い合わせ」が開くページ（仕様書 2-25）。
    func testSupportURL() {
        XCTAssertEqual(YutarouAppsConfig.supportURL.absoluteString, "https://yutaroulabs.com/support/ketsuatsu-record/")
    }

    /// 「使い方・よくある質問」を開いている間だけ、バナーを作らない（仕様書 1-7）。
    @MainActor
    func testManualHidesBannerWhileOpen() {
        let navigation = AppNavigation()
        XCTAssertFalse(navigation.isManualOpen)
        navigation.manualDidOpen()
        XCTAssertTrue(navigation.isManualOpen)
        navigation.manualDidClose()
        XCTAssertFalse(navigation.isManualOpen)
        navigation.manualDidClose()
        navigation.manualDidOpen()
        XCTAssertTrue(navigation.isManualOpen, "余分に閉じても、次に開いたときは隠す")
    }
}
