import AppKit
import Foundation
import SwiftUI

// MARK: - 数据模型

enum EnvCategory: String, CaseIterable, Identifiable, Hashable {
    case homebrew = "Homebrew"
    case node = "Node / JS"
    case python = "Python"
    case ai = "AI / 模型"
    case containers = "容器"
    case mobile = "Xcode / Flutter"
    case languages = "其他语言"
    case launchAgents = "启动项"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .homebrew: return "shippingbox"
        case .node: return "cube.transparent"
        case .python: return "chevron.left.forwardslash.chevron.right"
        case .ai: return "brain.head.profile"
        case .containers: return "shippingbox.and.arrow.backward"
        case .mobile: return "hammer"
        case .languages: return "terminal"
        case .launchAgents: return "bolt.badge.clock"
        }
    }

    var tint: Color {
        switch self {
        case .homebrew: return .orange
        case .node: return .green
        case .python: return .blue
        case .ai: return .purple
        case .containers: return .cyan
        case .mobile: return .indigo
        case .languages: return .teal
        case .launchAgents: return .pink
        }
    }
}

enum EnvBadgeTone: Equatable {
    case neutral, accent, healthy, warning, danger

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .accent: return AppPalette.accent
        case .healthy: return AppPalette.healthy
        case .warning: return AppPalette.warning
        case .danger: return AppPalette.danger
        }
    }
}

struct EnvBadge: Identifiable, Equatable {
    var id: String { text }
    let text: String
    var tone: EnvBadgeTone = .neutral
}

struct EnvAction: Identifiable, Equatable {
    enum Kind: Equatable {
        case command(executable: String, arguments: [String])
        case trashPath(path: String)
        case revealPath(path: String)
        case openURL(url: URL)
    }

    let id: String
    let title: String
    let symbolName: String
    let destructive: Bool
    let confirmMessage: String?
    let kind: Kind

    var commandPreview: String? {
        if case let .command(executable, arguments) = kind {
            let bin = URL(fileURLWithPath: executable).lastPathComponent
            return ([bin] + arguments).joined(separator: " ")
        }
        return nil
    }
}

struct EnvItem: Identifiable, Equatable {
    let id: String
    let name: String
    var subtitle: String?
    var version: String?
    var sizeBytes: UInt64?
    var badges: [EnvBadge] = []
    var path: String?
    var homepage: URL?
    /// 用于 Homebrew 区分手动安装的包（leaves / on-request）与自动拉取的依赖
    var isManuallyInstalled: Bool = true
    var primaryAction: EnvAction?
    var secondaryAction: EnvAction?
}

struct EnvGroup: Identifiable, Equatable {
    let id: String
    let category: EnvCategory
    let title: String
    var subtitle: String?
    var versionText: String?
    var totalSizeBytes: UInt64?
    var quickActions: [EnvAction] = []
    var items: [EnvItem] = []
    var supportsManualFilter: Bool = false
}

// MARK: - 进程执行器（防止 64KB 管道死锁 + 统一 PATH + 超时保护）

enum EnvCommandRunner {
    struct Output {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let timedOut: Bool

        var succeeded: Bool { exitCode == 0 && !timedOut }
        var combined: String {
            [stdout, stderr]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
    }

    static var enrichedPath: String {
        let home = NSHomeDirectory()
        let extras = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "\(home)/.deno/bin",
            "\(home)/go/bin",
            "\(home)/.volta/bin",
            "\(home)/.fnm",
            "\(home)/.pyenv/shims",
            "\(home)/.rbenv/shims",
            "\(home)/.local/share/mise/shims",
            "\(home)/.asdf/shims",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let existing = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let parts = (extras + existing.split(separator: ":").map(String.init))
        var seen: Set<String> = []
        return parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    static func resolveExecutable(_ name: String) -> String? {
        if name.hasPrefix("/") {
            return FileManager.default.isExecutableFile(atPath: name) ? name : nil
        }
        for dir in enrichedPath.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// 同步执行外部命令（必须在后台线程调用），先读尽管道再 waitUntilExit，带超时避免僵尸进程
    static func run(_ executable: String, arguments: [String], timeout: TimeInterval = 15) -> Output {
        guard let resolved = resolveExecutable(executable) else {
            return Output(exitCode: 127, stdout: "", stderr: "未找到命令：\(executable)", timedOut: false)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = enrichedPath
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["NO_COLOR"] = "1"
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return Output(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }

        // 并发读取 stdout 与 stderr，防止任一管道超过 64KB 导致死锁
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let timedOut = group.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
            return Output(exitCode: -2, stdout: "", stderr: "命令执行超时（>\(Int(timeout))s）", timedOut: true)
        }

        process.waitUntilExit()
        return Output(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? "",
            timedOut: false
        )
    }
}

// MARK: - 纯解析函数（便于单测）

enum DevEnvParsers {
    struct BrewFormulaInfo: Equatable {
        let name: String
        let desc: String?
        let homepage: URL?
        let versions: [String]
        let outdated: Bool
        let installedOnRequest: Bool
        let runtimeDependencies: [String]
        var usedBy: [String] = []
    }

    struct BrewCaskInfo: Equatable {
        let token: String
        let displayName: String
        let desc: String?
        let homepage: URL?
        let installedVersion: String
        let outdated: Bool
    }

    struct BrewServiceInfo: Equatable {
        let name: String
        let status: String
        let user: String?
        let plistPath: String?

        var isRunning: Bool { status.lowercased() == "started" }
    }

    struct OllamaModelInfo: Equatable {
        let name: String
        let modelID: String
        let sizeBytes: UInt64?
        let modified: String
    }

    struct ColimaProfileInfo: Equatable {
        let name: String
        let status: String
        let arch: String
        let cpus: String
        let memory: String
        let disk: String
        let runtime: String

        var isRunning: Bool { status.lowercased() == "running" }
    }

    struct LaunchAgentInfo: Equatable {
        let label: String
        let plistPath: String
        let executablePath: String?
        let runAtLoad: Bool
        let isLoaded: Bool
        let isOrphan: Bool
        let isUserLevel: Bool
    }

    // MARK: Homebrew JSON v2

    private struct RawBrewInfoV2: Decodable {
        struct Formula: Decodable {
            struct InstalledEntry: Decodable {
                struct RuntimeDep: Decodable {
                    let full_name: String
                }
                let version: String
                let installed_on_request: Bool?
                let runtime_dependencies: [RuntimeDep]?
            }
            let name: String
            let desc: String?
            let homepage: String?
            let outdated: Bool?
            let installed: [InstalledEntry]?
        }

        struct Cask: Decodable {
            let token: String
            let name: [String]?
            let desc: String?
            let homepage: String?
            let version: String?
            let installed: String?
            let outdated: Bool?
        }

        let formulae: [Formula]?
        let casks: [Cask]?
    }

    static func parseBrewInfoJSON(_ data: Data) -> (formulae: [BrewFormulaInfo], casks: [BrewCaskInfo]) {
        guard let raw = try? JSONDecoder().decode(RawBrewInfoV2.self, from: data) else {
            return ([], [])
        }

        var formulae: [BrewFormulaInfo] = (raw.formulae ?? []).map { f in
            let entries = f.installed ?? []
            let versions = entries.map(\.version)
            let onRequest = entries.contains { $0.installed_on_request == true }
            let deps = Array(Set(entries.flatMap { $0.runtime_dependencies ?? [] }.map(\.full_name)))
            return BrewFormulaInfo(
                name: f.name,
                desc: f.desc,
                homepage: f.homepage.flatMap(URL.init(string:)),
                versions: versions,
                outdated: f.outdated ?? false,
                installedOnRequest: onRequest,
                runtimeDependencies: deps
            )
        }

        // 计算反向依赖：哪些其他已安装包依赖当前包
        var reverseMap: [String: [String]] = [:]
        for f in formulae {
            for dep in f.runtimeDependencies {
                reverseMap[dep, default: []].append(f.name)
            }
        }
        for idx in formulae.indices {
            formulae[idx].usedBy = (reverseMap[formulae[idx].name] ?? []).sorted()
        }

        let casks: [BrewCaskInfo] = (raw.casks ?? []).map { c in
            BrewCaskInfo(
                token: c.token,
                displayName: c.name?.first ?? c.token,
                desc: c.desc,
                homepage: c.homepage.flatMap(URL.init(string:)),
                installedVersion: c.installed ?? c.version ?? "",
                outdated: c.outdated ?? false
            )
        }

        return (formulae, casks)
    }

    static func parseBrewServices(_ output: String) -> [BrewServiceInfo] {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count > 1 else { return [] }
        return lines.dropFirst().compactMap { line in
            let cols = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 2 else { return nil }
            let name = cols[0]
            let status = cols[1]
            let user = cols.count >= 3 ? cols[2] : nil
            let file = cols.count >= 4 ? cols[3...].joined(separator: " ") : nil
            return BrewServiceInfo(name: name, status: status, user: user, plistPath: file)
        }
    }

    // MARK: npm / pnpm

    static func parseNpmGlobalJSON(_ data: Data) -> [(name: String, version: String)] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deps = json["dependencies"] as? [String: Any] else { return [] }
        return deps.compactMap { key, value -> (String, String)? in
            guard let dict = value as? [String: Any] else { return nil }
            let version = (dict["version"] as? String) ?? ""
            return (key, version)
        }
        .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    static func parsePnpmGlobalJSON(_ data: Data) -> [(name: String, version: String)] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var result: [(String, String)] = []
        for entry in list {
            if let deps = entry["dependencies"] as? [String: Any] {
                for (key, value) in deps {
                    if let dict = value as? [String: Any] {
                        result.append((key, (dict["version"] as? String) ?? ""))
                    }
                }
            }
        }
        return result.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    // MARK: Ollama

    static func parseOllamaList(_ output: String) -> [OllamaModelInfo] {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count > 1 else { return [] }
        return lines.dropFirst().compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 4 else { return nil }
            let name = parts[0]
            let id = parts[1]
            // SIZE 通常是 "6.0 GB"（两段）或 "6.0GB"（一段）
            let sizeBytes: UInt64?
            let modifiedStart: Int
            if parts.count >= 5, let parsed = parseHumanSize("\(parts[2]) \(parts[3])") {
                sizeBytes = parsed
                modifiedStart = 4
            } else {
                sizeBytes = parseHumanSize(parts[2])
                modifiedStart = 3
            }
            let modified = parts.count > modifiedStart ? parts[modifiedStart...].joined(separator: " ") : ""
            return OllamaModelInfo(name: name, modelID: id, sizeBytes: sizeBytes, modified: modified)
        }
    }

    // MARK: uv

    static func parseUvPythonList(_ output: String) -> [(name: String, path: String)] {
        var seen: Set<String> = []
        var result: [(String, String)] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let cols = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard cols.count == 2 else { continue }
            let key = cols[0]
            // 同一版本只保留主路径，避免 python3 与 python3.15 重复展示
            if seen.insert(key).inserted {
                let path = cols[1].components(separatedBy: " -> ").first ?? cols[1]
                result.append((key, path))
            }
        }
        return result
    }

