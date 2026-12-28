import XCTest
@testable import Ketsuatsu

/// 「プライバシー設定 → ATT → 保存 → 広告の開始」の順番と、ATT が決まらないときの動き（仕様書 1-5・1-14）。
@MainActor
final class ConsentFlowTests: XCTestCase {

    /// 端末の代わり。`onRequest` で、ATT を要求したときに何が起きるかを決める。
    @MainActor
    private final class Device {
        var isUndetermined = true
        var isActive = true
        var events: [String] = []
        var onRequest: (Device) -> Void = { _ in }
        var onPause: (Device) -> Void = { _ in }

        func run() async {
            await ConsentFlow(
                applyPrivacySettings: { self.events.append("privacy") },
                isTrackingUndetermined: { self.isUndetermined },
                isAppActive: { self.isActive },
                waitUntilActive: {
                    self.events.append("wait")
                    self.isActive = true
                },
                requestTracking: {
                    self.events.append("att")
                    self.onRequest(self)
                },
                pauseBeforeRetry: {
                    self.events.append("pause")
                    self.onPause(self)
                },
                saveChoice: { self.events.append("save") },
                startAds: { self.events.append("start") }
            ).run()
        }
    }

    func testStartsAdsAfterTrackingIsAnswered() async {
        let device = Device()
        device.onRequest = { $0.isUndetermined = false }
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "att", "save", "start"])
    }

    func testSkipsRequestWhenAlreadyAnswered() async {
        let device = Device()
        device.isUndetermined = false
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "save", "start"])
    }

    /// 前面にいないときは、戻るまで待ってから要求する。
    func testWaitsForForegroundBeforeRequest() async {
        let device = Device()
        device.isActive = false
        device.onRequest = { $0.isUndetermined = false }
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "wait", "att", "save", "start"])
    }

    /// 画面が出そこなって未決定のまま戻ったら、1 回だけ出し直す。
    func testRetriesOnceWhenStillUndetermined() async {
        let device = Device()
        device.onPause = { $0.onRequest = { $0.isUndetermined = false } }
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "att", "pause", "att", "save", "start"])
    }

    /// 出し直しても未決定なら広告を始めない。選んだ内容は保存し、アプリは使える。次の回は ATT からやり直す。
    func testDoesNotStartAdsWhileUndeterminedAndRestartsNextTime() async {
        let device = Device()
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "att", "pause", "att", "save"])

        device.events = []
        device.onRequest = { $0.isUndetermined = false }
        await device.run()
        XCTAssertEqual(device.events, ["privacy", "att", "save", "start"])
    }

    /// 要求の途中や出し直す前に前面でなくなったら、裏では出し直さず、広告も始めない。
    func testDoesNotRetryAfterLeavingForeground() async {
        let duringRequest = Device()
        duringRequest.onRequest = { $0.isActive = false }
        await duringRequest.run()
        XCTAssertEqual(duringRequest.events, ["privacy", "att", "save"])

        let duringPause = Device()
        duringPause.onPause = { $0.isActive = false }
        await duringPause.run()
        XCTAssertEqual(duringPause.events, ["privacy", "att", "pause", "save"])
    }
}
