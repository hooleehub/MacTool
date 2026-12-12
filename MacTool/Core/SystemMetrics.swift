import Darwin
import Foundation
import IOKit

struct MetricPoint: Identifiable, Equatable {
    let time: Date
    let value: Double
    var id: Date { time }
}

struct NetPoint: Identifiable, Equatable {
    let time: Date
    let down: Double
    let up: Double
    var id: Date { time }
}

struct CPUSample: Equatable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64
}

/// 按需采样范围：面板收起时仅采集菜单栏与告警真正需要的维度，显著降低后台 IOKit/sysctl 开销
struct SamplingScope: OptionSet, Sendable, Equatable {
    let rawValue: UInt8

    static let cpu     = SamplingScope(rawValue: 1 << 0)
    static let gpu     = SamplingScope(rawValue: 1 << 1)
    static let memory  = SamplingScope(rawValue: 1 << 2)
    static let disk    = SamplingScope(rawValue: 1 << 3)
    static let network = SamplingScope(rawValue: 1 << 4)
    static let full: SamplingScope = [.cpu, .gpu, .memory, .disk, .network]
}

/// 一次后台采样的结果,回主线程再写入 Observable 属性
struct MetricsSnapshot: Sendable {
    let now: Date
    let scope: SamplingScope
    let cpuUsage: Double
    let cpuUser: Double
    let cpuSystem: Double
    let perCore: [Double]
    let loadAverage: [Double]
    let gpuUsage: Double?
    let memUsed: UInt64
    let memApp: UInt64
    let memWired: UInt64
    let memCompressed: UInt64
    let swapUsed: UInt64
    let diskUsed: UInt64
    let diskTotal: UInt64
    let diskReadBps: Double
    let diskWriteBps: Double
    let netDownBps: Double
    let netUpBps: Double
    let netTotalDown: UInt64
    let netTotalUp: UInt64
    let localIP: String?
}

/// 纯计算逻辑,独立于 actor 便于测试
enum MetricMath {
    /// 两次采样差值 -> CPU 繁忙占比 (0...1)
    static func cpuUsage(prev: CPUSample, cur: CPUSample) -> Double {
        let b = cpuBreakdown(prev: prev, cur: cur)
        return b.user + b.system
    }

    /// 两次采样差值 -> (用户态含 nice, 系统态) 占比
    static func cpuBreakdown(prev: CPUSample, cur: CPUSample) -> (user: Double, system: Double) {
        let dUser = cur.user &- prev.user
        let dSystem = cur.system &- prev.system
        let dIdle = cur.idle &- prev.idle
        let dNice = cur.nice &- prev.nice
        let total = dUser &+ dSystem &+ dIdle &+ dNice
        guard total > 0 else { return (0, 0) }
        return (Double(dUser &+ dNice) / Double(total), Double(dSystem) / Double(total))
    }

    /// 单调递增计数器的速率;计数器回绕或重置时返回 0
    static func rate(prev: UInt64, cur: UInt64, seconds: Double) -> Double {
        guard seconds > 0, cur >= prev else { return 0 }
        return Double(cur - prev) / seconds
    }
}

