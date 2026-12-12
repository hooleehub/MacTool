import SwiftUI

/// 工作台：一行状态、文件暂存架和快捷操作。
struct WorkbenchView: View {
    @Environment(ModuleRegistry.self) private var modules
    @Environment(SystemMetrics.self) private var metrics
    @Environment(BatteryService.self) private var battery
    @Environment(ToolService.self) private var tools
    @Environment(ScreenCaptureService.self) private var capture
    @State private var expanded = false
    @Binding var tab: MenuBarView.Tab

    private var showOverview: Bool {
        modules.isEnabled(.monitor) || modules.isEnabled(.battery)
    }

    var body: some View {
        VStack(spacing: 10) {
            if showOverview {
                overviewStrip
            }

            if modules.isEnabled(.staging) {
                StagingShelfView()
                    .frame(maxHeight: .infinity)
            }

            quickActionsCard

            if let message = tools.message {
                StatusBanner(text: message)
            }

            if !modules.isEnabled(.staging) {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 指标概览

    private var overviewStrip: some View {
        HStack(spacing: 0) {
            if modules.isEnabled(.monitor) {
                overviewCell(
                    "CPU", value: metrics.cpuPercentText,
                    tint: metrics.cpuUsage > 0.85 ? AppPalette.danger : .primary,
                    destination: .monitor
                )
                Divider()
                overviewCell(
                    "内存", value: metrics.memPercentText,
                    tint: metrics.memFraction > 0.85 ? AppPalette.warning : .primary,
                    destination: .monitor
                )
                Divider()
                netCell
            }
            if modules.isEnabled(.battery) {
                if modules.isEnabled(.monitor) { Divider() }
                overviewCell(
                    "电量", value: battery.percentText,
                    tint: battery.supported && battery.percent < 20 ? AppPalette.danger : .primary,
                    destination: .battery
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .background(SurfaceBackground())
    }

    private func overviewCell(_ title: String, value: String, tint: Color, destination: MenuBarView.Tab) -> some View {
        Button { tab = destination } label: {
            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleHoverButtonStyle())
        .accessibilityLabel("\(title) \(value)")
    }

    private var netCell: some View {
        let up = ByteFormatter.compactRate(metrics.netUpBps)
        let down = ByteFormatter.compactRate(metrics.netDownBps)
        return Button { tab = .monitor } label: {
            VStack(alignment: .leading, spacing: 3) {
                Label(up, systemImage: "arrow.up")
                Label(down, systemImage: "arrow.down")
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleHoverButtonStyle())
        .help("上传 \(up)/s，下载 \(down)/s")
        .accessibilityLabel("网速，上传 \(up)/s，下载 \(down)/s")
    }

    // MARK: - 快捷控制

    private var quickActionsCard: some View {
        BentoCard(padding: 6, spacing: 5) {
            HStack(spacing: 4) {
                if modules.isEnabled(.capture) {
                    controlTile("截图", systemImage: "camera.viewfinder") {
                        capture.capture(.region)
                    }
                }
                if modules.isEnabled(.clipboard) {
                    controlTile("剪贴板", systemImage: "doc.on.clipboard") {
                        MenuBarController.shared.closePanel()
                        ClipboardPanelController.shared.toggle()
                    }
                }
                controlTile(
                    tools.caffeinating ? "防休眠中" : "防休眠",
                    systemImage: tools.caffeinating ? "cup.and.saucer.fill" : "cup.and.saucer",
                    active: tools.caffeinating,
                    activeTint: AppPalette.warning
                ) {
                    if tools.caffeinating {
                        tools.stopCaffeinate()
                    } else {
                        tools.startCaffeinate(.forever)
                    }
                }
                controlTile(expanded ? "收起" : "更多", systemImage: expanded ? "chevron.up" : "ellipsis") {
                    expanded.toggle()
                }
            }
            if expanded {
                SubtleDivider()
                HStack(spacing: 4) {
                    controlTile("锁屏", systemImage: "lock.fill") {
                        tools.lockScreen()
                    }
                    controlTile("擦屏", systemImage: "sparkles") {
                        ScreenCleanController.shared.show()
                    }
                    controlTile("深色模式", systemImage: "moon.fill") {
                        tools.toggleDarkMode()
                    }
                    controlTile(
                        tools.desktopIcons ? "隐藏桌面" : "显示桌面",
                        systemImage: tools.desktopIcons ? "macwindow" : "eye.slash",
                        active: !tools.desktopIcons
                    ) {
                        tools.toggleDesktopIcons()
                    }
                    controlTile(
                        tools.ejecting ? "推出中" : "推出磁盘",
                        systemImage: "eject.fill"
                    ) {
                        tools.ejectAll()
                    }
                }
            }
        }
    }

    private func controlTile(
        _ title: String,
        systemImage: String,
        active: Bool = false,
        activeTint: Color = AppPalette.accent,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .frame(height: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? activeTint : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(active ? activeTint.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 9))
    }
}
