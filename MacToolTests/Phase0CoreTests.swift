@testable import MacTool
import XCTest

@MainActor
final class Phase0CoreTests: XCTestCase {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "dev.lihao.MacTool.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testModuleRegistryDefaultsAndPersistence() {
        let defaults = makeIsolatedDefaults()
        let registry = ModuleRegistry(defaults: defaults)
        XCTAssertEqual(registry.enabledModules, Set(AppModule.allCases))

        var toggled: [(AppModule, Bool)] = []
        registry.onChange = { toggled.append(($0, $1)) }

        registry.setEnabled(.cleaner, false)
        registry.setEnabled(.cleaner, false) // 重复设置不重复通知
        XCTAssertFalse(registry.isEnabled(.cleaner))
        XCTAssertEqual(toggled.count, 1)
        XCTAssertEqual(toggled.first?.0, .cleaner)
        XCTAssertEqual(toggled.first?.1, false)

        // 新实例从同一 defaults 恢复
        let restored = ModuleRegistry(defaults: defaults)
        XCTAssertFalse(restored.isEnabled(.cleaner))
        XCTAssertTrue(restored.isEnabled(.monitor))
    }

    func testSamplingPolicyMinimizesBackgroundWork() {
        // 监控模块关闭 → 完全不采
        XCTAssertEqual(
            SamplingPolicy.metricsScope(
                monitorEnabled: false,
                panelVisible: true,
                menuBarMetrics: [.cpu, .gpu, .memory, .network],
                cpuAlert: true,
                memoryAlert: true,
                diskAlert: true
            ),
            []
        )

        // 面板展开 → 全量采集
        XCTAssertEqual(
            SamplingPolicy.metricsScope(
                monitorEnabled: true,
                panelVisible: true,
                menuBarMetrics: [.cpu],
                cpuAlert: false,
                memoryAlert: false,
                diskAlert: false
            ),
            .full
        )

        // 面板收起、菜单栏仅 CPU、仅开启磁盘告警 → 只采 CPU 和磁盘，跳过 GPU/内存/网络
        XCTAssertEqual(
            SamplingPolicy.metricsScope(
                monitorEnabled: true,
                panelVisible: false,
                menuBarMetrics: [.cpu],
                cpuAlert: false,
                memoryAlert: false,
                diskAlert: true
            ),
            [.cpu, .disk]
        )

        // 面板收起、菜单栏无监控项且无告警 → 空集零开销
        XCTAssertEqual(
            SamplingPolicy.metricsScope(
                monitorEnabled: true,
                panelVisible: false,
                menuBarMetrics: [.battery],
                cpuAlert: false,
                memoryAlert: false,
                diskAlert: false
            ),
            []
        )
    }

    func testSettingsBackupJSONRoundtrip() throws {
        let defaultsA = makeIsolatedDefaults()
        let settingsA = AppSettings(defaults: defaultsA)
        let modulesA = ModuleRegistry(defaults: defaultsA)
        let clipA = ClipboardStore(storeURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), defaults: defaultsA)

        settingsA.refreshInterval = 5
        settingsA.batteryNotifyAt80 = false
        settingsA.hoverOpenEnabled = false
        settingsA.setMenuBarMetric(.cpu, enabled: false)
        settingsA.setMenuBarMetric(.network, enabled: true)
        settingsA.setAlert(.cpu, enabled: true)
        modulesA.setEnabled(.staging, false)
        modulesA.setEnabled(.cleaner, false)

        let json = try settingsA.encodeBackupJSON(modules: modulesA, clipboard: clipA)

        let defaultsB = makeIsolatedDefaults()
        let settingsB = AppSettings(defaults: defaultsB)
        let modulesB = ModuleRegistry(defaults: defaultsB)
        let clipB = ClipboardStore(storeURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), defaults: defaultsB)

        try settingsB.importBackupJSON(json, modules: modulesB, clipboard: clipB, applyHotKeys: false)

        XCTAssertEqual(settingsB.refreshInterval, 5)
        XCTAssertFalse(settingsB.batteryNotifyAt80)
        XCTAssertFalse(settingsB.hoverOpenEnabled)
        XCTAssertFalse(settingsB.isMenuBarMetricEnabled(.cpu))
        XCTAssertTrue(settingsB.isMenuBarMetricEnabled(.network))
        XCTAssertTrue(settingsB.isAlertEnabled(.cpu))
        XCTAssertFalse(modulesB.isEnabled(.staging))
        XCTAssertFalse(modulesB.isEnabled(.cleaner))
        XCTAssertTrue(modulesB.isEnabled(.monitor))
    }

    func testMenuBarStripItemEqualityForDirtyCheck() {
        let a: [MenuBarMetricsStrip.Item] = [
            .init(top: "CPU", bottom: "23%"),
            .init(top: "↑ 1K", bottom: "↓ 0K", style: .stacked),
        ]
        let b: [MenuBarMetricsStrip.Item] = [
            .init(top: "CPU", bottom: "23%"),
            .init(top: "↑ 1K", bottom: "↓ 0K", style: .stacked),
        ]
        let c: [MenuBarMetricsStrip.Item] = [
            .init(top: "CPU", bottom: "24%"),
            .init(top: "↑ 1K", bottom: "↓ 0K", style: .stacked),
        ]
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }
}
