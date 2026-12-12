import AppKit
import CoreServices
import Foundation
import UniformTypeIdentifiers

// MARK: - 数据模型

enum AppInstallSource: String, CaseIterable, Identifiable, Equatable {
    case all = "全部"
    case appStore = "App Store"
    case homebrewCask = "Homebrew"
    case setapp = "Setapp"
    case userFolder = "用户目录"
    case manual = "手动安装"

    var id: String { rawValue }
}

enum AppArchitecture: String, Equatable {
    case appleSilicon = "Apple Silicon"
    case universal = "Universal"
    case intel = "Intel"
    case unknown = "未知"
}

enum AppSortOption: String, CaseIterable, Identifiable {
    case sizeDesc = "体积"
    case lastUsed = "最近使用"
    case nameAsc = "名称"

    var id: String { rawValue }
}

struct InstalledApp: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bundleID: String?
    let version: String?
    let source: AppInstallSource
    let architecture: AppArchitecture
    var appSize: UInt64?
    var lastUsedDate: Date?
    var isRunning: Bool = false

    /// 超过 90 天未打开（且有记录时间）视为长期未用
    var isUnusedRecently: Bool {
        guard let lastUsedDate else { return false }
        return Date().timeIntervalSince(lastUsedDate) > 90 * 24 * 3600
    }
}

struct Leftover: Identifiable, Equatable {
    let path: String
    var size: UInt64?
    var selected = true
    /// macOS 的"App 数据"保护会阻止读取其他应用的目录
    var isProtected = false
    /// 是否属于缓存/日志类（用于“仅清理缓存”功能）
    var isCacheOrLog = false
    var id: String { path }
}

struct OrphanLeftover: Identifiable, Equatable {
    let path: String
    let category: String
    let identifier: String
    var size: UInt64?
    var selected = false
    var id: String { path }
}

struct UninstallTarget: Equatable {
    let appURL: URL
    let name: String
    let bundleID: String?
    var version: String?
    var source: AppInstallSource = .manual
    var architecture: AppArchitecture = .unknown
    var lastUsedDate: Date?
    var appSize: UInt64?
    var leftovers: [Leftover] = []

    static func == (lhs: UninstallTarget, rhs: UninstallTarget) -> Bool {
        lhs.appURL == rhs.appURL
            && lhs.appSize == rhs.appSize
            && lhs.leftovers == rhs.leftovers
            && lhs.version == rhs.version
    }
}

// MARK: - 残留匹配与软件扫描（纯函数，便于单测）

