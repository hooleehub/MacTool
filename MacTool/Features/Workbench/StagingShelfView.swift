import AppKit
import SwiftUI

/// 搜索只使用显示文件名，不读取文件内容或访问文件路径。筛选作用域也是批量操作的安全边界。
struct StagingShelfResults {
    let visible: [FileStagingStore.Item]
    let selected: [FileStagingStore.Item]
    let isFiltered: Bool
    private let hasSelection: Bool

    init(items: [FileStagingStore.Item], query: String, selectedIDs: Set<UUID>) {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        isFiltered = !terms.isEmpty
        visible = terms.isEmpty ? items : items.filter { item in
            terms.allSatisfy { item.name.localizedStandardContains($0) }
        }
        selected = visible.filter { selectedIDs.contains($0.id) }
        hasSelection = !selectedIDs.isEmpty
    }

    var targets: [FileStagingStore.Item] { hasSelection ? selected : visible }
    var scopeLabel: String { hasSelection ? "所选" : (isFiltered ? "筛选结果中的" : "全部") }
}

/// 文件暂存架：内嵌标题 Bento 卡，支持拖入暂存、单条/批量拖出、打包 ZIP、压缩图片、AirDrop、拷贝路径。
struct StagingShelfView: View {
    @Environment(FileStagingStore.self) private var staging
    @State private var dropTargeted = false
    @State private var confirmClear = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var searchOpen = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = StagingShelfResults(items: staging.items, query: query, selectedIDs: selectedIDs)
        VStack(spacing: 8) {
            BentoCard("暂存架", systemImage: "tray.and.arrow.down.fill", iconTint: AppPalette.accent, padding: 11, spacing: 8) {
                if dropTargeted {
                    PillBadge(text: "松开暂存", tint: AppPalette.accent)
                } else if !staging.items.isEmpty {
                    HStack(spacing: 6) {
                        if !results.selected.isEmpty {
                            PillBadge(text: "已选 \(results.selected.count)", tint: AppPalette.accent)
                        } else if results.isFiltered {
                            PillBadge(text: "\(results.visible.count)/\(staging.items.count) 项")
                        } else {
                            PillBadge(text: "\(staging.items.count) 项")
                        }

                        if searchOpen || staging.items.count > 1 {
                            Button {
                                if searchOpen { closeSearch() } else {
                                    confirmClear = false
                                    searchOpen = true
                                }
                            } label: {
                                Image(systemName: searchOpen ? "xmark" : "magnifyingglass")
                                    .font(.system(size: 11, weight: .medium))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 5))
                            .accessibilityLabel(searchOpen ? "关闭暂存架搜索" : "搜索暂存架")
                            .help(searchOpen ? "关闭暂存架搜索" : "搜索暂存架")
                        }

                        if !searchOpen {
                            Button("清空") { withAnimation { confirmClear = true } }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } content: {
                VStack(spacing: 6) {
                    if searchOpen { searchField }

                    shelfBody(results)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let status = staging.statusMessage {
                        HStack(spacing: 5) {
                            if staging.processing {
                                ProgressView().controlSize(.mini)
                            }
                            Text(status)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                    }

                    if !results.targets.isEmpty {
                        SubtleDivider()
                        batchActionBar(results)
                    }
                }
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AppPalette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .padding(1)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                loadDropped(providers)
                return true
            }
            .onChange(of: staging.items) { _, items in
                let valid = Set(items.map(\.id))
                selectedIDs.formIntersection(valid)
                if items.isEmpty { closeSearch() }
            }

            if confirmClear {
                ConfirmBar(
                    message: "将从暂存架移除全部 \(staging.items.count) 项，用户原文件不受影响。",
                    confirmTitle: "清空",
                    onConfirm: {
                        withAnimation { confirmClear = false }
                        selectedIDs.removeAll()
                        staging.clear()
                    },
                    onCancel: { withAnimation { confirmClear = false } }
                )
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索文件名或扩展名", text: Binding(
                get: { query },
                set: { updateQuery($0) }
            ))
            .textFieldStyle(.plain)
            .focused($searchFocused)
            .accessibilityLabel("搜索暂存文件")
            .onAppear { searchFocused = true }

            if !query.isEmpty {
                Button {
                    updateQuery("")
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索词")
                .help("清除搜索词")
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
    }

    private func updateQuery(_ value: String) {
        guard query != value else { return }
        selectedIDs.removeAll()
        query = value
    }

    private func closeSearch() {
        updateQuery("")
        searchFocused = false
        searchOpen = false
    }

    @ViewBuilder
    private func shelfBody(_ results: StagingShelfResults) -> some View {
        if staging.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("拖入文件或截图临时存放")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("拖到菜单栏图标也可自动展开暂存架")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .foregroundStyle(.quaternary)
            )
        } else if results.visible.isEmpty {
            VStack(spacing: 6) {
                Text("没有匹配的文件")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Button("清除筛选") {
                    updateQuery("")
                    searchFocused = true
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(results.visible) { item in
                        let isSelected = selectedIDs.contains(item.id)
                        let dragURLs: [URL] = isSelected && results.selected.count > 1
                            ? results.selected.map(\.url)
                            : [item.url]
                        StagedFileRow(
                            item: item,
                            dragURLs: dragURLs,
                            selected: isSelected,
                            onToggleSelect: {
                                if isSelected { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
                            }
                        )
                    }
                }
            }
        }
    }

    /// 底部顺手处理快捷条：打包 ZIP / 压缩图片 / 隔空投送 / 拷贝路径 / 全部拖出
    private func batchActionBar(_ results: StagingShelfResults) -> some View {
        let activeTargets = results.targets
        return HStack(spacing: 5) {
            shelfChip("打包", icon: "archivebox") {
                staging.zipItems(activeTargets)
            }
            .disabled(staging.processing)
            .help("将\(results.scopeLabel)文件打包为 ZIP")

            if let img = activeTargets.first(where: \.isImage) {
                Menu {
                    ForEach(StagingImageFormat.allCases) { fmt in
                        Button(fmt.title) { staging.compressImage(img, format: fmt) }
                    }
                    Divider()
                    Button("缩放至 1280px (JPG)") {
                        staging.compressImage(img, format: .jpeg80, maxPixelDimension: 1280)
                    }
                } label: {
                    Label("转图", systemImage: "photo.badge.arrow.down")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.primary.opacity(0.055), in: Capsule())
                .disabled(staging.processing)
                .help("压缩或转换「\(img.name)」格式")
            }

            shelfChip("隔空投送", icon: "airplayaudio") {
                staging.shareViaAirDrop(activeTargets)
            }
            .help("通过 AirDrop 分享\(results.scopeLabel)文件")

            shelfChip("路径", icon: "link") {
                staging.copyPaths(activeTargets)
            }
            .help("拷贝\(results.scopeLabel)文件的路径到剪贴板")

            Spacer(minLength: 0)

            if activeTargets.count > 1 {
                FileDragSource(urls: activeTargets.map(\.url), onClick: {}) {
                    Label("拖出(\(activeTargets.count))", systemImage: "arrow.up.right.square")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppPalette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(AppPalette.accent.opacity(0.11), in: Capsule())
                } menuItems: { [] }
                .fixedSize()
                .help("按住直接将这 \(activeTargets.count) 个文件一起拖到其他应用")
            }
        }
    }

    private func shelfChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.primary.opacity(0.055), in: Capsule())
        }
        .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 10))
    }

    private func loadDropped(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    staging.add(urls: [url])
                }
            }
        }
    }
}