    static func parseUvToolList(_ output: String) -> [(name: String, version: String)] {
        var result: [(String, String)] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            // 顶层工具行不以空格或 '-' 开头，形如 "ruff v0.8.4"
            guard !line.hasPrefix(" "), !line.hasPrefix("-") else { continue }
            let cols = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 2 else { continue }
            result.append((cols[0], cols[1]))
        }
        return result
    }

    // MARK: Colima & Docker

    static func parseColimaList(_ output: String) -> [ColimaProfileInfo] {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count > 1 else { return [] }
        return lines.dropFirst().compactMap { line in
            let cols = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 7 else { return nil }
            return ColimaProfileInfo(
                name: cols[0],
                status: cols[1],
                arch: cols[2],
                cpus: cols[3],
                memory: cols[4],
                disk: cols[5],
                runtime: cols[6]
            )
        }
    }

    static func parseDockerImages(_ output: String) -> [(repo: String, tag: String, imageID: String, sizeBytes: UInt64?)] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let cols = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 4 else { return nil }
            return (cols[0], cols[1], cols[2], parseHumanSize(cols[3]))
        }
    }

    // MARK: 体积字符串解析

    static func parseHumanSize(_ raw: String) -> UInt64? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let pattern = #"^([0-9]+(?:\.[0-9]+)?)\s*([A-Za-z]+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let numRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let number = Double(text[numRange]) else { return nil }

        let unit = text[unitRange].uppercased()
        let multiplier: Double
        switch unit {
        case "B": multiplier = 1
        case "KB", "K": multiplier = 1_000
        case "KIB": multiplier = 1_024
        case "MB", "M": multiplier = 1_000_000
        case "MIB": multiplier = 1_048_576
        case "GB", "G": multiplier = 1_000_000_000
        case "GIB": multiplier = 1_073_741_824
        case "TB", "T": multiplier = 1_000_000_000_000
        case "TIB": multiplier = 1_099_511_627_776
        default: return nil
        }
        return UInt64(number * multiplier)
    }

    // MARK: LaunchAgent Plist 解析

    static func parseLaunchAgentPlist(at url: URL, loadedLabels: Set<String>, isUserLevel: Bool) -> LaunchAgentInfo? {
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        let label = (dict["Label"] as? String) ?? url.deletingPathExtension().lastPathComponent
        let program: String? = (dict["Program"] as? String)
            ?? (dict["ProgramArguments"] as? [String])?.first
        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
        let isLoaded = loadedLabels.contains(label)
        let isOrphan: Bool
        if let program, program.hasPrefix("/") {
            isOrphan = !FileManager.default.fileExists(atPath: program)
        } else {
            isOrphan = false
        }
        return LaunchAgentInfo(
            label: label,
            plistPath: url.path,
            executablePath: program,
            runAtLoad: runAtLoad,
            isLoaded: isLoaded,
            isOrphan: isOrphan,
            isUserLevel: isUserLevel
        )
    }
}

// MARK: - 各环境扫描实现（后台调用）

private enum DevEnvScanner {
    static func scanAll() -> [EnvGroup] {
        var groups: [EnvGroup] = []
        groups.append(contentsOf: scanHomebrew())
        groups.append(contentsOf: scanNode())
        groups.append(contentsOf: scanPython())
        groups.append(contentsOf: scanAI())
        groups.append(contentsOf: scanContainers())
        groups.append(contentsOf: scanMobileAndAppleDev())
        groups.append(contentsOf: scanOtherLanguages())
        groups.append(contentsOf: scanLaunchAgents())
        return groups
    }

    static func scan(category: EnvCategory) -> [EnvGroup] {
        switch category {
        case .homebrew: return scanHomebrew()
        case .node: return scanNode()
        case .python: return scanPython()
        case .ai: return scanAI()
        case .containers: return scanContainers()
        case .mobile: return scanMobileAndAppleDev()
        case .languages: return scanOtherLanguages()
        case .launchAgents: return scanLaunchAgents()
        }
    }

    // MARK: 1. Homebrew

