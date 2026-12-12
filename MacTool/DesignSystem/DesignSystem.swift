import SwiftUI

/// 统一的语义色板：克制且一致，避免五颜六色造成的视觉杂乱
enum AppPalette {
    static let accent = Color.accentColor
    static let performance = Color.blue
    static let memory = Color.indigo
    static let healthy = Color.green
    static let warning = Color.orange
    static let danger = Color.red
}

/// 面板画布底面：浅色下提供柔和冷灰基底以衬托纯白卡片，暗色下保持通透材质
struct PanelCanvasModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            if colorScheme == .light {
                Color(nsColor: .windowBackgroundColor)
                    .overlay(Color.black.opacity(0.03))
            } else {
                Color.clear
            }
        }
    }
}

extension View {
    func panelCanvas() -> some View {
        modifier(PanelCanvasModifier())
    }
}

/// 统一的 Bento 卡片底面：浅色纯白微浮，暗色磨砂提亮 + 0.5pt 细腻描边
struct SurfaceBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(colorScheme == .dark ? Color.white.opacity(0.065) : Color(nsColor: .controlBackgroundColor))
            .overlay {
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065),
                    lineWidth: 0.5
                )
            }
            .shadow(
                color: colorScheme == .dark ? .black.opacity(0.25) : .black.opacity(0.045),
                radius: colorScheme == .dark ? 3 : 2,
                y: 1
            )
    }
}

/// 现代 Bento 卡片：标题、图标与右侧操作全部内嵌在卡片顶部，告别卡片外零散飘浮标题
struct BentoCard<Trailing: View, Content: View>: View {
    let title: String?
    let systemImage: String?
    var iconTint: Color = .secondary
    var padding: CGFloat = 12
    var spacing: CGFloat = 10
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content

    init(
        _ title: String? = nil,
        systemImage: String? = nil,
        iconTint: Color = .secondary,
        padding: CGFloat = 12,
        spacing: CGFloat = 10,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.padding = padding
        self.spacing = spacing
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                HStack(spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(iconTint)
                            .frame(width: 14)
                    }
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    trailing
                }
            }
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SurfaceBackground())
    }
}

extension BentoCard where Trailing == EmptyView {
    init(
        _ title: String? = nil,
        systemImage: String? = nil,
        iconTint: Color = .secondary,
        padding: CGFloat = 12,
        spacing: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.padding = padding
        self.spacing = spacing
        self.trailing = EmptyView()
        self.content = content()
    }
}

/// 轻量二级胶囊切换栏（避免与顶部主导航形成 Segmented 套娃）
struct SegmentedPillBar<Option: Hashable & CaseIterable & RawRepresentable>: View where Option.RawValue == String, Option.AllCases: RandomAccessCollection {
    @Binding var selection: Option
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Option.allCases), id: \.self) { option in
                let selected = selection == option
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        selection = option
                    }
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.2 : 0.06), radius: 1.5, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// 精致圆形多选勾选控件，替代原生生硬的灰色方框 Checkbox
struct SelectionCheck: View {
    let selected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(selected ? AppPalette.accent : Color.clear)
            Circle()
                .strokeBorder(selected ? AppPalette.accent : Color.secondary.opacity(0.35), lineWidth: 1.4)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 16, height: 16)
        .animation(.easeOut(duration: 0.12), value: selected)
    }
}

/// 统一的轻量 Switch 开关行（macOS Control Center 风格）
struct CompactSwitchRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// 统一渐变进度条
struct MetricMeter: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 5

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.08))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
                }
            }
    }
}

/// 统一内联反馈条
struct StatusBanner: View {
    enum Tone {
        case info, warning, error

        var color: Color {
            switch self {
            case .info: return .secondary
            case .warning: return .orange
            case .error: return .red
            }
        }

        var symbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    let text: String
    var tone: Tone = .info

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: tone.symbol)
                .foregroundStyle(tone.color)
            Text(text)
                .foregroundStyle(tone == .info ? .secondary : tone.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tone.color.opacity(tone == .info ? 0.07 : 0.12))
        )
    }
}

/// 统一小徽章（快捷键、计数、状态）
struct PillBadge: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.11), in: Capsule())
    }
}

/// 柔和悬停态按钮样式
struct SubtleHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.10 : hovering ? 0.05 : 0),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .onHover { hovering = $0 }
    }
}

/// 卡片内轻量分割线
struct SubtleDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 0.5)
    }
}