/// 单个暂存文件：左侧选择圈 + 中部拖动/点击/右键区 + 右侧移除按钮
private struct StagedFileRow: View {
    @Environment(FileStagingStore.self) private var staging
    let item: FileStagingStore.Item
    let dragURLs: [URL]
    let selected: Bool
    let onToggleSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if hovering || selected {
                Button(action: onToggleSelect) {
                    SelectionCheck(selected: selected)
                        .scaleEffect(0.85)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }

            FileDragSource(urls: dragURLs, onClick: { staging.open(item) }) {
                HStack(spacing: 8) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 20, height: 20)
                    Text(item.name)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let sizeText {
                        Text(sizeText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 5)
                .padding(.leading, (hovering || selected) ? 2 : 6)
            } menuItems: {
                var actions: [FileDragMenuAction] = [
                    .init(title: "打开", action: { staging.open(item) }),
                    .init(title: "在访达中显示", action: { staging.reveal(item) }),
                    .init(title: "拷贝文件", action: { staging.copyToClipboard(item) }),
                    .init(title: "拷贝文件路径", action: { staging.copyPaths([item]) }),
                    .init(title: "打包为 ZIP", action: { staging.zipItems([item]) }),
                ]
                if item.isImage {
                    actions.append(.init(title: "压缩为 JPG (80%)", action: { staging.compressImage(item, format: .jpeg80) }))
                    actions.append(.init(title: "转为 HEIC (高压缩)", action: { staging.compressImage(item, format: .heic80) }))
                }
                actions.append(.init(title: "隔空投送 (AirDrop)", action: { staging.shareViaAirDrop([item]) }))
                actions.append(.init(title: "从暂存架移除", action: { staging.remove(item) }))
                return actions
            }

            Button {
                staging.remove(item)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0)
            .help("从暂存架移除")
            .padding(.trailing, 2)
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? AppPalette.accent.opacity(0.08) : Color.primary.opacity(hovering ? 0.055 : 0))
        )
        .onHover { hovering = $0 }
    }

    private var icon: NSImage {
        let icon = NSWorkspace.shared.icon(forFile: item.path)
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }

    private var sizeText: String? {
        let size = StagingProcessor.fileSize(item.url)
        return size > 0 ? ByteFormatter.string(size) : nil
    }
}

