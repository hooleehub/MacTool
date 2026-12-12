import AppKit
import SwiftUI

// 只由 scripts/screenshots.sh 编译，绝不加入应用和 XCTest 的 target。
// 所有页面重用生产视图，模拟数据在相应服务的 MACTOOL_SCREENSHOTS 分支注入。
enum ScreenshotSamples {
    static let memory: UInt64 = 16 << 30

    static let metrics: [MetricsSnapshot] = {
        let cpu = [12, 15, 13, 19, 23, 21, 27, 39, 25, 17, 22, 16, 19, 20, 30, 49, 38, 25, 21, 17, 20, 19, 21]
        let gpu = [5, 7, 8, 11, 7, 9, 14, 20, 16, 8, 5, 10, 13, 8, 7, 14, 21, 18, 9, 7, 8, 14, 12]
        return cpu.indices.map { i in
            let used = memory * UInt64(46 + (i / 5) % 3) / 100
            return MetricsSnapshot(
                now: Date(timeIntervalSince1970: 1_735_689_600 + Double(i * 2)), scope: .full,
                cpuUsage: Double(cpu[i]) / 100, cpuUser: Double(cpu[i] - 6) / 100,
                cpuSystem: 0.06, perCore: [0.32, 0.18, 0.24, 0.12, 0.11, 0.48, 0.13, 0.10],
                loadAverage: [1.32, 1.16, 1.04], gpuUsage: Double(gpu[i]) / 100,
                memUsed: used, memApp: used - (2 << 30), memWired: 1536 << 20,
                memCompressed: 512 << 20, swapUsed: 0, diskUsed: 192 << 30, diskTotal: 512 << 30,
                diskReadBps: 4_800_000, diskWriteBps: 612_000, netDownBps: 2_400_000,
                netUpBps: 122_880, netTotalDown: 3 << 30, netTotalUp: 230 << 20,
                localIP: "192.0.2.10"
            )
        }
    }()

    static let battery = BatterySnapshot(
        supported: true, percent: 79, timeToEmptyMin: 384, cycleCount: 82,
        designCycleCount: 1000, designCapacity: 5000, maxCapacity: 4900,
        healthPercent: 98, temperatureC: 30.5, voltageV: 11.64, wattageW: 6.8,
        chargePolicy: .chargeLimit(80)
    )

    static let processes: [ProcessEntry] = [
        .init(pid: 1_000_001, name: "Preview", cpu: 8.2, memBytes: 148 << 20),
        .init(pid: 1_000_002, name: "Safari", cpu: 5.7, memBytes: 412 << 20),
        .init(pid: 1_000_003, name: "Finder", cpu: 2.9, memBytes: 102 << 20),
        .init(pid: 1_000_004, name: "Notes", cpu: 1.4, memBytes: 86 << 20),
        .init(pid: 1_000_005, name: "Music", cpu: 0.8, memBytes: 74 << 20)
    ]

    static let bluetooth: [BluetoothDevice] = [
        .init(name: "Magic Mouse", minorType: "Mouse", levels: [.init(label: nil, percent: 72)])
    ]

    static let categories: [CleanCategory] = [
        .init(id: UUID(), name: "用户缓存", path: "~/Library/Caches", sizeBytes: 842 << 20, selected: true),
        .init(id: UUID(), name: "用户日志", path: "~/Library/Logs", sizeBytes: 56 << 20),
        .init(id: UUID(), group: .developer, name: "npm 缓存", path: "~/.npm/_cacache", sizeBytes: 164 << 20),
        .init(id: UUID(), group: .developer, name: "Gradle 缓存", path: "~/.gradle/caches", sizeBytes: 382 << 20),
        .init(id: UUID(), group: .xcode, name: "Xcode 编译缓存 (DerivedData)",
              path: "~/Library/Developer/Xcode/DerivedData", sizeBytes: 1260 << 20),
        .init(id: UUID(), group: .installers, name: "下载目录安装包 (.dmg / .pkg)",
              path: "~/Downloads", sizeBytes: 230 << 20)
    ]
}

@main
@MainActor
struct ScreenshotRenderer {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .aqua)
        // macOS 的 FileManager.temporaryDirectory 可能不采用子进程 TMPDIR。
        guard CommandLine.arguments.count > 1 else { throw CocoaError(.fileNoSuchFile) }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard dir.lastPathComponent.hasPrefix("MacToolSamples.") else { throw CocoaError(.fileWriteNoPermission) }
        let output = dir.appendingPathComponent("Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let suite = "MacToolScreenshots." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = ClipboardStore(storeURL: dir.appendingPathComponent("clipboard.json"),
                                       defaults: defaults, pasteboard: board)
        FileStagingStore.storeDirectory = dir
        let staging = FileStagingStore(loadPersisted: false)
        for name in ["说明文档.pdf", "配色方案.fig", "设计稿.zip"] {
            let file = dir.appendingPathComponent(name)
            try Data().write(to: file, options: .withoutOverwriting)
            staging.add(urls: [file])
        }

        let metrics = SystemMetrics(alertsEnabled: false)
        let battery = BatteryService(alertsEnabled: false)
        let modules = ModuleRegistry(defaults: defaults)
        let settings = AppSettings(defaults: defaults)
        let tools = ToolService()
        let capture = ScreenCaptureService()
        let pages: [(String, MenuBarView.Tab)] = [
            ("workbench", .workbench), ("monitor", .monitor), ("battery", .battery),
            ("cleaner", .cleaner), ("tools", .tools)
        ]
        let panelSize = NSSize(width: 380, height: 560)
        for (name, tab) in pages {
            defaults.set(tab.rawValue, forKey: "panelTab")
            let page = MenuBarView(initialTab: tab)
                .defaultAppStorage(defaults)
                .environment(modules).environment(PermissionCenter())
                .environment(metrics).environment(battery).environment(BluetoothBatteryService())
                .environment(ProcessMonitor()).environment(SpeedTestService())
                .environment(CleanerService()).environment(clipboard).environment(capture)
                .environment(settings).environment(tools).environment(staging)
            try save(page, name, in: output, size: panelSize)
        }
        try save(ScreenCleanView(model: ScreenCleanModel(), onCycle: {}, onExit: {}),
                 "screenclean", in: output, size: panelSize)
        let strip = MenuBarMetricsStrip(items: [
            .init(top: "CPU", bottom: metrics.cpuPercentText),
            .init(top: "GPU", bottom: metrics.gpuPercentText),
            .init(top: "内存", bottom: metrics.memPercentText),
            .init(top: "↑ " + ByteFormatter.compactRate(metrics.netUpBps),
                  bottom: "↓ " + ByteFormatter.compactRate(metrics.netDownBps), style: .stacked),
            .init(top: "电量", bottom: battery.percentText)
        ])
        .padding(.horizontal, 8)
        .background(Color(white: 0.93), in: RoundedRectangle(cornerRadius: 6))
        .padding(4)
        try save(strip, "menubar", in: output)
    }

    // XCTest 宿主中 cacheDisplay 可能漏绘文字；使用独立 AppKit 进程的离屏窗口。
    static func save(_ view: some View, _ name: String, in output: URL, size: NSSize? = nil) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        let bounds = NSRect(origin: .zero, size: size ?? host.fittingSize)
        host.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .withoutOverwriting)
    }
}
