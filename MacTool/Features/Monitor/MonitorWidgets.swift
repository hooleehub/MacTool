import Charts
import SwiftUI

struct MonitorCard<Content: View>: View {
    let title: String
    let systemImage: String
    let value: String?
    var iconTint: Color = AppPalette.accent
    @ViewBuilder let content: Content

    var body: some View {
        BentoCard(title, systemImage: systemImage, iconTint: iconTint, padding: 12, spacing: 9) {
            if let value {
                Text(value)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
        } content: {
            content
        }
    }
}

struct StatText: View {
    let label: String
    let value: String
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().foregroundStyle(.primary)
        }
        .font(.system(size: 11))
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var copyable = false

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
            if copyable {
                CopyButton(text: value)
            }
        }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? .green : .secondary)
                .frame(width: 12)
        }
        .buttonStyle(.borderless)
        .help("复制")
    }
}

struct UsageChart: View {
    let points: [MetricPoint]
    let color: Color

    var body: some View {
        Chart(points) { point in
            AreaMark(x: .value("时间", point.time), y: .value("占用", point.value))
                .foregroundStyle(
                    LinearGradient(
                        colors: [color.opacity(0.24), color.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            LineMark(x: .value("时间", point.time), y: .value("占用", point.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [50]) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(.primary.opacity(0.08))
            }
        }
        .frame(height: 46)
    }
}

struct NetworkChart: View {
    let points: [NetPoint]

    private struct Sample: Identifiable {
        let time: Date
        let value: Double
        let kind: String
        var id: String { "\(kind)-\(time.timeIntervalSince1970)" }
    }

    private var samples: [Sample] {
        points.flatMap {
            [Sample(time: $0.time, value: $0.down, kind: "下载"), Sample(time: $0.time, value: $0.up, kind: "上传")]
        }
    }

    var body: some View {
        Chart(samples) { sample in
            LineMark(x: .value("时间", sample.time), y: .value("速率", sample.value))
                .foregroundStyle(by: .value("方向", sample.kind))
                .lineStyle(StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        .chartForegroundStyleScale(["下载": AppPalette.healthy, "上传": AppPalette.performance])
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 42)
    }
}

struct CoreBars: View {
    let values: [Double]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(values.indices, id: \.self) { index in
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(color(values[index]).gradient)
                            .frame(height: max(2, geo.size.height * values[index]))
                    }
                }
                .background(RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
        }
        .frame(height: 22)
        .help("每个核心的占用")
    }

    private func color(_ usage: Double) -> Color {
        switch usage {
        case ..<0.5: return AppPalette.performance
        case ..<0.8: return AppPalette.warning
        default: return AppPalette.danger
        }
    }
}

struct ProcessList: View {
    let title: String
    let entries: [ProcessEntry]
    let value: (ProcessEntry) -> String
    let onTerminate: (ProcessEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SubtleDivider()
                .padding(.vertical, 2)
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.tertiary)
            if entries.isEmpty {
                Text("读取中…")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(entries) { entry in
                let info = ProcessMonitor.appInfo(for: entry.pid)
                HStack(spacing: 6) {
                    if let icon = info?.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "terminal")
                            .font(.system(size: 10))
                            .frame(width: 14, height: 14)
                            .foregroundStyle(.secondary)
                    }
                    Text(info?.name ?? entry.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(value(entry))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5))
                .padding(.vertical, 1)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("结束进程 \(info?.name ?? entry.name)") { onTerminate(entry) }
                }
                .help("右键可结束进程 (PID \(entry.pid))")
            }
        }
    }
}
