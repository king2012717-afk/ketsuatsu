import UserNotifications
import XCTest
@testable import Ketsuatsu

/// 通知を登録できなかったことを記録し、次に前面へ戻ったときに登録し直すこと（監査 F589bc8db68・仕様書 2-18）。
final class ReminderStoreTests: XCTestCase {

    @MainActor
    private final class FakeCenter: ReminderNotificationCenter {
        struct AddFailure: Error {}

        var status = UNAuthorizationStatus.authorized
        /// 登録を失敗させる時刻（時）
        var failingHours: Set<Int> = []
        private(set) var pending: [String: UNNotificationRequest] = [:]

        func authorizationStatus() async -> UNAuthorizationStatus { status }
        func requestAuthorization() async throws -> Bool { status == .authorized }
        func pendingIdentifiers() async -> [String] { Array(pending.keys) }

        func removePending(identifiers: [String]) {
            for identifier in identifiers { pending[identifier] = nil }
        }

        func add(_ request: UNNotificationRequest) async throws {
            let hour = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.hour
            if let hour, failingHours.contains(hour) { throw AddFailure() }
            pending[request.identifier] = request
        }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "reminder-store-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 既定の 3 回（7・13・21 時）のうち 1 件が失敗しても、残りは登録し、失敗を数える。次の前面復帰で登録し直す。
    @MainActor
    func testFailedRegistrationIsRecordedAndRetriedOnForeground() async {
        let center = FakeCenter()
        let store = ReminderStore(defaults: defaults, center: center)
        center.failingHours = [13]

        await store.refreshForForeground()

        XCTAssertEqual(center.pending.count, 2)
        XCTAssertEqual(store.failedNotificationCount, 1)

        center.failingHours = []
        await store.refreshForForeground()

        XCTAssertEqual(center.pending.count, 3)
        XCTAssertEqual(store.failedNotificationCount, 0)
    }

    /// 通知が許可されていないことは、登録の失敗に数えない。
    @MainActor
    func testDeniedIsNotCountedAsFailure() async {
        let center = FakeCenter()
        center.status = .denied
        let store = ReminderStore(defaults: defaults, center: center)

        await store.synchronize()

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(store.failedNotificationCount, 0)
    }
}