enum LeftoverMatcher {
    /// ~/Library 下常见的应用数据目录
    static let searchDirectories = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers",
        "Saved Application State", "Logs", "HTTPStorages", "WebKit", "Application Scripts",
        "Cookies", "LaunchAgents",
    ]

    static let cacheOrLogDirectories: Set<String> = [
        "Caches", "Logs", "Saved Application State", "HTTPStorages", "WebKit",
    ]

    static func isCacheOrLogPath(_ path: String, libraryPath: String) -> Bool {
        let prefix = libraryPath.hasSuffix("/") ? libraryPath : libraryPath + "/"
        guard path.hasPrefix(prefix) else { return false }
        let relative = String(path.dropFirst(prefix.count))
        guard let firstComponent = relative.split(separator: "/").first else { return false }
        return cacheOrLogDirectories.contains(String(firstComponent))
    }

    static func matches(entry: String, bundleID: String?, appName: String) -> Bool {
        let lower = entry.lowercased()
        if let id = bundleID?.lowercased(), !id.isEmpty {
            // com.foo.app / com.foo.app.plist / com.foo.app.savedState / TEAMID.com.foo.app / group.com.foo.app
            if lower == id || lower.hasPrefix(id + ".") || lower.hasSuffix("." + id) {
                return true
            }
        }
        let name = appName.lowercased()
        return name.count >= 3 && lower == name
    }

    /// "厂商/应用" 两层目录的匹配依据,如 com.google.Chrome -> Google/Chrome
    static func nestedCandidates(bundleID: String?, appName: String) -> (vendor: String, names: Set<String>)? {
        guard let parts = bundleID?.lowercased().split(separator: "."), parts.count >= 3 else { return nil }
        let vendor = String(parts[1])
        let name = appName.lowercased()
        var names: Set<String> = [name, String(parts[parts.count - 1])]
        if name.hasPrefix(vendor + " ") {
            names.insert(String(name.dropFirst(vendor.count + 1)))
        }
        return (vendor, names.filter { $0.count >= 3 })
    }

    static func findLeftovers(bundleID: String?, appName: String, library: URL) -> [String] {
        let fm = FileManager.default
        let nested = nestedCandidates(bundleID: bundleID, appName: appName)
        var result: [String] = []
        for dir in searchDirectories {
            let url = library.appendingPathComponent(dir)
            guard let entries = try? fm.contentsOfDirectory(atPath: url.path) else { continue }
            for entry in entries {
                let entryURL = url.appendingPathComponent(entry)
                if matches(entry: entry, bundleID: bundleID, appName: appName) {
                    result.append(entryURL.path)
                } else if let nested, entry.lowercased() == nested.vendor,
                          let children = try? fm.contentsOfDirectory(atPath: entryURL.path) {
                    for child in children where nested.names.contains(child.lowercased()) {
                        result.append(entryURL.appendingPathComponent(child).path)
                    }
                }
            }
        }
        return result
    }

    /// 识别反向域名格式的 bundleID，并筛出不属于任何已安装应用的孤儿残留
    static func findOrphanLeftovers(
        installedBundleIDs: Set<String>,
        installedAppNames: Set<String>,
        library: URL
    ) -> [(path: String, category: String, identifier: String)] {
        let fm = FileManager.default
        let scanDirs = ["Application Support", "Caches", "Containers", "Saved Application State", "Preferences", "HTTPStorages"]
        let normalizedIDs = Set(installedBundleIDs.map { $0.lowercased() })
        let normalizedNames = Set(installedAppNames.map { $0.lowercased() })
        let vendorPrefixes: Set<String> = Set(normalizedIDs.compactMap { id -> String? in
            let parts = id.split(separator: ".")
            guard parts.count >= 2 else { return nil }
            return "\(parts[0]).\(parts[1])"
        })

        var found: [(String, String, String)] = []
        for dir in scanDirs {
            let dirURL = library.appendingPathComponent(dir)
            guard let entries = try? fm.contentsOfDirectory(atPath: dirURL.path) else { continue }
            for entry in entries {
                let cleaned = stripSuffixes(entry)
                guard looksLikeReverseDNS(cleaned) else { continue }
                let lower = cleaned.lowercased()
                // 跳过 Apple 系统组件与常见框架级目录
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("apple.") || lower.hasPrefix("group.com.apple.") {
                    continue
                }
                if lower.hasPrefix("org.chromium.") || lower.hasPrefix("com.electron.") || lower.hasPrefix("com.google.keystone") {
                    continue
                }
                if isOwnedByInstalled(lower, installedIDs: normalizedIDs, installedNames: normalizedNames, vendorPrefixes: vendorPrefixes) {
                    continue
                }
                found.append((dirURL.appendingPathComponent(entry).path, dir, cleaned))
            }
        }
        return found
    }

    static func stripSuffixes(_ entry: String) -> String {
        var result = entry
        for suffix in [".savedState", ".plist", ".binarycookies", ".LSSharedFileList"] {
            if result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
            }
        }
        return result
    }

    static func looksLikeReverseDNS(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        guard parts.count >= 3 else { return false }
        let tlds: Set<String> = ["com", "org", "net", "io", "dev", "app", "co", "me", "ai", "cn", "im", "cc", "xyz", "so", "sh"]
        return tlds.contains(parts[0].lowercased())
    }

    private static func isOwnedByInstalled(
        _ lowerID: String,
        installedIDs: Set<String>,
        installedNames: Set<String>,
        vendorPrefixes: Set<String>
    ) -> Bool {
        if installedIDs.contains(lowerID) { return true }
        for id in installedIDs {
            if lowerID.hasPrefix(id + ".") || id.hasPrefix(lowerID + ".") || lowerID.hasSuffix("." + id) {
                return true
            }
        }
        // 如果同一厂商下仍有应用在运行或安装，例如 com.google.Chrome.helper 对应 com.google.Chrome，上面已覆盖；
        // 对同厂商共用组件（如 com.microsoft.autoupdate / com.adobe.*）保守跳过以防误删
        let parts = lowerID.split(separator: ".")
        if parts.count >= 3 {
            let last = String(parts[parts.count - 1])
            if installedNames.contains(last) { return true }
            let prefix = "\(parts[0]).\(parts[1])"
            if vendorPrefixes.contains(prefix) && (last.contains("helper") || last.contains("updater") || last.contains("agent") || last.contains("shared")) {
                return true
            }
        }
        return false
    }
}

