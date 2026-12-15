import SwiftUI
import ImageIO

enum Limits {
    static let mb = 1_000_000
    static let memory = 32
    static let disk = 512
    static let quality = 1080
}

enum Appearance: String, CaseIterable {
    case system = "跟随系统", light = "浅色", dark = "深色"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct Preferences: View {
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("memoryMB") private var memory = Limits.memory
    @AppStorage("diskMB") private var disk = Limits.disk
    @AppStorage("quality") private var quality = Limits.quality
    @AppStorage("preload") private var preload = true
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("playbackRate") private var playbackRate = PlaybackRate.normal.rawValue
    @ViewState private var imageBytes = 0
    @ViewState private var videoBytes = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                BrandIcon().frame(width: 42, height: 42)
                Text("果果设置").font(.system(size: 22, weight: .bold))
                Spacer()
                Button(action: Diagnostics.reveal) {
                    Label("查看日志", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 32)
                        .background(.primary.opacity(0.06), in: Capsule())
                }.buttonStyle(HoverStyle()).help("在访达中显示本地诊断日志，最多保留 5 份，每份 4 MB")
            }
            section("外观", icon: "circle.lefthalf.filled") {
                HStack(spacing: 14) {
                    ForEach(Appearance.allCases, id: \.self) { mode in
                        Button { appearance = mode } label: {
                            VStack(spacing: 10) {
                                ZStack {
                                    themePreview(dark: mode == .dark)
                                    if mode == .system {
                                        themePreview(dark: true).mask { HStack(spacing: 0) { Color.clear; Color.black } }
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(appearance == mode ? Color.coral : Color.primary.opacity(0.08), lineWidth: appearance == mode ? 2 : 1))
                                HStack(spacing: 5) {
                                    if appearance == mode { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.coral) }
                                    Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                                }
                            }.contentShape(Rectangle())
                        }.help(mode.rawValue)
                    }
                }
            }
            section("播放", icon: "play.rectangle.fill") {
                HStack {
                    Text("首选清晰度")
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach([1080, 720, 540, 480, 360], id: \.self) { value in
                            Button { quality = value } label: {
                                Text("\(String(value))p").font(.system(size: 12, weight: .semibold))
                                    .frame(width: 58, height: 29)
                                    .foregroundStyle(quality == value ? Color.white : .primary)
                                    .background(quality == value ? Color.coral : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.help("优先播放 \(String(value))p，缺少该档位时优先向下匹配")
                        }
                    }.padding(3).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                }
                Divider()
                HStack {
                    Text("播放速度")
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach(PlaybackRate.allCases, id: \.rawValue) { rate in
                            Button { playbackRate = rate.rawValue } label: {
                                Text(rate.label).font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .frame(width: 46, height: 29)
                                    .foregroundStyle(playbackRate == rate.rawValue ? Color.white : .primary)
                                    .background(playbackRate == rate.rawValue ? Color.coral : .clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.help("以 \(rate.label) 速度播放")
                        }
                    }.padding(3).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                }
                Divider()
                HStack {
                    Toggle("自动播放下一集", isOn: $autoplay).toggleStyle(.switch).controlSize(.small)
                    Spacer()
                    Toggle("预缓存下一集", isOn: $preload).toggleStyle(.switch).controlSize(.small)
                        .help("最多提前缓存一集，与当前集共用播放临时文件上限")
                }
            }
            section("缓存", icon: "internaldrive.fill") {
                limitRow("封面内存", usage: imageBytes, limit: $memory, options: [0, 8, 16, 32, 64, 128])
                limitRow("播放临时文件", usage: videoBytes, limit: $disk, options: [64, 128, 256, 512, 1024, 2048])
                Text("内存上限仅计入封面缓存。临时文件上限从下次加载生效，退出播放时自动清理。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 26).padding(.vertical, 22).frame(width: 568)
        .background(scheme == .dark ? Color.canvas : Color(white: 0.962))
        .preferredColorScheme(appearance.scheme).buttonStyle(.plain).tint(.coral)
        .task(id: memory) {
            await PosterCache.shared.resize(megabytes: memory)
            while !Task.isCancelled {
                imageBytes = await PosterCache.shared.cost
                videoBytes = await Media.shared.usage()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Color.coral)
                Text(title).font(.system(size: 16, weight: .bold))
            }
            content()
        }.padding(18).background(scheme == .dark ? Color.white.opacity(0.055) : .white, in: RoundedRectangle(cornerRadius: 17))
    }

    private func themePreview(dark: Bool) -> some View {
        HStack(spacing: 7) {
            VStack(spacing: 5) {
                Circle().fill(Color.coral).frame(width: 9, height: 9)
                ForEach(0..<3) { _ in Capsule().frame(width: 17, height: 3) }
            }.padding(.horizontal, 4)
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [.coral, .orange.opacity(0.66)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Image(systemName: "play.fill").font(.caption).foregroundStyle(.white))
                HStack(spacing: 4) {
                    ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 3) }
                }.frame(height: 16)
            }
        }.padding(10).frame(height: 76)
        .foregroundStyle(dark ? Color.white.opacity(0.23) : Color.black.opacity(0.13))
        .background(dark ? Color(white: 0.15) : Color(white: 0.95))
    }

    private func limitRow(_ title: String, usage: Int, limit: Binding<Int>, options: [Int]) -> some View {
        HStack(spacing: 22) {
            VStack(spacing: 7) {
                HStack {
                    Text(title)
                    Spacer()
                    Text("已用 \(Double(usage) / Double(Limits.mb), specifier: "%.1f") MB").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    let portion = min(1, Double(usage) / Double(max(1, limit.wrappedValue * Limits.mb)))
                    Capsule().fill(.primary.opacity(0.08)).overlay(alignment: .leading) {
                        Capsule().fill(Color.coral).frame(width: proxy.size.width * portion)
                    }
                }.frame(height: 5)
            }
            Picker(title, selection: limit) {
                ForEach(options, id: \.self) { value in
                    Text(value == 0 ? "关闭" : "\(value) MB").tag(value)
                }
            }.labelsHidden().pickerStyle(.menu).buttonStyle(.bordered).frame(width: 100)
        }
    }
}

actor PosterCache {
    static let shared = PosterCache()
    private var limit = Limits.memory * Limits.mb
    private(set) var cost = 0
    private var images: [String: CGImage] = [:]
    private var order: [String] = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    func resize(megabytes: Int) {
        limit = max(0, min(128, megabytes)) * Limits.mb
        trim()
    }

    private func trim() {
        while cost > limit, let oldest = order.first {
            order.removeFirst()
            if let image = images.removeValue(forKey: oldest) {
                cost -= image.bytesPerRow * image.height
            }
        }
    }

    func image(for id: String, address: String) async throws -> CGImage {
        if let image = images[id] {
            order.removeAll { $0 == id }
            order.append(id)
            return image
        }
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        try Task.checkCancellation()
        if let image = images[id] { return image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 560,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let response = response as? HTTPURLResponse, response.statusCode != 200 {
            throw PlayerError.http(response.statusCode)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw URLError(.cannotDecodeContentData)
        }
        let size = image.bytesPerRow * image.height
        if size <= limit {
            cost += size
            images[id] = image
            order.append(id)
            trim()
        }
        return image
    }
}