/// AppKit 多文件拖动源：支持一次拖出单个或多个 fileURL 到访达/微信/邮件等任意应用
struct FileDragMenuAction {
    let title: String
    let action: () -> Void
}

struct FileDragSource<Content: View>: NSViewRepresentable {
    let urls: [URL]
    let onClick: () -> Void
    @ViewBuilder let content: Content
    let menuItems: () -> [FileDragMenuAction]

    init(url: URL, onClick: @escaping () -> Void, @ViewBuilder content: () -> Content, menuItems: @escaping () -> [FileDragMenuAction]) {
        self.urls = [url]
        self.onClick = onClick
        self.content = content()
        self.menuItems = menuItems
    }

    init(urls: [URL], onClick: @escaping () -> Void, @ViewBuilder content: () -> Content, menuItems: @escaping () -> [FileDragMenuAction]) {
        self.urls = urls
        self.onClick = onClick
        self.content = content()
        self.menuItems = menuItems
    }

    func makeNSView(context: Context) -> FileDragSourceView {
        let view = FileDragSourceView()
        view.fileURLs = urls
        view.onClick = onClick
        view.menuBuilder = menuItems
        view.embed(content)
        return view
    }

    func updateNSView(_ nsView: FileDragSourceView, context: Context) {
        nsView.fileURLs = urls
        nsView.onClick = onClick
        nsView.menuBuilder = menuItems
        nsView.update(content)
    }
}

final class FileDragSourceView: NSView, NSDraggingSource {
    var fileURLs: [URL] = []
    var onClick: (() -> Void)?
    var menuBuilder: (() -> [FileDragMenuAction])?

    private var hosting: NSHostingView<AnyView>?
    private var menuActions: [MenuActionTarget] = []

    func embed<Content: View>(_ content: Content) {
        let hosting = NSHostingView(rootView: AnyView(content))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        self.hosting = hosting
    }

    func update<Content: View>(_ content: Content) {
        hosting?.rootView = AnyView(content)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !fileURLs.isEmpty else { return }
        let snap = snapshot()
        let items: [NSDraggingItem] = fileURLs.enumerated().map { idx, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let frame = bounds.offsetBy(dx: CGFloat(idx) * 3, dy: -CGFloat(idx) * 3)
            item.setDraggingFrame(frame, contents: snap)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let entries = menuBuilder?(), !entries.isEmpty else { return nil }
        menuActions = entries.map { MenuActionTarget($0.action) }
        let menu = NSMenu()
        for (index, entry) in entries.enumerated() {
            let item = NSMenuItem(title: entry.title, action: #selector(MenuActionTarget.run), keyEquivalent: "")
            item.target = menuActions[index]
            menu.addItem(item)
        }
        return menu
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    private func snapshot() -> NSImage {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else {
            return NSImage(size: bounds.size)
        }
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private final class MenuActionTarget: NSObject {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func run() { handler() }
    }
}
