import Observation
import SwiftUI

struct LANShareView: View {
    @Bindable var model: LANShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choosingRoots = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            sharingCard
            rootsSection
            devicesSection
            privacyNote
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(width: 560)
        .frame(minHeight: 610, alignment: .topLeading)
        .background(scheme == .dark ? Color.canvas : Color(white: 0.962))
        .preferredColorScheme(nil)
        .buttonStyle(.plain).tint(.coral)
        .fileImporter(isPresented: $choosingRoots,
                      allowedContentTypes: [.folder] + LocalPlaylist.videoTypes,
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            model.addRoots(urls)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi").font(.title2).foregroundStyle(Color.coral)
            VStack(alignment: .leading, spacing: 2) {
                Text("局域网共享").font(.system(size: 22, weight: .bold))
                Text("让同一局域网内的 iPhone 直接发现并连接这台 Mac")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("完成") { dismiss() }.buttonStyle(.appSecondary)
        }
    }

    private var sharingCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.statusText).font(.system(size: 15, weight: .semibold))
                    Text(statusDetail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                    .labelsHidden()
                    .disabled(model.busy || (!model.isEnabled && model.sharedRoots.isEmpty))
                    .accessibilityLabel("局域网共享")
            }
            if model.isEnabled {
                Divider()
                Label("无需配对码。手机打开「来自 Mac」后会直接连接；只有下面明确添加的内容可见。手机连接后可左滑永久删除共享视频，原文件不会进入废纸篓。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                if let message = model.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else if case let .failed(message) = model.phase {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else if model.sharedRoots.isEmpty {
                Label("先添加一个允许手机访问的文件夹或视频，再开启共享。", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(scheme == .dark ? Color.white.opacity(0.055) : .white, in: RoundedRectangle(cornerRadius: 16))
    }

    private var statusColor: Color {
        switch model.phase {
        case .running: .green
        case .starting, .stopping: .orange
        case .failed: .red
        case .off: .secondary
        }
    }

    private var statusDetail: String {
        if case let .failed(message) = model.phase { return message }
        guard model.isEnabled else { return "默认关闭，只允许你在下面明确添加的内容" }
        if model.sharedMediaCount > 0 { return "已共享 \(model.sharedMediaCount) 个视频 · 仅限当前局域网" }
        return "正在统计共享内容 · 仅限当前局域网"
    }

    private var rootsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("允许访问的内容", systemImage: "folder.fill")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button("添加文件夹或视频…") { chooseRoots() }
                    .buttonStyle(.appSecondary)
                    .disabled(model.busy)
            }
            if model.sharedRoots.isEmpty {
                ContentUnavailableView("还没有共享内容", systemImage: "folder.badge.plus",
                                       description: Text("默认不共享任何文件。添加后，手机只能看到这些文件夹或视频。"))
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .background(scheme == .dark ? Color.white.opacity(0.04) : .white,
                                in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(spacing: 0) {
                    ForEach(model.sharedRoots, id: \.path) { url in
                        HStack(spacing: 10) {
                            Image(systemName: isDirectory(url) ? "folder.fill" : "film.fill")
                                .foregroundStyle(Color.coral).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(displayPath(url)).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                model.removeRoot(url)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .help("移除共享内容")
                            .accessibilityLabel("移除 \(url.lastPathComponent)")
                            .disabled(model.busy)
                        }
                        .padding(.horizontal, 12).frame(height: 48)
                        if url.path != model.sharedRoots.last?.path { Divider().padding(.leading, 42) }
                    }
                }
                .background(scheme == .dark ? Color.white.opacity(0.055) : .white,
                            in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("已连接的设备", systemImage: "iphone")
                .font(.system(size: 15, weight: .bold))
            if model.devices.isEmpty {
                ContentUnavailableView("还没有连接过手机", systemImage: "iphone.slash",
                                       description: Text("开启共享后，在 iPhone 轻果的「本地」页打开「来自 Mac」，发现后会直接连接。"))
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .background(scheme == .dark ? Color.white.opacity(0.04) : .white,
                                in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(spacing: 0) {
                    ForEach(model.devices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name).lineLimit(1)
                                Text("最近连接于 \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("断开") { model.revoke(device) }
                                .buttonStyle(.appSecondary).disabled(model.busy)
                        }
                        .padding(.horizontal, 12).frame(height: 52)
                        if device.id != model.devices.last?.id { Divider().padding(.leading, 42) }
                    }
                }
                .background(scheme == .dark ? Color.white.opacity(0.055) : .white,
                            in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("手机只能看到你在 Mac 上明确添加的内容，不能浏览其他目录。连接后可永久删除这些共享视频：删除会直接移除 Mac 原文件，不进入废纸篓，也无法恢复。",
                  systemImage: "lock.shield")
            Label("共享期间可以关闭屏幕或锁定 Mac，轻果会保持网络服务并阻止自动睡眠。合盖或手动让 Mac 进入睡眠会断开连接。",
                  systemImage: "moon.zzz")
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseRoots() {
        choosingRoots = true
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func displayPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// A compact entry point intended for the local media toolbar. The full
/// sheet is presented only after the user chooses to manage sharing.
struct LANShareButton: View {
    @Bindable var model: LANShareModel
    @ViewState private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Label(model.isEnabled ? "共享中" : "共享",
                  systemImage: model.isEnabled ? "wifi.circle.fill" : "wifi.circle")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 34)
                .foregroundStyle(model.isEnabled ? Color.coral : Color.primary.opacity(0.78))
                .background((model.isEnabled ? Color.coral.opacity(0.11) : Color.primary.opacity(0.07)),
                            in: Capsule())
        }
        .buttonStyle(HoverStyle())
        .help("管理 Mac 与 iPhone 的局域网连接")
        .accessibilityLabel("局域网共享")
        .sheet(isPresented: $showing) {
            LANShareView(model: model)
        }
    }
}
