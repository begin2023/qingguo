import SwiftUI
import Openhongguo
import UIKit

extension Color {
    static let coral = Color(red: 0.96, green: 0.19, blue: 0.27)
}

enum PhoneTestEnvironment {
    static let enabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-GuoguoUITest")
        #else
        false
        #endif
    }()

    @MainActor static let store: UserDefaults = {
        guard enabled else { return .standard }
        let suite = "local.guomu.GuoguoPhone.UITests"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        if ProcessInfo.processInfo.arguments.contains("-GuoguoUITestReset") {
            defaults.removePersistentDomain(forName: suite)
        }
        if ProcessInfo.processInfo.arguments.contains("-GuoguoUITestHistory") {
            let records = (1...3).map { number in
                ProgressRecord(drama: Drama(id: "history-fixture-\(number)", title: "历史测试 \(number)", cover: "", count: 3), episode: number, seconds: 10)
            }
            defaults.set(try? JSONEncoder().encode(records), forKey: "history")
        }
        if ProcessInfo.processInfo.arguments.contains("-GuoguoUITestGroupedHistory") {
            let seasons = (1...12).map { number in
                Season(seriesId: "grouped-history-\(number)", title: "叠放测试 第\(number)季",
                       index: number, episodeCount: 20)
            }
            let album = Album(id: "grouped-history-album", title: "叠放测试", seasons: seasons)
            let records = seasons.map { season in
                ProgressRecord(
                    drama: Drama(id: season.seriesId, title: season.title, cover: "", count: season.episodeCount),
                    episode: season.index,
                    seconds: 10,
                    updatedAt: Date(timeIntervalSince1970: Double(100 - season.index))
                )
            }
            defaults.set(try? JSONEncoder().encode(records), forKey: "history")
            defaults.set(try? JSONEncoder().encode([album]), forKey: "historyAlbums")
        }
        if let appearance = testAppearance {
            defaults.set(appearance.rawValue, forKey: "appearance")
        }
        return defaults
    }()

    private static let testAppearance: Appearance? = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-GuoguoUITestAppearance"),
              arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "light": return .light
        case "dark": return .dark
        case "system": return .system
        default: return nil
        }
        #else
        return nil
        #endif
    }()

    static let localAccessFile = enabled ? "local-access-uitests.plist" : "local-access.plist"

    static let lanEnabled: Bool = {
        #if DEBUG
        !enabled || ProcessInfo.processInfo.arguments.contains("-GuoguoUITestLAN")
        #else
        true
        #endif
    }()
}

@MainActor
final class PhoneOrientationController {
    static let shared = PhoneOrientationController()

    private enum Rotation {
        case automatic, manualLandscape, preservingLandscape
    }

    private var owner: UUID?
    private var rotation = Rotation.automatic

    var supportedOrientations: UIInterfaceOrientationMask {
        owner != nil || rotation == .preservingLandscape ? .landscape : .allButUpsideDown
    }

    private init() {}

    func rotatePlayer(toLandscape landscape: Bool) {
        guard owner == nil else { return }
        rotation = landscape ? .manualLandscape : .automatic
        requestGeometryUpdate(landscape ? .landscape : .portrait)
    }

    func playerSceneChanged(from previous: ScenePhase, to phase: ScenePhase) {
        guard owner == nil else { return }
        if previous == .active, rotation == .manualLandscape {
            // Capture the visible orientation before UIKit reorients the inactive scene.
            guard activeWindowScene?.effectiveGeometry.interfaceOrientation.isLandscape == true else {
                rotation = .automatic
                return
            }
            rotation = .preservingLandscape
            refreshSupportedOrientations()
        } else if phase == .active, rotation == .preservingLandscape {
            resumeLandscape()
        }
    }

    func playerDismissed() {
        guard rotation != .automatic else { return }
        let wasPreserving = rotation == .preservingLandscape
        rotation = .automatic
        if wasPreserving { refreshSupportedOrientations() }
        guard owner == nil, !UIDevice.current.orientation.isLandscape else { return }
        requestGeometryUpdate(.portrait)
    }

    func isLocked(by owner: UUID) -> Bool {
        self.owner == owner
    }

    func lock(owner: UUID) {
        guard self.owner == nil || self.owner == owner else { return }
        adopt(owner: owner)
    }

    func adopt(owner: UUID) {
        self.owner = owner
        refreshSupportedOrientations()
        requestGeometryUpdate(.landscape)
    }

    func unlock(owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        resumeLandscape()
    }

