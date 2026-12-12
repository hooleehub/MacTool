import AppKit
import Foundation

enum CleanGroupKind: String, CaseIterable, Identifiable, Equatable {
    case system = "系统与应用"
    case developer = "开发与包管理"
    case xcode = "Xcode"
    case installers = "安装包"

    var id: String { rawValue }
}

struct CleanChildItem: Identifiable, Equatable {
    var id: String { path }
    let name: String
    let path: String
    let sizeBytes: UInt64
    var selected = false
}

struct CleanCategory: Identifiable, Equatable {
    let id: UUID
    var group: CleanGroupKind = .system
    var name: String
    var path: String
    /// 若非空，只扫描和清理指定扩展名的文件（如 Downloads 下的 .dmg/.pkg）
    var allowedExtensions: Set<String>? = nil
    var sizeBytes: UInt64?
    var scanning = false
    var selected = false
    var expanded = false
    var loadingChildren = false
    var childrenLoaded = false
    var children: [CleanChildItem] = []

    /// 当前项实际将被清理的体积（支持子项局部勾选）
    var effectiveSelectedBytes: UInt64 {
        if childrenLoaded && children.contains(where: \.selected) {
            return children.filter(\.selected).reduce(0) { $0 + $1.sizeBytes }
        }
        return selected ? (sizeBytes ?? 0) : 0
    }

    var hasAnySelection: Bool {
        selected || children.contains(where: \.selected)
    }
}

enum LargeScanMode: String, CaseIterable, Identifiable {
    case files = "大文件"
    case artifacts = "构建产物"

    var id: String { rawValue }
}

struct LargeFile: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let size: UInt64
    var isDirectory: Bool = false
    var tag: String? = nil
}

/// 磁盘遍历，非 actor 隔离，供后台任务调用
enum DiskScan {
    static let projectArtifactNames: Set<String> = [
        "node_modules", ".build", "target", "DerivedData", ".venv", "venv",
        "Pods", ".next", ".nuxt", ".turbo", ".gradle", "build", "dist",
    ]

