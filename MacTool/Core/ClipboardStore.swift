import AppKit
import CryptoKit
import Foundation
import ImageIO

/// 剪贴板类型过滤标签
enum ClipboardFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case text = "文本"
    case image = "图片"
    case file = "文件"
    case pinned = "置顶"

    var id: String { rawValue }
}

/// 纯函数：解析独立 HEX 色值（如 #3B82F6 / #FFF / #112233CC）
enum ColorHexParser {
    static func parse(_ raw: String) -> NSColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = String(trimmed.dropFirst())
        guard hex.count == 3 || hex.count == 6 || hex.count == 8,
              hex.allSatisfy(\.isHexDigit) else { return nil }

        let expanded: String
        if hex.count == 3 {
            expanded = hex.map { "\($0)\($0)" }.joined() + "FF"
        } else if hex.count == 6 {
            expanded = hex + "FF"
        } else {
            expanded = hex
        }
        guard let value = UInt64(expanded, radix: 16) else { return nil }
        let r = CGFloat((value >> 24) & 0xFF) / 255
        let g = CGFloat((value >> 16) & 0xFF) / 255
        let b = CGFloat((value >> 8) & 0xFF) / 255
        let a = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

/// 剪贴板历史 2.0：
/// - 文本 / 文件 / 图片，支持置顶、分类筛选、搜索、来源 App、色值/链接识别
/// - 图片按内容哈希落盘至 ClipboardMedia/，内存仅缓存下采样缩略图，大幅压低内存占用且支持跨重启保留
/// - 支持排除指定应用（默认忽略常见密码管理器）及敏感剪贴板标记
@Observable
@MainActor
final class ClipboardStore {
    struct Item: Identifiable, Equatable, Codable {
        enum Content: Equatable, Codable {
            case text(String)
            case files([String])
            case imageFile(name: String, width: Int, height: Int, byteCount: Int)
        }

        var id = UUID()
        let content: Content
        var time: Date
        var pinned = false
        var sourceAppBundleID: String?
        var sourceAppName: String?

        var isImage: Bool {
            if case .imageFile = content { return true }
            return false
        }

        var isText: Bool {
            if case .text = content { return true }
            return false
        }

        var isFiles: Bool {
            if case .files = content { return true }
            return false
        }

        /// 识别独立 URL 链接
        var detectedURL: URL? {
            guard case .text(let raw) = content else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.contains("\n"), !trimmed.contains(" "),
                  (trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://")),
                  let url = URL(string: trimmed), url.host != nil else { return nil }
            return url
        }

        /// 识别独立 HEX 色值
        var detectedColor: NSColor? {
            guard case .text(let raw) = content else { return nil }
            return ColorHexParser.parse(raw)
        }

        /// 列表展示与搜索用的文字
        var title: String {
            switch content {
            case .text(let text):
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .files(let paths):
                return paths.map { ($0 as NSString).lastPathComponent }.joined(separator: "、")
            case .imageFile(_, let width, let height, let bytes):
                if width > 0, height > 0 {
                    return "图片 \(width)×\(height) · \(ByteFormatter.string(UInt64(max(0, bytes))))"
                }
                return "图片"
            }
        }

        var symbolName: String {
            if detectedURL != nil { return "link" }
            switch content {
            case .text: return "doc.text"
            case .files(let paths): return paths.count > 1 ? "doc.on.doc" : "doc"
            case .imageFile: return "photo"
            }
        }

        func matches(_ query: String, filter: ClipboardFilter = .all) -> Bool {
            switch filter {
            case .all: break
            case .text: if !isText { return false }
            case .image: if !isImage { return false }
            case .file: if !isFiles { return false }
            case .pinned: if !pinned { return false }
            }
            guard !query.isEmpty else { return true }
            if let app = sourceAppName, app.localizedCaseInsensitiveContains(query) {
                return true
            }
            if case .files(let paths) = content {
                return paths.contains { $0.localizedCaseInsensitiveContains(query) }
            }
            return title.localizedCaseInsensitiveContains(query)
        }
    }

    static let persistKey = "clipboardPersist"
    static let ignoredAppsKey = "clipboardIgnoredApps"
    /// 未置顶条目的上限；置顶条目不计入、不会被挤掉
    static let limit = 150
    /// 超过此大小的图片不记录
    static let maxImageBytes = 25 * 1024 * 1024

    static let defaultIgnoredBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess",
    ]

    /// 密码管理器等会用这些类型标记敏感/临时内容（nspasteboard.org 约定），不记录
    private static let ignoredTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"),
        .init("org.nspasteboard.TransientType"),
        .init("org.nspasteboard.AutoGeneratedType"),
        .init("com.agilebits.onepassword"),
    ]

