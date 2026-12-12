import Foundation
import IOKit
import IOKit.ps
import UserNotifications

/// 电池容量解析,兼容新旧两种 AppleSmartBattery 格式
enum BatteryMath {
    /// 旧系统:顶层 DesignCapacity / MaxCapacity(mAh);
    /// 新系统:数据在 BatteryData 子字典,顶层 MaxCapacity 变成了百分比(<=100)
    static func capacities(_ props: [String: Any]) -> (design: Int?, max: Int?) {
        let data = props["BatteryData"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int? {
            (props[key] as? NSNumber)?.intValue ?? (data[key] as? NSNumber)?.intValue
        }
        let design = int("DesignCapacity")
        let maxCap = int("NominalChargeCapacity")
            ?? int("AppleRawMaxCapacity")
            ?? int("FullChargeCapacity")
            ?? int("MaxCapacity").flatMap { $0 > 100 ? $0 : nil }
        return (design, maxCap)
    }

    /// 与"系统设置 > 电池"一致,最高显示 100%
    static func health(design: Int?, max: Int?) -> Double? {
        guard let design, let max, design > 0 else { return nil }
        return min(100, Double(max) / Double(design) * 100)
    }
}

/// IOKit / IOPS 读取结果,后台线程采完再回主线程
struct BatterySnapshot: Sendable {
    var supported = false
    var percent = 0
    var isCharging = false
    var isCharged = false
    var onAC = false
    var timeToEmptyMin: Int?
    var timeToFullMin: Int?
    var cycleCount: Int?
    var designCycleCount: Int?
    var designCapacity: Int?
    var maxCapacity: Int?
    var adapterWattage: Int?
    var healthPercent: Double?
    var temperatureC: Double?
    var voltageV: Double?
    var wattageW: Double?
    var chargePolicy: ChargePolicy = .unknown
}

enum BatteryReader {
    static func snapshot() -> BatterySnapshot {
        var snap = BatterySnapshot()
        readPowerSources(into: &snap)
        if snap.supported {
            readSmartBattery(into: &snap)
            snap.chargePolicy = ChargePolicyReader.read()
        }
        return snap
    }

    // MARK: - IOPSCopyPowerSourcesInfo(电量/充电状态/剩余时间)

    private static func readPowerSources(into snap: inout BatterySnapshot) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            snap.supported = false
            return
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey] as? String,
                  type == kIOPSInternalBatteryType else { continue }
            snap.supported = true
            snap.percent = intValue(desc["Current Capacity"]) ?? snap.percent
            snap.isCharging = desc["Is Charging"] as? Bool ?? snap.isCharging
            snap.isCharged = desc["Is Charged"] as? Bool ?? snap.isCharged
            snap.onAC = (desc["Power Source State"] as? String) == kIOPSACPowerValue
            snap.timeToEmptyMin = intValue(desc["Time to Empty"]).flatMap { $0 > 0 ? $0 : nil }
            snap.timeToFullMin = intValue(desc["Time to Full Charge"]).flatMap { $0 > 0 ? $0 : nil }
            return
        }
        snap.supported = false
    }

    // MARK: - IORegistryEntry AppleSmartBattery(循环次数/健康度/功率)

    private static func readSmartBattery(into snap: inout BatterySnapshot) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanaged?.takeRetainedValue() as? [String: Any] else { return }

        snap.cycleCount = intValue(props["CycleCount"])
        snap.designCycleCount = intValue(props["DesignCycleCount9C"])
        let capacities = BatteryMath.capacities(props)
        snap.designCapacity = capacities.design
        snap.maxCapacity = capacities.max
        snap.healthPercent = BatteryMath.health(design: capacities.design, max: capacities.max)
        if let t = intValue(props["Temperature"]) ?? intValue(props["VirtualTemperature"]) {
            snap.temperatureC = Double(t) / 100
        }
        if let v = intValue(props["Voltage"]) {
            snap.voltageV = Double(v) / 1000
        }
        let mA = int64Value(props["InstantAmperage"]) ?? int64Value(props["Amperage"])
        if let mA, let voltageV = snap.voltageV {
            snap.wattageW = abs(voltageV * Double(mA) / 1000)
        }
        if let charger = props["ChargerData"] as? [String: Any] {
            snap.adapterWattage = intValue(charger["Wattage"])
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        (value as? NSNumber)?.int64Value
    }
}