    static func directorySize(atPath path: String) -> UInt64 {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return allocatedSize(of: url, keys: keys)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            total += allocatedSize(of: fileURL, keys: keys)
        }
        return total
    }

    /// 优先使用物理已分配体积（避免 Colima / Docker 虚拟机稀疏镜像虚报几十 GB）
    private static func allocatedSize(of url: URL, keys: Set<URLResourceKey>) -> UInt64 {
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
        return UInt64(max(0, size))
    }

    static func filteredDirectorySize(atPath path: String, allowedExtensions: Set<String>) -> UInt64 {
        let url = URL(fileURLWithPath: path)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for child in children where allowedExtensions.contains(child.pathExtension.lowercased()) {
            if let values = try? child.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
                total += UInt64(max(0, size))
            }
        }
        return total
    }

    /// 列出目录下一级子项并按体积降序返回（用于分类展开下钻）
    static func topChildren(atPath path: String, allowedExtensions: Set<String>? = nil, limit: Int = 25) -> [CleanChildItem] {
        let url = URL(fileURLWithPath: path)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [CleanChildItem] = []
        for child in children {
            if let allowed = allowedExtensions, !allowed.contains(child.pathExtension.lowercased()) {
                continue
            }
            let size = directorySize(atPath: child.path)
            guard size > 0 else { continue }
            result.append(CleanChildItem(name: child.lastPathComponent, path: child.path, sizeBytes: size))
        }
        return Array(result.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(limit))
    }

    /// 把每个目录下的子项移入废纸篓（支持过滤扩展名），返回 (成功数, 失败数)
    static func trashContents(ofPaths paths: [(path: String, allowedExtensions: Set<String>?)]) -> (Int, Int) {
        let fm = FileManager.default
        var removed = 0
        var failed = 0
        for entry in paths {
            let url = URL(fileURLWithPath: entry.path)
            guard let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { continue }
            for child in children {
                if let allowed = entry.allowedExtensions, !allowed.contains(child.pathExtension.lowercased()) {
                    continue
                }
                do {
                    try fm.trashItem(at: child, resultingItemURL: nil)
                    removed += 1
                } catch {
                    failed += 1
                }
            }
        }
        return (removed, failed)
    }

    /// 精确把指定路径列表移入废纸篓，返回 (成功数, 失败数)
    static func trashSpecificPaths(_ paths: [String]) -> (Int, Int) {
        let fm = FileManager.default
        var removed = 0
        var failed = 0
        for path in paths {
            do {
                try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                removed += 1
            } catch {
                failed += 1
            }
        }
        return (removed, failed)
    }

    static func largestFiles(in folder: URL, limit: Int) -> [LargeFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        var files: [LargeFile] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0 else { continue }
            files.append(LargeFile(path: fileURL.path, size: UInt64(size)))
        }
        return Array(files.sorted { $0.size > $1.size }.prefix(limit))
    }

    /// 扫描项目构建产物目录（node_modules / target / .build / .venv / Pods 等），命中后跳过子目录避免重复统计
    static func projectArtifacts(in folder: URL, limit: Int) -> [LargeFile] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        let skipDirs: Set<String> = [".git", "Library", ".Trash", "Pictures", "Movies", "Music"]
        var found: [LargeFile] = []
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isDirectory == true,
                  vals.isSymbolicLink != true else { continue }
            let name = url.lastPathComponent
            if skipDirs.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            if projectArtifactNames.contains(name) {
                enumerator.skipDescendants()
                let size = directorySize(atPath: url.path)
                // 仅展示 >= 10 MB 的构建产物目录
                if size >= 10 * 1024 * 1024 {
                    found.append(LargeFile(path: url.path, size: size, isDirectory: true, tag: name))
                }
            }
        }
        return Array(found.sorted { $0.size > $1.size }.prefix(limit))
    }
}

@Observable
@MainActor
final class CleanerService {
    var categories: [CleanCategory]
    var scanning = false
    var cleaning = false
    var cleanedMessage: String?

    var largeFiles: [LargeFile] = []
    var scanningLarge = false
    var largeFolderPath: String?
    var largeScanMode: LargeScanMode = .files
    var largeMessage: String?

    init() {
        #if MACTOOL_SCREENSHOTS
        categories = ScreenshotSamples.categories
        #else
        let home = NSHomeDirectory()
        let candidates: [(CleanGroupKind, String, String, Set<String>?)] = [
            // 系统与应用
            (.system, "用户缓存", "\(home)/Library/Caches", nil),
            (.system, "用户日志", "\(home)/Library/Logs", nil),
            (.system, "应用崩溃报告", "\(home)/Library/Logs/DiagnosticReports", nil),
            // 开发与包管理缓存
            (.developer, "Homebrew 下载缓存", "\(home)/Library/Caches/Homebrew", nil),
            (.developer, "pnpm 缓存", "\(home)/Library/Caches/pnpm", nil),
            (.developer, "npm 缓存", "\(home)/.npm/_cacache", nil),
            (.developer, "Yarn 缓存", "\(home)/Library/Caches/Yarn", nil),
            (.developer, "Bun 缓存", "\(home)/.bun/install/cache", nil),
            (.developer, "pip 缓存", "\(home)/Library/Caches/pip", nil),
            (.developer, "uv 缓存", "\(home)/.cache/uv", nil),
            (.developer, "Colima 缓存", "\(home)/Library/Caches/colima", nil),
            (.developer, "HuggingFace 缓存", "\(home)/.cache/huggingface", nil),
            (.developer, "Pub (Flutter/Dart) 缓存", "\(home)/.pub-cache", nil),
            (.developer, "CocoaPods 缓存", "\(home)/Library/Caches/CocoaPods", nil),
            (.developer, "Gradle 缓存", "\(home)/.gradle/caches", nil),
            (.developer, "Go 编译缓存", "\(home)/Library/Caches/go-build", nil),
            (.developer, "Cargo 缓存", "\(home)/.cargo/registry/cache", nil),
            // Xcode
            (.xcode, "Xcode 编译缓存 (DerivedData)", "\(home)/Library/Developer/Xcode/DerivedData", nil),
            (.xcode, "Xcode 归档 (Archives)", "\(home)/Library/Developer/Xcode/Archives", nil),
            (.xcode, "Xcode 真机支持文件", "\(home)/Library/Developer/Xcode/iOS DeviceSupport", nil),
            (.xcode, "模拟器缓存", "\(home)/Library/Developer/CoreSimulator/Caches", nil),
            // 旧安装包
            (.installers, "下载目录安装包 (.dmg / .pkg)", "\(home)/Downloads", ["dmg", "pkg"]),
        ]
        categories = candidates
            .filter { FileManager.default.fileExists(atPath: $0.2) }
            .map {
                CleanCategory(
                    id: UUID(),
                    group: $0.0,
                    name: $0.1,
                    path: $0.2,
                    allowedExtensions: $0.3
                )
            }
        #endif
    }

