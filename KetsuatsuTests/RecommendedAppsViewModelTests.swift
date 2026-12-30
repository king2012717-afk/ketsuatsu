import XCTest
@testable import Ketsuatsu

/// おすすめアプリを読み込めなかったときに、次に設定を開いたときに読み直すこと（監査 F96052d538a）。
final class RecommendedAppsViewModelTests: XCTestCase {

    @MainActor
    private final class Source {
        var apps: [YutarouApp] = []
        private(set) var fetchCount = 0

        func fetch() async -> [YutarouApp] {
            fetchCount += 1
            return apps
        }
    }

    private func app() throws -> YutarouApp {
        let json: [String: Any] = [
            "id": "book",
            "name": "うちの本棚",
            "description": "説明",
            "category": "life",
            "published": true,
            "iosUrl": "https://apps.apple.com/jp/app/id1234567890"
        ]
        return try JSONDecoder().decode(YutarouApp.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @MainActor
    func testReloadsUntilAppsAreFetched() async throws {
        let source = Source()
        let viewModel = YutarouRecommendedAppsViewModel(fetch: { await source.fetch() })

        await viewModel.loadIfNeeded()
        XCTAssertTrue(viewModel.apps.isEmpty)
        XCTAssertFalse(viewModel.isLoading)

        source.apps = [try app()]
        await viewModel.loadIfNeeded()
        XCTAssertEqual(viewModel.apps.map(\.id), ["book"])

        await viewModel.loadIfNeeded()
        XCTAssertEqual(source.fetchCount, 2, "取れたあとは読み直さない")
    }
}
