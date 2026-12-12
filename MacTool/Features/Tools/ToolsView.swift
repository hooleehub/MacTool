import SwiftUI

/// 工具页：聚焦深度效率工具（截图与贴图、定时防休眠、系统维护、剪贴板历史），与工作台形成互补而不重复堆砌
struct ToolsView: View {
    @Environment(ModuleRegistry.self) private var modules
    @Environment(ToolService.self) private var tools
    @State private var confirmEmptyTrash = false

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if modules.isEnabled(.capture) {
                    CaptureSection()
                }

                caffeinateCard

                maintenanceCard

                if confirmEmptyTrash {
                    ConfirmBar(
                        message: "废纸篓中的所有文件将被永久删除，无法恢复。",
                        confirmTitle: "清空废纸篓",
                        onConfirm: {
                            withAnimation { confirmEmptyTrash = false }
                            tools.emptyTrash()
                        },
                        onCancel: { withAnimation { confirmEmptyTrash = false } }
                    )
                }

                if let message = tools.message {
                    StatusBanner(text: message)
                }

                if modules.isEnabled(.clipboard) {
                    ClipboardSection()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - 定时防休眠（胶囊时长直选 + mini switch）

    private var caffeinateCard: some View {
        @Bindable var tools = tools
        return BentoCard("防休眠", systemImage: tools.caffeinating ? "cup.and.saucer.fill" : "cup.and.saucer", iconTint: AppPalette.warning) {
            if tools.caffeinating {
                HStack(spacing: 6) {
                    PillBadge(text: "运行中", tint: AppPalette.healthy)
                    Button("关闭") { tools.stopCaffeinate() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppPalette.danger)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 9) {
                if tools.caffeinating {
                    if let until = tools.caffeinateUntil {
                        Text("将在 \(until, style: .time) 结束（剩余 \(until, style: .timer)）")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("持续防休眠中，直到手动关闭")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 6) {
                        ForEach(CaffeinateDuration.allCases) { duration in
                            Button {
                                tools.startCaffeinate(duration)
                            } label: {
                                Text(duration.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 4)
                                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 7))
                        }
                    }
                }

                SubtleDivider()

                CompactSwitchRow(
                    title: "保持屏幕常亮",
                    subtitle: "关闭后仅阻止系统休眠，屏幕仍按设置熄灭",
                    isOn: $tools.keepDisplayOn
                )
            }
        }
    }

    // MARK: - 系统维护（精简去重，统一控件语言）

    private var maintenanceCard: some View {
        BentoCard("系统维护", systemImage: "slider.horizontal.3", iconTint: AppPalette.accent, padding: 12, spacing: 9) {
            CompactSwitchRow(
                title: "显示访达隐藏文件",
                isOn: Binding(
                    get: { tools.hiddenFiles },
                    set: { _ in tools.toggleHiddenFiles() }
                )
            )
            SubtleDivider()
            CompactSwitchRow(
                title: "显示桌面图标",
                isOn: Binding(
                    get: { tools.desktopIcons },
                    set: { _ in tools.toggleDesktopIcons() }
                )
            )
            SubtleDivider()
            HStack(spacing: 8) {
                Text("重启系统服务")
                    .font(.system(size: 12.5))
                Spacer()
                pillAction("程序坞") { tools.restartDock() }
                pillAction("访达") { tools.restartFinder() }
            }
            SubtleDivider()
            HStack(spacing: 8) {
                Text("废纸篓")
                    .font(.system(size: 12.5))
                Spacer()
                Button {
                    withAnimation { confirmEmptyTrash = true }
                } label: {
                    Text(tools.emptyingTrash ? "清空中…" : "清空废纸篓")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppPalette.danger)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(AppPalette.danger.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(tools.emptyingTrash)
            }
        }
    }

    private func pillAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 10))
    }
}
