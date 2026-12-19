import Observation
import SwiftUI

struct LANShareView: View {
    @Bindable var model: LANShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choosingRoots = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sharingCard
                    ForEach(model.pendingDevices) { device in
                        LANTrustRequest(model: model, device: device)
                    }
                    devicesSection
                    rootsSection
                }
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            privacyNote.padding(.horizontal, 24).padding(.vertical, 16)
        }
        .font(.system(size: 14, weight: .medium))
        .frame(width: 560, height: 534)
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
                Text("信任一次，之后在同一局域网内自动同步观看进度、收藏和搜索历史")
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
                    .toggleStyle(.switch)
                    .disabled(model.busy)
                    .accessibilityLabel("局域网共享")
            }
            if let message = model.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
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
        guard model.isEnabled else { return "自动同步和视频共享已暂停，信任的设备和共享列表会保留" }
        return "已信任 \(model.devices.count) 台设备 · 已共享 \(model.sharedMediaCount) 个视频"
    }

    private func emptyRow(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme == .dark ? Color.white.opacity(0.055) : .white, in: RoundedRectangle(cornerRadius: 14))
    }

    private var rootsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("共享的视频", systemImage: "folder.fill")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button("添加文件夹或视频…") { chooseRoots() }
                    .buttonStyle(.appSecondary)
                    .disabled(model.busy)
            }
            if model.sharedRoots.isEmpty {
                emptyRow("还没有共享视频", detail: "不添加视频也能同步个人记录。手机只能访问这里选中的内容。",
                         icon: "folder.badge.plus")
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
            Label("已信任的设备", systemImage: "iphone")
                .font(.system(size: 15, weight: .bold))
            if model.devices.isEmpty {
                emptyRow("还没有信任的设备", detail: "开启共享后，在 iPhone 轻果的「本地 → 来自 Mac」中选择这台 Mac。",
                         icon: "iphone.and.arrow.forward")
            } else {
                VStack(spacing: 0) {
                    ForEach(model.devices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name).lineLimit(1).truncationMode(.middle)
                                Text("信任于 \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除信任") { model.revoke(device) }
                                .buttonStyle(.appSecondary).disabled(model.busy).fixedSize()
                                .help("立即断开连接，再次连接时需要重新信任")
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
            Label("已信任的手机可永久删除共享视频。Mac 上的原文件不会进入废纸篓。",
                  systemImage: "lock.shield")
            Label("手机播放共享视频时，Mac 可息屏但不会自动睡眠。闲置时允许睡眠，睡眠期间无法连接。",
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

private struct LANTrustRequest: View {
    let model: LANShareModel
    let device: LANSharePendingDevice
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.title2).foregroundStyle(Color.coral)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(device.name).lineLimit(1).truncationMode(.middle)
                    Text("请求连接").fixedSize()
                    if let confirmation = device.confirmation {
                        Text(confirmation).monospacedDigit().tracking(1.5)
                            .foregroundStyle(Color.coral)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.coral.opacity(0.1), in: Capsule())
                            .fixedSize()
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                if device.confirmation != nil {
                    Text("核对手机上的数字后点击信任，无需输入。")
                }
                Text("信任后可同步个人记录、播放和永久删除共享视频。")
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("拒绝") { model.reject(device) }
                .buttonStyle(.appSecondary).fixedSize()
            Button {
                model.approve(device)
            } label: {
                Text("信任").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14).frame(height: 34)
                    .foregroundStyle(.white).background(Color.coral, in: Capsule())
            }
            .buttonStyle(HoverStyle()).fixedSize()
        }
        .disabled(model.busy)
        .padding(14)
        .background(scheme == .dark ? Color(white: 0.15) : .white, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.coral.opacity(0.4)) }
    }
}

struct LANTrustRequestBanner: View {
    let model: LANShareModel

    var body: some View {
        if !model.showingSettings, let device = model.pendingDevices.first {
            LANTrustRequest(model: model, device: device)
                .id(device.id)
                .frame(width: 520)
                .shadow(color: .black.opacity(0.16), radius: 16, y: 4)
                .padding(.top, 18)
        }
    }
}

/// A compact entry point intended for the local media toolbar. The full
/// sheet is presented only after the user chooses to manage sharing.
struct LANShareButton: View {
    @Bindable var model: LANShareModel

    var body: some View {
        let pending = !model.pendingDevices.isEmpty
        let title = model.isEnabled ? "共享中" : "共享"
        let icon = model.isEnabled ? "wifi.circle.fill" : "wifi.circle"
        let foreground = model.isEnabled ? Color.coral : Color.primary.opacity(0.78)
        let background = model.isEnabled ? Color.coral.opacity(0.11) : Color.primary.opacity(0.07)
        Button {
            model.showingSettings = true
        } label: {
            Label(pending ? "待信任" : title, systemImage: pending ? "iphone" : icon)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 11).frame(height: 34)
                .foregroundStyle(pending ? Color.white : foreground)
                .background(pending ? Color.coral : background, in: Capsule())
        }
        .buttonStyle(HoverStyle())
        .help("管理 Mac 与 iPhone 的局域网连接")
        .accessibilityLabel("局域网共享")
        .sheet(isPresented: $model.showingSettings) {
            LANShareView(model: model)
        }
    }
}