@Observable
@MainActor
final class BatteryService {
    private(set) var supported = false
    private(set) var percent = 0
    private(set) var isCharging = false
    private(set) var isCharged = false
    private(set) var onAC = false
    private(set) var timeToEmptyMin: Int?
    private(set) var timeToFullMin: Int?
    private(set) var cycleCount: Int?
    private(set) var designCycleCount: Int?
    private(set) var designCapacity: Int?
    private(set) var maxCapacity: Int?
    private(set) var adapterWattage: Int?
    private(set) var healthPercent: Double?
    private(set) var temperatureC: Double?
    private(set) var voltageV: Double?
    private(set) var wattageW: Double?
    /// 系统当前生效的充电管理策略(充电上限/优化充电)
    private(set) var chargePolicy: ChargePolicy = .unknown
    /// 本次开始插电的时间,跨重启持久化;断开电源即清空
    private(set) var acConnectedSince: Date?

    private static let acSinceKey = "batteryACConnectedSince"
    private var notified80 = false
    private var task: Task<Void, Never>?
    /// 截图/测试用的临时实例不发通知
    private let alertsEnabled: Bool

    init(alertsEnabled: Bool = true) {
        self.alertsEnabled = alertsEnabled
        #if MACTOOL_SCREENSHOTS
        apply(ScreenshotSamples.battery)
        #else
        acConnectedSince = UserDefaults.standard.object(forKey: Self.acSinceKey) as? Date
        #endif
    }

    var percentText: String { supported ? "\(percent)%" : "--" }

    var symbolName: String {
        if isCharging { return "battery.100percent.bolt" }
        // 取最接近的档位
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var statusText: String {
        if isCharging { return "充电中" }
        if isCharged { return "已充满" }
        return onAC ? "使用电源适配器" : "使用电池"
    }

    /// 插电状态下显示本次已持续插电时长
    var acDurationText: String? {
        guard onAC, let acConnectedSince else { return nil }
        return DurationFormatter.uptime(Date().timeIntervalSince(acConnectedSince))
    }

    /// 按官方保养建议生成当前状态下的提示
    var careTips: [CareTip] {
        BatteryCare.tips(policy: chargePolicy, onAC: onAC,
                         acDuration: acConnectedSince.map { Date().timeIntervalSince($0) },
                         temperatureC: temperatureC, healthPercent: healthPercent)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                let snap = await Task.detached(priority: .utility) {
                    BatteryReader.snapshot()
                }.value
                guard let self, !Task.isCancelled else { return }
                self.apply(snap)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func apply(_ snap: BatterySnapshot) {
        supported = snap.supported
        percent = snap.percent
        isCharging = snap.isCharging
        isCharged = snap.isCharged
        onAC = snap.onAC
        timeToEmptyMin = snap.timeToEmptyMin
        timeToFullMin = snap.timeToFullMin
        cycleCount = snap.cycleCount
        designCycleCount = snap.designCycleCount
        designCapacity = snap.designCapacity
        maxCapacity = snap.maxCapacity
        adapterWattage = snap.adapterWattage
        healthPercent = snap.healthPercent
        temperatureC = snap.temperatureC
        voltageV = snap.voltageV
        wattageW = snap.wattageW
        chargePolicy = snap.chargePolicy
        trackACDuration()
        maybeNotify80()
        if supported, alertsEnabled {
            AlertMonitor.shared.check(batteryPercent: percent, onAC: onAC)
            if let temperatureC {
                AlertMonitor.shared.check(batteryTemperature: temperatureC)
            }
        }
    }

    /// 记录本次插电的起始时间(写 UserDefaults,重启后继续累计)
    private func trackACDuration() {
        if onAC {
            if acConnectedSince == nil {
                acConnectedSince = Date()
                UserDefaults.standard.set(acConnectedSince, forKey: Self.acSinceKey)
            }
        } else if acConnectedSince != nil {
            acConnectedSince = nil
            UserDefaults.standard.removeObject(forKey: Self.acSinceKey)
        }
    }

    // MARK: - 80% 充电提醒

    private func maybeNotify80() {
        if percent < 78 { notified80 = false }
        guard percent >= 80, isCharging, alertsEnabled,
              UserDefaults.standard.bool(forKey: AppSettings.notify80Key),
              !notified80 else { return }
        notified80 = true
        Notifier.post(id: "battery80", title: "电量已达 \(percent)%", body: "可以拔掉充电器,有助于延长电池寿命。")
    }
}
