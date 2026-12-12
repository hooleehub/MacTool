import AppKit
import Foundation

/// 文件暂存架 2.0：保存文件引用（不复制用户文件），拖进暂存、拖出去用；
/// 支持打包 ZIP、图片压缩/转格式、AirDrop、拷贝路径与多文件批量拖出。
@Observable
@MainActor
final class FileStagingStore {
    struct Item: Codable, Equatable, Identifiable {
        var id: UUID
        var path: String
        /// true 表示文件在 MacTool 的 Staging 目录里、由本 App 管理，移除时一起删除
        var owned: Bool
        var addedAt: Date

        var url: URL { URL(fileURLWithPath: path) }
        var name: String { url.lastPathComponent }
        var isImage: Bool { StagingProcessor.isImageFile(url) }

        init(id: UUID = UUID(), path: String, owned: Bool, addedAt: Date = Date()) {
            self.id = id
            self.path = path
            self.owned = owned
            self.addedAt = addedAt
        }
    }

    private(set) var items: [Item] = []
    private(set) var processing = false
    var statusMessage: String?

    @ObservationIgnored private var statusClearTask: Task<Void, Never>?

    /// var 而非计算属性：测试可以替换为临时目录，避免污染真实数据
    static var storeDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("MacTool", isDirectory: true)
    }()

    /// owned 文件的存放目录
    static var stagingDirectory: URL {
        storeDirectory.appendingPathComponent("Staging", isDirectory: true)
    }

    private static var storeURL: URL {
        storeDirectory.appendingPathComponent("staging.json")
    }

    init(loadPersisted: Bool = true) {
        guard loadPersisted else { return }
        load()
    }

    /// 拖入的用户文件只存引用，已存在的路径去重并置顶
    func add(urls: [URL]) {
        for url in urls where url.isFileURL {
            let path = url.path
            items.removeAll { $0.path == path }
            items.insert(Item(path: path, owned: false), at: 0)
        }
        save()
    }

    /// MacTool 自己的产物（截图/压缩图/ZIP）：复制进 Staging 目录，移除时一并删除
    func addCopyingIntoStore(_ source: URL) {
        do {
            try FileManager.default.createDirectory(at: Self.stagingDirectory, withIntermediateDirectories: true)
            let destination = Self.stagingDirectory
                .appendingPathComponent(UUID().uuidString.prefix(8) + "-" + source.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            items.insert(Item(path: destination.path, owned: true), at: 0)
            save()
        } catch {
            NSLog("MacTool: 暂存文件失败 \(error.localizedDescription)")
        }
    }

    /// 注册已经生成在 stagingDirectory 中的自有文件
    func registerOwnedFile(_ url: URL) {
        items.removeAll { $0.path == url.path }
        items.insert(Item(path: url.path, owned: true), at: 0)
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        if item.owned {
            try? FileManager.default.removeItem(at: item.url)
        }
        save()
    }

    func clear() {
        for item in items where item.owned {
            try? FileManager.default.removeItem(at: item.url)
        }
        items.removeAll()
        save()
    }

    func reveal(_ item: Item) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func open(_ item: Item) {
        NSWorkspace.shared.open(item.url)
    }

    func copyToClipboard(_ item: Item) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item.url as NSURL])
        flashStatus("已拷贝文件")
    }

    func copyPaths(_ targets: [Item]) {
        guard !targets.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(targets.map(\.path).joined(separator: "\n"), forType: .string)
        flashStatus(targets.count == 1 ? "已拷贝文件路径" : "已拷贝 \(targets.count) 个路径")
    }

    func shareViaAirDrop(_ targets: [Item]) {
        let urls = targets.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop) else {
            flashStatus("当前无法调用隔空投送")
            return
        }
        service.perform(withItems: urls)
    }

    /// 将指定项打包为 ZIP 并直接放入暂存架顶部
    func zipItems(_ targets: [Item]) {
        guard !targets.isEmpty, !processing else { return }
        let urls = targets.map(\.url)
        let dir = Self.stagingDirectory
        processing = true
        flashStatus("正在打包 \(targets.count) 项…", autoClear: false)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let zipURL = try StagingProcessor.createZip(from: urls, into: dir)
                let size = StagingProcessor.fileSize(zipURL)
                await MainActor.run { [weak self] in
                    self?.processing = false
                    self?.registerOwnedFile(zipURL)
                    self?.flashStatus("已打包「\(zipURL.lastPathComponent)」(\(ByteFormatter.string(size)))")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.processing = false
                    self?.flashStatus("打包失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 压缩/转换图片并放入暂存架顶部
    func compressImage(_ item: Item, format: StagingImageFormat, maxPixelDimension: Int? = nil) {
        guard item.isImage, !processing else { return }
        let source = item.url
        let dir = Self.stagingDirectory
        processing = true
        flashStatus("正在处理图片…", autoClear: false)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try StagingProcessor.convertImage(at: source, format: format, maxPixelDimension: maxPixelDimension, into: dir)
                await MainActor.run { [weak self] in
                    self?.processing = false
                    self?.registerOwnedFile(result.url)
                    self?.flashStatus("已完成：\(ByteFormatter.string(result.originalBytes)) → \(ByteFormatter.string(result.outputBytes))")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.processing = false
                    self?.flashStatus("图片处理失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func flashStatus(_ message: String, autoClear: Bool = true) {
        statusClearTask?.cancel()
        statusMessage = message
        guard autoClear else { return }
        statusClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: Self.storeDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: Self.storeURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.storeURL.path)
        } catch {
            NSLog("MacTool: 暂存架保存失败 \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        items = saved.filter { FileManager.default.fileExists(atPath: $0.path) }
        if items.count != saved.count { save() }
    }
}
