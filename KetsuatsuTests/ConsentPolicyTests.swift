import XCTest
@testable import Ketsuatsu

/// 広告の同意と ATT の順番（仕様書 1-5・1-14）。
final class ConsentPolicyTests: XCTestCase {

    // MARK: - ATT の次の動き

    /// 前面にいれば要求し、いなければ前面に戻るまで待つ。
    func testFirstRequestWaitsForForeground() {
        XCTAssertEqual(action(isAppActive: true, requestCount: 0), .request)
        XCTAssertEqual(action(isAppActive: false, requestCount: 0), .waitForForeground)
    }

    /// 未決定のまま戻ったら、前面にいる間に 1 回だけ出し直す。それでも未決定なら次に前面へ戻るまで止める。
    func testRetriesOnceOnlyWhileActive() {
        XCTAssertEqual(action(isAppActive: true, requestCount: 1), .request)
        XCTAssertEqual(action(isAppActive: false, requestCount: 1), .stopUntilNextForeground)
        XCTAssertEqual(action(isAppActive: true, requestCount: 2), .stopUntilNextForeground)
        XCTAssertEqual(action(isAppActive: false, requestCount: 2), .stopUntilNextForeground)
    }

    /// 決まっていれば、前面かどうかや回数に関わらず先へ進む。
    func testSettledTrackingIsNotRequestedAgain() {
        for isAppActive in [true, false] {
            for count in 0...2 {
                XCTAssertEqual(
                    ConsentPolicy.trackingAction(isUndetermined: false, isAppActive: isAppActive, requestCount: count),
                    .settled
                )
            }
        }
    }

    private func action(isAppActive: Bool, requestCount: Int) -> ConsentPolicy.TrackingAction {
        ConsentPolicy.trackingAction(isUndetermined: true, isAppActive: isAppActive, requestCount: requestCount)
    }

    // MARK: - 選んだ内容

    /// 同意が取れていない（値が無い・読めない）ときは同意画面を出す。
    func testUnknownConsentShowsScreen() {
        for stored in [nil, "", "broken"] as [String?] {
            let choice = ConsentPolicy.storedChoice(stored)
            XCTAssertNil(choice)
            XCTAssertTrue(ConsentPolicy.needsConsentScreen(choice: choice))
        }
        for choice in ConsentPolicy.Choice.allCases {
            XCTAssertFalse(ConsentPolicy.needsConsentScreen(choice: choice))
        }
    }

    /// 1.5 までに保存した値を、そのまま読める（更新した人に同意画面をもう一度出さない）。
    func testReadsChoiceSavedByEarlierVersions() {
        XCTAssertEqual(ConsentPolicy.storedChoice("personalized"), .personalized)
        XCTAssertEqual(ConsentPolicy.storedChoice("nonPersonalized"), .nonPersonalized)
    }

    /// 「興味に合わせない」では、GDPR は同意なし、CCPA は販売・共有しない。
    func testPrivacyValues() {
        XCTAssertTrue(ConsentPolicy.Choice.personalized.gdprConsent)
        XCTAssertFalse(ConsentPolicy.Choice.personalized.ccpaOptOut)
        XCTAssertFalse(ConsentPolicy.Choice.nonPersonalized.gdprConsent)
        XCTAssertTrue(ConsentPolicy.Choice.nonPersonalized.ccpaOptOut)
    }

    /// 初回の案内（「次へ」だけ）のあとは、ATT の答えで広告の種類を決める（Guideline 5.1.1(iv)）
    func testFirstChoiceFollowsTrackingAnswer() {
        XCTAssertEqual(ConsentPolicy.Choice.afterTracking(authorized: true), .personalized)
        XCTAssertEqual(ConsentPolicy.Choice.afterTracking(authorized: false), .nonPersonalized, "拒否・制限・未決定では、興味に合わせない")
    }
}
