import SwiftUI

/// おすすめアプリの読み込みと、表示の回数の記録。
///
/// 共通部品からの変更点（仕様書 4-9）：読み直しのきっかけを設定画面に置くため、設定画面が持つ形にしている。
/// 欄が空のときは欄の `.task` が動かないことがあり、読み込みに失敗すると欄が出ないままになるため（監査 F96052d538a）。
@MainActor
final class YutarouRecommendedAppsViewModel: ObservableObject {
    @Published private(set) var apps: [YutarouApp] = []
    @Published private(set) var isLoading = true
    private let fetch: () async -> [YutarouApp]
    private var isFetching = false
    /// recommended_app_impression をいつ送るかの記録（半分以上見えたか・前面の間に送ったか）。
    private var impressions = ImpressionTracker()

    /// - Parameter fetch: 一覧を読み込む処理（テストで差し替えられる）。
    init(fetch: @escaping () async -> [YutarouApp]) {
        self.fetch = fetch
    }

    convenience init(currentAppID: String, currentCategory: String) {
        self.init(fetch: {
            await YutarouAppsService.loadRecommendations(
                currentAppID: currentAppID,
                currentCategory: currentCategory
            )
        })
    }

    /// まだ 1 件も取れていなければ読み込む。設定画面を開くたびに呼ぶ。
    func loadIfNeeded() async {
        guard apps.isEmpty, !isFetching else { return }
        isFetching = true
        isLoading = true
        defer {
            isFetching = false
            isLoading = false
        }
        apps = await fetch()
    }

    /// 行の見えている割合が変わったときに呼ぶ。今回送るべきなら true を返す。
    func shouldLogImpression(for app: YutarouApp, visibleFraction: Double) -> Bool {
        impressions.update(id: app.id, visibleFraction: visibleFraction)
    }

    /// アプリが背面に回ったら、表示の回数を数え直す。
    func didEnterBackground() {
        impressions.didEnterBackground()
    }

    /// アプリが前面に戻ったとき、見えている行のうちまだ送っていないアプリを返す。
    func appsToLogOnBecomingActive() -> [YutarouApp] {
        let ids = Set(impressions.didBecomeActive())
        return apps.filter { ids.contains($0.id) }
    }
}

/// 設定画面などに埋め込める、YutarouLabs共通のおすすめアプリ一覧。
struct YutarouLabsRecommendedApps: View {
    /// 読み込み（`loadIfNeeded()`）は、この欄を置く画面が、開くたびに呼ぶ。
    @ObservedObject private var viewModel: YutarouRecommendedAppsViewModel
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    init(viewModel: YutarouRecommendedAppsViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        Section {
            if viewModel.isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(viewModel.apps) { app in
                    Button {
                        if let url = app.iosURL {
                            AnalyticsService.recommendedAppClick(
                                destinationApp: app.id,
                                placement: "settings_recommendations",
                                campaign: "yutaroulabs_cross_promo"
                            )
                            openURL(url)
                        }
                    } label: {
                        recommendationRow(for: app)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("App Storeで開きます")
                    .onVisibleFractionChange { fraction in
                        // 行の半分以上が画面に入ったときだけ、前面にいる間アプリごとに 1 回送る（仕様書 4-8）。
                        guard viewModel.shouldLogImpression(for: app, visibleFraction: fraction) else { return }
                        logImpression(of: app)
                    }
                }
            }
        } header: {
            if viewModel.isLoading || !viewModel.apps.isEmpty {
                Text("YutarouLabsのおすすめ")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                viewModel.didEnterBackground()
            case .active:
                viewModel.appsToLogOnBecomingActive().forEach(logImpression)
            default:
                break
            }
        }
    }

    private func logImpression(of app: YutarouApp) {
        AnalyticsService.recommendedAppImpression(
            destinationApp: app.id,
            placement: "settings_recommendations",
            campaign: "yutaroulabs_cross_promo"
        )
    }

    private func recommendationRow(for app: YutarouApp) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: app.iconURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    iconPlaceholder
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: Theme.appIconCornerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(app.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    private var iconPlaceholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.appIconCornerRadius, style: .continuous)
                .fill(.secondary.opacity(0.15))
            Image(systemName: "square.grid.2x2.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }
}
