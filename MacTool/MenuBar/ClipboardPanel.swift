import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// 快捷键呼出的剪贴板 2.0 双栏浮窗：
/// - 左侧：搜索 + 类型筛选胶囊（Tab 切换）+ 历史列表
/// - 右侧：实时富预览（文本/色块/URL/图片/文件元数据）+ 跨模块联动（贴图 / OCR / 放入暂存架）
/// - 键盘流：↑↓ 选择 · ↩ 粘贴 · ⇧↩ 纯文本粘贴 · ⌘1-9 直达 · ⌘P 置顶 · ⌘⌫ 删除 · Tab 切换分类 · Esc 关闭
@MainActor
final class ClipboardPanelController: NSObject, NSWindowDelegate {
    static let shared = ClipboardPanelController()
    static let autoPasteKey = "clipboardAutoPaste"

    var store: ClipboardStore?
    var staging: FileStagingStore?
    private var panel: KeyablePanel?
    private let model = ClipboardPopupModel()
    private let size = NSSize(width: 620, height: 440)

    static var autoPasteEnabled: Bool {
        UserDefaults.standard.object(forKey: autoPasteKey) as? Bool ?? true
    }

    /// 自动粘贴需要“辅助功能”权限来模拟 ⌘V；prompt 为 true 时弹出系统授权引导
    @discardableResult
    static func accessibilityTrusted(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    private func show() {
        guard let store else { return }
        model.query = ""
        model.filter = .all
        model.selection = 0
        model.statusMessage = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        panel.contentView = NSHostingView(rootView: ClipboardPopupView(
            model: model,
            staging: staging,
            onSelect: { [weak self] item, plainText in self?.select(item, plainTextOnly: plainText) },
            onClose: { [weak self] in self?.close() }
        ).environment(store))
        panel.setFrame(NSRect(origin: origin(), size: size), display: false)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    private func makePanel() -> KeyablePanel {
        let panel = PanelKit.makePanel(.init(size: size, level: .popUpMenu, transient: true, movable: false))
        panel.delegate = self
        return panel
    }

    private func origin() -> NSPoint {
        PanelKit.originNearMouse(size: size)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let store else { return false }
        let items = store.filtered(model.query, filter: model.filter)
        let command = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_DownArrow:
            model.selection = min(max(0, items.count - 1), model.selection + 1)
        case kVK_UpArrow:
            model.selection = max(0, model.selection - 1)
        case kVK_Tab:
            let all = ClipboardFilter.allCases
            if let idx = all.firstIndex(of: model.filter) {
                let next = shift ? (idx - 1 + all.count) % all.count : (idx + 1) % all.count
                model.filter = all[next]
                model.selection = 0
            }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if items.indices.contains(model.selection) {
                select(items[model.selection], plainTextOnly: shift)
            }
        case kVK_Escape:
            close()
        case kVK_Delete where command:
            if items.indices.contains(model.selection) { store.remove(items[model.selection]) }
            model.selection = min(model.selection, max(0, items.count - 2))
        case kVK_ANSI_P where command:
            if items.indices.contains(model.selection) { store.togglePin(items[model.selection]) }
        default:
            guard command, let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) else { return false }
            if items.indices.contains(digit - 1) { select(items[digit - 1], plainTextOnly: shift) }
        }
        return true
    }

