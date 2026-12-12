import AppKit
import SwiftUI

struct BatteryView: View {
    @Environment(BatteryService.self) private var battery
    @Environment(BluetoothBatteryService.self) private var bluetooth
    @Environment(AppSettings.self) private var settings
    @AppStorage(AlertKind.lowBattery.storageKey) private var lowBatteryAlert = AlertKind.lowBattery.defaultEnabled
    @AppStorage(AlertKind.batteryTemp.storageKey) private var batteryTempAlert = AlertKind.batteryTemp.defaultEnabled

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if battery.supported {
                    heroCard
                    detailsAndCareCard
                } else if bluetooth.loaded && bluetooth.devices.isEmpty {
                    ContentUnavailableView(
                        "未检测到电池",
                        systemImage: "battery.0percent",
                        description: Text("此 Mac 可能没有内置电池，或权限受限。")
                    )
                }
                if !bluetooth.devices.isEmpty {
                    bluetoothCard
                }
                if battery.supported {
                    alertsCard
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { bluetooth.start() }
        .onDisappear { bluetooth.stop() }
    }

    // MARK: - 电池状态 Hero 卡（整合核心三项指标）

    private var heroCard: some View {
        let fraction = Double(battery.percent) / 100
        let tint: Color = battery.percent < 20 ? AppPalette.danger : AppPalette.healthy

        return BentoCard(padding: 14, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(battery.percentText)
                        .font(.system(size: 32, weight: .bold).monospacedDigit())
                    Text(battery.statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let timeText = battery.timeToFullMin.map({ "充满约 \(formatMinutes($0))" })
                    ?? battery.timeToEmptyMin.map({ "可用约 \(formatMinutes($0))" }) {
                    PillBadge(text: timeText, tint: tint)
                } else {
                    PillBadge(text: battery.chargePolicy.text, tint: tint)
                }
            }

            MetricMeter(fraction: fraction, color: tint, height: 7)

            SubtleDivider()

            HStack(spacing: 0) {
                heroStat(
                    label: "健康度",
                    value: battery.healthPercent.map { String(format: "%.0f%%", $0) } ?? "--"
                )
                heroStat(
                    label: "循环次数",
                    value: battery.cycleCount.map { "\($0) 次" } ?? "--"
                )
                heroStat(
                    label: battery.isCharging ? "充电功率" : "实时功率",
                    value: battery.wattageW.map { String(format: "%.1f W", $0) } ?? "--"
                )
            }
        }
    }

    private func heroStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 详情与电池保养（合二为一，告别碎片化）

    private var detailsAndCareCard: some View {
        BentoCard("详情与保养", systemImage: "leaf.fill", iconTint: AppPalette.healthy, padding: 12, spacing: 8) {
            Button("电池设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(AppPalette.accent)
        } content: {
            VStack(spacing: 5) {
                row("充电策略", battery.chargePolicy.text)
                optionalRow("已持续插电", battery.acDurationText)
                row("容量", capacitySummary)
                optionalRow("电压", battery.voltageV.map { String(format: "%.2f V", $0) })
                optionalRow("电池温度", battery.temperatureC.map { String(format: "%.1f ℃", $0) })
                optionalRow("电源适配器", battery.adapterWattage.map { "\($0) W" })
            }

            if !battery.careTips.isEmpty {
                SubtleDivider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(battery.careTips) { tip in
                        Label(tip.text, systemImage: tip.icon)
                            .font(.system(size: 11))
                            .foregroundStyle(tip.warning ? AppPalette.warning : .secondary)
                    }
                }
            }
        }
    }

    private var capacitySummary: String? {
        guard let max = battery.maxCapacity, let design = battery.designCapacity else { return nil }
        return "\(max) / \(design) mAh"
    }

    // MARK: - 蓝牙设备

    private var bluetoothCard: some View {
        BentoCard("蓝牙设备", systemImage: "wave.3.right", iconTint: AppPalette.performance) {
            VStack(spacing: 6) {
                ForEach(bluetooth.devices) { device in
                    HStack(spacing: 8) {
                        Image(systemName: device.symbolName)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)
                        Text(device.name)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        ForEach(device.levels.indices, id: \.self) { index in
                            let level = device.levels[index]
                            PillBadge(
                                text: [level.label, "\(level.percent)%"].compactMap { $0 }.joined(separator: " "),
                                tint: level.percent <= 20 ? AppPalette.danger : .secondary
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - 统一提醒开关（全部采用 mini switch，告别原生方框 checkbox）

    private var alertsCard: some View {
        @Bindable var settings = settings
        return BentoCard("智能提醒", systemImage: "bell.badge", iconTint: AppPalette.warning, padding: 12, spacing: 9) {
            CompactSwitchRow(title: "充电到 80% 时提醒", isOn: $settings.batteryNotifyAt80)
            SubtleDivider()
            CompactSwitchRow(title: "电量低于 20% 时提醒", isOn: $lowBatteryAlert)
            SubtleDivider()
            CompactSwitchRow(title: "电池温度高于 40℃ 时提醒", isOn: $batteryTempAlert)
        }
    }

    private func row(_ name: String, _ value: String?) -> some View {
        HStack {
            Text(name)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value ?? "--")
                .foregroundStyle(value == nil ? .tertiary : .primary)
                .monospacedDigit()
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private func optionalRow(_ name: String, _ value: String?) -> some View {
        if let value {
            row(name, value)
        }
    }

    private func formatMinutes(_ minutes: Int) -> String {
        if minutes >= 60 {
            return "\(minutes / 60) 小时 \(minutes % 60) 分"
        }
        return "\(minutes) 分钟"
    }
}
