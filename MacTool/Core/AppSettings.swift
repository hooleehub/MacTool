import Foundation
import ServiceManagement

enum MenuBarMetric: String, CaseIterable, Identifiable, Codable {
    case cpu, gpu, memory, network, battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "内存"
        case .network: return "网速(上传/下载)"
        case .battery: return "电量"
        }
    }

    var storageKey: String { "menuBarShow_" + rawValue }

    var defaultEnabled: Bool { self == .cpu }
}

/// 可序列化导入/导出的配置快照
struct SettingsBackup: Codable, Equatable {
    var version: Int = 1
    var refreshInterval: Double
    var batteryNotifyAt80: Bool
    var hoverOpenEnabled: Bool
    var menuBarMetrics: [String: Bool]
    var alerts: [String: Bool]
    var modules: [String: Bool]
    var clipboardHotKey: String
    var clipboardAutoPaste: Bool
    var clipboardPersist: Bool
    var screenshotHotKey: String
    var captureAfterAction: String
    var captureSaveFolderPath: String
    var captureShowPreview: Bool
    var captureAddToStaging: Bool
    var capturePlaySound: Bool
    var captureWindowShadow: Bool
}

/// 统一强类型配置存储，完全兼容 v0.6 的 UserDefaults 键名并支持配置导入/导出
@Observable
@MainActor
final class AppSettings {
    static let refreshIntervalKey = "refreshInterval"
    static let notify80Key = "batteryNotifyAt80"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onHoverOpenChanged: ((Bool) -> Void)?
    @ObservationIgnored var onMenuBarMetricsChanged: (() -> Void)?

    /// 监控采样间隔(秒)
    var refreshInterval: Double {
        didSet { defaults.set(refreshInterval, forKey: Self.refreshIntervalKey) }
    }

    var batteryNotifyAt80: Bool {
        didSet { defaults.set(batteryNotifyAt80, forKey: Self.notify80Key) }
    }