enum AppInventoryScanner {
    /// 读取 Homebrew Caskroom 中已注册的应用名（用于标记应用来源为 Homebrew）
    static func detectHomebrewCaskAppNames() -> Set<String> {
        let caskRoots = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]
        let fm = FileManager.default
        var names: Set<String> = []
        for root in caskRoots {
            guard let tokens = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for token in tokens where !token.hasPrefix(".") {
                names.insert(token.lowercased())
                let tokenDir = URL(fileURLWithPath: root).appendingPathComponent(token)
                guard let versions = try? fm.contentsOfDirectory(atPath: tokenDir.path) else { continue }
                for version in versions where !version.hasPrefix(".") {
                    let verDir = tokenDir.appendingPathComponent(version)
                    guard let items = try? fm.contentsOfDirectory(atPath: verDir.path) else { continue }
                    for item in items where item.hasSuffix(".app") {
                        names.insert(URL(fileURLWithPath: item).deletingPathExtension().lastPathComponent.lowercased())
                    }
                }
            }
        }
        return names
    }

    static func scanAppURLs() -> [URL] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "\(home)/Applications"),
        ]
        var urls: [URL] = []
        var seen: Set<String> = []

        for root in roots {
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children {
                if child.pathExtension == "app" {
                    if seen.insert(child.path).inserted {
                        urls.append(child)
                    }
                } else {
                    // 支持一层子目录（如 /Applications/Setapp、/Applications/Utilities 中的非系统应用）
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    guard isDir, child.lastPathComponent != "Utilities" else { continue }
                    if let sub = try? fm.contentsOfDirectory(
                        at: child,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) {
                        for item in sub where item.pathExtension == "app" {
                            if seen.insert(item.path).inserted {
                                urls.append(item)
                            }
                        }
                    }
                }
            }
        }
        return urls
    }

    static func inspectApp(at url: URL, brewCaskNames: Set<String>, runningBundleIDs: Set<String>) -> InstalledApp? {
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
        // 排除系统核心应用与 MacTool 自身
        if url.path.hasPrefix("/System") { return nil }
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let fileStem = url.deletingPathExtension().lastPathComponent
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

        let source = detectSource(url: url, name: fileStem, brewCaskNames: brewCaskNames)
        let arch = detectArchitecture(bundle: bundle)
        let lastUsed = lastUsedDate(for: url)
        let running = bundleID.map { runningBundleIDs.contains($0) } ?? false

        return InstalledApp(
            url: url,
            name: name.isEmpty ? fileStem : name,
            bundleID: bundleID,
            version: version,
            source: source,
            architecture: arch,
            appSize: nil,
            lastUsedDate: lastUsed,
            isRunning: running
        )
    }

    static func detectSource(url: URL, name: String, brewCaskNames: Set<String>) -> AppInstallSource {
        let path = url.path
        if path.contains("/Setapp/") { return .setapp }
        if FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
            return .appStore
        }
        let lowerName = name.lowercased()
        let dashed = lowerName.replacingOccurrences(of: " ", with: "-")
        if brewCaskNames.contains(lowerName) || brewCaskNames.contains(dashed) {
            return .homebrewCask
        }
        if path.hasPrefix(NSHomeDirectory() + "/Applications") {
            return .userFolder
        }
        return .manual
    }

    static func detectArchitecture(bundle: Bundle?) -> AppArchitecture {
        guard let archs = bundle?.executableArchitectures?.map(\.intValue), !archs.isEmpty else {
            return .unknown
        }
        let hasArm = archs.contains(NSBundleExecutableArchitectureARM64)
        let hasIntel = archs.contains(NSBundleExecutableArchitectureX86_64)
        if hasArm && hasIntel { return .universal }
        if hasArm { return .appleSilicon }
        if hasIntel { return .intel }
        return .unknown
    }

    static func lastUsedDate(for url: URL) -> Date? {
        if let mdItem = MDItemCreateWithURL(nil, url as CFURL),
           let date = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date {
            return date
        }
        return (try? url.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate)
    }
}

