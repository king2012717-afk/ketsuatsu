import XCTest
@testable import Ketsuatsu

/// 広告 SDK の返事を待つ状態（仕様書 1-10）。
final class AdLoadStateTests: XCTestCase {

    func testOnlyOneLoadAtATime() {
        var state = AdLoadState()
        XCTAssertNotNil(state.begin())
        XCTAssertNil(state.begin())

        state.succeed()
        XCTAssertNotNil(state.begin())
        XCTAssertTrue(state.fail())
        XCTAssertNotNil(state.begin())
    }

    /// 成功も失敗も返らないときは、時間切れで次の読み込みを始められる。
    func testTimeoutReleasesLoading() throws {
        var state = AdLoadState()
        let attempt = try XCTUnwrap(state.begin())

        XCTAssertTrue(state.expire(attempt))
        XCTAssertFalse(state.isLoading)
        XCTAssertNotNil(state.begin())
    }

    /// 返事が来たあと・次の回が始まったあとに届いた時間切れは、何も止めない。
    func testOldTimeoutIsIgnored() throws {
        var state = AdLoadState()
        let first = try XCTUnwrap(state.begin())
        state.succeed()
        XCTAssertFalse(state.expire(first))

        _ = state.begin()
        XCTAssertFalse(state.expire(first))
        XCTAssertTrue(state.isLoading)
    }

    /// 時間切れのあとに遅れて届いた失敗で、再試行を二重に数えない。
    func testLateFailureAfterTimeoutIsNotCountedTwice() throws {
        var state = AdLoadState()
        let attempt = try XCTUnwrap(state.begin())
        XCTAssertTrue(state.expire(attempt))
        XCTAssertFalse(state.fail())
    }

    /// 読み込んだあとの自動更新の失敗は、これまでどおり再試行の対象にする。
    func testFailureWithoutLoadingIsRetried() {
        var state = AdLoadState()
        XCTAssertTrue(state.fail())
    }
}
