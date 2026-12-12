import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(PermissionCenter.self) private var permissions
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: SettingsTab = .general

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "通用"
        case modules = "模块"
        case menuBar = "菜单栏"
        case clipboard = "剪贴板"
        case capture = "截图"
        case permissions = "权限"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .general: return "gear"
            case .modules: return "square.grid.2x2"
            case .menuBar: return "menubar.rectangle"
            case .clipboard: return "doc.on.clipboard"
            case .capture: return "camera.viewfinder"
            case .permissions: return "checkmark.shield"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

            Divider()

            Group {
                switch selectedTab {
                case .general: GeneralSettingsTab()
                case .modules: ModulesSettingsTab()
                case .menuBar: MenuBarAlertsTab()
                case .clipboard: ClipboardSettingsTab()
                case .capture: CaptureSettingsTab()
                case .permissions: PermissionsSettingsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 470)
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { tab in
                let selected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                                .frame(height: 18)
                            if tab == .permissions && permissions.missingCoreCount > 0 {
                                Circle()
                                    .fill(.orange)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 4, y: -1)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? AppPalette.accent : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.accentColor.opacity(0.10))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 8))
            }
        }
    }
}

// MARK: - 通用

private struct GeneralSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ModuleRegistry.self) private var modules
    @Environment(ClipboardStore.self) private var clipboard
    @State private var backupMessage: String?

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section("行为") {
                Toggle("开机自动启动", isOn: $settings.launchAtLogin)
                Toggle("鼠标悬停在菜单栏图标时自动展开面板", isOn: $settings.hoverOpenEnabled)
                Slider(value: $settings.refreshInterval, in: 1...10, step: 1) {
                    Text("监控采样间隔：\(Int(settings.refreshInterval)) 秒")
                }
            }

            Section {
                HStack {
                    Button("导出配置…", action: exportConfig)
                    Button("导入配置…", action: importConfig)
                    Spacer()
                }
                if let backupMessage {
                    Text(backupMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("配置备份")
            } footer: {
                Text("导出或恢复模块开关、菜单栏显示、快捷键与提醒设置（不含剪贴板历史）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "--")
            }

            if let error = settings.errorMessage {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MacTool-Settings.json"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try settings.encodeBackupJSON(modules: modules, clipboard: clipboard)
            try data.write(to: url, options: .atomic)
            backupMessage = "已导出配置到「\(url.lastPathComponent)」"
        } catch {
            backupMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            try settings.importBackupJSON(data, modules: modules, clipboard: clipboard)
            backupMessage = "已恢复配置「\(url.lastPathComponent)」"
        } catch {
            backupMessage = "导入失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 模块开关

private struct ModulesSettingsTab: View {
    @Environment(ModuleRegistry.self) private var modules

    var body: some View {
        Form {
            Section {
                ForEach(AppModule.allCases) { module in
                    Toggle(isOn: modules.binding(for: module)) {
                        HStack(spacing: 10) {
                            Image(systemName: module.systemImage)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(module.tint)
                                .frame(width: 26, height: 26)
                                .background(module.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.title)
                                Text(module.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("功能模块")
            } footer: {
                Text("关闭不需要的模块会停止对应后台采样和全局快捷键，并从面板中隐藏，实现零额外开销。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 菜单栏与提醒

private struct MenuBarAlertsTab: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        Form {
            Section {
                ForEach(MenuBarMetric.allCases) { metric in
                    MetricToggle(metric: metric)
                }
            } header: {
                Text("菜单栏实时指标")
            } footer: {
                Text("面板收起时仅采集已勾选指标与已开启告警对应的数据；指标值不变时不重绘图标。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("阈值与电量提醒") {
                Toggle("充电到 80% 时提醒", isOn: $settings.batteryNotifyAt80)
                ForEach(AlertKind.allCases) { kind in
                    AlertToggle(kind: kind)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 剪贴板

private struct ClipboardSettingsTab: View {
    @Environment(ClipboardStore.self) private var clipboard
    @Environment(PermissionCenter.self) private var permissions
    @AppStorage(ClipboardHotKey.storageKey) private var hotKey = ClipboardHotKey.defaultValue
    @AppStorage(ClipboardPanelController.autoPasteKey) private var autoPaste = true

    var body: some View {
        @Bindable var clipboard = clipboard

        Form {
            Section {
                Picker("呼出快捷键", selection: $hotKey) {
                    ForEach(ClipboardHotKey.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .onChange(of: hotKey) { _, preset in GlobalHotKey.shared.apply(preset) }

                Toggle("选中后自动粘贴到当前应用", isOn: $autoPaste)
                    .onChange(of: autoPaste) { _, enabled in
                        if enabled && !permissions.accessibility {
                            permissions.requestAccessibility()
                        }
                    }

                if autoPaste && !permissions.accessibility {
                    HStack {
                        Text("自动粘贴需要「辅助功能」权限")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("去授权") { permissions.requestAccessibility() }
                    }
                    .font(.caption)
                }

                Toggle("保存历史到磁盘（重启后保留文本、文件与图片）", isOn: $clipboard.persist)
            } header: {
                Text("剪贴板历史")
            } footer: {
                Text("图片按内容哈希存储在磁盘缓存，内存仅保留小缩略图；密码管理器标记为敏感的内容不会被记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if clipboard.ignoredBundleIDs.isEmpty {
                    Text("暂无忽略的应用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(clipboard.ignoredBundleIDs, id: \.self) { bundleID in
                        HStack {
                            Text(displayName(for: bundleID))
                            Text(bundleID)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                clipboard.removeIgnoredApp(bundleID)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                Button("添加要忽略的应用…", action: pickIgnoredApp)
            } header: {
                Text("隐私排除名单")
            } footer: {
                Text("在这些应用中执行复制时，剪贴板历史会自动跳过，不记录任何内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func displayName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    private func pickIgnoredApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = "添加到排除名单"
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        clipboard.addIgnoredApp(bundleID)
    }
}

// MARK: - 截图

private struct CaptureSettingsTab: View {
    @Environment(ScreenCaptureService.self) private var capture
    @Environment(PermissionCenter.self) private var permissions
    @AppStorage(ScreenshotHotKey.storageKey) private var hotKey = ScreenshotHotKey.defaultValue
    @AppStorage(CaptureAfterAction.storageKey) private var afterAction = CaptureAfterAction.defaultValue
    @AppStorage(CaptureActions.saveFolderKey) private var saveFolderPath = ""
    @AppStorage(ScreenCaptureService.showPreviewKey) private var showPreview = true
    @AppStorage(ScreenCaptureService.addToStagingKey) private var addToStaging = true
    @AppStorage(ScreenCaptureService.playSoundKey) private var playSound = true
    @AppStorage(ScreenCaptureService.windowShadowKey) private var windowShadow = true

    var body: some View {
        Form {
            Section {
                Picker("区域截图快捷键", selection: $hotKey) {
                    ForEach(ScreenshotHotKey.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .onChange(of: hotKey) { _, preset in GlobalHotKey.shared.apply(preset) }

                Picker("截图后", selection: $afterAction) {
                    ForEach(CaptureAfterAction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)

                LabeledContent("保存位置") {
                    HStack {
                        Text((CaptureActions.saveFolder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("更改…", action: chooseFolder)
                    }
                }

                Toggle("截图后显示预览浮窗", isOn: $showPreview)
                Toggle("截图后放入暂存架", isOn: $addToStaging)
                Toggle("播放快门声", isOn: $playSound)
                Toggle("窗口截图带阴影", isOn: $windowShadow)

                if !permissions.screenRecording {
                    HStack {
                        Text("截图需要「录屏与系统录音」权限，授权后需重新打开 App")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("去授权") { capture.requestPermission() }
                    }
                    .font(.caption)
                }
            } header: {
                Text("截图与贴图")
            } footer: {
                Text("区域截图时按空格切换为窗口选择；贴图可拖动、滚轮缩放，双击或 Esc 关闭。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = CaptureActions.saveFolder
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            saveFolderPath = url.path
        }
    }
}

// MARK: - 权限体检中心

private struct PermissionsSettingsTab: View {
    @Environment(PermissionCenter.self) private var permissions

    var body: some View {
        Form {
            Section {
                permissionRow(
                    title: "录屏与系统录音",
                    detail: "用于区域、窗口与全屏截图（授权后需重启 MacTool）",
                    granted: permissions.screenRecording,
                    statusText: permissions.screenRecording ? "已授权" : "未授权",
                    actionTitle: "去授权",
                    action: permissions.requestScreenRecording
                )
                permissionRow(
                    title: "辅助功能",
                    detail: "用于剪贴板历史选中后自动模拟 ⌘V 粘贴到前台应用",
                    granted: permissions.accessibility,
                    statusText: permissions.accessibility ? "已授权" : "未授权",
                    actionTitle: "去授权",
                    action: permissions.requestAccessibility
                )
                permissionRow(
                    title: "系统通知",
                    detail: "用于 80% 充电提醒、低电量、高温及 CPU/内存/磁盘阈值告警",
                    granted: permissions.notifications.isGranted,
                    statusText: permissions.notifications.title,
                    actionTitle: permissions.notifications == .denied ? "打开设置" : "去授权",
                    action: permissions.requestNotifications
                )
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动化（控制访达）")
                        Text("仅在执行「清空废纸篓」时由系统自动弹窗申请")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开设置") { permissions.openAutomationSettings() }
                        .controlSize(.small)
                }
            } header: {
                HStack {
                    Text("权限体检")
                    Spacer()
                    Button("刷新状态") { permissions.refresh() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            } footer: {
                Text("本地编译（ad-hoc 签名）的构建在重新编译后，macOS 可能需要重新勾选辅助功能与录屏权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        statusText: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    PillBadge(text: statusText, tint: granted ? .green : .orange)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - 子组件

private struct AlertToggle: View {
    let kind: AlertKind
    @AppStorage private var isOn: Bool

    init(kind: AlertKind) {
        self.kind = kind
        _isOn = AppStorage(wrappedValue: kind.defaultEnabled, kind.storageKey)
    }

    var body: some View {
        Toggle(kind.title, isOn: $isOn)
    }
}

private struct MetricToggle: View {
    @Environment(AppSettings.self) private var settings
    let metric: MenuBarMetric
    @AppStorage private var isOn: Bool

    init(metric: MenuBarMetric) {
        self.metric = metric
        _isOn = AppStorage(wrappedValue: metric.defaultEnabled, metric.storageKey)
    }

    var body: some View {
        Toggle(metric.title, isOn: $isOn)
            .onChange(of: isOn) { _, newValue in
                settings.setMenuBarMetric(metric, enabled: newValue)
            }
    }
}