    private static func scanHomebrew() -> [EnvGroup] {
        guard let brewBin = EnvCommandRunner.resolveExecutable("brew") else { return [] }
        let prefix = brewBin.hasPrefix("/opt/homebrew") ? "/opt/homebrew" : "/usr/local"
        let home = NSHomeDirectory()
        let cachePath = "\(home)/Library/Caches/Homebrew"
        let cacheSize = FileManager.default.fileExists(atPath: cachePath) ? DiskScan.directorySize(atPath: cachePath) : 0

        let infoOut = EnvCommandRunner.run(brewBin, arguments: ["info", "--installed", "--json=v2"], timeout: 15)
        let parsed = DevEnvParsers.parseBrewInfoJSON(Data(infoOut.stdout.utf8))
        let servicesOut = EnvCommandRunner.run(brewBin, arguments: ["services", "list"], timeout: 10)
        let services = DevEnvParsers.parseBrewServices(servicesOut.stdout)

        let manualCount = parsed.formulae.filter(\.installedOnRequest).count
        let multiVersionCount = parsed.formulae.filter { $0.versions.count > 1 }.count
        let outdatedCount = parsed.formulae.filter(\.outdated).count + parsed.casks.filter(\.outdated).count

        var groups: [EnvGroup] = []

        // Formulae 组
        let formulaItems: [EnvItem] = parsed.formulae.map { f in
            var badges: [EnvBadge] = []
            if f.installedOnRequest {
                badges.append(.init(text: "手动安装", tone: .accent))
            } else {
                badges.append(.init(text: "依赖", tone: .neutral))
            }
            if f.outdated {
                badges.append(.init(text: "有更新", tone: .warning))
            }
            if f.versions.count > 1 {
                badges.append(.init(text: "旧版本 ×\(f.versions.count - 1)", tone: .warning))
            }
            if !f.usedBy.isEmpty {
                badges.append(.init(text: "被 \(f.usedBy.count) 个依赖", tone: .neutral))
            }

            let depWarning = f.usedBy.isEmpty
                ? "执行 brew uninstall \(f.name) 卸载该命令行包。"
                : "警告：\(f.name) 正被 \(f.usedBy.prefix(4).joined(separator: "、")) 等 \(f.usedBy.count) 个包依赖，强行卸载可能影响它们；将执行 brew uninstall \(f.name)。"

            let cellarPath = "\(prefix)/Cellar/\(f.name)"
            let upgradeAction: EnvAction? = f.outdated ? EnvAction(
                id: "brew_upgrade_\(f.name)",
                title: "更新",
                symbolName: "arrow.up.circle",
                destructive: false,
                confirmMessage: "执行 brew upgrade \(f.name) 更新到最新版本。",
                kind: .command(executable: brewBin, arguments: ["upgrade", f.name])
            ) : nil

            return EnvItem(
                id: "brew_formula_\(f.name)",
                name: f.name,
                subtitle: f.desc,
                version: f.versions.last,
                sizeBytes: nil,
                badges: badges,
                path: FileManager.default.fileExists(atPath: cellarPath) ? cellarPath : nil,
                homepage: f.homepage,
                isManuallyInstalled: f.installedOnRequest,
                primaryAction: EnvAction(
                    id: "brew_uninstall_\(f.name)",
                    title: "卸载",
                    symbolName: "trash",
                    destructive: true,
                    confirmMessage: depWarning,
                    kind: .command(executable: brewBin, arguments: ["uninstall", f.name])
                ),
                secondaryAction: upgradeAction
            )
        }
        .sorted {
            if $0.isManuallyInstalled != $1.isManuallyInstalled {
                return $0.isManuallyInstalled
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        var brewQuickActions: [EnvAction] = [
            EnvAction(
                id: "brew_cleanup",
                title: "清理缓存与旧版本",
                symbolName: "sparkles",
                destructive: false,
                confirmMessage: "执行 brew cleanup --prune=all，清理下载缓存（约 \(ByteFormatter.string(cacheSize))）与 \(multiVersionCount) 个包的旧版本残留。",
                kind: .command(executable: brewBin, arguments: ["cleanup", "--prune=all"])
            ),
            EnvAction(
                id: "brew_autoremove",
                title: "清理无用依赖",
                symbolName: "leaf",
                destructive: false,
                confirmMessage: "执行 brew autoremove，自动卸载不再被任何包依赖的孤立 Formulae。",
                kind: .command(executable: brewBin, arguments: ["autoremove"])
            ),
        ]
        if outdatedCount > 0 {
            brewQuickActions.append(EnvAction(
                id: "brew_upgrade_all",
                title: "更新全部 (\(outdatedCount))",
                symbolName: "arrow.up.circle",
                destructive: false,
                confirmMessage: "执行 brew upgrade 更新所有已过时的 Homebrew 包（可能耗时数分钟）。",
                kind: .command(executable: brewBin, arguments: ["upgrade"])
            ))
        }

        groups.append(EnvGroup(
            id: "brew_formulae",
            category: .homebrew,
            title: "Homebrew Formulae（命令行包）",
            subtitle: "共 \(parsed.formulae.count) 个（手动安装 \(manualCount) 个）· 下载缓存 \(ByteFormatter.string(cacheSize))",
            versionText: prefix,
            totalSizeBytes: cacheSize > 0 ? cacheSize : nil,
            quickActions: brewQuickActions,
            items: formulaItems,
            supportsManualFilter: true
        ))

        // Casks 组
        if !parsed.casks.isEmpty {
            let caskItems: [EnvItem] = parsed.casks.map { c in
                var badges: [EnvBadge] = [.init(text: "Cask", tone: .accent)]
                if c.outdated { badges.append(.init(text: "有更新", tone: .warning)) }
                let caskPath = "\(prefix)/Caskroom/\(c.token)"
                return EnvItem(
                    id: "brew_cask_\(c.token)",
                    name: c.displayName == c.token ? c.token : "\(c.displayName) (\(c.token))",
                    subtitle: c.desc,
                    version: c.installedVersion,
                    sizeBytes: FileManager.default.fileExists(atPath: caskPath) ? DiskScan.directorySize(atPath: caskPath) : nil,
                    badges: badges,
                    path: FileManager.default.fileExists(atPath: caskPath) ? caskPath : nil,
                    homepage: c.homepage,
                    isManuallyInstalled: true,
                    primaryAction: EnvAction(
                        id: "brew_uninstall_cask_\(c.token)",
                        title: "卸载",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "执行 brew uninstall --cask \(c.token) 卸载该 Cask 软件。",
                        kind: .command(executable: brewBin, arguments: ["uninstall", "--cask", c.token])
                    )
                )
            }
            groups.append(EnvGroup(
                id: "brew_casks",
                category: .homebrew,
                title: "Homebrew Casks（桌面与 SDK）",
                subtitle: "共 \(caskItems.count) 个 Cask",
                items: caskItems
            ))
        }

        // Services 组
        if !services.isEmpty {
            let serviceItems: [EnvItem] = services.map { s in
                let badge = EnvBadge(
                    text: s.isRunning ? "运行中" : (s.status == "none" ? "未运行" : s.status),
                    tone: s.isRunning ? .healthy : .neutral
                )
                let toggleAction: EnvAction = s.isRunning
                    ? EnvAction(
                        id: "brew_svc_stop_\(s.name)",
                        title: "停止",
                        symbolName: "stop.circle",
                        destructive: false,
                        confirmMessage: "执行 brew services stop \(s.name) 停止该后台服务。",
                        kind: .command(executable: brewBin, arguments: ["services", "stop", s.name])
                    )
                    : EnvAction(
                        id: "brew_svc_start_\(s.name)",
                        title: "启动",
                        symbolName: "play.circle",
                        destructive: false,
                        confirmMessage: nil,
                        kind: .command(executable: brewBin, arguments: ["services", "start", s.name])
                    )
                let restartAction: EnvAction? = s.isRunning ? EnvAction(
                    id: "brew_svc_restart_\(s.name)",
                    title: "重启",
                    symbolName: "arrow.clockwise",
                    destructive: false,
                    confirmMessage: nil,
                    kind: .command(executable: brewBin, arguments: ["services", "restart", s.name])
                ) : nil

                return EnvItem(
                    id: "brew_service_\(s.name)",
                    name: s.name,
                    subtitle: s.plistPath ?? "Homebrew 后台服务",
                    badges: [badge],
                    path: s.plistPath.map { ($0 as NSString).expandingTildeInPath },
                    primaryAction: toggleAction,
                    secondaryAction: restartAction
                )
            }
            let runningCount = services.filter(\.isRunning).count
            groups.append(EnvGroup(
                id: "brew_services",
                category: .homebrew,
                title: "Homebrew Services（后台服务）",
                subtitle: "\(runningCount) 个运行中 / 共 \(services.count) 个",
                items: serviceItems
            ))
        }

        return groups
    }

    // MARK: 2. Node / JS 生态

    private static func scanNode() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        // 运行时与版本管理器
        var runtimeItems: [EnvItem] = []
        for (cmd, label) in [("node", "Node.js"), ("npm", "npm"), ("pnpm", "pnpm"), ("yarn", "Yarn"), ("bun", "Bun"), ("deno", "Deno")] {
            if let bin = EnvCommandRunner.resolveExecutable(cmd) {
                let ver = EnvCommandRunner.run(bin, arguments: ["--version"], timeout: 4).stdout
                    .split(whereSeparator: \.isNewline).first.map(String.init)
                runtimeItems.append(EnvItem(
                    id: "js_rt_\(cmd)",
                    name: label,
                    subtitle: bin,
                    version: ver,
                    badges: [.init(text: "已安装", tone: .healthy)],
                    path: bin
                ))
            }
        }

        // nvm / fnm / volta 多版本扫描
        let versionManagerDirs: [(name: String, dir: String)] = [
            ("nvm", "\(home)/.nvm/versions/node"),
            ("fnm", "\(home)/.local/share/fnm/node-versions"),
            ("fnm", "\(home)/.fnm/node-versions"),
            ("volta", "\(home)/.volta/tools/image/node"),
        ]
        for (mgr, dir) in versionManagerDirs {
            guard let versions = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for ver in versions where !ver.hasPrefix(".") {
                let fullPath = "\(dir)/\(ver)"
                let size = DiskScan.directorySize(atPath: fullPath)
                runtimeItems.append(EnvItem(
                    id: "js_vm_\(mgr)_\(ver)",
                    name: "Node \(ver)",
                    subtitle: "\(mgr) 管理的版本 · \(fullPath)",
                    version: ver,
                    sizeBytes: size,
                    badges: [.init(text: mgr, tone: .accent)],
                    path: fullPath,
                    primaryAction: EnvAction(
                        id: "trash_node_\(mgr)_\(ver)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将 \(mgr) 中的 Node \(ver)（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: fullPath)
                    )
                ))
            }
        }

        if !runtimeItems.isEmpty {
            groups.append(EnvGroup(
                id: "node_runtimes",
                category: .node,
                title: "Node / JS 运行时与版本管理",
                subtitle: "检测到 \(runtimeItems.count) 项运行时/工具",
                items: runtimeItems
            ))
        }

        // npm 全局包
        if let npmBin = EnvCommandRunner.resolveExecutable("npm") {
            let out = EnvCommandRunner.run(npmBin, arguments: ["list", "-g", "--depth=0", "--json"], timeout: 10)
            let pkgs = DevEnvParsers.parseNpmGlobalJSON(Data(out.stdout.utf8))
            if !pkgs.isEmpty {
                let protected: Set<String> = ["npm", "corepack"]
                let items = pkgs.map { pkg -> EnvItem in
                    let isCore = protected.contains(pkg.name)
                    return EnvItem(
                        id: "npm_global_\(pkg.name)",
                        name: pkg.name,
                        subtitle: isCore ? "npm 内置核心包" : "npm 全局 CLI 包",
                        version: pkg.version,
                        badges: [isCore ? .init(text: "核心", tone: .neutral) : .init(text: "全局包", tone: .accent)],
                        primaryAction: isCore ? nil : EnvAction(
                            id: "npm_rm_\(pkg.name)",
                            title: "卸载",
                            symbolName: "trash",
                            destructive: true,
                            confirmMessage: "执行 npm uninstall -g \(pkg.name) 卸载该全局包。",
                            kind: .command(executable: npmBin, arguments: ["uninstall", "-g", pkg.name])
                        )
                    )
                }
                groups.append(EnvGroup(
                    id: "npm_global",
                    category: .node,
                    title: "npm 全局包",
                    subtitle: "共 \(items.count) 个全局 CLI",
                    items: items
                ))
            }
        }

        // pnpm 全局包
        if let pnpmBin = EnvCommandRunner.resolveExecutable("pnpm") {
            let out = EnvCommandRunner.run(pnpmBin, arguments: ["list", "-g", "--depth=0", "--json"], timeout: 8)
            let pkgs = DevEnvParsers.parsePnpmGlobalJSON(Data(out.stdout.utf8))
            if !pkgs.isEmpty {
                let items = pkgs.map { pkg in
                    EnvItem(
                        id: "pnpm_global_\(pkg.name)",
                        name: pkg.name,
                        subtitle: "pnpm 全局 CLI 包",
                        version: pkg.version,
                        badges: [.init(text: "pnpm", tone: .accent)],
                        primaryAction: EnvAction(
                            id: "pnpm_rm_\(pkg.name)",
                            title: "卸载",
                            symbolName: "trash",
                            destructive: true,
                            confirmMessage: "执行 pnpm remove -g \(pkg.name) 卸载该全局包。",
                            kind: .command(executable: pnpmBin, arguments: ["remove", "-g", pkg.name])
                        )
                    )
                }
                groups.append(EnvGroup(
                    id: "pnpm_global",
                    category: .node,
                    title: "pnpm 全局包",
                    subtitle: "共 \(items.count) 个全局 CLI",
                    items: items
                ))
            }
        }

        // JS 缓存目录
        let jsCaches: [(String, String)] = [
            ("pnpm Store / 缓存", "\(home)/Library/Caches/pnpm"),
            ("pnpm Store (~/.pnpm-store)", "\(home)/.pnpm-store"),
            ("npm 缓存", "\(home)/.npm/_cacache"),
            ("Yarn 缓存", "\(home)/Library/Caches/Yarn"),
            ("Bun 缓存", "\(home)/.bun/install/cache"),
            ("Node 编译缓存", "\(home)/.cache/node"),
            ("Prisma 引擎缓存", "\(home)/.cache/prisma"),
        ]
        let cacheItems = buildCacheItems(jsCaches, idPrefix: "js_cache")
        if !cacheItems.isEmpty {
            let total = cacheItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "node_caches",
                category: .node,
                title: "Node / 包管理器缓存",
                subtitle: "合计 \(ByteFormatter.string(total))，清理后移入废纸篓",
                totalSizeBytes: total,
                items: cacheItems
            ))
        }

