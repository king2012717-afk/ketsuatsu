import IronSource
import SwiftUI
import UIKit

private enum AdConfig {
    static let appKey = AdConfiguration.appKey
    static let bannerUnitID = AdConfiguration.bannerUnitID
    static let isConfigured = AdConfiguration.isConfigured
}

/// LevelPlay SDK の初期化（アプリ起動中に 1 回だけ）。
/// 同意と ATT が終わってから `PrivacyConsentManager` が呼ぶ（仕様書 1-5）。起動時に直接呼ばない。
final class LevelPlayBannerController: ObservableObject {
    static let shared = LevelPlayBannerController()

    @Published private(set) var isReady = false
    /// 初期化の返事を待っている状態。返事が無いまま止まらないよう、待つ時間に上限がある（仕様書 1-10）。
    private var initialization = AdLoadState()
    /// 初期化に失敗したあとの再初期化の間隔と上限（仕様書 1-10）。
    private var initializationRetry = AdInitializationRetry()

    private init() {}

    func start() {
        guard !isReady, AdConfig.isConfigured, let attempt = initialization.begin() else { return }
        #if DEBUG
        // 仕様書 1-6：ビルド構成（Debug／Release）で広告を出し分けない。Debug でも本番の広告ユニットへ
        // 要求が飛ぶので、動作確認は LevelPlay の Test devices に登録した端末でだけ行う。
        // `setAdaptersDebug` はログを出すだけで、テスト広告になる保証ではない。
        // 手順は docs/広告の動作確認手順.md。
        print("[Ads] Debug ビルドでも本番の広告ユニットへ要求します。LevelPlay の Test devices に登録した端末でだけ確認し、広告には触れないでください（docs/広告の動作確認手順.md）")
        print("[Ads] この端末の IDFV（Test devices に登録する値）: \(UIDevice.current.identifierForVendor?.uuidString ?? "取得できません")")
        LevelPlay.setAdaptersDebug(true)
        #endif
        let request = LPMInitRequestBuilder(appKey: AdConfig.appKey).build()
        LevelPlay.initWith(request) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    #if DEBUG
                    print("[Ads] LevelPlay 初期化失敗: \(error.localizedDescription)")
                    #endif
                    if self.initialization.fail() { self.initializationRetry.recordFailure() }
                    return
                }
                self.initialization.succeed()
                self.isReady = true
            }
        }
        // 成功も失敗も返らないときは失敗として数え、次に前面へ戻ったときに初期化し直せるようにする。
        DispatchQueue.main.asyncAfter(deadline: .now() + AdLoadState.timeout) { [weak self] in
            guard let self, self.initialization.expire(attempt) else { return }
            #if DEBUG
            print("[Ads] LevelPlay の初期化の返事が無いため、待つのをやめます")
            #endif
            self.initializationRetry.recordFailure()
        }
    }

    /// 初期化に失敗していたら、間隔と上限の範囲でもう一度初期化する。アプリが前面に出たときに呼ぶ
    /// （圏外で失敗したまま、アプリを終了するまで広告が出ない状態にしないため）。
    func retryIfInitializationFailed() {
        guard !isReady, !initialization.isLoading, initializationRetry.shouldRetry() else { return }
        start()
    }
}