    private func select(_ item: ClipboardStore.Item, plainTextOnly: Bool = false) {
        close()
        store?.copyBack(item, plainTextOnly: plainTextOnly)
        guard Self.autoPasteEnabled, Self.accessibilityTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { Self.postCommandV() }
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyCode = CGKeyCode(kVK_ANSI_V)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

@Observable
@MainActor
final class ClipboardPopupModel {
    var query = ""
    var filter: ClipboardFilter = .all
    var selection = 0
    var statusMessage: String?
}

struct ClipboardPopupView: View {
    @Environment(ClipboardStore.self) private var clipboard
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var model: ClipboardPopupModel
    let staging: FileStagingStore?
    let onSelect: (ClipboardStore.Item, Bool) -> Void
    let onClose: () -> Void
    @FocusState private var searchFocused: Bool
    @State private var recognizingOCR = false

    var body: some View {
        let items = clipboard.filtered(model.query, filter: model.filter)
        let selectedItem: ClipboardStore.Item? = items.indices.contains(model.selection) ? items[model.selection] : items.first

        VStack(spacing: 0) {
            // 顶部搜索与分类栏
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("搜索剪贴板历史、来源应用或文件名…", text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($searchFocused)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 4) {
                    ForEach(ClipboardFilter.allCases) { tab in
                        let active = model.filter == tab
                        Button {
                            model.filter = tab
                            model.selection = 0
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .white : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(active ? AppPalette.accent : Color.primary.opacity(0.055), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Text("\(items.count) 条")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)

            SubtleDivider()

            // 左右双栏主体
            HStack(spacing: 0) {
                // 左侧列表
                Group {
                    if items.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "clipboard")
                                .font(.system(size: 24, weight: .light))
                                .foregroundStyle(.tertiary)
                            Text(clipboard.items.isEmpty ? "暂无剪贴板记录" : "没有匹配的记录")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                        ClipboardRow(
                                            item: item,
                                            highlighted: index == model.selection,
                                            shortcutIndex: index < 9 ? index : nil
                                        )
                                        .id(item.id)
                                        .onTapGesture {
                                            if index == model.selection {
                                                onSelect(item, false)
                                            } else {
                                                model.selection = index
                                            }
                                        }
                                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                                            onSelect(item, false)
                                        })
                                    }
                                }
                                .padding(6)
                            }
                            .onChange(of: model.selection) { _, selection in
                                guard items.indices.contains(selection) else { return }
                                proxy.scrollTo(items[selection].id)
                            }
                        }
                    }
                }
                .frame(width: 280)

                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 0.5)

                // 右侧富预览区
                previewPane(for: selectedItem)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)

            SubtleDivider()

            // 底部快捷键提示栏
            HStack(spacing: 8) {
                if let status = model.statusMessage {
                    Text(status)
                        .foregroundStyle(AppPalette.accent)
                } else {
                    Text("↑↓ 选择 · ↩ \(pasteVerb) · ⇧↩ 纯文本 · Tab 分类 · ⌘P 置顶 · ⌘⌫ 删除 · Esc 关闭")
                }
                Spacer(minLength: 4)
                if ClipboardPanelController.autoPasteEnabled && !ClipboardPanelController.accessibilityTrusted() {
                    Text("未授权辅助功能，仅复制")
                        .foregroundStyle(AppPalette.warning)
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .frame(width: 620, height: 440)
        .panelCanvas()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.75)
        )
        .onChange(of: model.query) { model.selection = 0 }
        .onAppear { searchFocused = true }
    }

    @ViewBuilder
    private func previewPane(for item: ClipboardStore.Item?) -> some View {
        if let item {
            VStack(alignment: .leading, spacing: 10) {
                // 预览主体
                Group {
                    switch item.content {
                    case .text(let text):
                        VStack(alignment: .leading, spacing: 8) {
                            if let nsColor = item.detectedColor {
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(nsColor: nsColor))
                                        .frame(width: 44, height: 44)
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
                                            .font(.system(.headline, design: .monospaced))
                                        Text("识别为 HEX 颜色值")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(SurfaceBackground(cornerRadius: 10))
                            }
                            ScrollView {
                                Text(text)
                                    .font(.system(size: 12))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                            }
                            .background(SurfaceBackground(cornerRadius: 10))
                        }

                    case .imageFile(_, let w, let h, let bytes):
                        VStack(spacing: 8) {
                            if let image = clipboard.previewImage(for: item) {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .padding(6)
                                    .background(SurfaceBackground(cornerRadius: 10))
                            }
                            HStack {
                                Text("\(w) × \(h) px")
                                Spacer()
                                Text(ByteFormatter.string(UInt64(max(0, bytes))))
                            }
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }

                    case .files(let paths):
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(paths, id: \.self) { path in
                                    HStack(spacing: 8) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                            .resizable()
                                            .frame(width: 22, height: 22)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text((path as NSString).lastPathComponent)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                            Text(shortenPath(path))
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                    }
                                    .padding(7)
                                    .background(SurfaceBackground(cornerRadius: 8))
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 元信息行（来源 App + 字符数/时间）
                HStack(spacing: 6) {
                    if let icon = clipboard.sourceAppIcon(for: item) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 14, height: 14)
                    }
                    if let appName = item.sourceAppName {
                        Text(appName)
                    }
                    if case .text(let text) = item.content {
                        Text("· \(text.count) 字")
                    }
                    Spacer()
                    Text(item.time.formatted(date: .omitted, time: .shortened))
                        .monospacedDigit()
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                // 跨模块快捷动作条
                HStack(spacing: 6) {
                    actionChip(pasteVerb, icon: "doc.on.clipboard") {
                        onSelect(item, false)
                    }
                    if item.isText {
                        if let url = item.detectedURL {
                            actionChip("打开链接", icon: "safari") {
                                onClose()
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    if item.isImage {
                        actionChip("贴图", icon: "pin") {
                            if let img = clipboard.fullImage(for: item) {
                                let data = clipboard.imageData(for: item)
                                onClose()
                                PinController.shared.pin(img, png: data)
                            }
                        }
                        actionChip(recognizingOCR ? "识别中…" : "识字", icon: "text.viewfinder") {
                            guard !recognizingOCR, let img = clipboard.fullImage(for: item) else { return }
                            recognizingOCR = true
                            model.statusMessage = "正在识别图片文字…"
                            Task {
                                let msg = await CaptureActions.copyRecognizedText(from: img)
                                recognizingOCR = false
                                model.statusMessage = msg
                            }
                        }
                        if let staging, let url = clipboard.imageURL(for: item) {
                            actionChip("入暂存架", icon: "tray.and.arrow.down") {
                                staging.addCopyingIntoStore(url)
                                model.statusMessage = "已放入暂存架"
                            }
                        }
                    }
                    if case .files(let paths) = item.content {
                        if let staging {
                            actionChip("入暂存架", icon: "tray.and.arrow.down") {
                                staging.add(urls: paths.map { URL(fileURLWithPath: $0) })
                                model.statusMessage = "已放入暂存架"
                            }
                        }
                        if let first = paths.first {
                            actionChip("访达", icon: "folder") {
                                onClose()
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
                            }
                        }
                    }
                    Spacer()
                }
            }
            .padding(12)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("选择一条记录查看预览")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func actionChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.primary.opacity(0.065), in: Capsule())
        }
        .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 10))
    }

    private var pasteVerb: String {
        ClipboardPanelController.autoPasteEnabled && ClipboardPanelController.accessibilityTrusted() ? "粘贴" : "复制"
    }
}