    var totalScannedBytes: UInt64 {
        // 避免 ~/Library/Caches 与其子缓存（如 Homebrew/pnpm/pip）重复累加，汇总时扣除已单独列出的子路径
        let topCachesPath = "\(NSHomeDirectory())/Library/Caches"
        let hasTopCaches = categories.contains { $0.path == topCachesPath }
        return categories.reduce(0) { sum, cat in
            if hasTopCaches && cat.path != topCachesPath && cat.path.hasPrefix(topCachesPath + "/") {
                return sum
            }
            return sum + (cat.sizeBytes ?? 0)
        }
    }

    var totalSelectedBytes: UInt64 {
        categories.reduce(0) { $0 + $1.effectiveSelectedBytes }
    }

    func scanAll() {
        #if !MACTOOL_SCREENSHOTS
        for index in categories.indices {
            rescan(index)
        }
        #endif
    }

    private func rescan(_ index: Int) {
        categories[index].scanning = true
        categories[index].sizeBytes = nil
        categories[index].childrenLoaded = false
        categories[index].children = []
        let path = categories[index].path
        let allowed = categories[index].allowedExtensions
        Task.detached { [weak self] in
            let size: UInt64
            if let allowed {
                size = DiskScan.filteredDirectorySize(atPath: path, allowedExtensions: allowed)
            } else {
                size = DiskScan.directorySize(atPath: path)
            }
            await MainActor.run { [weak self] in
                guard let self, index < self.categories.count else { return }
                self.categories[index].sizeBytes = size
                self.categories[index].scanning = false
                if self.categories[index].expanded {
                    self.loadChildren(for: index)
                }
            }
        }
    }

    func toggleExpand(categoryID: UUID) {
        guard let index = categories.firstIndex(where: { $0.id == categoryID }) else { return }
        categories[index].expanded.toggle()
        if categories[index].expanded && !categories[index].childrenLoaded && !categories[index].loadingChildren {
            loadChildren(for: index)
        }
    }

    private func loadChildren(for index: Int) {
        guard index < categories.count else { return }
        categories[index].loadingChildren = true
        let path = categories[index].path
        let allowed = categories[index].allowedExtensions
        let parentSelected = categories[index].selected
        Task.detached { [weak self] in
            var items = DiskScan.topChildren(atPath: path, allowedExtensions: allowed, limit: 25)
            if parentSelected {
                for idx in items.indices { items[idx].selected = true }
            }
            let finalItems = items
            await MainActor.run { [weak self] in
                guard let self, index < self.categories.count else { return }
                self.categories[index].children = finalItems
                self.categories[index].childrenLoaded = true
                self.categories[index].loadingChildren = false
            }
        }
    }

