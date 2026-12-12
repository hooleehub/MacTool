import Foundation
import SwiftUI

/// 可独立开关的功能模块;关闭后停止对应后台任务并从界面隐藏
enum AppModule: String, CaseIterable, Identifiable, Codable, Hashable {
    case monitor
    case battery
    case cleaner
    case staging
    case clipboard
    case capture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monitor: return "系统监控"
        case .battery: return "电池管家"
        case .cleaner: return "系统清理"
        case .staging: return "文件暂存架"
        case .clipboard: return "剪贴板历史"
        case .capture: return "截图与贴图"
        }
    }

    var subtitle: String {
        switch self {
        case .monitor: return "CPU/GPU/内存/磁盘/网络监控、进程管理与测速"
        case .battery: return "电池健康、充电策略、蓝牙电量与电量提醒"
        case .cleaner: return "垃圾缓存清理、应用卸载残留扫描与大文件查找"
        case .staging: return "工作台文件暂存区，跨应用拖放文件与截图"
        case .clipboard: return "文本/文件/图片历史、全局快捷键弹窗与自动粘贴"
        case .capture: return "区域/窗口/全屏截图、预览浮窗、贴图与本地 OCR"
        }
    }

    var systemImage: String {
        switch self {
        case .monitor: return "gauge.with.dots.needle.33percent"
        case .battery: return "battery.75percent"
        case .cleaner: return "trash"
        case .staging: return "tray.and.arrow.down"
        case .clipboard: return "doc.on.clipboard"
        case .capture: return "camera.viewfinder"
        }
    }

    var tint: Color {
        switch self {
        case .monitor: return .blue
        case .battery: return .green
        case .cleaner: return .pink
        case .staging: return .indigo
        case .clipboard: return .orange
        case .capture: return .purple
        }
    }

    var storageKey: String { "moduleEnabled_" + rawValue }
}

/// 模块开关注册表：驱动界面显隐与后台服务按需启停
@Observable
@MainActor
final class ModuleRegistry {
    private(set) var enabledModules: Set<AppModule>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onChange: ((AppModule, Bool) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var enabled = Set<AppModule>()
        for module in AppModule.allCases {
            let value = defaults.object(forKey: module.storageKey) as? Bool ?? true
            if value { enabled.insert(module) }
        }
        self.enabledModules = enabled
    }

    func isEnabled(_ module: AppModule) -> Bool {
        enabledModules.contains(module)
    }

    func setEnabled(_ module: AppModule, _ enabled: Bool) {
        guard isEnabled(module) != enabled else { return }
        if enabled {
            enabledModules.insert(module)
        } else {
            enabledModules.remove(module)
        }
        defaults.set(enabled, forKey: module.storageKey)
        onChange?(module, enabled)
    }

    func binding(for module: AppModule) -> Binding<Bool> {
        Binding(
            get: { self.isEnabled(module) },
            set: { self.setEnabled(module, $0) }
        )
    }

    func snapshot() -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: AppModule.allCases.map { ($0.rawValue, isEnabled($0)) })
    }

    func applySnapshot(_ map: [String: Bool]) {
        for module in AppModule.allCases {
            if let enabled = map[module.rawValue] {
                setEnabled(module, enabled)
            }
        }
    }
}
