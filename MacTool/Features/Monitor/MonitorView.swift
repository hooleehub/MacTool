import SwiftUI

struct MonitorView: View {
    @Environment(SystemMetrics.self) private var metrics
    @Environment(ProcessMonitor.self) private var processes
    @Environment(SpeedTestService.self) private var speedTest

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                cpuCard
                if metrics.gpuUsage != nil {
                    gpuCard
                }
                memoryCard
                diskCard
                networkCard
                if let message = processes.message {
                    StatusBanner(text: message)
                }
                Text("已运行 \(DurationFormatter.uptime(metrics.uptime))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { processes.start() }
        .onDisappear { processes.stop() }
    }

    // MARK: - CPU

    private var cpuCard: some View {
        MonitorCard(title: "CPU", systemImage: "cpu", value: metrics.cpuPercentText, iconTint: AppPalette.performance) {
            UsageChart(points: metrics.cpuHistory, color: AppPalette.performance)
            HStack(spacing: 12) {
                StatText(label: "用户", value: SystemMetrics.percent(metrics.cpuUser), color: AppPalette.performance)
                StatText(label: "系统", value: SystemMetrics.percent(metrics.cpuSystem), color: AppPalette.danger)
                Spacer()
                if metrics.loadAverage.count == 3 {
                    StatText(label: "负载", value: metrics.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " "))
                }
            }
            if !metrics.perCore.isEmpty {
                CoreBars(values: metrics.perCore)
            }
            ProcessList(
                title: "占用最高",
                entries: processes.topCPU,
                value: { String(format: "%.1f%%", $0.cpu) },
                onTerminate: processes.terminate
            )
        }
    }

    // MARK: - GPU

    private var gpuCard: some View {
        MonitorCard(title: "GPU", systemImage: "cube.transparent", value: metrics.gpuPercentText, iconTint: .teal) {
            UsageChart(points: metrics.gpuHistory, color: .teal)
        }
    }

    // MARK: - 内存

    private var memoryCard: some View {
        MonitorCard(title: "内存", systemImage: "memorychip", value: metrics.memPercentText, iconTint: AppPalette.memory) {
            UsageChart(points: metrics.memHistory, color: AppPalette.memory)
            HStack {
                Text("\(ByteFormatter.string(metrics.memUsed)) / \(ByteFormatter.string(metrics.memTotal))")
                Spacer()
                if metrics.swapUsed > 0 {
                    Text("交换 \(ByteFormatter.string(metrics.swapUsed))")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                StatText(label: "App", value: ByteFormatter.string(metrics.memApp), color: AppPalette.memory)
                StatText(label: "联动", value: ByteFormatter.string(metrics.memWired), color: AppPalette.warning)
                StatText(label: "压缩", value: ByteFormatter.string(metrics.memCompressed), color: .gray)
                Spacer()
            }
            ProcessList(
                title: "占用最高",
                entries: processes.topMemory,
                value: { ByteFormatter.string($0.memBytes) },
                onTerminate: processes.terminate
            )
        }
    }

    // MARK: - 磁盘

    private var diskCard: some View {
        let fraction = metrics.diskTotal > 0 ? Double(metrics.diskUsed) / Double(metrics.diskTotal) : 0
        return MonitorCard(title: "磁盘", systemImage: "internaldrive", value: SystemMetrics.percent(fraction), iconTint: AppPalette.warning) {
            MetricMeter(fraction: fraction, color: fraction > 0.85 ? AppPalette.danger : AppPalette.warning, height: 6)
            HStack {
                Text("已用 \(ByteFormatter.string(metrics.diskUsed)),可用 \(ByteFormatter.string(metrics.diskTotal - min(metrics.diskTotal, metrics.diskUsed)))")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                StatText(label: "读", value: ByteFormatter.rate(metrics.diskReadBps), color: .green)
                StatText(label: "写", value: ByteFormatter.rate(metrics.diskWriteBps), color: .orange)
                Spacer()
            }
        }
    }

    // MARK: - 网络

    private var networkCard: some View {
        MonitorCard(title: "网络", systemImage: "network", value: nil) {
            HStack {
                Label(ByteFormatter.rate(metrics.netDownBps), systemImage: "arrow.down")
                    .foregroundStyle(.green)
                Spacer()
                Label(ByteFormatter.rate(metrics.netUpBps), systemImage: "arrow.up")
                    .foregroundStyle(.blue)
            }
            .font(.callout.monospacedDigit())
            NetworkChart(points: metrics.netHistory)
            VStack(spacing: 3) {
                InfoRow(label: "本机 IP", value: metrics.localIP ?? "未连接", copyable: metrics.localIP != nil)
                HStack {
                    Text("公网 IP").foregroundStyle(.secondary)
                    Spacer()
                    if metrics.fetchingPublicIP {
                        ProgressView().controlSize(.mini)
                    } else if let ip = metrics.publicIP {
                        Text(ip).textSelection(.enabled)
                        if ip.first?.isNumber == true || ip.contains(":") {
                            CopyButton(text: ip)
                        }
                    } else {
                        Button("点击获取") { Task { await metrics.fetchPublicIP() } }
                            .buttonStyle(.link)
                    }
                }
                InfoRow(label: "开机以来", value: "↓ \(ByteFormatter.string(metrics.netTotalDown))  ↑ \(ByteFormatter.string(metrics.netTotalUp))")
            }
            .font(.caption)
            Divider()
            speedTestSection
        }
    }

    private var speedTestSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("网络测速")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                if speedTest.running {
                    ProgressView().controlSize(.mini)
                    if let started = speedTest.startedAt {
                        Text("测速中 \(started, style: .timer)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Button("取消") { speedTest.cancel() }
                        .buttonStyle(.link)
                        .font(.caption)
                } else {
                    Button(speedTest.result == nil ? "开始测速" : "重新测速") { speedTest.start() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("使用系统自带的 networkQuality,约需 20 秒,会消耗一定流量")
                }
            }
            if let error = speedTest.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let result = speedTest.result {
                HStack(spacing: 12) {
                    StatText(label: "下载", value: ByteFormatter.mbps(result.downloadBps), color: .green)
                    StatText(label: "上传", value: ByteFormatter.mbps(result.uploadBps), color: .blue)
                    Spacer()
                }
                HStack(spacing: 12) {
                    if let latency = result.latencyMs {
                        StatText(label: "延迟", value: String(format: "%.0f ms", latency))
                    }
                    if let rpm = result.responsivenessRPM, let level = result.responsivenessLevel {
                        StatText(label: "响应性", value: "\(level)(\(Int(rpm)) RPM)")
                            .help("负载下每分钟可完成的往返次数,越高越好(苹果标准:<200 低,>1000 高)")
                    }
                    Spacer()
                    Text(result.date, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}
