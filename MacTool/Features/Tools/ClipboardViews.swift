import SwiftUI

/// 剪贴板一行：图标/缩略图/色块 + 内容 + 来源 App & 时间；工具页与快捷键弹窗共用
struct ClipboardRow: View {
    @Environment(ClipboardStore.self) private var clipboard
    let item: ClipboardStore.Item
    var highlighted = false
    var shortcutIndex: Int?
    var justCopied = false

    var body: some View {
        HStack(spacing: 8) {
            leading
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.title)
                    .lineLimit(2)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .foregroundStyle(highlighted ? .white : AppPalette.warning)
                    }
                    if let app = item.sourceAppName {
                        Text(app)
                            .lineLimit(1)
                        Text("·")
                    }
                    Text(item.time, style: .time)
                }
                .font(.caption2)
                .foregroundStyle(highlighted ? .white.opacity(0.8) : Color.secondary.opacity(0.8))
            }
            Spacer(minLength: 0)
            if let shortcutIndex {
                Text("⌘\(shortcutIndex + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(highlighted ? .white.opacity(0.8) : Color.secondary.opacity(0.6))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(highlighted ? .white : .primary)
        .padding(.vertical, 4.5)
        .padding(.horizontal, 6)
        .background(highlighted ? AppPalette.accent : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leading: some View {
        if justCopied {
            Image(systemName: "checkmark").foregroundStyle(AppPalette.healthy)
        } else if let nsColor = item.detectedColor {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: nsColor))
                .frame(width: 22, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.18), lineWidth: 0.5))
        } else if let image = clipboard.thumbnail(for: item) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if case .files(let paths) = item.content, let first = paths.first {
            Image(nsImage: NSWorkspace.shared.icon(forFile: first))
                .resizable()
                .frame(width: 24, height: 24)
        } else {
            Image(systemName: item.symbolName)
                .foregroundStyle(highlighted ? .white : .secondary)
        }
    }
}

/// 工具页里的剪贴板历史 Bento 卡
struct ClipboardSection: View {
    @Environment(ClipboardStore.self) private var clipboard
    @Environment(FileStagingStore.self) private var staging
    @AppStorage(ClipboardHotKey.storageKey) private var hotKey = ClipboardHotKey.defaultValue
    @State private var query = ""
    @State private var filter: ClipboardFilter = .all
    @State private var copiedItemID: UUID?
    @State private var feedback: String?

    var body: some View {
        BentoCard("剪贴板历史", systemImage: "clipboard", iconTint: AppPalette.accent) {
            HStack(spacing: 8) {
                if hotKey != .off {
                    PillBadge(text: hotKey.title)
                        .help("按 \(hotKey.title) 随时呼出剪贴板双栏弹窗")
                }
                if clipboard.items.contains(where: { !$0.pinned }) {
                    Button("清空") { clipboard.clear() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .help("清空未置顶的记录")
                }
            }
        } content: {
            VStack(spacing: 8) {
                if !clipboard.items.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        TextField("搜索历史记录", text: $query)
                            .textFieldStyle(.plain)
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    HStack(spacing: 4) {
                        ForEach(ClipboardFilter.allCases) { tab in
                            let active = filter == tab
                            Button { filter = tab } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 7.5)
                                    .padding(.vertical, 2.5)
                                    .background(active ? AppPalette.accent : Color.primary.opacity(0.05), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }

                if let feedback {
                    StatusBanner(text: feedback)
                }

                let items = Array(clipboard.filtered(query, filter: filter).prefix(50))
                if items.isEmpty {
                    Text(emptyText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            Button {
                                clipboard.copyBack(item)
                                copiedItemID = item.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                    if copiedItemID == item.id { copiedItemID = nil }
                                }
                            } label: {
                                ClipboardRow(item: item, justCopied: copiedItemID == item.id)
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 7))
                            .contextMenu {
                                Button(item.pinned ? "取消置顶" : "置顶") { clipboard.togglePin(item) }
                                if item.isImage {
                                    Button("贴到屏幕") {
                                        if let img = clipboard.fullImage(for: item) {
                                            let data = clipboard.imageData(for: item)
                                            MenuBarWindow.dismiss()
                                            PinController.shared.pin(img, png: data)
                                        }
                                    }
                                    Button("识别文字 (OCR)") {
                                        guard let img = clipboard.fullImage(for: item) else { return }
                                        feedback = "正在识别文字…"
                                        Task {
                                            feedback = await CaptureActions.copyRecognizedText(from: img)
                                        }
                                    }
                                    if let url = clipboard.imageURL(for: item) {
                                        Button("放入暂存架") {
                                            staging.addCopyingIntoStore(url)
                                            feedback = "已放入暂存架"
                                        }
                                    }
                                }
                                if case .files(let paths) = item.content {
                                    Button("复制文件路径") {
                                        clipboard.copyBack(item, plainTextOnly: true)
                                    }
                                    Button("放入暂存架") {
                                        staging.add(urls: paths.map { URL(fileURLWithPath: $0) })
                                        feedback = "已放入暂存架"
                                    }
                                }
                                Divider()
                                Button("删除", role: .destructive) { clipboard.remove(item) }
                            }
                            .help("点击复制，右键更多操作（贴图 / OCR / 暂存架 / 置顶）")
                            if item.id != items.last?.id {
                                SubtleDivider().padding(.leading, 40)
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyText: String {
        if !query.isEmpty || filter != .all { return "没有匹配的记录" }
        return clipboard.persist
            ? "暂无记录，复制的文本、文件和图片会自动记录并持久化。"
            : "暂无记录，复制的文本、文件和图片会自动记录在这里。"
    }
}