    private func resumeLandscape() {
        // Remember which side was up before UIKit refreshes its orientation mask.
        let target: UIInterfaceOrientationMask = switch activeWindowScene?.effectiveGeometry.interfaceOrientation {
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: .landscape
        }
        rotation = .manualLandscape
        UIView.performWithoutAnimation {
            refreshSupportedOrientations()
            requestGeometryUpdate(target)
        }
    }

    func release(owner: UUID) {
        guard self.owner == owner else { return }
        let target = dismissalTarget()
        self.owner = nil
        if target == .portrait { rotation = .automatic }
        refreshSupportedOrientations()
        requestGeometryUpdate(target)
    }

    private func dismissalTarget() -> UIInterfaceOrientationMask {
        switch UIDevice.current.orientation {
        case .portrait, .portraitUpsideDown:
            return .portrait
        case .landscapeLeft, .landscapeRight:
            return .landscape
        default:
            let interface = activeWindowScene?.interfaceOrientation
            return interface == .portrait || interface == .portraitUpsideDown ? .portrait : .landscape
        }
    }

    private func refreshSupportedOrientations() {
        guard let scene = activeWindowScene else { return }
        for window in scene.windows {
            var controller = window.rootViewController
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            while let presented = controller?.presentedViewController {
                controller = presented
                controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }

    private func requestGeometryUpdate(_ mask: UIInterfaceOrientationMask) {
        activeWindowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            Diagnostics.record("orientation.update.failed", ["message": error.localizedDescription])
        }
    }

    private var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

@MainActor
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PhoneOrientationController.shared.supportedOrientations
    }
}

@main
struct GuoguoApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @State private var library: Library?
    @State private var failed = false
    @AppStorage("appearance", store: PhoneTestEnvironment.store) private var appearance = Appearance.system

    init() {
        if PhoneTestEnvironment.enabled,
           ProcessInfo.processInfo.arguments.contains("-GuoguoUITestReset") {
            try? FileManager.default.removeItem(
                at: URL.applicationSupportDirectory.appending(path: PhoneTestEnvironment.localAccessFile)
            )
        }
        if FileManager.default.fileExists(atPath: Media.cache.path) {
            do { try FileManager.default.removeItem(at: Media.cache) }
            catch { Diagnostics.record("cache.cleanup.failed", error: error) }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let library {
                    PhoneRoot(library: library).environment(library)
                } else if failed {
                    ContentUnavailableView {
                        Label("无法打开轻果", systemImage: "exclamationmark.circle")
                    } actions: { Button("重试", action: start) }
                } else {
                    ProgressView().onAppear(perform: start)
                }
            }
            .tint(.coral)
            .preferredColorScheme(appearance.scheme)
        }
    }

    private func start() {
        do {
            let client = try OpenhongguoClient.create(options: .init(logger: { Diagnostics.record("sdk", ["message": $0]) }))
            library = Library(client: client, defaults: PhoneTestEnvironment.store)
        } catch {
            failed = true
            Diagnostics.record("sdk.init.failed", error: error)
        }
    }
}

private struct PhoneRoot: View {
    @Bindable var library: Library
    @Environment(\.scenePhase) private var phase
    @State private var chart = Chart.hot
    @State private var sync = PhoneSyncCoordinator()

    var body: some View {
        TabView {
            Tab("精选", systemImage: "house.fill") {
                NavigationStack { PhoneHome() }
            }
            Tab("榜单", systemImage: "chart.bar.fill") {
                NavigationStack {
                    VStack(spacing: 0) {
                        TabView(selection: $chart) {
                            ForEach(Chart.allCases, id: \.self) { chart in
                                PhoneFeed(feed: .chart(chart))
                                    .tag(chart)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .accessibilityIdentifier("chartPager")
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(alignment: .center, spacing: 10) {
                            Text("排行榜")
                                .font(.title.bold())
                                .frame(maxWidth: .infinity, alignment: .center)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("chartsTitle")
                            Picker("榜单", selection: $chart) {
                                ForEach(Chart.allCases, id: \.self) { Text($0.rawValue) }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                        .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
            Tab("本地", systemImage: "play.rectangle.fill") { PhoneLocal(sync: sync) }
            Tab("我的", systemImage: "person.fill") { PhoneLibrary() }
        }
        .phonePlayerCover(item: $library.selected) { drama in
            PhonePlayer(drama: drama, library: library, sync: sync).id(drama.id)
                .environment(library)
        }
        .task {
            if PhoneTestEnvironment.lanEnabled {
                sync.start(library: library)
            }
        }
        .onChange(of: phase) {
            guard PhoneTestEnvironment.lanEnabled else { return }
            if phase == .active { sync.resume() }
            if phase == .background { sync.suspend() }
        }
        .onChange(of: sync.client.state) {
            if sync.client.state == .connected { Task { await sync.syncNow() } }
        }
    }
}
