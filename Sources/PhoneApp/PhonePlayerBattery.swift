import Combine
import SwiftUI
import UIKit

@MainActor
struct PhonePlayerBattery: View {
    private static var owners = Set<UUID>()
    private static var wasMonitoring = false
    @State private var owner = UUID()
    @State private var percent: Int?
    @State private var charging = false

    var body: some View {
        let value = percent.map { "\($0)%" }
        HStack(spacing: 4) {
            HStack(spacing: 1) {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(lineWidth: 1.2)
                    .frame(width: 22, height: 11)
                    .overlay(alignment: .leading) {
                        if let percent {
                            RoundedRectangle(cornerRadius: 1)
                                .frame(width: 18 * CGFloat(percent) / 100, height: 7)
                                .padding(.leading, 2)
                        }
                    }
                Capsule().frame(width: 1.5, height: 4)
            }
            if charging { Image(systemName: "bolt.fill").font(.system(size: 11)) }
            Text(value ?? "—").font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .fixedSize()
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("playerBattery")
        .accessibilityLabel("电池电量")
        .accessibilityValue((value ?? "未知") + (charging ? "，正在充电" : ""))
        .onAppear {
            let device = UIDevice.current
            if Self.owners.isEmpty {
                Self.wasMonitoring = device.isBatteryMonitoringEnabled
                device.isBatteryMonitoringEnabled = true
            }
            Self.owners.insert(owner)
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification))
            .receive(on: RunLoop.main)) { _ in refresh() }
        .onDisappear {
            if Self.owners.remove(owner) != nil, Self.owners.isEmpty {
                UIDevice.current.isBatteryMonitoringEnabled = Self.wasMonitoring
            }
        }
    }

    private func refresh() {
        let device = UIDevice.current
        let level = device.batteryLevel
        percent = (0...1).contains(level) ? Int((level * 100).rounded()) : nil
        charging = device.batteryState == .charging
    }
}