// MARK: - AppUninstaller 服务

@Observable
@MainActor
final class AppUninstaller {
    var installedApps: [InstalledApp] = []
    var loadingApps = false
    var computingSizes = false

    var target: UninstallTarget? {
        didSet { refreshRunning() }
    }
    var scanning = false
    var working = false
    var message: String?
    /// 存储属性以便界面随应用启动/退出实时刷新
    private(set) var isTargetRunning = false

    var orphanLeftovers: [OrphanLeftover] = []
    var scanningOrphans = false
    var orphanScanDone = false

    init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            }
        }
    }

    private func refreshRunning() {
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for idx in installedApps.indices {
            if let bid = installedApps[idx].bundleID {
                installedApps[idx].isRunning = runningIDs.contains(bid)
            }
        }
        guard let id = target?.bundleID else {
            isTargetRunning = false
            return
        }
        isTargetRunning = runningIDs.contains(id)
    }

    var totalAppsSize: UInt64 {
        installedApps.compactMap(\.appSize).reduce(0, +)
    }

    var selectedBytes: UInt64 {
        guard let target else { return 0 }
        return (target.appSize ?? 0) + target.leftovers.filter(\.selected).compactMap(\.size).reduce(0, +)
    }

    var selectedCacheBytes: UInt64 {
        guard let target else { return 0 }
        return target.leftovers.filter { $0.selected && $0.isCacheOrLog }.compactMap(\.size).reduce(0, +)
    }

    var selectedOrphanBytes: UInt64 {
        orphanLeftovers.filter(\.selected).compactMap(\.size).reduce(0, +)
    }

    /// 全量扫描 /Applications 与 ~/Applications，列表先秒出，体积后台逐批回填
    func scanInstalledApps(force: Bool = false) {
        if loadingApps { return }
        if !force && !installedApps.isEmpty { return }
        loadingApps = true
        computingSizes = true

        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        Task.detached { [weak self] in
            let brewCasks = AppInventoryScanner.detectHomebrewCaskAppNames()
            let urls = AppInventoryScanner.scanAppURLs()
            let apps = urls
                .compactMap { AppInventoryScanner.inspectApp(at: $0, brewCaskNames: brewCasks, runningBundleIDs: runningIDs) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.installedApps = apps
                self.loadingApps = false
            }

            // 后台并发统计应用体积，每完成 5 个刷新一次 UI，避免卡顿
            var sizeMap: [String: UInt64] = [:]
            var batchCount = 0
            for app in apps {
                let size = DiskScan.directorySize(atPath: app.url.path)
                sizeMap[app.id] = size
                batchCount += 1
                if batchCount >= 5 {
                    let snapshot = sizeMap
                    sizeMap.removeAll(keepingCapacity: true)
                    batchCount = 0
                    await MainActor.run { [weak self] in
                        self?.applySizes(snapshot)
                    }
                }
            }
            let remaining = sizeMap
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.applySizes(remaining)
                self.computingSizes = false
            }
        }
    }

    private func applySizes(_ map: [String: UInt64]) {
        guard !map.isEmpty else { return }
        for idx in installedApps.indices {
            if let size = map[installedApps[idx].id] {
                installedApps[idx].appSize = size
            }
        }
    }

    /// 扫描 ~/Library 中的孤儿残留（对应 App 已不在本机）
    func scanOrphanLeftovers() {
        guard !scanningOrphans else { return }
        scanningOrphans = true
        orphanLeftovers = []
        let library = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        let knownIDs = Set(installedApps.compactMap(\.bundleID))
        let knownNames = Set(installedApps.map(\.name))

        Task.detached { [weak self] in
            // 若还没扫描过应用列表，先顺手拉一次当前所有已装 Bundle ID（含 /System/Applications）
            var allIDs = knownIDs
            var allNames = knownNames
            if allIDs.isEmpty {
                for url in AppInventoryScanner.scanAppURLs() {
                    if let bid = Bundle(url: url)?.bundleIdentifier { allIDs.insert(bid) }
                    allNames.insert(url.deletingPathExtension().lastPathComponent)
                }
            }
            if let sysApps = try? FileManager.default.contentsOfDirectory(atPath: "/System/Applications") {
                for entry in sysApps where entry.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: "/System/Applications/\(entry)")
                    if let bid = Bundle(url: url)?.bundleIdentifier { allIDs.insert(bid) }
                    allNames.insert(url.deletingPathExtension().lastPathComponent)
                }
            }
            if let selfID = Bundle.main.bundleIdentifier { allIDs.insert(selfID) }

            let raw = LeftoverMatcher.findOrphanLeftovers(
                installedBundleIDs: allIDs,
                installedAppNames: allNames,
                library: library
            )
            let items: [OrphanLeftover] = raw.compactMap { entry in
                let fm = FileManager.default
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: entry.path, isDirectory: &isDir) else { return nil }
                let size: UInt64
                if isDir.boolValue {
                    size = DiskScan.directorySize(atPath: entry.path)
                } else {
                    size = UInt64((try? fm.attributesOfItem(atPath: entry.path)[.size] as? Int) ?? 0)
                }
                return OrphanLeftover(path: entry.path, category: entry.category, identifier: entry.identifier, size: size)
            }
            .sorted { ($0.size ?? 0) > ($1.size ?? 0) }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.orphanLeftovers = items
                self.scanningOrphans = false
                self.orphanScanDone = true
            }
        }
    }

    func trashSelectedOrphans() {
        let selected = orphanLeftovers.filter(\.selected)
        guard !selected.isEmpty, !working else { return }
        working = true
        let freed = selectedOrphanBytes
        Task.detached { [weak self] in
            var removedPaths: Set<String> = []
            var failed = 0
            for item in selected {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                    removedPaths.insert(item.path)
                } catch {
                    failed += 1
                }
            }
            let finalRemoved = removedPaths
            let finalFailed = failed
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.orphanLeftovers.removeAll { finalRemoved.contains($0.path) }
                self.working = false
                if finalFailed == 0 {
                    self.message = "已将 \(finalRemoved.count) 项孤儿残留（\(ByteFormatter.string(freed))）移入废纸篓"
                } else {
                    self.message = "已清理 \(finalRemoved.count) 项孤儿残留，\(finalFailed) 项受系统保护未能移除"
                }
            }
        }
    }

    func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = "选择要卸载的应用"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    func select(_ app: InstalledApp) {
        load(app.url, preloaded: app)
    }

    func load(_ url: URL, preloaded: InstalledApp? = nil) {
        message = nil
        guard url.pathExtension == "app" else {
            message = "请选择 .app 应用"
            return
        }
        let bundle = Bundle(url: url)
        let bundleID = preloaded?.bundleID ?? bundle?.bundleIdentifier
        if url.path.hasPrefix("/System") || bundleID?.hasPrefix("com.apple.") == true {
            message = "系统自带应用不能卸载"
            return
        }
        if bundleID == Bundle.main.bundleIdentifier {
            message = "不能卸载 MacTool 自己"
            return
        }
        let name = preloaded?.name ?? url.deletingPathExtension().lastPathComponent
        target = UninstallTarget(
            appURL: url,
            name: name,
            bundleID: bundleID,
            version: preloaded?.version ?? (bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String),
            source: preloaded?.source ?? .manual,
            architecture: preloaded?.architecture ?? AppInventoryScanner.detectArchitecture(bundle: bundle),
            lastUsedDate: preloaded?.lastUsedDate ?? AppInventoryScanner.lastUsedDate(for: url),
            appSize: preloaded?.appSize
        )
        scanning = true

        let library = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        let libraryPath = library.path
        let existingSize = preloaded?.appSize
        Task.detached { [weak self] in
            let appSize = existingSize ?? DiskScan.directorySize(atPath: url.path)
            let fileStem = url.deletingPathExtension().lastPathComponent
            let leftovers = LeftoverMatcher.findLeftovers(bundleID: bundleID, appName: fileStem, library: library)
                .map { path -> Leftover in
                    let fm = FileManager.default
                    let isCache = LeftoverMatcher.isCacheOrLogPath(path, libraryPath: libraryPath)
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: path, isDirectory: &isDir)
                    guard isDir.boolValue else {
                        return Leftover(
                            path: path,
                            size: UInt64((try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? 0),
                            isCacheOrLog: isCache
                        )
                    }
                    guard (try? fm.contentsOfDirectory(atPath: path)) != nil else {
                        return Leftover(path: path, size: nil, isProtected: true, isCacheOrLog: isCache)
                    }
                    return Leftover(path: path, size: DiskScan.directorySize(atPath: path), isCacheOrLog: isCache)
                }
                .sorted { ($0.size ?? 0) > ($1.size ?? 0) }
            await MainActor.run { [weak self] in
                guard let self, self.target?.appURL == url else { return }
                self.target?.appSize = appSize
                self.target?.leftovers = leftovers
                self.scanning = false
            }
        }
    }

    func quitTarget() {
        guard let id = target?.bundleID else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.terminate() }
    }

    func revealTarget() {
        guard let url = target?.appURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// 仅清理当前应用选中的缓存/日志残留，保留应用本体与偏好设置
    func cleanTargetCachesOnly() {
        guard let target, !working else { return }
        let cacheItems = target.leftovers.filter { $0.selected && $0.isCacheOrLog }
        guard !cacheItems.isEmpty else { return }
        working = true
        let freed = cacheItems.compactMap(\.size).reduce(0, +)
        Task.detached { [weak self] in
            var trashed: Set<String> = []
            var failed = 0
            for item in cacheItems {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                    trashed.insert(item.path)
                } catch {
                    failed += 1
                }
            }
            let finalTrashed = trashed
            let finalFailed = failed
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.working = false
                self.target?.leftovers.removeAll { finalTrashed.contains($0.path) }
                if finalFailed == 0 {
                    self.message = "已清理 \(target.name) 的 \(finalTrashed.count) 项缓存（\(ByteFormatter.string(freed))），已移入废纸篓"
                } else {
                    self.message = "已清理 \(finalTrashed.count) 项缓存，\(finalFailed) 项受保护或正在使用"
                }
            }
        }
    }

    /// 应用本体 + 勾选的残留一起移入废纸篓(可恢复)
    func uninstall() {
        guard let target, !working else { return }
        if isTargetRunning {
            message = "请先退出 \(target.name)"
            return
        }
        working = true
        let urls = [target.appURL] + target.leftovers.filter(\.selected).map { URL(fileURLWithPath: $0.path) }
        let freed = selectedBytes
        Task.detached { [weak self] in
            let failed: [String] = urls.compactMap { url in
                (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil ? url.lastPathComponent : nil
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.working = false
                if failed.isEmpty {
                    self.installedApps.removeAll { $0.url == target.appURL }
                    self.message = "已卸载 \(target.name)，\(ByteFormatter.string(freed)) 已移入废纸篓"
                    self.target = nil
                } else if failed.contains(target.appURL.lastPathComponent) {
                    self.message = "应用本体无法移除（可能需要管理员权限，可在访达中手动删除）"
                } else {
                    self.installedApps.removeAll { $0.url == target.appURL }
                    self.message = "已卸载 \(target.name)，\(failed.count) 个残留文件移除失败"
                    self.target = nil
                }
            }
        }
    }

    func reset() {
        target = nil
        message = nil
    }
}
