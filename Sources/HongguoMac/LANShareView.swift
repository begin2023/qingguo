import Observation
import SwiftUI

struct LANShareView: View {
    @Bindable var model: LANShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choosingRoots = false
    @ViewState private var now = Date()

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
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi").font(.title2).foregroundStyle(Color.coral)
            VStack(alignment: .leading, spacing: 2) {
                Text("局域网共享").font(.system(size: 22, weight: .bold))
                Text("让已配对的 iPhone 在家访问这台 Mac 上的视频")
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
                pairingRow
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

    @ViewBuilder private var pairingRow: some View {
        if let pairing = model.pairing {
            let remaining = max(0, Int(pairing.expiresAt.timeIntervalSince(now)))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("配对码").font(.caption).foregroundStyle(.secondary)
                    Text(pairing.code)
                        .font(.system(size: 25, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .textSelection(.enabled)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 5) {
                    Text(remaining > 0 ? "\(remaining / 60):\(String(format: "%02d", remaining % 60)) 后失效" : "配对码已失效")
                        .font(.caption).foregroundStyle(remaining > 0 ? Color.secondary : Color.orange)
                    Button("更换配对码") { model.refreshPairing() }
                        .buttonStyle(.appSecondary)
                        .disabled(model.busy)
                }
            }
        } else {
            HStack {
                Text(model.phase == .running ? "配对码已失效，请更换后再配对" : "正在生成配对码…")
                    .font(.caption).foregroundStyle(model.phase == .running ? .orange : .secondary)
                Spacer()
                if model.phase == .running {
                    Button("生成新配对码") { model.refreshPairing() }
                        .buttonStyle(.appSecondary)
                        .disabled(model.busy)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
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
            Label("已配对的设备", systemImage: "iphone")
                .font(.system(size: 15, weight: .bold))
            if !model.pendingDevices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(model.pendingDevices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone.gen3").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name).lineLimit(1)
                                Text("请求连接 · 请确认是你自己的手机").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("拒绝") { model.reject(device) }
                                .buttonStyle(.appSecondary).disabled(model.busy)
                            Button("允许") { model.approve(device) }
                                .buttonStyle(.borderedProminent).tint(.coral)
                                .disabled(model.busy)
                        }
                        .padding(.horizontal, 12).frame(height: 54)
                    }
                }
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            }
            if model.devices.isEmpty {
                ContentUnavailableView("还没有配对的手机", systemImage: "iphone.slash",
                                       description: Text("开启共享后，在 iPhone 果果的「本地」页输入配对码。"))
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
                                Text("配对于 \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除授权") { model.revoke(device) }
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
            Label("手机只能读取你在 Mac 上明确添加的视频，不能浏览其他目录，也不能修改、移动或删除原文件。移除授权后，手机将无法继续访问。",
                  systemImage: "lock.shield")
            Label("共享期间可以关闭屏幕或锁定 Mac，果果会保持网络服务并阻止自动睡眠。合盖或手动让 Mac 进入睡眠会断开连接。",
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
