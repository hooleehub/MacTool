import AppKit
import SwiftUI

struct MenuBarView: View {
    private let search = WorkshopPanelController.shared.search
    @Environment(ToolService.self) private var tools
    @Environment(ModuleRegistry.self) private var modules
    @Environment(PermissionCenter.self) private var permissions
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("panelTab") private var tabRaw = Tab.workbench.rawValue

    enum Tab: String, CaseIterable {
        case workbench = "工作台"
        case monitor = "监控"
        case battery = "电池"
        case cleaner = "清理"
        case tools = "工具"
    }

    private var visibleTabs: [Tab] {
        Tab.allCases.filter { isTabVisible($0) }
    }

    private var tab: Tab {
        let candidate = Tab(rawValue: tabRaw) ?? .workbench
        return isTabVisible(candidate) ? candidate : .workbench
    }

    init(initialTab: Tab = .workbench) {
        if UserDefaults.standard.string(forKey: "panelTab") == nil {
            UserDefaults.standard.set(initialTab.rawValue, forKey: "panelTab")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topNavBar
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Group {
                switch tab {
                case .workbench:
                    WorkbenchView(tab: Binding(
                        get: { tab },
                        set: { tabRaw = $0.rawValue }
                    ))
                case .monitor: MonitorView()
                case .battery: BatteryView()
                case .cleaner: CleanerView()
                case .tools: ToolsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SubtleDivider()
                .padding(.horizontal, 12)

            footerBar
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .opacity(search.isOpen ? 0 : 1)
        .allowsHitTesting(!search.isOpen)
        .accessibilityHidden(search.isOpen)
        .frame(width: 380, height: 560)
        .overlay {
            if search.isOpen {
                ActionSearchView(search: search, select: run)
            }
        }
        .panelCanvas()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.75)
        )
    }

    // MARK: - 模块导航

    private var topNavBar: some View {
        HStack(spacing: 2) {
            ForEach(visibleTabs, id: \.self) { item in
                let selected = tab == item
                Button {
                    tabRaw = item.rawValue
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.09))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 7))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: - 底部轻工具栏

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button { WorkshopPanelController.shared.openSearch() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                    Text("搜索操作")
                    Text("⌘K").foregroundStyle(.tertiary)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
            }
            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))
            .help("面板获得焦点时按 ⌘K 搜索")
            Spacer()
            Button {
                MenuBarWindow.dismiss()
                openSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                    Text("设置")
                    if permissions.missingCoreCount > 0 {
                        Circle()
                            .fill(.orange)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))
            .help(permissions.missingCoreCount > 0
                  ? "设置（有 \(permissions.missingCoreCount) 项权限待开启）"
                  : "打开设置")

            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
            }
            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))
            .accessibilityLabel("退出 MacTool")
            .help("退出 MacTool")
        }
    }

    private func run(_ action: PanelAction) {
        guard PanelAction.results(search.query, modules: modules.enabledModules,
                                  awake: tools.caffeinating).contains(action) else { return }
        search.setOpen(false)
        switch action {
        case .workbench: tabRaw = Tab.workbench.rawValue
        case .monitor: tabRaw = Tab.monitor.rawValue
        case .battery: tabRaw = Tab.battery.rawValue
        case .cleaner: tabRaw = Tab.cleaner.rawValue
        case .tools: tabRaw = Tab.tools.rawValue
        case .clipboard:
            MenuBarWindow.dismiss()
            ClipboardPanelController.shared.toggle()
        case .settings:
            MenuBarWindow.dismiss()
            openSettings()
        case .awake, .stop:
            tabRaw = Tab.workbench.rawValue
            if action == .awake { tools.startCaffeinate(.minutes30) }
            else { tools.stopCaffeinate() }
        }
    }

    private func isTabVisible(_ tab: Tab) -> Bool {
        switch tab {
        case .workbench, .tools: return true
        case .monitor: return modules.isEnabled(.monitor)
        case .battery: return modules.isEnabled(.battery)
        case .cleaner: return modules.isEnabled(.cleaner)
        }
    }

    /// 面板是手工托管的 NSHostingView，不在 SwiftUI 场景层级里，`openSettings` 环境动作不可用；
    /// 且 macOS 14+ 中 `showSettingsWindow:` 不再可靠响应，统一走独立托管的 SettingsWindowController。
    private func openSettings() {
        SettingsWindowController.shared.show()
    }
}

enum MenuBarWindow {
    /// 打开设置 / 截图前把工作台面板关掉，避免遮挡或被截进去
    @MainActor
    static func dismiss() {
        MenuBarController.shared.closePanel()
    }
}