/// バナーを置く入れ物。`LPMBannerAdView` の生成と読み込みは `makeUIView` の中では行わず、
/// SwiftUI の更新処理から抜けてから行う（仕様書 1-13：広告オブジェクトの生成とロードも SDK の呼び出し）。
private struct LevelPlayBannerRepresentable: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        let coordinator = context.coordinator
        Task { @MainActor in
            await leaveSwiftUIUpdate()
            coordinator.attachBanner(to: container)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detachBanner()
    }

    private static func topViewController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .rootViewController
        var current = root
        while let presented = current?.presentedViewController { current = presented }
        return current
    }

    /// 読み込みに失敗したときは、間隔を延ばしながら上限回数まで再試行する（仕様書 1-10）。
    /// アプリが背面にいる間は再試行せず、前面に戻ってから試す。
    final class Coordinator: NSObject, LPMBannerAdViewDelegate {
        private(set) var banner: LPMBannerAdView?
        private var retryPolicy = AdRetryPolicy()
        private var pendingRetry: DispatchWorkItem?
        private var waitsForForeground = false
        /// 読み込み中か。同時に読み込むのは 1 件まで。SDK の返事を待つ時間に上限がある（仕様書 1-10）。
        private var loadState = AdLoadState()
        private var pendingTimeout: DispatchWorkItem?
        private var foregroundObserver: NSObjectProtocol?

        override init() {
            super.init()
            foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.retryIfWaitingForForeground()
            }
        }

        deinit {
            pendingRetry?.cancel()
            pendingTimeout?.cancel()
            if let foregroundObserver {
                NotificationCenter.default.removeObserver(foregroundObserver)
            }
        }

        /// バナーの View がもう画面から外されたか（生成の前に外された場合は作らない）。
        private var isDismantled = false

        /// バナーを作って入れ物に置き、読み込みを 1 回だけ始める。
        func attachBanner(to container: UIView) {
            guard !isDismantled, banner == nil else { return }
            let view = LPMBannerAdView(adUnitId: AdConfig.bannerUnitID)
            view.setDelegate(self)
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            banner = view
            load()
        }

        private func load() {
            guard !loadState.isLoading, let banner else { return }
            guard let viewController = LevelPlayBannerRepresentable.topViewController() else {
                // 画面がまだ取れないときは、読み込みの失敗と同じように間隔をあけて試す。
                scheduleRetry()
                return
            }
            guard let attempt = loadState.begin() else { return }
            scheduleTimeout(for: attempt)
            banner.loadAd(with: viewController)
        }

        /// SDK が成功も失敗も返さないときは、読み込みの失敗と同じように扱う。
        private func scheduleTimeout(for attempt: Int) {
            pendingTimeout?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.loadState.expire(attempt) else { return }
                #if DEBUG
                print("[Ads] バナーの読み込みの返事が無いため、待つのをやめます")
                #endif
                self.scheduleRetry()
            }
            pendingTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + AdLoadState.timeout, execute: work)
        }

        func detachBanner() {
            isDismantled = true
            pendingRetry?.cancel()
            pendingTimeout?.cancel()
            guard let banner else { return }
            self.banner = nil
            banner.removeFromSuperview()
            // SwiftUI の更新処理の中で呼ばれるので、抜けてから SDK を呼ぶ（仕様書 1-13）。
            Task { @MainActor in
                await leaveSwiftUIUpdate()
                banner.destroy()
            }
        }

        func didLoadAd(with adInfo: LPMAdInfo) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loadState.succeed()
                self.pendingTimeout?.cancel()
                // 時間切れのあとに遅れて成功したときは、予約した再試行を取りやめる。
                self.pendingRetry?.cancel()
                self.waitsForForeground = false
                self.retryPolicy.reset()
            }
        }

        func didFailToLoadAd(withAdUnitId adUnitId: String, error: Error) {
            #if DEBUG
            print("[Ads] バナー読み込み失敗: \(error.localizedDescription)")
            #endif
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadState.fail() else { return }
                self.pendingTimeout?.cancel()
                self.scheduleRetry()
            }
        }

        private func scheduleRetry() {
            pendingRetry?.cancel()
            guard let delay = retryPolicy.nextDelay() else {
                #if DEBUG
                print("[Ads] 再試行の上限に達したため、バナーの読み込みをやめます")
                #endif
                return
            }
            let work = DispatchWorkItem { [weak self] in
                self?.reload()
            }
            pendingRetry = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func reload() {
            guard UIApplication.shared.applicationState == .active else {
                waitsForForeground = true
                return
            }
            load()
        }

        private func retryIfWaitingForForeground() {
            guard waitsForForeground else { return }
            waitsForForeground = false
            reload()
        }

        func didClickAd(with adInfo: LPMAdInfo) {}
        func didDisplayAd(with adInfo: LPMAdInfo) {}
        func didFailToDisplayAd(with adInfo: LPMAdInfo, error: Error) {}
        func didLeaveApp(with adInfo: LPMAdInfo) {}
        func didExpandAd(with adInfo: LPMAdInfo) {}
        func didCollapseAd(with adInfo: LPMAdInfo) {}
    }
}

/// 画面上部の常設バナー。同意と ATT が終わり、SDK の初期化が成功するまで View 自体を作らない（仕様書 1-7）。
/// 「使い方・よくある質問」を開いている間も作らない。
struct AdBanner: View {
    @ObservedObject private var controller = LevelPlayBannerController.shared
    @Environment(PrivacyConsentManager.self) private var consent

    var body: some View {
        if AdConfiguration.isEnabled, !AppNavigation.shared.isManualOpen, consent.canRequestAds, controller.isReady {
            LevelPlayBannerRepresentable()
                .frame(width: 320, height: 50)
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground))
                .accessibilityLabel("広告")
        }
    }
}