    var hoverOpenEnabled: Bool {
        didSet {
            defaults.set(hoverOpenEnabled, forKey: MenuBarController.hoverOpenKey)
            onHoverOpenChanged?(hoverOpenEnabled)
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    var errorMessage: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateMenuBarKeys(defaults)
        refreshInterval = defaults.object(forKey: Self.refreshIntervalKey) as? Double ?? 2
        batteryNotifyAt80 = defaults.object(forKey: Self.notify80Key) as? Bool ?? true
        hoverOpenEnabled = defaults.object(forKey: MenuBarController.hoverOpenKey) as? Bool ?? true
    }

    func isMenuBarMetricEnabled(_ metric: MenuBarMetric) -> Bool {
        defaults.object(forKey: metric.storageKey) as? Bool ?? metric.defaultEnabled
    }

    func setMenuBarMetric(_ metric: MenuBarMetric, enabled: Bool) {
        defaults.set(enabled, forKey: metric.storageKey)
        onMenuBarMetricsChanged?()
    }

    func enabledMenuBarMetrics() -> Set<MenuBarMetric> {
        Set(MenuBarMetric.allCases.filter { isMenuBarMetricEnabled($0) })
    }

    func isAlertEnabled(_ kind: AlertKind) -> Bool {
        defaults.object(forKey: kind.storageKey) as? Bool ?? kind.defaultEnabled
    }

    func setAlert(_ kind: AlertKind, enabled: Bool) {
        defaults.set(enabled, forKey: kind.storageKey)
    }

    // MARK: - 配置导入导出

    func exportBackup(modules: ModuleRegistry, clipboard: ClipboardStore) -> SettingsBackup {
        SettingsBackup(
            refreshInterval: refreshInterval,
            batteryNotifyAt80: batteryNotifyAt80,
            hoverOpenEnabled: hoverOpenEnabled,
            menuBarMetrics: Dictionary(uniqueKeysWithValues: MenuBarMetric.allCases.map { ($0.rawValue, isMenuBarMetricEnabled($0)) }),
            alerts: Dictionary(uniqueKeysWithValues: AlertKind.allCases.map { ($0.rawValue, isAlertEnabled($0)) }),
            modules: modules.snapshot(),
            clipboardHotKey: ClipboardHotKey.current.rawValue,
            clipboardAutoPaste: defaults.object(forKey: ClipboardPanelController.autoPasteKey) as? Bool ?? true,
            clipboardPersist: clipboard.persist,
            screenshotHotKey: ScreenshotHotKey.current.rawValue,
            captureAfterAction: CaptureAfterAction.current.rawValue,
            captureSaveFolderPath: defaults.string(forKey: CaptureActions.saveFolderKey) ?? "",
            captureShowPreview: defaults.object(forKey: ScreenCaptureService.showPreviewKey) as? Bool ?? true,
            captureAddToStaging: defaults.object(forKey: ScreenCaptureService.addToStagingKey) as? Bool ?? true,
            capturePlaySound: defaults.object(forKey: ScreenCaptureService.playSoundKey) as? Bool ?? true,
            captureWindowShadow: defaults.object(forKey: ScreenCaptureService.windowShadowKey) as? Bool ?? true
        )
    }

    func applyBackup(_ backup: SettingsBackup, modules: ModuleRegistry, clipboard: ClipboardStore, applyHotKeys: Bool = true) {
        refreshInterval = min(max(backup.refreshInterval, 1), 10)
        batteryNotifyAt80 = backup.batteryNotifyAt80
        hoverOpenEnabled = backup.hoverOpenEnabled
        for metric in MenuBarMetric.allCases {
            if let enabled = backup.menuBarMetrics[metric.rawValue] {
                defaults.set(enabled, forKey: metric.storageKey)
            }
        }
        onMenuBarMetricsChanged?()
        for kind in AlertKind.allCases {
            if let enabled = backup.alerts[kind.rawValue] {
                defaults.set(enabled, forKey: kind.storageKey)
            }
        }
        modules.applySnapshot(backup.modules)

        defaults.set(backup.clipboardHotKey, forKey: ClipboardHotKey.storageKey)
        defaults.set(backup.clipboardAutoPaste, forKey: ClipboardPanelController.autoPasteKey)
        clipboard.persist = backup.clipboardPersist

        defaults.set(backup.screenshotHotKey, forKey: ScreenshotHotKey.storageKey)
        defaults.set(backup.captureAfterAction, forKey: CaptureAfterAction.storageKey)
        defaults.set(backup.captureSaveFolderPath, forKey: CaptureActions.saveFolderKey)
        defaults.set(backup.captureShowPreview, forKey: ScreenCaptureService.showPreviewKey)
        defaults.set(backup.captureAddToStaging, forKey: ScreenCaptureService.addToStagingKey)
        defaults.set(backup.capturePlaySound, forKey: ScreenCaptureService.playSoundKey)
        defaults.set(backup.captureWindowShadow, forKey: ScreenCaptureService.windowShadowKey)

        if applyHotKeys {
            if let preset = ClipboardHotKey(rawValue: backup.clipboardHotKey) {
                GlobalHotKey.shared.apply(preset)
            }
            if let preset = ScreenshotHotKey(rawValue: backup.screenshotHotKey) {
                GlobalHotKey.shared.apply(preset)
            }
        }
    }

    func encodeBackupJSON(modules: ModuleRegistry, clipboard: ClipboardStore) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(exportBackup(modules: modules, clipboard: clipboard))
    }

    func importBackupJSON(_ data: Data, modules: ModuleRegistry, clipboard: ClipboardStore, applyHotKeys: Bool = true) throws {
        let backup = try JSONDecoder().decode(SettingsBackup.self, from: data)
        applyBackup(backup, modules: modules, clipboard: clipboard, applyHotKeys: applyHotKeys)
    }

    /// 旧版本用单个字符串/数组存菜单栏显示项,迁移到每项一个 Bool key
    private static func migrateMenuBarKeys(_ defaults: UserDefaults) {
        let rawList: [String]?
        if let array = defaults.stringArray(forKey: "menuBarMetrics") {
            rawList = array
            defaults.removeObject(forKey: "menuBarMetrics")
        } else if let single = defaults.string(forKey: "menuBarMetric") {
            rawList = [single]
            defaults.removeObject(forKey: "menuBarMetric")
        } else {
            rawList = nil
        }
        guard let rawList else { return }
        for metric in MenuBarMetric.allCases where defaults.object(forKey: metric.storageKey) == nil {
            defaults.set(rawList.contains(metric.rawValue), forKey: metric.storageKey)
        }
    }

    /// 服务循环内读取,避免与视图层耦合
    static var refreshIntervalValue: Double {
        UserDefaults.standard.object(forKey: refreshIntervalKey) as? Double ?? 2
    }
}