        return groups
    }

    // MARK: 3. Python 生态

    private static func scanPython() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        var runtimeItems: [EnvItem] = []
        var quickActions: [EnvAction] = []

        if let uvBin = EnvCommandRunner.resolveExecutable("uv") {
            let uvVer = EnvCommandRunner.run(uvBin, arguments: ["--version"], timeout: 4).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pyListOut = EnvCommandRunner.run(uvBin, arguments: ["python", "list", "--only-installed"], timeout: 8)
            let pythons = DevEnvParsers.parseUvPythonList(pyListOut.stdout)
            for py in pythons {
                runtimeItems.append(EnvItem(
                    id: "uv_py_\(py.name)",
                    name: py.name,
                    subtitle: py.path,
                    badges: [.init(text: "uv 发现", tone: .accent)],
                    path: py.path
                ))
            }
            quickActions.append(EnvAction(
                id: "uv_cache_clean",
                title: "清理 uv 缓存",
                symbolName: "sparkles",
                destructive: false,
                confirmMessage: "执行 uv cache clean 清理 uv 下载和构建缓存。",
                kind: .command(executable: uvBin, arguments: ["cache", "clean"])
            ))

            // uv tool 全局工具
            let toolOut = EnvCommandRunner.run(uvBin, arguments: ["tool", "list"], timeout: 6)
            let tools = DevEnvParsers.parseUvToolList(toolOut.stdout)
            if !tools.isEmpty {
                let toolItems = tools.map { t in
                    EnvItem(
                        id: "uv_tool_\(t.name)",
                        name: t.name,
                        subtitle: "uv 全局 Python 工具",
                        version: t.version,
                        badges: [.init(text: "uv tool", tone: .accent)],
                        primaryAction: EnvAction(
                            id: "uv_tool_rm_\(t.name)",
                            title: "卸载",
                            symbolName: "trash",
                            destructive: true,
                            confirmMessage: "执行 uv tool uninstall \(t.name) 卸载该工具。",
                            kind: .command(executable: uvBin, arguments: ["tool", "uninstall", t.name])
                        )
                    )
                }
                groups.append(EnvGroup(
                    id: "uv_tools",
                    category: .python,
                    title: "uv 全局工具",
                    subtitle: "uv \(uvVer) · 共 \(toolItems.count) 个工具",
                    items: toolItems
                ))
            }
        } else if let pyBin = EnvCommandRunner.resolveExecutable("python3") {
            let ver = EnvCommandRunner.run(pyBin, arguments: ["--version"], timeout: 4).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            runtimeItems.append(EnvItem(
                id: "sys_python3",
                name: "Python 3",
                subtitle: pyBin,
                version: ver,
                badges: [.init(text: "已安装", tone: .healthy)],
                path: pyBin
            ))
        }

        // pyenv / conda / 独立虚拟环境扫描
        let envDirs: [(manager: String, dir: String)] = [
            ("pyenv", "\(home)/.pyenv/versions"),
            ("conda", "\(home)/miniconda3/envs"),
            ("conda", "\(home)/anaconda3/envs"),
            ("conda", "\(home)/.conda/envs"),
            ("virtualenv", "\(home)/.virtualenvs"),
        ]
        var venvItems: [EnvItem] = []
        for (mgr, dir) in envDirs {
            guard let children = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for child in children where !child.hasPrefix(".") {
                let full = "\(dir)/\(child)"
                let size = DiskScan.directorySize(atPath: full)
                venvItems.append(EnvItem(
                    id: "py_env_\(mgr)_\(child)",
                    name: child,
                    subtitle: "\(mgr) 环境 · \(full)",
                    sizeBytes: size,
                    badges: [.init(text: mgr, tone: .accent)],
                    path: full,
                    primaryAction: EnvAction(
                        id: "trash_pyenv_\(mgr)_\(child)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将 \(mgr) 环境「\(child)」（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: full)
                    )
                ))
            }
        }

        // 主目录下形如 ~/.venv* 的虚拟环境
        if let homeEntries = try? fm.contentsOfDirectory(atPath: home) {
            for entry in homeEntries where entry.hasPrefix(".venv") {
                let full = "\(home)/\(entry)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }
                let size = DiskScan.directorySize(atPath: full)
                venvItems.append(EnvItem(
                    id: "home_venv_\(entry)",
                    name: entry,
                    subtitle: "主目录虚拟环境 · \(full)",
                    sizeBytes: size,
                    badges: [.init(text: "venv", tone: .accent)],
                    path: full,
                    primaryAction: EnvAction(
                        id: "trash_venv_\(entry)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将虚拟环境「\(entry)」（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: full)
                    )
                ))
            }
        }

        if !runtimeItems.isEmpty {
            groups.insert(EnvGroup(
                id: "python_runtimes",
                category: .python,
                title: "Python 解释器",
                subtitle: "检测到 \(runtimeItems.count) 个 Python 运行时",
                quickActions: quickActions,
                items: runtimeItems
            ), at: 0)
        }

        if !venvItems.isEmpty {
            let total = venvItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "python_venvs",
                category: .python,
                title: "Python 虚拟环境",
                subtitle: "共 \(venvItems.count) 个 · \(ByteFormatter.string(total))",
                totalSizeBytes: total,
                items: venvItems
            ))
        }

        let pyCaches: [(String, String)] = [
            ("pip 缓存", "\(home)/Library/Caches/pip"),
            ("uv 缓存", "\(home)/.cache/uv"),
            ("Poetry 缓存", "\(home)/Library/Caches/pypoetry"),
        ]
        let cacheItems = buildCacheItems(pyCaches, idPrefix: "py_cache")
        if !cacheItems.isEmpty {
            let total = cacheItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "python_caches",
                category: .python,
                title: "Python 包缓存",
                subtitle: "合计 \(ByteFormatter.string(total))",
                totalSizeBytes: total,
                items: cacheItems
            ))
        }

        return groups
    }

    // MARK: 4. AI / 本地模型与运行时

    private static func scanAI() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        // Ollama 本地大模型
        if let ollamaBin = EnvCommandRunner.resolveExecutable("ollama") {
            let out = EnvCommandRunner.run(ollamaBin, arguments: ["list"], timeout: 8)
            let models = DevEnvParsers.parseOllamaList(out.stdout)
            let ollamaDir = "\(home)/.ollama"
            let dirSize = fm.fileExists(atPath: ollamaDir) ? DiskScan.directorySize(atPath: ollamaDir) : 0
            let items: [EnvItem] = models.map { m in
                EnvItem(
                    id: "ollama_\(m.name)",
                    name: m.name,
                    subtitle: "ID: \(m.modelID) · 更新于 \(m.modified)",
                    sizeBytes: m.sizeBytes,
                    badges: [.init(text: "Ollama 模型", tone: .accent)],
                    path: ollamaDir,
                    primaryAction: EnvAction(
                        id: "ollama_rm_\(m.name)",
                        title: "删除模型",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "执行 ollama rm \(m.name) 删除该本地大模型（释放约 \(m.sizeBytes.map(ByteFormatter.string) ?? "未知")）。",
                        kind: .command(executable: ollamaBin, arguments: ["rm", m.name])
                    )
                )
            }
            if !items.isEmpty || dirSize > 0 {
                groups.append(EnvGroup(
                    id: "ai_ollama",
                    category: .ai,
                    title: "Ollama 本地大模型",
                    subtitle: items.isEmpty ? "已安装 Ollama（服务未启动或暂无模型）" : "\(items.count) 个模型 · 目录占用 \(ByteFormatter.string(dirSize))",
                    totalSizeBytes: dirSize > 0 ? dirSize : nil,
                    items: items
                ))
            }
        }

        // HuggingFace 模型缓存
        let hfHub = "\(home)/.cache/huggingface/hub"
        if let entries = try? fm.contentsOfDirectory(atPath: hfHub) {
            let modelDirs = entries.filter { $0.hasPrefix("models--") || $0.hasPrefix("datasets--") }
            let items: [EnvItem] = modelDirs.map { entry in
                let full = "\(hfHub)/\(entry)"
                let size = DiskScan.directorySize(atPath: full)
                let cleanName = entry
                    .replacingOccurrences(of: "models--", with: "")
                    .replacingOccurrences(of: "datasets--", with: "[数据集] ")
                    .replacingOccurrences(of: "--", with: "/")
                return EnvItem(
                    id: "hf_\(entry)",
                    name: cleanName,
                    subtitle: full,
                    sizeBytes: size,
                    badges: [.init(text: "HuggingFace", tone: .accent)],
                    path: full,
                    primaryAction: EnvAction(
                        id: "trash_hf_\(entry)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将 HuggingFace 缓存「\(cleanName)」（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: full)
                    )
                )
            }
            .sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }

            if !items.isEmpty {
                let total = items.compactMap(\.sizeBytes).reduce(0, +)
                groups.append(EnvGroup(
                    id: "ai_huggingface",
                    category: .ai,
                    title: "HuggingFace 模型缓存",
                    subtitle: "\(items.count) 个缓存模型 · \(ByteFormatter.string(total))",
                    totalSizeBytes: total,
                    items: items
                ))
            }
        }

        // AI Agent 运行时缓存（如 ~/.cache/codex-runtimes, LM Studio）
        let extraAICaches: [(String, String)] = [
            ("Codex 运行时缓存", "\(home)/.cache/codex-runtimes"),
            ("LM Studio 模型", "\(home)/.lmstudio/models"),
            ("LM Studio 缓存", "\(home)/.cache/lm-studio"),
        ]
        var runtimeCacheItems: [EnvItem] = []
        for (title, path) in extraAICaches where fm.fileExists(atPath: path) {
            let size = DiskScan.directorySize(atPath: path)
            guard size > 0 else { continue }
            runtimeCacheItems.append(EnvItem(
                id: "ai_cache_\(path)",
                name: title,
                subtitle: path,
                sizeBytes: size,
                badges: [.init(text: "AI 缓存", tone: .warning)],
                path: path,
                primaryAction: EnvAction(
                    id: "trash_ai_\(path)",
                    title: "移入废纸篓",
                    symbolName: "trash",
                    destructive: true,
                    confirmMessage: "将「\(title)」（\(ByteFormatter.string(size))）移入废纸篓，下次使用对应工具时会按需重新下载。",
                    kind: .trashPath(path: path)
                )
            ))
        }
        if !runtimeCacheItems.isEmpty {
            let total = runtimeCacheItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "ai_runtimes",
                category: .ai,
                title: "AI 工具运行时与缓存",
                subtitle: "合计 \(ByteFormatter.string(total))",
                totalSizeBytes: total,
                items: runtimeCacheItems
            ))
        }

        return groups
    }

    // MARK: 5. 容器与虚拟化（Colima / Docker / OrbStack）

    private static func scanContainers() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        // Colima
        if let colimaBin = EnvCommandRunner.resolveExecutable("colima") {
            let out = EnvCommandRunner.run(colimaBin, arguments: ["list"], timeout: 8)
            let profiles = DevEnvParsers.parseColimaList(out.stdout)
            let colimaDir = "\(home)/.colima"
            let colimaCache = "\(home)/Library/Caches/colima"
            let dataSize = fm.fileExists(atPath: colimaDir) ? DiskScan.directorySize(atPath: colimaDir) : 0
            let cacheSize = fm.fileExists(atPath: colimaCache) ? DiskScan.directorySize(atPath: colimaCache) : 0

            let items: [EnvItem] = profiles.map { p in
                let action: EnvAction = p.isRunning
                    ? EnvAction(
                        id: "colima_stop_\(p.name)",
                        title: "停止",
                        symbolName: "stop.circle",
                        destructive: false,
                        confirmMessage: "执行 colima stop --profile \(p.name) 停止该容器虚拟机。",
                        kind: .command(executable: colimaBin, arguments: ["stop", "--profile", p.name])
                    )
                    : EnvAction(
                        id: "colima_start_\(p.name)",
                        title: "启动",
                        symbolName: "play.circle",
                        destructive: false,
                        confirmMessage: nil,
                        kind: .command(executable: colimaBin, arguments: ["start", "--profile", p.name])
                    )
                return EnvItem(
                    id: "colima_\(p.name)",
                    name: "Colima: \(p.name)",
                    subtitle: "\(p.arch) · \(p.cpus)核 / \(p.memory) / 磁盘 \(p.disk) · \(p.runtime)",
                    sizeBytes: p.name == "default" && dataSize > 0 ? dataSize : nil,
                    badges: [.init(text: p.isRunning ? "运行中" : "已停止", tone: p.isRunning ? .healthy : .neutral)],
                    path: colimaDir,
                    primaryAction: action
                )
            }
            var quickActions: [EnvAction] = []
            if cacheSize > 0 {
                quickActions.append(EnvAction(
                    id: "trash_colima_cache",
                    title: "清理缓存 (\(ByteFormatter.string(cacheSize)))",
                    symbolName: "sparkles",
                    destructive: false,
                    confirmMessage: "将 Colima 镜像下载缓存（\(ByteFormatter.string(cacheSize))）移入废纸篓。",
                    kind: .trashPath(path: colimaCache)
                ))
            }
            groups.append(EnvGroup(
                id: "containers_colima",
                category: .containers,
                title: "Colima 容器虚拟机",
                subtitle: "数据目录 \(ByteFormatter.string(dataSize)) · 缓存 \(ByteFormatter.string(cacheSize))",
                totalSizeBytes: dataSize + cacheSize,
                quickActions: quickActions,
                items: items
            ))
        }

        // Docker CLI & 镜像
        if let dockerBin = EnvCommandRunner.resolveExecutable("docker") {
            let imgOut = EnvCommandRunner.run(
                dockerBin,
                arguments: ["images", "--format", "{{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.Size}}"],
                timeout: 4
            )
            if imgOut.succeeded {
                let images = DevEnvParsers.parseDockerImages(imgOut.stdout)
                let items = images.map { img in
                    let ref = img.tag == "<none>" ? img.imageID : "\(img.repo):\(img.tag)"
                    return EnvItem(
                        id: "docker_img_\(img.imageID)_\(img.tag)",
                        name: ref,
                        subtitle: "镜像 ID: \(img.imageID)",
                        sizeBytes: img.sizeBytes,
                        badges: [img.tag == "<none>" ? .init(text: "悬空镜像", tone: .warning) : .init(text: "镜像", tone: .accent)],
                        primaryAction: EnvAction(
                            id: "docker_rmi_\(img.imageID)",
                            title: "删除",
                            symbolName: "trash",
                            destructive: true,
                            confirmMessage: "执行 docker rmi \(img.imageID) 删除该镜像。",
                            kind: .command(executable: dockerBin, arguments: ["rmi", img.imageID])
                        )
                    )
                }
                let total = items.compactMap(\.sizeBytes).reduce(0, +)
                groups.append(EnvGroup(
                    id: "containers_docker",
                    category: .containers,
                    title: "Docker 镜像",
                    subtitle: items.isEmpty ? "Docker 引擎运行中，暂无本地镜像" : "共 \(items.count) 个镜像 · \(ByteFormatter.string(total))",
                    totalSizeBytes: total > 0 ? total : nil,
                    quickActions: [
                        EnvAction(
                            id: "docker_prune",
                            title: "清理无用镜像与缓存",
                            symbolName: "sparkles",
                            destructive: true,
                            confirmMessage: "执行 docker system prune -f，清理已停止容器、悬空镜像与无用网络。",
                            kind: .command(executable: dockerBin, arguments: ["system", "prune", "-f"])
                        ),
                    ],
                    items: items
                ))
            } else {
                groups.append(EnvGroup(
                    id: "containers_docker_stopped",
                    category: .containers,
                    title: "Docker CLI",
                    subtitle: "已安装 docker，但当前引擎未启动（启动 Colima / Docker Desktop / OrbStack 后可查看镜像）",
                    items: [
                        EnvItem(
                            id: "docker_cli_info",
                            name: "Docker CLI",
                            subtitle: dockerBin,
                            badges: [.init(text: "引擎未运行", tone: .neutral)],
                            path: dockerBin
                        ),
                    ]
                ))
            }
        }

        // OrbStack
        let orbDir = "\(home)/.orbstack"
        if fm.fileExists(atPath: orbDir) {
            let size = DiskScan.directorySize(atPath: orbDir)
            groups.append(EnvGroup(
                id: "containers_orbstack",
                category: .containers,
                title: "OrbStack",
                subtitle: "数据目录占用 \(ByteFormatter.string(size))",
                totalSizeBytes: size,
                items: [
                    EnvItem(
                        id: "orbstack_data",
                        name: "OrbStack 数据目录",
                        subtitle: orbDir,
                        sizeBytes: size,
                        badges: [.init(text: "已安装", tone: .healthy)],
                        path: orbDir
                    ),
                ]
            ))
        }

        return groups
    }

    // MARK: 6. Xcode / Flutter / 移动端开发

    private static func scanMobileAndAppleDev() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        // Flutter & Dart
        var flutterItems: [EnvItem] = []
        var flutterActions: [EnvAction] = []
        if let dartBin = EnvCommandRunner.resolveExecutable("dart") {
            let ver = EnvCommandRunner.run(dartBin, arguments: ["--version"], timeout: 5).combined
            flutterItems.append(EnvItem(
                id: "dart_sdk",
                name: "Dart SDK",
                subtitle: dartBin,
                version: ver.replacingOccurrences(of: "Dart SDK version: ", with: "").split(separator: " ").first.map(String.init),
                badges: [.init(text: "已安装", tone: .healthy)],
                path: dartBin
            ))
        }
        if let flutterBin = EnvCommandRunner.resolveExecutable("flutter") {
            flutterItems.append(EnvItem(
                id: "flutter_sdk",
                name: "Flutter SDK",
                subtitle: flutterBin,
                badges: [.init(text: "已安装", tone: .healthy)],
                path: flutterBin
            ))
        }
        let pubCache = "\(home)/.pub-cache"
        var pubSize: UInt64 = 0
        if fm.fileExists(atPath: pubCache) {
            pubSize = DiskScan.directorySize(atPath: pubCache)
            flutterItems.append(EnvItem(
                id: "dart_pub_cache",
                name: "Pub 依赖缓存 (~/.pub-cache)",
                subtitle: pubCache,
                sizeBytes: pubSize,
                badges: [.init(text: "缓存", tone: .neutral)],
                path: pubCache,
                primaryAction: EnvAction(
                    id: "trash_pub_cache",
                    title: "移入废纸篓",
                    symbolName: "trash",
                    destructive: false,
                    confirmMessage: "将 ~/.pub-cache（\(ByteFormatter.string(pubSize))）移入废纸篓，之后 flutter/dart pub get 会自动重新拉取。",
                    kind: .trashPath(path: pubCache)
                )
            ))
        }
        if !flutterItems.isEmpty {
            if let dartBin = EnvCommandRunner.resolveExecutable("dart"), pubSize > 0 {
                flutterActions.append(EnvAction(
                    id: "dart_pub_clean",
                    title: "清理 Pub 缓存",
                    symbolName: "sparkles",
                    destructive: false,
                    confirmMessage: "执行 dart pub cache clean -f 清理 Pub 依赖缓存。",
                    kind: .command(executable: dartBin, arguments: ["pub", "cache", "clean", "-f"])
                ))
            }
            groups.append(EnvGroup(
                id: "mobile_flutter",
                category: .mobile,
                title: "Flutter & Dart",
                subtitle: pubSize > 0 ? "Pub 缓存占用 \(ByteFormatter.string(pubSize))" : "已检测到 Flutter / Dart SDK",
                totalSizeBytes: pubSize > 0 ? pubSize : nil,
                quickActions: flutterActions,
                items: flutterItems
            ))
        }

        // Xcode & 模拟器缓存
        let xcodePaths: [(String, String)] = [
            ("Xcode DerivedData（编译缓存）", "\(home)/Library/Developer/Xcode/DerivedData"),
            ("Xcode Archives（打包归档）", "\(home)/Library/Developer/Xcode/Archives"),
            ("iOS DeviceSupport（真机符号）", "\(home)/Library/Developer/Xcode/iOS DeviceSupport"),
            ("CoreSimulator 缓存", "\(home)/Library/Developer/CoreSimulator/Caches"),
            ("CocoaPods 缓存", "\(home)/Library/Caches/CocoaPods"),
        ]
        let xcodeItems = buildCacheItems(xcodePaths, idPrefix: "xcode")
        if !xcodeItems.isEmpty || EnvCommandRunner.resolveExecutable("xcodebuild") != nil {
            let total = xcodeItems.compactMap(\.sizeBytes).reduce(0, +)
            var actions: [EnvAction] = []
            if let xcrunBin = EnvCommandRunner.resolveExecutable("xcrun") {
                actions.append(EnvAction(
                    id: "simctl_delete_unavailable",
                    title: "清理不可用模拟器",
                    symbolName: "sparkles",
                    destructive: false,
                    confirmMessage: "执行 xcrun simctl delete unavailable，删除不再受当前 Xcode 支持的旧模拟器设备。",
                    kind: .command(executable: xcrunBin, arguments: ["simctl", "delete", "unavailable"])
                ))
            }
            groups.append(EnvGroup(
                id: "mobile_xcode",
                category: .mobile,
                title: "Xcode 与 iOS 开发缓存",
                subtitle: total > 0 ? "可清理缓存 \(ByteFormatter.string(total))" : "已安装 Xcode 工具链",
                totalSizeBytes: total > 0 ? total : nil,
                quickActions: actions,
                items: xcodeItems
            ))
        }

        return groups
    }

    // MARK: 7. 其他语言（Rust / Go / Java / Ruby / Mise / Asdf）

    private static func scanOtherLanguages() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var groups: [EnvGroup] = []

        // Rust
        if let cargoBin = EnvCommandRunner.resolveExecutable("cargo") {
            var items: [EnvItem] = []
            let ver = EnvCommandRunner.run(cargoBin, arguments: ["--version"], timeout: 4).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(EnvItem(id: "rust_cargo", name: "Cargo / Rust", subtitle: cargoBin, version: ver, badges: [.init(text: "已安装", tone: .healthy)], path: cargoBin))
            items.append(contentsOf: buildCacheItems([
                ("Cargo Registry 缓存", "\(home)/.cargo/registry"),
                ("Cargo Git 缓存", "\(home)/.cargo/git"),
            ], idPrefix: "rust"))
            let total = items.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(id: "lang_rust", category: .languages, title: "Rust 工具链", subtitle: ver, totalSizeBytes: total > 0 ? total : nil, items: items))
        }

        // Go
        if let goBin = EnvCommandRunner.resolveExecutable("go") {
            let ver = EnvCommandRunner.run(goBin, arguments: ["version"], timeout: 4).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var items: [EnvItem] = [
                EnvItem(id: "go_bin", name: "Go", subtitle: goBin, version: ver, badges: [.init(text: "已安装", tone: .healthy)], path: goBin),
            ]
            items.append(contentsOf: buildCacheItems([
                ("Go 编译缓存", "\(home)/Library/Caches/go-build"),
                ("Go 模块缓存 (~/go/pkg/mod)", "\(home)/go/pkg/mod"),
            ], idPrefix: "go"))
            let total = items.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "lang_go",
                category: .languages,
                title: "Go 工具链",
                subtitle: ver,
                totalSizeBytes: total > 0 ? total : nil,
                quickActions: [
                    EnvAction(
                        id: "go_clean_cache",
                        title: "清理编译缓存",
                        symbolName: "sparkles",
                        destructive: false,
                        confirmMessage: "执行 go clean -cache 清理 Go 编译缓存。",
                        kind: .command(executable: goBin, arguments: ["clean", "-cache"])
                    ),
                ],
                items: items
            ))
        }

        // Java / JDK / Gradle / Maven
        var javaItems: [EnvItem] = []
        let jvmDir = "/Library/Java/JavaVirtualMachines"
        if let jvms = try? fm.contentsOfDirectory(atPath: jvmDir) {
            for jvm in jvms where !jvm.hasPrefix(".") {
                let full = "\(jvmDir)/\(jvm)"
                javaItems.append(EnvItem(
                    id: "jdk_\(jvm)",
                    name: jvm,
                    subtitle: full,
                    sizeBytes: DiskScan.directorySize(atPath: full),
                    badges: [.init(text: "JDK", tone: .accent)],
                    path: full
                ))
            }
        }
        let sdkmanJava = "\(home)/.sdkman/candidates/java"
        if let vers = try? fm.contentsOfDirectory(atPath: sdkmanJava) {
            for v in vers where !v.hasPrefix(".") && v != "current" {
                let full = "\(sdkmanJava)/\(v)"
                let size = DiskScan.directorySize(atPath: full)
                javaItems.append(EnvItem(
                    id: "sdkman_java_\(v)",
                    name: "SDKMAN Java \(v)",
                    subtitle: full,
                    sizeBytes: size,
                    badges: [.init(text: "SDKMAN", tone: .accent)],
                    path: full,
                    primaryAction: EnvAction(
                        id: "trash_sdkman_\(v)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将 SDKMAN Java \(v)（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: full)
                    )
                ))
            }
        }
        javaItems.append(contentsOf: buildCacheItems([
            ("Gradle 缓存", "\(home)/.gradle/caches"),
            ("Maven 仓库 (~/.m2/repository)", "\(home)/.m2/repository"),
        ], idPrefix: "java"))
        if !javaItems.isEmpty {
            let total = javaItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "lang_java",
                category: .languages,
                title: "Java / Gradle / Maven",
                subtitle: "检测到 \(javaItems.count) 项 · \(ByteFormatter.string(total))",
                totalSizeBytes: total > 0 ? total : nil,
                items: javaItems
            ))
        }

        // Ruby / rbenv
        var rubyItems: [EnvItem] = []
        let rbenvDir = "\(home)/.rbenv/versions"
        if let vers = try? fm.contentsOfDirectory(atPath: rbenvDir) {
            for v in vers where !v.hasPrefix(".") {
                let full = "\(rbenvDir)/\(v)"
                let size = DiskScan.directorySize(atPath: full)
                rubyItems.append(EnvItem(
                    id: "rbenv_\(v)",
                    name: "Ruby \(v)",
                    subtitle: full,
                    sizeBytes: size,
                    badges: [.init(text: "rbenv", tone: .accent)],
                    path: full,
                    primaryAction: EnvAction(
                        id: "trash_rbenv_\(v)",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: true,
                        confirmMessage: "将 rbenv 中的 Ruby \(v)（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: full)
                    )
                ))
            }
        }
        if !rubyItems.isEmpty {
            groups.append(EnvGroup(
                id: "lang_ruby",
                category: .languages,
                title: "Ruby (rbenv)",
                subtitle: "共 \(rubyItems.count) 个版本",
                items: rubyItems
            ))
        }

        // Mise / Asdf 多语言版本管理
        let polyglotDirs: [(String, String)] = [
            ("mise", "\(home)/.local/share/mise/installs"),
            ("asdf", "\(home)/.asdf/installs"),
        ]
        var polyglotItems: [EnvItem] = []
        for (mgr, root) in polyglotDirs {
            guard let tools = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for tool in tools where !tool.hasPrefix(".") {
                let toolPath = "\(root)/\(tool)"
                let size = DiskScan.directorySize(atPath: toolPath)
                let versions = (try? fm.contentsOfDirectory(atPath: toolPath))?.filter { !$0.hasPrefix(".") } ?? []
                polyglotItems.append(EnvItem(
                    id: "\(mgr)_\(tool)",
                    name: tool,
                    subtitle: versions.isEmpty ? toolPath : "版本：\(versions.joined(separator: ", "))",
                    sizeBytes: size,
                    badges: [.init(text: mgr, tone: .accent)],
                    path: toolPath
                ))
            }
        }
        let miseCache = "\(home)/Library/Caches/mise"
        if fm.fileExists(atPath: miseCache) {
            let size = DiskScan.directorySize(atPath: miseCache)
            if size > 0 {
                polyglotItems.append(EnvItem(
                    id: "mise_cache",
                    name: "mise 缓存",
                    subtitle: miseCache,
                    sizeBytes: size,
                    badges: [.init(text: "缓存", tone: .neutral)],
                    path: miseCache,
                    primaryAction: EnvAction(
                        id: "trash_mise_cache",
                        title: "移入废纸篓",
                        symbolName: "trash",
                        destructive: false,
                        confirmMessage: "将 mise 缓存（\(ByteFormatter.string(size))）移入废纸篓。",
                        kind: .trashPath(path: miseCache)
                    )
                ))
            }
        }
        if !polyglotItems.isEmpty {
            let total = polyglotItems.compactMap(\.sizeBytes).reduce(0, +)
            groups.append(EnvGroup(
                id: "lang_polyglot",
                category: .languages,
                title: "Mise / Asdf 版本管理",
                subtitle: "合计 \(ByteFormatter.string(total))",
                totalSizeBytes: total > 0 ? total : nil,
                items: polyglotItems
            ))
        }

        return groups
    }

    // MARK: 8. 后台启动项 (LaunchAgents)

    private static func scanLaunchAgents() -> [EnvGroup] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let launchctlOut = EnvCommandRunner.run("/bin/launchctl", arguments: ["list"], timeout: 5)
        let loadedLabels = Set(
            launchctlOut.stdout
                .split(whereSeparator: \.isNewline)
                .dropFirst()
                .compactMap { line -> String? in
                    let cols = line.split(whereSeparator: \.isWhitespace)
                    return cols.count >= 3 ? String(cols[2]) : nil
                }
        )
        let uid = getuid()

        func loadDir(_ dir: String, isUserLevel: Bool) -> [EnvItem] {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
            return files
                .filter { $0.hasSuffix(".plist") }
                .sorted()
                .compactMap { file -> EnvItem? in
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(file)
                    guard let info = DevEnvParsers.parseLaunchAgentPlist(
                        at: url,
                        loadedLabels: loadedLabels,
                        isUserLevel: isUserLevel
                    ) else { return nil }

                    var badges: [EnvBadge] = []
                    if info.isOrphan {
                        badges.append(.init(text: "目标缺失(孤儿)", tone: .danger))
                    } else if info.isLoaded {
                        badges.append(.init(text: "已加载", tone: .healthy))
                    } else {
                        badges.append(.init(text: "未加载", tone: .neutral))
                    }
                    if info.runAtLoad {
                        badges.append(.init(text: "登录自启", tone: .accent))
                    }

                    let primary: EnvAction? = isUserLevel
                        ? EnvAction(
                            id: "trash_agent_\(info.label)",
                            title: "移入废纸篓",
                            symbolName: "trash",
                            destructive: true,
                            confirmMessage: "将用户启动项「\(info.label)」的 plist 移入废纸篓（下次登录不再自动拉起，可从废纸篓恢复）。",
                            kind: .trashPath(path: info.plistPath)
                        )
                        : nil
                    let secondary: EnvAction? = (isUserLevel && info.isLoaded)
                        ? EnvAction(
                            id: "bootout_agent_\(info.label)",
                            title: "停用",
                            symbolName: "stop.circle",
                            destructive: false,
                            confirmMessage: "执行 launchctl bootout gui/\(uid) \(info.plistPath) 停止当前后台进程。",
                            kind: .command(executable: "/bin/launchctl", arguments: ["bootout", "gui/\(uid)", info.plistPath])
                        )
                        : nil

                    return EnvItem(
                        id: "agent_\(isUserLevel ? "user" : "sys")_\(info.label)",
                        name: info.label,
                        subtitle: info.executablePath ?? info.plistPath,
                        badges: badges,
                        path: info.plistPath,
                        primaryAction: primary,
                        secondaryAction: secondary
                    )
                }
        }

        var groups: [EnvGroup] = []
        let userAgents = loadDir("\(home)/Library/LaunchAgents", isUserLevel: true)
        if !userAgents.isEmpty {
            let orphanCount = userAgents.filter { $0.badges.contains(where: { $0.tone == .danger }) }.count
            groups.append(EnvGroup(
                id: "launch_agents_user",
                category: .launchAgents,
                title: "用户后台启动项 (~/Library/LaunchAgents)",
                subtitle: orphanCount > 0 ? "共 \(userAgents.count) 项（含 \(orphanCount) 项孤儿残留）" : "共 \(userAgents.count) 项",
                items: userAgents
            ))
        }

        let systemAgents = loadDir("/Library/LaunchAgents", isUserLevel: false)
        if !systemAgents.isEmpty {
            groups.append(EnvGroup(
                id: "launch_agents_system",
                category: .launchAgents,
                title: "系统级第三方启动项 (/Library/LaunchAgents)",
                subtitle: "共 \(systemAgents.count) 项（只读查看，可在访达定位）",
                items: systemAgents
            ))
        }

        return groups
    }

    // MARK: 通用缓存项构建

    private static func buildCacheItems(_ candidates: [(String, String)], idPrefix: String) -> [EnvItem] {
        let fm = FileManager.default
        return candidates.compactMap { title, path in
            guard fm.fileExists(atPath: path) else { return nil }
            let size = DiskScan.directorySize(atPath: path)
            guard size > 0 else { return nil }
            return EnvItem(
                id: "\(idPrefix)_\(path)",
                name: title,
                subtitle: path,
                sizeBytes: size,
                badges: [.init(text: "可清理", tone: .neutral)],
                path: path,
                primaryAction: EnvAction(
                    id: "trash_\(idPrefix)_\(path)",
                    title: "移入废纸篓",
                    symbolName: "trash",
                    destructive: false,
                    confirmMessage: "将「\(title)」（\(ByteFormatter.string(size))）移入废纸篓，可随时恢复。",
                    kind: .trashPath(path: path)
                )
            )
        }
        .sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
    }
}