/// Mach / IOKit / sysctl 采样放在后台 actor,避免卡住菜单栏
actor MetricsSampler {
    private var prevCPU: [CPUSample] = []
    private var prevNet: (rx: UInt64, tx: UInt64, time: Date)?
    private var prevDisk: (read: UInt64, write: UInt64, time: Date)?
    /// 首次采样只有计数器没有差值,CPU 等保持上一帧对外可见值
    private var last: MetricsSnapshot?

    func sample(scope: SamplingScope = .full) -> MetricsSnapshot {
        let now = Date()
        let previous = last
        let cpu = scope.contains(.cpu) ? sampleCPU() : nil
        let gpu = scope.contains(.gpu) ? sampleGPU() : previous?.gpuUsage
        let mem = scope.contains(.memory) ? sampleMemory() : nil
        let disk = scope.contains(.disk) ? sampleDisk(now) : nil
        let net = scope.contains(.network) ? sampleNetwork(now) : nil
        let snap = MetricsSnapshot(
            now: now,
            scope: scope,
            cpuUsage: (cpu?.ready == true ? cpu?.usage : nil) ?? (previous?.cpuUsage ?? 0),
            cpuUser: (cpu?.ready == true ? cpu?.user : nil) ?? (previous?.cpuUser ?? 0),
            cpuSystem: (cpu?.ready == true ? cpu?.system : nil) ?? (previous?.cpuSystem ?? 0),
            perCore: (cpu?.ready == true ? cpu?.perCore : nil) ?? (previous?.perCore ?? []),
            loadAverage: cpu?.loadAverage ?? (previous?.loadAverage ?? []),
            gpuUsage: gpu,
            memUsed: mem?.used ?? (previous?.memUsed ?? 0),
            memApp: mem?.app ?? (previous?.memApp ?? 0),
            memWired: mem?.wired ?? (previous?.memWired ?? 0),
            memCompressed: mem?.compressed ?? (previous?.memCompressed ?? 0),
            swapUsed: mem?.swap ?? (previous?.swapUsed ?? 0),
            diskUsed: disk?.used ?? (previous?.diskUsed ?? 0),
            diskTotal: disk?.total ?? (previous?.diskTotal ?? 0),
            diskReadBps: disk?.readBps ?? (previous?.diskReadBps ?? 0),
            diskWriteBps: disk?.writeBps ?? (previous?.diskWriteBps ?? 0),
            netDownBps: net?.downBps ?? (previous?.netDownBps ?? 0),
            netUpBps: net?.upBps ?? (previous?.netUpBps ?? 0),
            netTotalDown: net?.totalDown ?? (previous?.netTotalDown ?? 0),
            netTotalUp: net?.totalUp ?? (previous?.netTotalUp ?? 0),
            localIP: net?.localIP ?? previous?.localIP
        )
        last = snap
        return snap
    }

    // MARK: - CPU

    private func sampleCPU() -> (ready: Bool, usage: Double, user: Double, system: Double, perCore: [Double], loadAverage: [Double]) {
        var cpuCount: mach_msg_type_number_t = 0
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &cpuInfoCount)
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return (false, 0, 0, 0, [], [])
        }
        defer {
            let size = vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), size)
        }

        var cores = [CPUSample]()
        cores.reserveCapacity(Int(cpuCount))
        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(cpuCount) {
            let base = stride * i
            cores.append(CPUSample(
                user: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                system: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                idle: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                nice: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            ))
        }

        var ready = false
        var usage = 0.0
        var user = 0.0
        var system = 0.0
        var perCore: [Double] = []
        if prevCPU.count == cores.count, !cores.isEmpty {
            var usages = [Double]()
            var userSum = 0.0
            var systemSum = 0.0
            for (prev, cur) in zip(prevCPU, cores) {
                let b = MetricMath.cpuBreakdown(prev: prev, cur: cur)
                usages.append(b.user + b.system)
                userSum += b.user
                systemSum += b.system
            }
            let n = Double(usages.count)
            perCore = usages
            user = userSum / n
            system = systemSum / n
            usage = user + system
            ready = true
        }
        prevCPU = cores

        var loads = [Double](repeating: 0, count: 3)
        let loadAverage = getloadavg(&loads, 3) == 3 ? loads : []
        return (ready, usage, user, system, perCore, loadAverage)
    }

    // MARK: - GPU

    private func sampleGPU() -> Double? {
        var best: Double?
        forEachService(matching: "IOAccelerator") { service in
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let util = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { return }
            best = max(best ?? 0, util)
        }
        return best.map { min(1, max(0, $0 / 100)) }
    }

    // MARK: - 内存

    private func sampleMemory() -> (used: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, swap: UInt64) {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return (0, 0, 0, 0, 0)
        }

        var pageSize = vm_size_t(0)
        host_page_size(mach_host_self(), &pageSize)
        let p = UInt64(pageSize)
        // 与"活动监视器"一致:App 内存(internal - purgeable) + 联动 + 压缩
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let memApp = (internalPages > purgeable ? internalPages - purgeable : 0) * p
        let memWired = UInt64(stats.wire_count) * p
        let memCompressed = UInt64(stats.compressor_page_count) * p
        let memUsed = memApp + memWired + memCompressed

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        var swapUsed: UInt64 = 0
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            swapUsed = swap.xsu_used
        }
        return (memUsed, memApp, memWired, memCompressed, swapUsed)
    }

    // MARK: - 磁盘

    private func sampleDisk(_ now: Date) -> (used: UInt64, total: UInt64, readBps: Double, writeBps: Double) {
        var diskTotal: UInt64 = 0
        var diskUsed: UInt64 = 0
        let root = URL(fileURLWithPath: "/")
        if let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = values.volumeTotalCapacity,
           let free = values.volumeAvailableCapacityForImportantUsage {
            diskTotal = UInt64(max(0, total))
            diskUsed = UInt64(max(0, Int64(total) - free))
        }

        var read: UInt64 = 0
        var write: UInt64 = 0
        forEachService(matching: "IOBlockStorageDriver") { service in
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { return }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        var readBps = 0.0
        var writeBps = 0.0
        if let prev = prevDisk {
            let dt = now.timeIntervalSince(prev.time)
            readBps = MetricMath.rate(prev: prev.read, cur: read, seconds: dt)
            writeBps = MetricMath.rate(prev: prev.write, cur: write, seconds: dt)
        }
        prevDisk = (read, write, now)
        return (diskUsed, diskTotal, readBps, writeBps)
    }

    // MARK: - 网络

    private func sampleNetwork(_ now: Date) -> (downBps: Double, upBps: Double, totalDown: UInt64, totalUp: UInt64, localIP: String?) {
        let (rx, tx) = Self.interfaceCounters()
        var downBps = 0.0
        var upBps = 0.0
        if let prev = prevNet {
            let dt = now.timeIntervalSince(prev.time)
            downBps = MetricMath.rate(prev: prev.rx, cur: rx, seconds: dt)
            upBps = MetricMath.rate(prev: prev.tx, cur: tx, seconds: dt)
        }
        prevNet = (rx, tx, now)
        return (downBps, upBps, rx, tx, Self.primaryIPv4())
    }

    /// 通过 NET_RT_IFLIST2 读取 64 位计数(getifaddrs 的 if_data 是 32 位,超过 4GB 会回绕)。
    /// 只统计 en*(Wi-Fi/以太网),避免 VPN 隧道重复计数
    private static func interfaceCounters() -> (UInt64, UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return (0, 0) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if if_indextoname(UInt32(msg.ifm_index), &nameBuffer) != nil,
                       String(cString: nameBuffer).hasPrefix("en") {
                        rx += msg.ifm_data.ifi_ibytes
                        tx += msg.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (rx, tx)
    }

    private static func primaryIPv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0 else { return nil }
        defer { freeifaddrs(addrs) }
        var cursor = addrs
        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    // MARK: - IOKit

    private func forEachService(matching className: String, _ body: (io_object_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != IO_OBJECT_NULL {
            body(service)
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
    }
}

@Observable
@MainActor
final class SystemMetrics {
    // CPU
    private(set) var cpuUsage: Double = 0            // 0...1
    private(set) var cpuUser: Double = 0
    private(set) var cpuSystem: Double = 0
    private(set) var perCore: [Double] = []          // 每核 0...1
    private(set) var cpuHistory: [MetricPoint] = []  // 0...100
    private(set) var loadAverage: [Double] = []

    // GPU(Apple Silicon / 部分 Intel 机型可读)
    private(set) var gpuUsage: Double?               // 0...1
    private(set) var gpuHistory: [MetricPoint] = []

    // 内存
    private(set) var memUsed: UInt64 = 0
    private(set) var memApp: UInt64 = 0
    private(set) var memWired: UInt64 = 0
    private(set) var memCompressed: UInt64 = 0
    private(set) var swapUsed: UInt64 = 0
    private(set) var memHistory: [MetricPoint] = []

    // 磁盘
    private(set) var diskUsed: UInt64 = 0
    private(set) var diskTotal: UInt64 = 0
    private(set) var diskReadBps: Double = 0
    private(set) var diskWriteBps: Double = 0

    // 网络
    private(set) var netDownBps: Double = 0
    private(set) var netUpBps: Double = 0
    private(set) var netTotalDown: UInt64 = 0
    private(set) var netTotalUp: UInt64 = 0
    private(set) var netHistory: [NetPoint] = []
    private(set) var localIP: String?
    private(set) var publicIP: String?
    private(set) var fetchingPublicIP = false

    private var task: Task<Void, Never>?
    private let sampler = MetricsSampler()
    private let historyLimit = 90
    /// 截图/测试用的临时实例不发通知
    private let alertsEnabled: Bool
    /// 由宿主注入按需采样策略；默认全量（测试/截图无须额外配置）
    @ObservationIgnored var scopeProvider: (() -> SamplingScope)?

    init(alertsEnabled: Bool = true) {
        self.alertsEnabled = alertsEnabled
        #if MACTOOL_SCREENSHOTS
        for sample in ScreenshotSamples.metrics { apply(sample) }
        #endif
    }

    #if MACTOOL_SCREENSHOTS
    var memTotal: UInt64 { ScreenshotSamples.memory }
    var uptime: TimeInterval { 18_900 }
    #else
    var memTotal: UInt64 { ProcessInfo.processInfo.physicalMemory }
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    #endif
    var cpuPercentText: String { Self.percent(cpuUsage) }
    var memPercentText: String { Self.percent(memFraction) }
    var gpuPercentText: String { gpuUsage.map(Self.percent) ?? "--" }
    var memFraction: Double {
        guard memTotal > 0 else { return 0 }
        return min(1, Double(memUsed) / Double(memTotal))
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    func start() {
        guard task == nil else { return }
        let sampler = self.sampler
        task = Task { [weak self] in
            while !Task.isCancelled {
                let scope = self?.scopeProvider?() ?? .full
                if !scope.isEmpty {
                    let snap = await sampler.sample(scope: scope)
                    guard let self, !Task.isCancelled else { return }
                    self.apply(snap)
                }
                try? await Task.sleep(for: .seconds(AppSettings.refreshIntervalValue))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// 面板刚展开时立即补采一次全量数据，避免用户看到旧缓存
    func sampleNow(scope: SamplingScope = .full) {
        let sampler = self.sampler
        Task { [weak self] in
            let snap = await sampler.sample(scope: scope)
            self?.apply(snap)
        }
    }

    func fetchPublicIP() async {
        guard !fetchingPublicIP, let url = URL(string: "https://api.ipify.org") else { return }
        fetchingPublicIP = true
        defer { fetchingPublicIP = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            publicIP = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            publicIP = "获取失败"
        }
    }

    private func apply(_ snap: MetricsSnapshot) {
        cpuUsage = snap.cpuUsage
        cpuUser = snap.cpuUser
        cpuSystem = snap.cpuSystem
        perCore = snap.perCore
        loadAverage = snap.loadAverage
        gpuUsage = snap.gpuUsage
        memUsed = snap.memUsed
        memApp = snap.memApp
        memWired = snap.memWired
        memCompressed = snap.memCompressed
        swapUsed = snap.swapUsed
        diskUsed = snap.diskUsed
        diskTotal = snap.diskTotal
        diskReadBps = snap.diskReadBps
        diskWriteBps = snap.diskWriteBps
        netDownBps = snap.netDownBps
        netUpBps = snap.netUpBps
        netTotalDown = snap.netTotalDown
        netTotalUp = snap.netTotalUp
        localIP = snap.localIP

        if snap.scope.contains(.cpu) {
            append(&cpuHistory, MetricPoint(time: snap.now, value: snap.cpuUsage * 100))
        }
        if snap.scope.contains(.memory) {
            append(&memHistory, MetricPoint(time: snap.now, value: memFraction * 100))
        }
        if snap.scope.contains(.gpu), let gpuUsage = snap.gpuUsage {
            append(&gpuHistory, MetricPoint(time: snap.now, value: gpuUsage * 100))
        }
        if snap.scope.contains(.network) {
            append(&netHistory, NetPoint(time: snap.now, down: snap.netDownBps, up: snap.netUpBps))
        }
        if alertsEnabled {
            AlertMonitor.shared.check(cpuUsage: cpuUsage, memFraction: memFraction, diskUsed: diskUsed, diskTotal: diskTotal)
        }
    }

    private func append<T>(_ history: inout [T], _ point: T) {
        history.append(point)
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }
}
