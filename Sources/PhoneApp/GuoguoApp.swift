import SwiftUI
import Openhongguo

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

@main
struct GuoguoApp: App {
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
        .fullScreenCover(item: $library.selected) { drama in
            PhonePlayer(drama: drama, library: library).id(drama.id)
                .environment(library)
        }
        .task {
            if PhoneTestEnvironment.lanEnabled {
                sync.start(library: library)
            }
        }
    }
}
