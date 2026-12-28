import XCTest
@testable import Ketsuatsu

/// 広告の同意と ATT の順番（仕様書 1-5・1-14）。
final class ConsentPolicyTests: XCTestCase {

    /// どちらを選んでも、ATT が未決定なら「設定 → ATT → 広告の開始」の順に進む。
    func testTrackingIsRequestedForEveryChoice() {
        for choice in ConsentPolicy.Choice.allCases {
            XCTAssertEqual(
                ConsentPolicy.steps(after: choice, isTrackingUndetermined: true),
                [.applyPrivacySettings, .requestTracking, .startAds],
                choice.rawValue
            )
        }
    }

    /// ATT に答え済みなら、もう一度は出さない。
    func testTrackingIsNotRequestedTwice() {
        for choice in ConsentPolicy.Choice.allCases {
            XCTAssertEqual(
                ConsentPolicy.steps(after: choice, isTrackingUndetermined: false),
                [.applyPrivacySettings, .startAds],
                choice.rawValue
            )
        }
    }

    /// 同意が取れていない（値が無い・読めない）ときは同意画面を出す。そこでどちらを選んでも ATT まで進む。
    func testUnknownConsentShowsScreenAndStillReachesTracking() {
        for stored in [nil, "", "broken"] as [String?] {
            let choice = ConsentPolicy.storedChoice(stored)
            XCTAssertNil(choice)
            XCTAssertTrue(ConsentPolicy.needsConsentScreen(choice: choice))
        }
        for choice in ConsentPolicy.Choice.allCases {
            XCTAssertFalse(ConsentPolicy.needsConsentScreen(choice: choice))
            XCTAssertTrue(ConsentPolicy.steps(after: choice, isTrackingUndetermined: true).contains(.requestTracking))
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
}
