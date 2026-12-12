import AppKit
import SwiftUI

// MARK: - 独立大窗口控制器

enum CleanerManagerSection: String, CaseIterable, Identifiable {
    case overview = "总览"
    case apps = "已装软件"
    case environments = "开发环境"
    case junk = "垃圾清理"
    case large = "大文件与产物"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .apps: return "app.badge.checkmark"
        case .environments: return "terminal"
        case .junk: return "sparkles"
        case .large: return "magnifyingglass"
        }
    }
}

@Observable
@MainActor
final class CleanerManagerNavigation {
    var section: CleanerManagerSection = .overview
    var selectedEnvCategory: EnvCategory? = nil
}

/// 独立可缩放的「清理与软件环境管理」窗口：适合浏览全量应用、Homebrew 与各类开发环境
@MainActor
final class CleanerManagerWindowController: NSObject, NSWindowDelegate {
    static let shared = CleanerManagerWindowController()

    private var window: NSWindow?
    private let navigation = CleanerManagerNavigation()

    func show(section: CleanerManagerSection = .overview, envCategory: EnvCategory? = nil) {
        navigation.section = section
        if let envCategory {
            navigation.selectedEnvCategory = envCategory
        } else if section == .environments {
            // 保留上次选择或回到全部
        }

        let win = ensureWindow()
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        if !win.isVisible {
            centerOnActiveScreen(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()

        // 按需触发后台扫描（已扫过的不会重复扫）
        let services = AppServices.shared
        services.uninstaller.scanInstalledApps()
        services.devEnv.scanAll()
        if services.cleaner.categories.allSatisfy({ $0.sizeBytes == nil && !$0.scanning }) {
            services.cleaner.scanAll()
        }
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let rootView = CleanerManagerRootView(navigation: navigation)
            .withAppServices(AppServices.shared)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "MacTool 清理与软件环境管理"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.minSize = NSSize(width: 820, height: 540)
        win.setContentSize(NSSize(width: 960, height: 650))
        win.delegate = self
        self.window = win
        return win
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        guard let visible = PanelKit.screenUnderMouse()?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.midY - size.height / 2
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - 根视图（左侧栏 + 右侧主内容）

struct CleanerManagerRootView: View {
    @Bindable var navigation: CleanerManagerNavigation
    @Environment(CleanerService.self) private var cleaner
    @Environment(AppUninstaller.self) private var uninstaller
    @Environment(DevEnvironmentService.self) private var devEnv
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
                .background(colorScheme == .dark ? Color.white.opacity(0.03) : Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch navigation.section {
                case .overview:
                    ManagerOverviewView(navigation: navigation)
                case .apps:
                    ManagerAppsView()
                case .environments:
                    ManagerEnvironmentsView(selectedCategory: $navigation.selectedEnvCategory)
                case .junk:
                    ManagerJunkView()
                case .large:
                    ManagerLargeFilesView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panelCanvas()
        }
        .frame(minWidth: 820, minHeight: 540)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppPalette.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("资产与清理")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("软件 · 环境 · 空间")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 8)

            VStack(spacing: 3) {
                ForEach(CleanerManagerSection.allCases) { item in
                    let selected = navigation.section == item
                    Button {
                        navigation.section = item
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? AppPalette.accent : .secondary)
                                .frame(width: 18)
                            Text(item.rawValue)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                            Spacer()
                            if let badge = sidebarBadge(for: item) {
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.accentColor.opacity(0.11))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            SubtleDivider()
                .padding(.horizontal, 10)

            Button {
                uninstaller.scanInstalledApps(force: true)
                devEnv.scanAll(force: true)
                cleaner.scanAll()
            } label: {
                HStack(spacing: 6) {
                    if uninstaller.loadingApps || devEnv.scanning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    Text("重新扫描全部")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 8))
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
    }

    private func sidebarBadge(for item: CleanerManagerSection) -> String? {
        switch item {
        case .overview: return nil
        case .apps: return uninstaller.installedApps.isEmpty ? nil : "\(uninstaller.installedApps.count)"
        case .environments: return devEnv.groups.isEmpty ? nil : "\(devEnv.detectedCategories.count) 类"
        case .junk: return cleaner.totalScannedBytes > 0 ? ByteFormatter.string(cleaner.totalScannedBytes) : nil
        case .large: return cleaner.largeFiles.isEmpty ? nil : "\(cleaner.largeFiles.count)"
        }
    }
}

// MARK: - 1. 总览页

private struct ManagerOverviewView: View {
    @Bindable var navigation: CleanerManagerNavigation
    @Environment(CleanerService.self) private var cleaner
    @Environment(AppUninstaller.self) private var uninstaller
    @Environment(DevEnvironmentService.self) private var devEnv

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本机软件与开发环境总览")
                            .font(.system(size: 18, weight: .bold))
                        Text("一目了然查看已安装软件、Homebrew、开发工具链、本地 AI 模型与可清理空间")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    overviewStatCard(
                        title: "已安装应用",
                        symbol: "app.badge.checkmark",
                        tint: .blue,
                        primary: "\(uninstaller.installedApps.count) 个",
                        secondary: uninstaller.computingSizes
                            ? "正在统计应用体积…"
                            : "本体占用 \(ByteFormatter.string(uninstaller.totalAppsSize))",
                        actionTitle: "管理软件"
                    ) {
                        navigation.section = .apps
                    }

                    overviewStatCard(
                        title: "可安全清理缓存",
                        symbol: "sparkles",
                        tint: .pink,
                        primary: ByteFormatter.string(cleaner.totalScannedBytes),
                        secondary: "涵盖 \(cleaner.categories.count) 个缓存与安装包目录（移入废纸篓可恢复）",
                        actionTitle: "去清理"
                    ) {
                        navigation.section = .junk
                    }

                    overviewStatCard(
                        title: "开发环境与工具链",
                        symbol: "terminal",
                        tint: .orange,
                        primary: devEnv.scanning ? "扫描中…" : "\(devEnv.detectedCategories.count) 大类",
                        secondary: "共追踪 \(devEnv.totalItemCount) 项包/模型/服务 · 缓存与数据约 \(ByteFormatter.string(devEnv.totalTrackedCacheBytes))",
                        actionTitle: "查看环境"
                    ) {
                        navigation.selectedEnvCategory = nil
                        navigation.section = .environments
                    }

                    overviewStatCard(
                        title: "大文件与项目构建产物",
                        symbol: "magnifyingglass",
                        tint: .indigo,
                        primary: cleaner.largeFiles.isEmpty ? "待扫描" : "\(cleaner.largeFiles.count) 项",
                        secondary: "支持快速查找 node_modules、.build、target、.venv 等构建产物",
                        actionTitle: "开始查找"
                    ) {
                        navigation.section = .large
                    }
                }

                // 已探测到的环境快览卡片矩阵
                BentoCard("本机检测到的环境与生态", systemImage: "cpu", iconTint: AppPalette.accent, padding: 14, spacing: 10) {
                    if devEnv.scanning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("探测中…").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("进入环境管理 →") {
                            navigation.selectedEnvCategory = nil
                            navigation.section = .environments
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppPalette.accent)
                    }
                } content: {
                    if devEnv.detectedCategories.isEmpty {
                        Text(devEnv.scanning ? "正在探测本机的 Homebrew、Node、Python、AI 模型、容器与启动项…" : "未检测到常见开发环境")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 10)], spacing: 10) {
                            ForEach(devEnv.detectedCategories) { cat in
                                let catGroups = devEnv.groups(in: cat)
                                let count = catGroups.reduce(0) { $0 + $1.items.count }
                                let bytes = catGroups.compactMap(\.totalSizeBytes).reduce(0, +)
                                Button {
                                    navigation.selectedEnvCategory = cat
                                    navigation.section = .environments
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: cat.symbolName)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(cat.tint)
                                                .frame(width: 24, height: 24)
                                                .background(cat.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            Text(cat.rawValue)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        HStack {
                                            Text("\(count) 项")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            if bytes > 0 {
                                                Text(ByteFormatter.string(bytes))
                                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(.primary)
                                            }
                                        }
                                    }
                                    .padding(10)
                                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 9))
                            }
                        }
                    }
                }

                // 体积最大的 Top 8 应用快览
                let topApps = uninstaller.installedApps
                    .filter { ($0.appSize ?? 0) > 0 }
                    .sorted { ($0.appSize ?? 0) > ($1.appSize ?? 0) }
                    .prefix(8)
                if !topApps.isEmpty {
                    BentoCard("体积占用 Top 应用", systemImage: "chart.bar.fill", iconTint: .blue, padding: 14, spacing: 8) {
                        Button("全部 \(uninstaller.installedApps.count) 个 →") {
                            navigation.section = .apps
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppPalette.accent)
                    } content: {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 6) {
                            ForEach(Array(topApps)) { app in
                                Button {
                                    uninstaller.select(app)
                                    navigation.section = .apps
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                            .resizable()
                                            .frame(width: 24, height: 24)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(app.name)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(app.source.rawValue)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        Text(app.appSize.map(ByteFormatter.string) ?? "--")
                                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 7))
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func overviewStatCard(
        title: String,
        symbol: String,
        tint: Color,
        primary: String,
        secondary: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        BentoCard(title, systemImage: symbol, iconTint: tint, padding: 14, spacing: 8) {
            Button(actionTitle, action: action)
                .buttonStyle(.borderless)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AppPalette.accent)
        } content: {
            Text(primary)
                .font(.system(size: 24, weight: .bold).monospacedDigit())
            Text(secondary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

// MARK: - 2. 全量软件盘点与卸载页（左右分栏 + 孤儿残留扫描）

private struct ManagerAppsView: View {
    @Environment(AppUninstaller.self) private var uninstaller
    @State private var mode: SubMode = .installed
    @State private var searchText = ""
    @State private var sortOption: AppSortOption = .sizeDesc
    @State private var sourceFilter: AppInstallSource = .all
    @State private var onlyUnused = false
    @State private var confirmAction: PendingAppAction? = nil
    @State private var confirmTrashOrphans = false
    @State private var dropTargeted = false

    enum SubMode: String, CaseIterable {
        case installed = "已安装软件"
        case orphans = "孤儿残留扫描"
    }

    enum PendingAppAction {
        case uninstall, cleanCachesOnly
    }

    private var filteredApps: [InstalledApp] {
        var list = uninstaller.installedApps
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.name.lowercased().contains(q)
                    || ($0.bundleID?.lowercased().contains(q) ?? false)
            }
        }
        if sourceFilter != .all {
            list = list.filter { $0.source == sourceFilter }
        }
        if onlyUnused {
            list = list.filter(\.isUnusedRecently)
        }
        switch sortOption {
        case .sizeDesc:
            return list.sorted { ($0.appSize ?? 0) > ($1.appSize ?? 0) }
        case .lastUsed:
            return list.sorted { ($0.lastUsedDate ?? .distantPast) > ($1.lastUsedDate ?? .distantPast) }
        case .nameAsc:
            return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部切换与操作栏
            HStack(spacing: 10) {
                SegmentedPillBar(selection: $mode)
                    .frame(width: 240)
                Spacer()
                if mode == .installed {
                    Button {
                        uninstaller.chooseApp()
                    } label: {
                        Label("选择其他 .app…", systemImage: "folder")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)

                    Button {
                        uninstaller.scanInstalledApps(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(uninstaller.loadingApps)
                    .help("重新扫描应用列表")
                } else {
                    Button {
                        uninstaller.scanOrphanLeftovers()
                    } label: {
                        HStack(spacing: 4) {
                            if uninstaller.scanningOrphans {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(uninstaller.scanningOrphans ? "扫描中…" : "扫描孤儿残留")
                        }
                        .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .disabled(uninstaller.scanningOrphans)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            SubtleDivider()

            if mode == .installed {
                installedSplitView
            } else {
                orphansView
            }
        }
        .onAppear {
            uninstaller.scanInstalledApps()
        }
        .onChange(of: uninstaller.target?.appURL) {
            confirmAction = nil
        }
    }

    private var installedSplitView: some View {
        HStack(spacing: 0) {
            // 左侧：搜索 + 过滤 + 应用列表
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.tertiary)
                    TextField("搜索软件名或 Bundle ID", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 6) {
                    Picker("来源", selection: $sourceFilter) {
                        ForEach(AppInstallSource.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Picker("排序", selection: $sortOption) {
                        ForEach(AppSortOption.allCases) { Text("按\($0.rawValue)").tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Toggle("吃灰(>90天)", isOn: $onlyUnused)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                }

                HStack {
                    Text("共 \(filteredApps.count) 个软件")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if uninstaller.computingSizes {
                        ProgressView().controlSize(.mini)
                        Text("统计体积…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(ByteFormatter.string(filteredApps.compactMap(\.appSize).reduce(0, +)))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(filteredApps) { app in
                            let selected = uninstaller.target?.appURL == app.url
                            Button {
                                uninstaller.select(app)
                            } label: {
                                HStack(spacing: 9) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                        .resizable()
                                        .frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(app.name)
                                                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if app.isRunning {
                                                Circle()
                                                    .fill(AppPalette.healthy)
                                                    .frame(width: 6, height: 6)
                                                    .help("正在运行")
                                            }
                                        }
                                        HStack(spacing: 5) {
                                            if let ver = app.version {
                                                Text("v\(ver)")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(.tertiary)
                                            }
                                            Text(app.source.rawValue)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                            if app.architecture == .intel {
                                                PillBadge(text: "Intel", tint: .orange)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Text(app.appSize.map(ByteFormatter.string) ?? "…")
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(AppPalette.accent.opacity(0.13))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 8))
                        }
                    }
                }
            }
            .padding(12)
            .frame(width: 340)

            Divider()

            // 右侧：应用详情 + 残留检查 + 清理/卸载
            ScrollView {
                VStack(spacing: 12) {
                    if let target = uninstaller.target {
                        appDetailInspector(target)
                    } else {
                        BentoCard(padding: 24) {
                            VStack(spacing: 10) {
                                Image(systemName: "app.dashed")
                                    .font(.system(size: 36, weight: .light))
                                    .foregroundStyle(dropTargeted ? AppPalette.accent : .secondary)
                                Text("在左侧点选任意应用，或直接拖入 .app")
                                    .font(.system(size: 14, weight: .semibold))
                                Text("自动扫描 ~/Library 中的缓存、容器、偏好设置与后台自启残留，支持「仅清缓存」或「彻底卸载」")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                        }
                    }

                    if let message = uninstaller.message {
                        StatusBanner(text: message)
                    }
                }
                .padding(16)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                uninstaller.load(url)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
    }

    private func appDetailInspector(_ target: UninstallTarget) -> some View {
        @Bindable var uninstaller = uninstaller
        return VStack(spacing: 12) {
            BentoCard(padding: 14, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: target.appURL.path))
                        .resizable()
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(target.name)
                            .font(.system(size: 16, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 5) {
                            if let ver = target.version {
                                PillBadge(text: "v\(ver)")
                            }
                            PillBadge(text: target.source.rawValue, tint: AppPalette.accent)
                            if target.architecture != .unknown {
                                PillBadge(
                                    text: target.architecture.rawValue,
                                    tint: target.architecture == .intel ? .orange : .secondary
                                )
                            }
                        }
                        Text(target.bundleID ?? "未知 Bundle ID")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("路径：\(shortenPath(target.appURL.path))")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let last = target.lastUsedDate {
                                Text("上次使用：\(last.formatted(.relative(presentation: .named)))")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(target.appSize.map(ByteFormatter.string) ?? "…")
                            .font(.system(size: 16, weight: .bold).monospacedDigit())
                            .fixedSize()
                        Button("访达定位") { uninstaller.revealTarget() }
                            .controlSize(.small)
                    }
                }

                if uninstaller.isTargetRunning {
                    SubtleDivider()
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AppPalette.warning)
                        Text("\(target.name) 正在运行，卸载前需先退出")
                            .font(.system(size: 12))
                        Spacer()
                        Button("退出应用") { uninstaller.quitTarget() }
                            .controlSize(.small)
                    }
                }
            }

            BentoCard("关联数据与残留文件（\(target.leftovers.count)）", systemImage: "folder.badge.gearshape", iconTint: .orange, padding: 14, spacing: 8) {
                if !target.leftovers.isEmpty {
                    let allSelected = target.leftovers.allSatisfy(\.selected)
                    Button(allSelected ? "取消全选" : "全选") {
                        let next = !allSelected
                        for idx in (uninstaller.target?.leftovers.indices ?? 0..<0) {
                            uninstaller.target?.leftovers[idx].selected = next
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppPalette.accent)
                }
            } content: {
                if uninstaller.scanning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在扫描 ~/Library 中的关联文件…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else if target.leftovers.isEmpty {
                    Text("未发现 ~/Library 中的额外残留文件")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Binding(
                            get: { uninstaller.target?.leftovers ?? [] },
                            set: { uninstaller.target?.leftovers = $0 }
                        )) { $item in
                            HStack(spacing: 8) {
                                Button { item.selected.toggle() } label: {
                                    HStack(spacing: 8) {
                                        SelectionCheck(selected: item.selected)
                                        Text(shortenPath(item.path))
                                            .font(.system(size: 12))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .foregroundStyle(.primary)
                                        if item.isCacheOrLog {
                                            PillBadge(text: "缓存/日志", tint: .blue)
                                        }
                                        Spacer()
                                        Text(item.isProtected ? "受保护" : item.size.map(ByteFormatter.string) ?? "--")
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(item.isProtected ? .tertiary : .secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("在访达中显示")
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                    }
                }
            }

            if let pending = confirmAction {
                switch pending {
                case .cleanCachesOnly:
                    ConfirmBar(
                        message: "仅清理 \(target.name) 选中的缓存/日志（约 \(ByteFormatter.string(uninstaller.selectedCacheBytes))），保留应用本体与个人配置。",
                        confirmTitle: "移入废纸篓",
                        destructive: false,
                        onConfirm: {
                            withAnimation { confirmAction = nil }
                            uninstaller.cleanTargetCachesOnly()
                        },
                        onCancel: { withAnimation { confirmAction = nil } }
                    )
                case .uninstall:
                    ConfirmBar(
                        message: "将 \(target.name) 本体及已选残留（共约 \(ByteFormatter.string(uninstaller.selectedBytes))）移入废纸篓，随时可恢复。",
                        confirmTitle: "彻底卸载",
                        destructive: true,
                        onConfirm: {
                            withAnimation { confirmAction = nil }
                            uninstaller.uninstall()
                        },
                        onCancel: { withAnimation { confirmAction = nil } }
                    )
                }
            }

            HStack(spacing: 10) {
                Spacer()
                if uninstaller.working {
                    ProgressView().controlSize(.small)
                }
                if uninstaller.selectedCacheBytes > 0 {
                    Button("仅清缓存 (\(ByteFormatter.string(uninstaller.selectedCacheBytes)))") {
                        withAnimation { confirmAction = .cleanCachesOnly }
                    }
                    .controlSize(.regular)
                    .disabled(uninstaller.scanning || uninstaller.working)
                }
                Button("彻底卸载 (\(ByteFormatter.string(uninstaller.selectedBytes)))") {
                    withAnimation { confirmAction = .uninstall }
                }
                .buttonStyle(.borderedProminent)
                .tint(AppPalette.danger)
                .controlSize(.regular)
                .disabled(uninstaller.scanning || uninstaller.working || uninstaller.isTargetRunning)
            }
        }
    }

    private var orphansView: some View {
        @Bindable var uninstaller = uninstaller
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    BentoCard("已卸载软件的孤儿残留", systemImage: "bandage", iconTint: .orange, padding: 14, spacing: 8) {
                        if !uninstaller.orphanLeftovers.isEmpty {
                            let allSel = uninstaller.orphanLeftovers.allSatisfy(\.selected)
                            Button(allSel ? "取消全选" : "全选") {
                                let next = !allSel
                                for idx in uninstaller.orphanLeftovers.indices {
                                    uninstaller.orphanLeftovers[idx].selected = next
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11.5))
                            .foregroundStyle(AppPalette.accent)
                        }
                    } content: {
                        Text("扫描 ~/Library 中带有第三方 Bundle ID、但本机已找不到对应 .app 的遗留目录（已自动排除 Apple 系统组件与正在使用的软件）。请人工核对后再勾选移入废纸篓。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        if uninstaller.scanningOrphans {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在比对本机应用与 ~/Library 目录…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 16)
                        } else if !uninstaller.orphanScanDone {
                            Button("立即扫描孤儿残留") {
                                uninstaller.scanOrphanLeftovers()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(.vertical, 8)
                        } else if uninstaller.orphanLeftovers.isEmpty {
                            Text("太干净了，未发现明显的第三方应用孤儿残留。")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 12)
                        } else {
                            SubtleDivider()
                            LazyVStack(spacing: 3) {
                                ForEach($uninstaller.orphanLeftovers) { $item in
                                    HStack(spacing: 8) {
                                        Button { item.selected.toggle() } label: {
                                            HStack(spacing: 8) {
                                                SelectionCheck(selected: item.selected)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    HStack(spacing: 6) {
                                                        Text(item.identifier)
                                                            .font(.system(size: 12.5, weight: .medium))
                                                            .foregroundStyle(.primary)
                                                        PillBadge(text: item.category)
                                                    }
                                                    Text(shortenPath(item.path))
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(.tertiary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                }
                                                Spacer()
                                                Text(item.size.map(ByteFormatter.string) ?? "--")
                                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                                        } label: {
                                            Image(systemName: "folder")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("在访达中定位")
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 5)
                                }
                            }
                        }
                    }

                    if confirmTrashOrphans {
                        ConfirmBar(
                            message: "将选中的孤儿残留（共 \(ByteFormatter.string(uninstaller.selectedOrphanBytes))）移入废纸篓，随时可恢复。",
                            confirmTitle: "移入废纸篓",
                            destructive: true,
                            onConfirm: {
                                withAnimation { confirmTrashOrphans = false }
                                uninstaller.trashSelectedOrphans()
                            },
                            onCancel: { withAnimation { confirmTrashOrphans = false } }
                        )
                    }

                    if let message = uninstaller.message {
                        StatusBanner(text: message)
                    }
                }
                .padding(16)
            }

            if !uninstaller.orphanLeftovers.isEmpty {
                SubtleDivider()
                HStack {
                    Text("已选 \(uninstaller.orphanLeftovers.filter(\.selected).count) 项（\(ByteFormatter.string(uninstaller.selectedOrphanBytes))）")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("移入废纸篓") { withAnimation { confirmTrashOrphans = true } }
                        .buttonStyle(.borderedProminent)
                        .tint(AppPalette.danger)
                        .controlSize(.small)
                        .disabled(uninstaller.selectedOrphanBytes == 0 || uninstaller.working)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }
}

// MARK: - 3. 开发环境 & Homebrew 可视化管理页

private struct ManagerEnvironmentsView: View {
    @Binding var selectedCategory: EnvCategory?
    @Environment(DevEnvironmentService.self) private var devEnv
    @State private var searchText = ""
    @State private var brewOnlyManual = true
    @State private var pendingConfirm: (action: EnvAction, category: EnvCategory)? = nil
    @State private var showLog = false

    private var visibleGroups: [EnvGroup] {
        devEnv.groups(in: selectedCategory).compactMap { group -> EnvGroup? in
            var copy = group
            if group.supportsManualFilter && brewOnlyManual && searchText.isEmpty {
                copy.items = copy.items.filter(\.isManuallyInstalled)
            }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                let titleMatch = group.title.lowercased().contains(q)
                if !titleMatch {
                    copy.items = copy.items.filter {
                        $0.name.lowercased().contains(q)
                            || ($0.subtitle?.lowercased().contains(q) ?? false)
                            || ($0.version?.lowercased().contains(q) ?? false)
                    }
                }
                if copy.items.isEmpty && !titleMatch { return nil }
            }
            return copy
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部搜索 + 分类筛选
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.tertiary)
                        TextField("搜索包名、环境、模型或启动项（如 brew、ollama、python）", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button {
                        if let cat = selectedCategory {
                            devEnv.rescan(category: cat)
                        } else {
                            devEnv.scanAll(force: true)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if devEnv.scanning {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("刷新")
                        }
                        .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .disabled(devEnv.scanning)
                }

                // 分类筛选条
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(title: "全部 (\(devEnv.detectedCategories.count))", symbol: "square.grid.2x2", selected: selectedCategory == nil, tint: AppPalette.accent) {
                            selectedCategory = nil
                        }
                        ForEach(devEnv.detectedCategories) { cat in
                            let count = devEnv.groups(in: cat).reduce(0) { $0 + $1.items.count }
                            categoryChip(title: "\(cat.rawValue) (\(count))", symbol: cat.symbolName, selected: selectedCategory == cat, tint: cat.tint) {
                                selectedCategory = cat
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            SubtleDivider()

            ScrollView {
                VStack(spacing: 12) {
                    // 操作确认条（展示将执行的精确命令或移入废纸篓路径）
                    if let pending = pendingConfirm {
                        VStack(alignment: .leading, spacing: 6) {
                            ConfirmBar(
                                message: pending.action.confirmMessage ?? "确认执行「\(pending.action.title)」？",
                                confirmTitle: pending.action.title,
                                destructive: pending.action.destructive,
                                onConfirm: {
                                    let target = pending
                                    withAnimation { pendingConfirm = nil }
                                    devEnv.perform(target.action, in: target.category)
                                },
                                onCancel: { withAnimation { pendingConfirm = nil } }
                            )
                            if let cmd = pending.action.commandPreview {
                                Text("将执行命令：\(cmd)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                            }
                        }
                    }

                    // 执行状态与输出日志
                    if let status = devEnv.statusMessage {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if devEnv.runningActionID != nil {
                                    ProgressView().controlSize(.mini)
                                }
                                StatusBanner(text: status, tone: devEnv.statusIsError ? .error : .info)
                                if devEnv.lastCommandOutput != nil {
                                    Button(showLog ? "收起日志" : "查看输出") {
                                        withAnimation { showLog.toggle() }
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                                }
                            }
                            if showLog, let log = devEnv.lastCommandOutput {
                                Text(log)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }

                    if devEnv.scanning && devEnv.groups.isEmpty {
                        BentoCard(padding: 24) {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在扫描 Homebrew、Node、Python、AI 模型、容器、Xcode / Flutter 与启动项…")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        }
                    } else if visibleGroups.isEmpty {
                        BentoCard(padding: 24) {
                            Text(searchText.isEmpty ? "当前分类暂无检测到的环境" : "未找到匹配「\(searchText)」的环境或包")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        }
                    } else {
                        ForEach(visibleGroups) { group in
                            envGroupCard(group)
                        }
                    }
                }
                .padding(16)
            }
        }
        .onAppear {
            devEnv.scanAll()
        }
    }

    private func categoryChip(title: String, symbol: String, selected: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? .white : tint)
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .white : .primary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(selected ? tint : Color.primary.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    private func envGroupCard(_ group: EnvGroup) -> some View {
        BentoCard(group.title, systemImage: group.category.symbolName, iconTint: group.category.tint, padding: 14, spacing: 8) {
            HStack(spacing: 6) {
                if group.supportsManualFilter {
                    Toggle("仅手动安装", isOn: $brewOnlyManual)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .help("只显示你主动安装的包（Leaves），隐藏自动拉取的底层依赖")
                }
                ForEach(group.quickActions) { action in
                    Button {
                        trigger(action, in: group.category)
                    } label: {
                        HStack(spacing: 4) {
                            if devEnv.runningActionID == action.id {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: action.symbolName)
                            }
                            Text(action.title)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                    }
                    .controlSize(.small)
                    .disabled(devEnv.runningActionID != nil)
                }
            }
        } content: {
            if let subtitle = group.subtitle {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            if !group.items.isEmpty {
                SubtleDivider()
                LazyVStack(spacing: 2) {
                    ForEach(group.items) { item in
                        envItemRow(item, category: group.category)
                        if item.id != group.items.last?.id {
                            SubtleDivider()
                        }
                    }
                }
            }
        }
    }

    private func envItemRow(_ item: EnvItem, category: EnvCategory) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let version = item.version, !version.isEmpty {
                        Text(version)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(item.badges) { badge in
                        PillBadge(text: badge.text, tint: badge.tone.color)
                    }
                }
                if let sub = item.subtitle, !sub.isEmpty {
                    Text(shortenPath(sub))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 8)

            if let size = item.sizeBytes {
                Text(ByteFormatter.string(size))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 4) {
                if let path = item.path {
                    Button {
                        devEnv.revealInFinder(path)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 5))
                    .help("在访达中定位：\(shortenPath(path))")
                }

                if let url = item.homepage {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 5))
                    .help("打开主页：\(url.absoluteString)")
                }

                if let secondary = item.secondaryAction {
                    Button {
                        trigger(secondary, in: category)
                    } label: {
                        Text(secondary.title)
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                    .disabled(devEnv.runningActionID != nil)
                }

                if let primary = item.primaryAction {
                    Button {
                        trigger(primary, in: category)
                    } label: {
                        HStack(spacing: 3) {
                            if devEnv.runningActionID == primary.id {
                                ProgressView().controlSize(.mini)
                            }
                            Text(primary.title)
                        }
                        .font(.system(size: 11, weight: .medium))
                    }
                    .controlSize(.small)
                    .tint(primary.destructive ? AppPalette.danger : AppPalette.accent)
                    .disabled(devEnv.runningActionID != nil)
                }
            }
        }
        .padding(.vertical, 5)
    }

    private func trigger(_ action: EnvAction, in category: EnvCategory) {
        if action.confirmMessage != nil {
            withAnimation { pendingConfirm = (action, category) }
        } else {
            devEnv.perform(action, in: category)
        }
    }
}

// MARK: - 4. 大窗口垃圾清理页（按分组 + 可展开子项下钻）

private struct ManagerJunkView: View {
    @Environment(CleanerService.self) private var cleaner
    @State private var confirmClean = false

    private var isScanningAny: Bool {
        cleaner.categories.contains(where: \.scanning)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    BentoCard(padding: 14, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("可释放缓存与安装包空间")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Text(ByteFormatter.string(cleaner.totalScannedBytes))
                                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                            }
                            Spacer()
                            Button {
                                cleaner.scanAll()
                            } label: {
                                HStack(spacing: 5) {
                                    if isScanningAny {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text(isScanningAny ? "扫描中…" : "重新扫描")
                                }
                                .font(.system(size: 12))
                            }
                            .controlSize(.small)
                            .disabled(isScanningAny)
                        }
                        Text("点开任意行左侧箭头可下钻查看具体占空间的 App/子目录，支持精准单选；所有清理一律移入废纸篓可随时恢复。")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    ForEach(CleanGroupKind.allCases) { group in
                        let items = cleaner.categories.filter { $0.group == group }
                        if !items.isEmpty {
                            BentoCard(group.rawValue, systemImage: groupSymbol(group), iconTint: groupTint(group), padding: 12, spacing: 4) {
                                let groupBytes = items.compactMap(\.sizeBytes).reduce(0, +)
                                Text(ByteFormatter.string(groupBytes))
                                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } content: {
                                VStack(spacing: 0) {
                                    ForEach(items) { category in
                                        junkCategoryRow(category)
                                        if category.id != items.last?.id {
                                            SubtleDivider().padding(.leading, 36)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if confirmClean {
                        ConfirmBar(
                            message: "将已选的约 \(ByteFormatter.string(cleaner.totalSelectedBytes)) 内容移入废纸篓，随时可恢复。",
                            confirmTitle: "移入废纸篓",
                            destructive: false,
                            onConfirm: {
                                withAnimation { confirmClean = false }
                                cleaner.cleanSelected()
                            },
                            onCancel: { withAnimation { confirmClean = false } }
                        )
                    }

                    if let message = cleaner.cleanedMessage {
                        StatusBanner(text: message)
                    }
                }
                .padding(16)
            }

            SubtleDivider()

            HStack {
                Text("已选 \(ByteFormatter.string(cleaner.totalSelectedBytes))")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if cleaner.cleaning {
                    ProgressView().controlSize(.mini)
                    Text("清理中…").font(.caption).foregroundStyle(.secondary)
                }
                Button("移入废纸篓") { withAnimation { confirmClean = true } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(cleaner.totalSelectedBytes == 0 || cleaner.cleaning || confirmClean)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func junkCategoryRow(_ category: CleanCategory) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.16)) {
                        cleaner.toggleExpand(categoryID: category.id)
                    }
                } label: {
                    Image(systemName: category.expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    cleaner.toggleCategorySelection(category.id)
                } label: {
                    HStack(spacing: 9) {
                        SelectionCheck(selected: category.selected)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(category.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(shortenPath(category.path))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if category.scanning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text(category.sizeBytes.map(ByteFormatter.string) ?? "--")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle((category.sizeBytes ?? 0) > 0 ? .primary : .tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    cleaner.revealInFinder(category.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("在访达中打开")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)

            if category.expanded {
                VStack(spacing: 2) {
                    if category.loadingChildren {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在统计子项体积…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.leading, 40)
                        .padding(.vertical, 5)
                    } else if category.children.isEmpty {
                        HStack {
                            Text("目录为空或受系统保护无法展开")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding(.leading, 40)
                        .padding(.vertical, 4)
                    } else {
                        ForEach(category.children) { child in
                            HStack(spacing: 8) {
                                Button {
                                    cleaner.toggleChildSelection(categoryID: category.id, childPath: child.path)
                                } label: {
                                    HStack(spacing: 8) {
                                        SelectionCheck(selected: child.selected)
                                        Text(child.name)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(ByteFormatter.string(child.sizeBytes))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    cleaner.revealInFinder(child.path)
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.leading, 36)
                            .padding(.trailing, 8)
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
        }
    }

    private func groupSymbol(_ kind: CleanGroupKind) -> String {
        switch kind {
        case .system: return "sparkles"
        case .developer: return "terminal"
        case .xcode: return "hammer"
        case .installers: return "shippingbox"
        }
    }

    private func groupTint(_ kind: CleanGroupKind) -> Color {
        switch kind {
        case .system: return AppPalette.accent
        case .developer: return .orange
        case .xcode: return .indigo
        case .installers: return .green
        }
    }
}

// MARK: - 5. 大文件与项目构建产物页

private struct ManagerLargeFilesView: View {
    @Environment(CleanerService.self) private var cleaner
    @State private var confirmTrashItem: LargeFile? = nil

    var body: some View {
        @Bindable var cleaner = cleaner
        let home = URL(fileURLWithPath: NSHomeDirectory())

        ScrollView {
            VStack(spacing: 12) {
                BentoCard("扫描范围与模式", systemImage: "magnifyingglass", iconTint: AppPalette.accent, padding: 14, spacing: 10) {
                    SegmentedPillBar(selection: $cleaner.largeScanMode)
                        .frame(width: 200)
                        .onChange(of: cleaner.largeScanMode) {
                            cleaner.rescanLargeWithCurrentFolder()
                        }
                } content: {
                    HStack(spacing: 8) {
                        Button("下载目录") { cleaner.scanPresetFolder(home.appendingPathComponent("Downloads")) }
                        Button("文稿目录") { cleaner.scanPresetFolder(home.appendingPathComponent("Documents")) }
                        Button("用户主目录 (~)") { cleaner.scanPresetFolder(home) }
                        Button("自定义目录…") { cleaner.chooseLargeFolder() }
                        Spacer()
                    }
                    .controlSize(.small)

                    Text(
                        cleaner.largeFolderPath.map { "当前目录：\(shortenPath($0))" }
                            ?? (cleaner.largeScanMode == .files
                                ? "选择一个目录，按体积列出前 50 个大文件。"
                                : "选择一个代码目录（如 ~/Documents），快速找出占用超过 10 MB 的 node_modules、.build、target、.venv、Pods 等项目构建产物。")
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }

                if let item = confirmTrashItem {
                    ConfirmBar(
                        message: "将「\(URL(fileURLWithPath: item.path).lastPathComponent)」（\(ByteFormatter.string(item.size))）移入废纸篓？",
                        confirmTitle: "移入废纸篓",
                        destructive: true,
                        onConfirm: {
                            withAnimation { confirmTrashItem = nil }
                            cleaner.trashLargeItem(item)
                        },
                        onCancel: { withAnimation { confirmTrashItem = nil } }
                    )
                }

                if let msg = cleaner.largeMessage {
                    StatusBanner(text: msg)
                }

                BentoCard(
                    cleaner.largeScanMode == .files ? "大文件结果（Top 50）" : "项目构建产物（>= 10 MB）",
                    systemImage: cleaner.largeScanMode == .files ? "doc.fill" : "folder.fill.badge.gearshape",
                    iconTint: .indigo,
                    padding: 14,
                    spacing: 6
                ) {
                    if !cleaner.largeFiles.isEmpty {
                        let sum = cleaner.largeFiles.reduce(0) { $0 + $1.size }
                        Text("合计 \(ByteFormatter.string(sum))")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } content: {
                    if cleaner.scanningLarge {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描，目录较大时请稍候…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 16)
                    } else if cleaner.largeFiles.isEmpty {
                        Text(cleaner.largeFolderPath == nil ? "点击上方快捷目录开始扫描" : "未发现符合条件的大文件或构建产物")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 12)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(cleaner.largeFiles) { file in
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        HStack(spacing: 6) {
                                            Text(URL(fileURLWithPath: file.path).lastPathComponent)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .lineLimit(1)
                                            if let tag = file.tag {
                                                PillBadge(text: tag, tint: .indigo)
                                            }
                                        }
                                        Text(shortenPath(file.path))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(ByteFormatter.string(file.size))
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.primary)
                                    Button {
                                        cleaner.revealInFinder(file.path)
                                    } label: {
                                        Image(systemName: "folder")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("在访达中定位")

                                    Button {
                                        withAnimation { confirmTrashItem = file }
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(AppPalette.danger)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("移入废纸篓")
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                if file.id != cleaner.largeFiles.last?.id {
                                    SubtleDivider()
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }
}
