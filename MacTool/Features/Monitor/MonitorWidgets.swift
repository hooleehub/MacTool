import Charts
import SwiftUI

struct MonitorCard<Content: View>: View {
    let title: String
    let systemImage: String
    let value: String?
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .padding(.top, 2)
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                if let value {
                    Text(value)
                        .font(.callout.monospacedDigit().bold())
                }
            }
        }
    }
}

struct StatText: View {
    let label: String
    let value: String
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.caption)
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
                .foregroundStyle(color.opacity(0.2))
            LineMark(x: .value("时间", point.time), y: .value("占用", point.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.2))
        }
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { _ in
                AxisGridLine().foregroundStyle(.quaternary)
            }
        }
        .frame(height: 50)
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
                .lineStyle(StrokeStyle(lineWidth: 1.2))
        }
        .chartForegroundStyleScale(["下载": Color.green, "上传": Color.blue])
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 44)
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
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(color(values[index]))
                            .frame(height: max(1.5, geo.size.height * values[index]))
                    }
                }
                .background(RoundedRectangle(cornerRadius: 1.5).fill(.quaternary.opacity(0.5)))
            }
        }
        .frame(height: 26)
        .help("每个核心的占用")
    }

    private func color(_ usage: Double) -> Color {
        switch usage {
        case ..<0.5: return .blue
        case ..<0.8: return .orange
        default: return .red
        }
    }
}

struct ProcessList: View {
    let title: String
    let entries: [ProcessEntry]
    let value: (ProcessEntry) -> String
    let onTerminate: (ProcessEntry) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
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
                .font(.caption)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("结束进程 \(info?.name ?? entry.name)") { onTerminate(entry) }
                }
                .help("右键可结束进程(PID \(entry.pid))")
            }
        }
    }
}
