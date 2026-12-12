import AppKit
import SwiftUI
import UserNotifications

/// 按需采样策略（纯函数，便于单测）：面板展开时全量采样，收起时仅采集菜单栏与已启用的告警维度
enum SamplingPolicy {
    static func metricsScope(
        monitorEnabled: Bool,
        panelVisible: Bool,
        menuBarMetrics: Set<MenuBarMetric>,
        cpuAlert: Bool,
        memoryAlert: Bool,
        diskAlert: Bool
    ) -> SamplingScope {
        guard monitorEnabled else { return [] }
        if panelVisible { return .full }
        var scope: SamplingScope = []
        if menuBarMetrics.contains(.cpu) || cpuAlert { scope.insert(.cpu) }
        if menuBarMetrics.contains(.gpu) { scope.insert(.gpu) }
        if menuBarMetrics.contains(.memory) || memoryAlert { scope.insert(.memory) }
        if menuBarMetrics.contains(.network) { scope.insert(.network) }
        if diskAlert { scope.insert(.disk) }
        return scope
    }
}

/// 应用级服务容器：菜单栏面板（手工托管）和 Settings 场景共用同一批实例，并由 ModuleRegistry 驱动按需启停
@MainActor
final class AppServices {
    static let shared = AppServices()

    let modules = ModuleRegistry()
    let permissions = PermissionCenter()
    let settings = AppSettings()

    let metrics = SystemMetrics()
    let battery = BatteryService()
    let clipboard = ClipboardStore()
    let capture = ScreenCaptureService()
    let processes = ProcessMonitor()
    let uninstaller = AppUninstaller()
    let cleaner = CleanerService()
    let devEnv = DevEnvironmentService()
    let tools = ToolService()
    let speedTest = SpeedTestService()
    let bluetooth = BluetoothBatteryService()
    let staging = FileStagingStore()

    private var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func start() {
        metrics.scopeProvider = { [weak self] in
            guard let self else { return [] }
            return SamplingPolicy.metricsScope(
                monitorEnabled: self.modules.isEnabled(.monitor),
                panelVisible: MenuBarController.shared.panelVisible,
                menuBarMetrics: self.settings.enabledMenuBarMetrics(),
                cpuAlert: self.settings.isAlertEnabled(.cpu),
                memoryAlert: self.settings.isAlertEnabled(.memory),
                diskAlert: self.settings.isAlertEnabled(.disk)
            )
        }

        settings.onHoverOpenChanged = { enabled in
            MenuBarController.shared.setHoverOpenEnabled(enabled)
        }
        settings.onMenuBarMetricsChanged = { [weak self] in
            MenuBarController.shared.refreshLabelNow()
            if self?.modules.isEnabled(.monitor) == true {
                self?.metrics.sampleNow(scope: self?.metrics.scopeProvider?() ?? .full)
            }
        }

        MenuBarController.shared.onPanelVisibilityChanged = { [weak self] visible in
            guard let self, visible else { return }
            if self.modules.isEnabled(.monitor) {
                self.metrics.sampleNow(scope: .full)
            }
        }

        modules.onChange = { [weak self] module, enabled in
            self?.handleModuleToggle(module, enabled: enabled)
        }

        syncAllServices()
        permissions.refresh()
    }

    func syncAllServices() {
        if modules.isEnabled(.monitor) { metrics.start() } else { metrics.stop() }
        if modules.isEnabled(.battery) { battery.start() } else { battery.stop() }
        if modules.isEnabled(.clipboard) { clipboard.start() } else { clipboard.stop() }
        if !isTestHost {
            applyHotKeys()
        }
    }

    func applyHotKeys() {
        if modules.isEnabled(.clipboard) {
            GlobalHotKey.shared.apply(ClipboardHotKey.current)
        } else {
            GlobalHotKey.shared.apply(ClipboardHotKey.off)
        }
        if modules.isEnabled(.capture) {
            GlobalHotKey.shared.apply(ScreenshotHotKey.current)
        } else {
            GlobalHotKey.shared.apply(ScreenshotHotKey.off)
        }
    }

    private func handleModuleToggle(_ module: AppModule, enabled: Bool) {
        switch module {
        case .monitor:
            if enabled {
                metrics.start()
                metrics.sampleNow(scope: .full)
            } else {
                metrics.stop()
                processes.stop()
            }
            MenuBarController.shared.refreshLabelNow()
        case .battery:
            if enabled { battery.start() } else { battery.stop(); bluetooth.stop() }
            MenuBarController.shared.refreshLabelNow()
        case .clipboard:
            if enabled { clipboard.start() } else { clipboard.stop(); ClipboardPanelController.shared.close() }
            if !isTestHost { applyHotKeys() }
        case .capture:
            if !enabled {
                CapturePreviewController.shared.dismiss()
                PinController.shared.closeAll()
            }
            if !isTestHost { applyHotKeys() }
        case .cleaner, .staging:
            break
        }
    }
}

extension View {
    @ViewBuilder
    func withAppServices(_ services: AppServices) -> some View {
        environment(services.modules)
            .environment(services.permissions)
            .environment(services.metrics)
            .environment(services.battery)
            .environment(services.cleaner)
            .environment(services.devEnv)
            .environment(services.clipboard)
            .environment(services.capture)
            .environment(services.tools)
            .environment(services.processes)
            .environment(services.uninstaller)
            .environment(services.speedTest)
            .environment(services.bluetooth)
            .environment(services.settings)
            .environment(services.staging)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 作为单元测试宿主运行时不做单实例处理，否则并行测试的宿主会互相结束
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // 单实例保护：后启动的实例顶替旧实例，避免菜单栏出现多个图标
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.lihao.MacTool"
        let currentPID = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        where app.processIdentifier != currentPID {
            app.terminate()
        }
        // 启动即申请通知权限，保证 80% 充电提醒可用
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in AppServices.shared.permissions.refresh() }
        }

        let services = AppServices.shared
        MenuBarController.shared.install(
            metrics: services.metrics,
            battery: services.battery,
            staging: services.staging,
            modules: services.modules
        )
        WorkshopPanelController.shared.install(content: AnyView(MenuBarView().withAppServices(services)))
    }
}

#if !MACTOOL_SCREENSHOTS
@main
struct MacToolApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // 测试宿主不能启动真实剪贴板监听、暂存架加载或权限检查。
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let services = AppServices.shared
        ClipboardPanelController.shared.store = services.clipboard
        ClipboardPanelController.shared.staging = services.staging
        services.capture.staging = services.staging
        GlobalHotKey.shared.actions[.clipboard] = {
            guard services.modules.isEnabled(.clipboard) else { return }
            ClipboardPanelController.shared.toggle()
        }
        GlobalHotKey.shared.actions[.screenshot] = { [capture = services.capture] in
            guard services.modules.isEnabled(.capture) else { return }
            capture.capture(.region)
        }
        services.start()
    }

    var body: some Scene {
        Settings {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                SettingsView()
                    .withAppServices(AppServices.shared)
            }
        }
    }
}
#endif
