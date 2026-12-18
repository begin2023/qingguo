import SwiftUI
import Openhongguo

extension Color {
    static let coral = Color(red: 0.96, green: 0.19, blue: 0.27)
}

@main
struct GuoguoApp: App {
    @State private var library: Library?
    @State private var failed = false
    @AppStorage("appearance") private var appearance = Appearance.system

    init() {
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
                        Label("无法打开果果", systemImage: "exclamationmark.circle")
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
            library = Library(client: client)
        } catch {
            failed = true
            Diagnostics.record("sdk.init.failed", error: error)
        }
    }
}

private struct PhoneRoot: View {
    @Bindable var library: Library
    @State private var chart = Chart.hot

    var body: some View {
        TabView {
            Tab("精选", systemImage: "house.fill") {
                NavigationStack { PhoneHome() }
            }
            Tab("榜单", systemImage: "chart.bar.fill") {
                NavigationStack {
                    VStack(spacing: 4) {
                        Picker("榜单", selection: $chart) {
                            ForEach(Chart.allCases, id: \.self) { Text($0.rawValue) }
                        }.pickerStyle(.segmented).padding(.horizontal)
                        PhoneFeed(feed: .chart(chart)).id(chart)
                    }
                    .navigationTitle("排行榜")
                }
            }
            Tab("本地", systemImage: "play.rectangle.fill") { PhoneLocal() }
            Tab("我的", systemImage: "person.fill") { PhoneLibrary() }
        }
        .fullScreenCover(item: $library.selected) { drama in
            PhonePlayer(drama: drama, library: library).id(drama.id)
                .environment(library)
        }
    }
}