    private(set) var items: [Item] = []

    var ignoredBundleIDs: [String] {
        didSet {
            defaults.set(ignoredBundleIDs, forKey: Self.ignoredAppsKey)
        }
    }

    var persist: Bool {
        didSet {
            defaults.set(persist, forKey: Self.persistKey)
            if persist {
                save()
            } else {
                try? FileManager.default.removeItem(at: storeURL)
            }
        }
    }

    /// 置顶在前，其余按时间倒序
    var sortedItems: [Item] {
        items.filter(\.pinned) + items.filter { !$0.pinned }
    }

    func filtered(_ query: String, filter: ClipboardFilter = .all) -> [Item] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return sortedItems.filter { $0.matches(query, filter: filter) }
    }

    private let pasteboard: NSPasteboard
    private let defaults: UserDefaults
    private var lastChangeCount = 0
    private var task: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private let storeURL: URL
    let mediaDirectory: URL

    /// 受限内存缩略图缓存（最多保留 48 张小图，防止常驻内存膨胀）
    @ObservationIgnored private let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        return cache
    }()

    init(storeURL: URL? = nil, mediaDirectory: URL? = nil, defaults: UserDefaults = .standard,
         pasteboard: NSPasteboard? = nil) {
        self.pasteboard = pasteboard ?? .general
        self.defaults = defaults
        let defaultBase = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacTool", isDirectory: true)
        let resolvedStore = storeURL ?? defaultBase.appendingPathComponent("clipboard.json")
        self.storeURL = resolvedStore
        self.mediaDirectory = mediaDirectory ?? resolvedStore.deletingLastPathComponent().appendingPathComponent("ClipboardMedia", isDirectory: true)
        self.persist = defaults.bool(forKey: Self.persistKey)
        self.ignoredBundleIDs = defaults.stringArray(forKey: Self.ignoredAppsKey) ?? Self.defaultIgnoredBundleIDs
    }

    func start() {
        guard task == nil else { return }
        if persist {
            load()
        } else {
            // 未开启持久化时清理上次会话遗留的临时图片文件
            purgeAllMedia()
        }
        lastChangeCount = pasteboard.changeCount
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func isAppIgnored(_ bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return ignoredBundleIDs.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func addIgnoredApp(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAppIgnored(trimmed) else { return }
        ignoredBundleIDs.append(trimmed)
    }

    func removeIgnoredApp(_ bundleID: String) {
        ignoredBundleIDs.removeAll { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    private func poll() {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount

        let frontApp = NSWorkspace.shared.frontmostApplication
        if isAppIgnored(frontApp?.bundleIdentifier) { return }

        let types = Set(pasteboard.types ?? [])
        guard types.isDisjoint(with: Self.ignoredTypes) else { return }

        let sourceID = frontApp?.bundleIdentifier
        let sourceName = frontApp?.localizedName

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            add(.files(urls.map(\.path)), sourceAppBundleID: sourceID, sourceAppName: sourceName)
            return
        }
        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            add(.text(text), sourceAppBundleID: sourceID, sourceAppName: sourceName)
            return
        }
        if let png = pasteboard.data(forType: .png), png.count <= Self.maxImageBytes {
            addImageData(png, sourceAppBundleID: sourceID, sourceAppName: sourceName)
            return
        }
        if let tiff = pasteboard.data(forType: .tiff), tiff.count <= Self.maxImageBytes * 4,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
           png.count <= Self.maxImageBytes {
            addImageData(png, sourceAppBundleID: sourceID, sourceAppName: sourceName)
        }
    }

    /// 图片按 SHA256 哈希落盘去重，列表仅保存轻量元数据
    @discardableResult
    func addImageData(
        _ png: Data,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        time: Date = .now
    ) -> Item? {
        guard !png.isEmpty, png.count <= Self.maxImageBytes else { return nil }
        let digest = SHA256.hash(data: png).prefix(8).map { String(format: "%02x", $0) }.joined()
        let fileName = "\(digest).png"
        let fileURL = mediaDirectory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try png.write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            }
        } catch {
            NSLog("MacTool: 写入剪贴板图片缓存失败 \(error)")
            return nil
        }

        let dims = Self.imageDimensions(from: png)
        let content = Item.Content.imageFile(name: fileName, width: dims.width, height: dims.height, byteCount: png.count)
        add(content, sourceAppBundleID: sourceAppBundleID, sourceAppName: sourceAppName, time: time)
        return items.first
    }

    func add(
        _ content: Item.Content,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        time: Date = .now
    ) {
        var item = Item(content: content, time: time, sourceAppBundleID: sourceAppBundleID, sourceAppName: sourceAppName)
        if let index = items.firstIndex(where: { $0.content == content }) {
            item = items.remove(at: index)
            item.time = time
            if let sourceAppBundleID { item.sourceAppBundleID = sourceAppBundleID }
            if let sourceAppName { item.sourceAppName = sourceAppName }
        }
        items.insert(item, at: 0)
        trim()
        scheduleSave()
    }

    private func trim() {
        var unpinned = 0
        var removedAny = false
        items.removeAll { item in
            guard !item.pinned else { return false }
            unpinned += 1
            if unpinned > Self.limit {
                removedAny = true
                return true
            }
            return false
        }
        if removedAny { gcOrphanMedia() }
    }

    func copyBack(_ item: Item, plainTextOnly: Bool = false) {
        pasteboard.clearContents()
        switch item.content {
        case .text(let text):
            pasteboard.setString(text, forType: .string)
        case .files(let paths):
            if plainTextOnly {
                pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
            } else {
                pasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
            }
        case .imageFile(let name, _, _, _):
            let url = mediaDirectory.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) {
                pasteboard.setData(data, forType: .png)
                if let tiff = NSImage(data: data)?.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
        }
        lastChangeCount = pasteboard.changeCount
        add(item.content, sourceAppBundleID: item.sourceAppBundleID, sourceAppName: item.sourceAppName)
    }

    func togglePin(_ item: Item) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].pinned.toggle()
        trim()
        scheduleSave()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        if case .imageFile(let name, _, _, _) = item.content {
            thumbnailCache.removeObject(forKey: name as NSString)
        }
        gcOrphanMedia()
        scheduleSave()
    }

    /// 只清空未置顶的记录
    func clear() {
        items.removeAll { !$0.pinned }
        thumbnailCache.removeAllObjects()
        gcOrphanMedia()
        scheduleSave()
    }

    // MARK: - 磁盘图片按需加载

    func imageURL(for item: Item) -> URL? {
        guard case .imageFile(let name, _, _, _) = item.content else { return nil }
        return mediaDirectory.appendingPathComponent(name)
    }

    func imageData(for item: Item) -> Data? {
        guard let url = imageURL(for: item) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// 列表用轻量缩略图（最大 96px，走 ImageIO 下采样 + NSCache）
    func thumbnail(for item: Item) -> NSImage? {
        guard case .imageFile(let name, _, _, _) = item.content else { return nil }
        let key = name as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let url = mediaDirectory.appendingPathComponent(name)
        guard let thumb = Self.downsampledImage(at: url, maxPixelSize: 96) else { return nil }
        thumbnailCache.setObject(thumb, forKey: key)
        return thumb
    }

    /// 预览区用高清缩略图（最大 800px，不常驻全量原图）
    func previewImage(for item: Item) -> NSImage? {
        guard let url = imageURL(for: item) else { return nil }
        return Self.downsampledImage(at: url, maxPixelSize: 800) ?? NSImage(contentsOf: url)
    }

    /// 原图 NSImage（供贴图 / OCR 使用）
    func fullImage(for item: Item) -> NSImage? {
        guard let url = imageURL(for: item) else { return nil }
        return NSImage(contentsOf: url)
    }

    func sourceAppIcon(for item: Item) -> NSImage? {
        guard let bundleID = item.sourceAppBundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private static func imageDimensions(from data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (w, h)
    }

    private static func downsampledImage(at url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func gcOrphanMedia() {
        let referenced = Set(items.compactMap { item -> String? in
            if case .imageFile(let name, _, _, _) = item.content { return name }
            return nil
        })
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path) else { return }
        for file in files where !referenced.contains(file) {
            try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(file))
        }
    }

    private func purgeAllMedia() {
        try? FileManager.default.removeItem(at: mediaDirectory)
    }

    // MARK: - 持久化

    private func scheduleSave() {
        guard persist else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func saveNow() {
        guard persist else { return }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(items).write(to: storeURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
        } catch {
            NSLog("MacTool: 保存剪贴板历史失败 \(error)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        // 丢弃磁盘文件已不存在的图片条目
        items = saved.filter { item in
            if case .imageFile(let name, _, _, _) = item.content {
                return FileManager.default.fileExists(atPath: mediaDirectory.appendingPathComponent(name).path)
            }
            return true
        }
        trim()
        gcOrphanMedia()
    }
}