    func toggleCategorySelection(_ categoryID: UUID) {
        guard let index = categories.firstIndex(where: { $0.id == categoryID }) else { return }
        let next = !categories[index].selected
        categories[index].selected = next
        if categories[index].childrenLoaded {
            for cIdx in categories[index].children.indices {
                categories[index].children[cIdx].selected = next
            }
        }
    }

    func toggleChildSelection(categoryID: UUID, childPath: String) {
        guard let index = categories.firstIndex(where: { $0.id == categoryID }),
              let cIdx = categories[index].children.firstIndex(where: { $0.path == childPath }) else { return }
        categories[index].children[cIdx].selected.toggle()
        let allSelected = !categories[index].children.isEmpty && categories[index].children.allSatisfy(\.selected)
        categories[index].selected = allSelected
    }

    /// 把所选目录或精确勾选的子项移入废纸篓（目录本身保留），可从废纸篓恢复；后台执行避免卡住界面
    func cleanSelected() {
        let activeIndices = categories.indices.filter { categories[$0].hasAnySelection }
        guard !activeIndices.isEmpty, !cleaning else { return }

        var wholeDirs: [(String, Set<String>?)] = []
        var specificPaths: [String] = []
        let freed = totalSelectedBytes

        for idx in activeIndices {
            let cat = categories[idx]
            if cat.childrenLoaded && !cat.selected {
                specificPaths.append(contentsOf: cat.children.filter(\.selected).map(\.path))
            } else {
                wholeDirs.append((cat.path, cat.allowedExtensions))
            }
        }

        cleaning = true
        cleanedMessage = nil
        Task.detached { [weak self] in
            let r1 = DiskScan.trashContents(ofPaths: wholeDirs)
            let r2 = DiskScan.trashSpecificPaths(specificPaths)
            let removed = r1.0 + r2.0
            let failed = r1.1 + r2.1
            await MainActor.run { [weak self] in
                guard let self else { return }
                for index in activeIndices {
                    self.categories[index].selected = false
                    for cIdx in self.categories[index].children.indices {
                        self.categories[index].children[cIdx].selected = false
                    }
                    self.rescan(index)
                }
                self.cleaning = false
                if failed == 0 {
                    self.cleanedMessage = "已将 \(removed) 项（约 \(ByteFormatter.string(freed))）移入废纸篓"
                } else {
                    self.cleanedMessage = "已清理 \(removed) 项；\(failed) 项失败（文件可能正在使用或受保护）"
                }
            }
        }
    }

    // MARK: - 大文件与构建产物查找

    func chooseLargeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "扫描此文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scanLarge(in: url)
    }

    func scanPresetFolder(_ url: URL) {
        scanLarge(in: url)
    }

    func rescanLargeWithCurrentFolder() {
        guard let path = largeFolderPath else { return }
        scanLarge(in: URL(fileURLWithPath: path))
    }

    func scanLarge(in folder: URL) {
        largeFolderPath = folder.path
        scanningLarge = true
        largeFiles = []
        largeMessage = nil
        let mode = largeScanMode
        Task.detached { [weak self] in
            let results: [LargeFile]
            switch mode {
            case .files:
                results = DiskScan.largestFiles(in: folder, limit: 50)
            case .artifacts:
                results = DiskScan.projectArtifacts(in: folder, limit: 50)
            }
            await MainActor.run { [weak self] in
                self?.largeFiles = results
                self?.scanningLarge = false
            }
        }
    }

    func findLargeFiles(in folder: URL) {
        largeScanMode = .files
        scanLarge(in: folder)
    }

    func trashLargeItem(_ item: LargeFile) {
        let url = URL(fileURLWithPath: item.path)
        Task.detached { [weak self] in
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.largeFiles.removeAll { $0.path == item.path }
                    self.largeMessage = "已将「\(url.lastPathComponent)」（\(ByteFormatter.string(item.size))）移入废纸篓"
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.largeMessage = "移入废纸篓失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
