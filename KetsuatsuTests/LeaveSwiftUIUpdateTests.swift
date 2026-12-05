import XCTest
@testable import Ketsuatsu

final class LeaveSwiftUIUpdateTests: XCTestCase {

    /// `leaveSwiftUIUpdate()` は、メインキューにすでに積まれている処理（＝いま進んでいる画面更新の続き）が
    /// 終わってから戻る。`await` を書いただけでは抜けないことの反対側を確かめる（仕様書 1-13）。
    @MainActor
    func testReturnsOnlyAfterWorkAlreadyQueuedOnMain() async {
        var order: [String] = []
        DispatchQueue.main.async { order.append("先に積まれた処理") }

        await leaveSwiftUIUpdate()
        order.append("広告 SDK を呼ぶところ")

        XCTAssertEqual(order, ["先に積まれた処理", "広告 SDK を呼ぶところ"])
    }

    /// 同意画面の選択や前面復帰で何度呼ばれても、毎回戻ってくる（止まったままにならない）。
    @MainActor
    func testReturnsEveryTime() async {
        for _ in 0..<5 { await leaveSwiftUIUpdate() }
    }
}
