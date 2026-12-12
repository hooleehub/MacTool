import SwiftUI

struct CleanerView: View {
    @State private var page = Page.junk

    enum Page: String, CaseIterable {
        case junk = "垃圾"
        case apps = "应用"
        case env = "环境"
        case large = "大文件"

        var managerSection: CleanerManagerSection {
            switch self {
            case .junk: return .junk
            case .apps: return .apps
            case .env: return .environments
            case .large: return .large
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SegmentedPillBar(selection: $page)

                Button {
                    let section = page.managerSection
                    MenuBarWindow.dismiss()
                    CleanerManagerWindowController.shared.show(section: section)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 8))
                .help("在独立大窗口中管理全部软件、Homebrew 与开发环境")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            switch page {
            case .junk: JunkCleanView()
            case .apps: UninstallerView()
            case .env: CompactEnvironmentsView()
            case .large: LargeFilesView()
            }
        }
    }
}

func shortenPath(_ path: String) -> String {
    path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
}

// MARK: - 垃圾清理（支持展开子项下钻）

private struct JunkCleanView: View {
    @Environment(CleanerService.self) private var cleaner
    @State private var confirmClean = false

    private var isScanningAny: Bool {
        cleaner.categories.contains(where: \.scanning)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    // 汇总 Hero 卡
                    BentoCard(padding: 13, spacing: 6) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("可释放空间")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(ByteFormatter.string(cleaner.totalScannedBytes))
                                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                            }
                            Spacer()
                            Button {
                                cleaner.scanAll()
                            } label: {
                                HStack(spacing: 4) {
                                    if isScanningAny {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text(isScanningAny ? "扫描中" : "重扫")
                                }
                                .font(.system(size: 11.5, weight: .medium))
                            }
                            .controlSize(.small)
                            .disabled(isScanningAny)
                        }
                        Text("点左侧箭头可展开具体子项；清理一律安全移入废纸篓")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }

                    // 分类列表卡
                    BentoCard("清理项（\(cleaner.categories.count)）", systemImage: "sparkles", iconTint: AppPalette.accent, padding: 10, spacing: 2) {
                        Button(allSelected ? "取消全选" : "全选") {
                            let target = !allSelected
                            for cat in cleaner.categories where (cat.sizeBytes ?? 0) > 0 {
                                if cat.selected != target {
                                    cleaner.toggleCategorySelection(cat.id)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                        .foregroundStyle(AppPalette.accent)
                    } content: {
                        VStack(spacing: 0) {
                            ForEach(cleaner.categories) { category in
                                VStack(spacing: 0) {
                                    HStack(spacing: 6) {
                                        Button {
                                            withAnimation(.snappy(duration: 0.16)) {
                                                cleaner.toggleExpand(categoryID: category.id)
                                            }
                                        } label: {
                                            Image(systemName: category.expanded ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(.tertiary)
                                                .frame(width: 14, height: 22)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            cleaner.toggleCategorySelection(category.id)
                                        } label: {
                                            HStack(spacing: 8) {
                                                SelectionCheck(selected: category.selected)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(category.name)
                                                        .font(.system(size: 12, weight: .medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    Text(shortenPath(category.path))
                                                        .font(.system(size: 10))
                                                        .foregroundStyle(.tertiary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                }
                                                Spacer(minLength: 4)
                                                if category.scanning {
                                                    ProgressView().controlSize(.mini)
                                                } else {
                                                    Text(category.sizeBytes.map(ByteFormatter.string) ?? "--")
                                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle((category.sizeBytes ?? 0) > 0 ? .primary : .tertiary)
                                                }
                                            }
                                            .padding(.vertical, 6)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 4)

                                    if category.expanded {
                                        VStack(spacing: 2) {
                                            if category.loadingChildren {
                                                HStack(spacing: 5) {
                                                    ProgressView().controlSize(.mini)
                                                    Text("统计子项…").font(.caption2).foregroundStyle(.secondary)
                                                    Spacer()
                                                }
                                                .padding(.leading, 30)
                                                .padding(.vertical, 4)
                                            } else if category.children.isEmpty {
                                                HStack {
                                                    Text("无可见子项").font(.caption2).foregroundStyle(.tertiary)
                                                    Spacer()
                                                }
                                                .padding(.leading, 30)
                                                .padding(.vertical, 3)
                                            } else {
                                                ForEach(category.children.prefix(8)) { child in
                                                    Button {
                                                        cleaner.toggleChildSelection(categoryID: category.id, childPath: child.path)
                                                    } label: {
                                                        HStack(spacing: 6) {
                                                            SelectionCheck(selected: child.selected)
                                                            Text(child.name)
                                                                .font(.system(size: 11))
                                                                .foregroundStyle(.primary)
                                                                .lineLimit(1)
                                                                .truncationMode(.middle)
                                                            Spacer()
                                                            Text(ByteFormatter.string(child.sizeBytes))
                                                                .font(.system(size: 10.5).monospacedDigit())
                                                                .foregroundStyle(.secondary)
                                                        }
                                                        .padding(.leading, 26)
                                                        .padding(.trailing, 4)
                                                        .padding(.vertical, 3.5)
                                                        .contentShape(Rectangle())
                                                    }
                                                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 5))
                                                }
                                            }
                                        }
                                        .padding(.bottom, 4)
                                    }
                                }

                                if category.id != cleaner.categories.last?.id {
                                    SubtleDivider().padding(.leading, 30)
                                }
                            }
                        }
                    }

                    if confirmClean {
                        ConfirmBar(
                            message: "将约 \(ByteFormatter.string(cleaner.totalSelectedBytes)) 的内容移入废纸篓，之后可从废纸篓恢复。",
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            HStack {
                Text("已选 \(ByteFormatter.string(cleaner.totalSelectedBytes))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if cleaner.cleaning {
                    ProgressView().controlSize(.mini)
                    Text("清理中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("移入废纸篓") { withAnimation { confirmClean = true } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(cleaner.totalSelectedBytes == 0 || cleaner.cleaning || confirmClean)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .onAppear {
            if cleaner.categories.allSatisfy({ $0.sizeBytes == nil && !$0.scanning }) {
                cleaner.scanAll()
            }
        }
    }

    private var allSelected: Bool {
        let nonEmpty = cleaner.categories.filter { ($0.sizeBytes ?? 0) > 0 }
        return !nonEmpty.isEmpty && nonEmpty.allSatisfy(\.selected)
    }
}

// MARK: - 开发环境与包管理（面板轻览 + 一键进入大窗口）

private struct CompactEnvironmentsView: View {
    @Environment(DevEnvironmentService.self) private var devEnv
    @State private var pendingConfirm: (action: EnvAction, category: EnvCategory)? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                BentoCard(padding: 12, spacing: 7) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已检测开发环境")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(devEnv.scanning && !devEnv.hasScanned ? "扫描中…" : "\(devEnv.detectedCategories.count) 大类")
                                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                                if devEnv.totalItemCount > 0 {
                                    Text("· \(devEnv.totalItemCount) 项")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            MenuBarWindow.dismiss()
                            CleanerManagerWindowController.shared.show(section: .environments)
                        } label: {
                            Label("打开管理", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    HStack {
                        Text("追踪缓存与数据：\(ByteFormatter.string(devEnv.totalTrackedCacheBytes))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("刷新") { devEnv.scanAll(force: true) }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(AppPalette.accent)
                            .disabled(devEnv.scanning)
                    }
                }

                if let pending = pendingConfirm {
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
                }

                if let status = devEnv.statusMessage {
                    StatusBanner(text: status, tone: devEnv.statusIsError ? .error : .info)
                }

                if devEnv.scanning && devEnv.groups.isEmpty {
                    BentoCard(padding: 18) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在探测 Homebrew、Node、Python、Ollama、容器与启动项…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                } else {
                    ForEach(devEnv.detectedCategories) { cat in
                        let catGroups = devEnv.groups(in: cat)
                        let itemCount = catGroups.reduce(0) { $0 + $1.items.count }
                        let bytes = catGroups.compactMap(\.totalSizeBytes).reduce(0, +)
                        let firstQuickAction = catGroups.flatMap(\.quickActions).first

                        BentoCard(padding: 11, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: cat.symbolName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(cat.tint)
                                    .frame(width: 24, height: 24)
                                    .background(cat.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                VStack(alignment: .leading, spacing: 1.5) {
                                    HStack(spacing: 5) {
                                        Text(cat.rawValue)
                                            .font(.system(size: 12.5, weight: .semibold))
                                        PillBadge(text: "\(itemCount) 项", tint: cat.tint)
                                    }
                                    Text(catGroups.compactMap(\.subtitle).first ?? "")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if bytes > 0 {
                                    Text(ByteFormatter.string(bytes))
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.primary)
                                }
                            }

                            HStack(spacing: 6) {
                                if let quick = firstQuickAction {
                                    Button {
                                        if quick.confirmMessage != nil {
                                            withAnimation { pendingConfirm = (quick, cat) }
                                        } else {
                                            devEnv.perform(quick, in: cat)
                                        }
                                    } label: {
                                        HStack(spacing: 3) {
                                            if devEnv.runningActionID == quick.id {
                                                ProgressView().controlSize(.mini)
                                            } else {
                                                Image(systemName: quick.symbolName)
                                            }
                                            Text(quick.title)
                                        }
                                        .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .controlSize(.mini)
                                    .disabled(devEnv.runningActionID != nil)
                                }
                                Spacer()
                                Button("查看全部 →") {
                                    MenuBarWindow.dismiss()
                                    CleanerManagerWindowController.shared.show(section: .environments, envCategory: cat)
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(AppPalette.accent)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear {
            devEnv.scanAll()
        }
    }
}

// MARK: - 大文件与构建产物

private struct LargeFilesView: View {
    @Environment(CleanerService.self) private var cleaner
    @State private var confirmTrashItem: LargeFile? = nil

    var body: some View {
        @Bindable var cleaner = cleaner
        let home = URL(fileURLWithPath: NSHomeDirectory())

        ScrollView {
            VStack(spacing: 10) {
                BentoCard("大文件与构建产物", systemImage: "magnifyingglass", iconTint: AppPalette.accent, padding: 11, spacing: 8) {
                    Button("自定义…") { cleaner.chooseLargeFolder() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                        .foregroundStyle(AppPalette.accent)
                } content: {
                    SegmentedPillBar(selection: $cleaner.largeScanMode)
                        .onChange(of: cleaner.largeScanMode) {
                            cleaner.rescanLargeWithCurrentFolder()
                        }

                    HStack(spacing: 6) {
                        Button("下载") { cleaner.scanPresetFolder(home.appendingPathComponent("Downloads")) }
                        Button("文稿") { cleaner.scanPresetFolder(home.appendingPathComponent("Documents")) }
                        Button("主目录") { cleaner.scanPresetFolder(home) }
                        Spacer()
                    }
                    .controlSize(.mini)

                    Text(
                        cleaner.largeFolderPath.map(shortenPath)
                            ?? (cleaner.largeScanMode == .files
                                ? "选一个目录，按体积列出大文件（点击定位或移入废纸篓）"
                                : "扫描 node_modules / .build / target / .venv / Pods 等构建产物")
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)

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

                    if cleaner.scanningLarge {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    } else if !cleaner.largeFiles.isEmpty {
                        SubtleDivider()
                        VStack(spacing: 2) {
                            ForEach(cleaner.largeFiles.prefix(20)) { file in
                                HStack(spacing: 6) {
                                    Button { cleaner.revealInFinder(file.path) } label: {
                                        HStack(spacing: 7) {
                                            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                                                .resizable()
                                                .frame(width: 15, height: 15)
                                            Text(URL(fileURLWithPath: file.path).lastPathComponent)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            if let tag = file.tag {
                                                PillBadge(text: tag, tint: .indigo)
                                            }
                                            Spacer()
                                            Text(ByteFormatter.string(file.size))
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.system(size: 11.5))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 4.5)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))
                                    .help(shortenPath(file.path))

                                    Button {
                                        withAnimation { confirmTrashItem = file }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(AppPalette.danger.opacity(0.85))
                                    }
                                    .buttonStyle(.borderless)
                                    .help("移入废纸篓")
                                }
                            }
                        }
                    } else if cleaner.largeFolderPath != nil {
                        Text("未找到符合条件的项目")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}