// MARK: - DevEnvironmentService

@Observable
@MainActor
final class DevEnvironmentService {
    var groups: [EnvGroup] = []
    var scanning = false
    var hasScanned = false
    var runningActionID: String?
    var statusMessage: String?
    var statusIsError = false
    var lastCommandOutput: String?

    var detectedCategories: [EnvCategory] {
        let present = Set(groups.map(\.category))
        return EnvCategory.allCases.filter { present.contains($0) }
    }

    var totalTrackedCacheBytes: UInt64 {
        groups.compactMap(\.totalSizeBytes).reduce(0, +)
    }

    var totalItemCount: Int {
        groups.reduce(0) { $0 + $1.items.count }
    }

    func groups(in category: EnvCategory?) -> [EnvGroup] {
        guard let category else { return groups }
        return groups.filter { $0.category == category }
    }

    func scanAll(force: Bool = false) {
        if scanning { return }
        if !force && hasScanned { return }
        scanning = true
        if force {
            groups = []
        }
        Task.detached { [weak self] in
            await withTaskGroup(of: (EnvCategory, [EnvGroup]).self) { group in
                for category in EnvCategory.allCases {
                    group.addTask {
                        (category, DevEnvScanner.scan(category: category))
                    }
                }
                for await (category, scanned) in group {
                    await MainActor.run { [weak self] in
                        self?.replaceGroups(for: category, with: scanned)
                    }
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.scanning = false
                self.hasScanned = true
            }
        }
    }

    func rescan(category: EnvCategory) {
        Task.detached { [weak self] in
            let updated = DevEnvScanner.scan(category: category)
            await MainActor.run { [weak self] in
                guard let self else { return }
                var next = self.groups.filter { $0.category != category }
                next.append(contentsOf: updated)
                let order = Dictionary(uniqueKeysWithValues: EnvCategory.allCases.enumerated().map { ($1, $0) })
                next.sort { (order[$0.category] ?? 99) < (order[$1.category] ?? 99) }
                self.groups = next
            }
        }
    }

    func perform(_ action: EnvAction, in category: EnvCategory) {
        guard runningActionID == nil else { return }
        switch action.kind {
        case let .revealPath(path):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case let .openURL(url):
            NSWorkspace.shared.open(url)
        case let .trashPath(path):
            runningActionID = action.id
            statusMessage = nil
            lastCommandOutput = nil
            Task.detached { [weak self] in
                let url = URL(fileURLWithPath: path)
                let errorText: String?
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    errorText = nil
                } catch {
                    errorText = error.localizedDescription
                }
                let updated = DevEnvScanner.scan(category: category)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningActionID = nil
                    self.replaceGroups(for: category, with: updated)
                    if let errorText {
                        self.statusIsError = true
                        self.statusMessage = "移入废纸篓失败：\(errorText)"
                    } else {
                        self.statusIsError = false
                        self.statusMessage = "已将「\(url.lastPathComponent)」移入废纸篓"
                    }
                }
            }
        case let .command(executable, arguments):
            runningActionID = action.id
            statusMessage = "正在执行：\(action.commandPreview ?? action.title)…"
            statusIsError = false
            lastCommandOutput = nil
            Task.detached { [weak self] in
                let result = EnvCommandRunner.run(executable, arguments: arguments, timeout: 120)
                let updated = DevEnvScanner.scan(category: category)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.runningActionID = nil
                    self.replaceGroups(for: category, with: updated)
                    let log = result.combined
                    self.lastCommandOutput = log.isEmpty ? nil : String(log.suffix(800))
                    if result.succeeded {
                        self.statusIsError = false
                        self.statusMessage = "已完成：\(action.title)"
                    } else {
                        self.statusIsError = true
                        let reason = log.split(whereSeparator: \.isNewline).last.map(String.init) ?? "退出码 \(result.exitCode)"
                        self.statusMessage = "执行失败（\(action.title)）：\(reason)"
                    }
                }
            }
        }
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func replaceGroups(for category: EnvCategory, with updated: [EnvGroup]) {
        var next = groups.filter { $0.category != category }
        next.append(contentsOf: updated)
        let order = Dictionary(uniqueKeysWithValues: EnvCategory.allCases.enumerated().map { ($1, $0) })
        next.sort { (order[$0.category] ?? 99) < (order[$1.category] ?? 99) }
        groups = next
    }
}
