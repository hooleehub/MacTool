import AppKit
import SwiftUI

/// 只收录导航和可随时撤销的操作。截图只进入工具页，不在搜索时申请录屏权限。
enum PanelAction: String, CaseIterable, Identifiable {
    case workbench = "工作台"
    case monitor = "系统监控"
    case battery = "电池与蓝牙"
    case cleaner = "清理面板"
    case tools = "实用工具"
    case clipboard = "剪贴板历史"
    case awake = "防休眠 30 分钟"
    case stop = "停止防休眠"
    case settings = "设置"

    var id: Self { self }

    var icon: String {
        switch self {
        case .workbench: "square.grid.2x2"
        case .monitor: AppModule.monitor.systemImage
        case .battery: AppModule.battery.systemImage
        case .cleaner: "sparkles"
        case .tools: "wrench.and.screwdriver"
        case .clipboard: AppModule.clipboard.systemImage
        case .awake: "cup.and.saucer"
        case .stop: "cup.and.saucer.fill"
        case .settings: "gearshape"
        }
    }

    private var module: AppModule? {
        switch self {
        case .monitor: .monitor
        case .battery: .battery
        case .cleaner: .cleaner
        case .clipboard: .clipboard
        default: nil
        }
    }

    func title(_ modules: Set<AppModule>) -> String {
        if self == .workbench && modules.contains(.staging) { return "工作台与暂存架" }
        if self == .tools && modules.contains(.capture) { return "工具与截图" }
        return rawValue
    }

    private func aliases(_ modules: Set<AppModule>) -> String {
        switch self {
        case .workbench: modules.contains(.staging) ? "home workbench staging shelf 文件 暂存" : "home workbench"
        case .monitor: "cpu gpu memory ram network disk monitor 内存 网速 网络 磁盘 进程"
        case .battery: "battery power bluetooth 电量 健康 充电"
        case .cleaner: "cleaner storage cache 清理 缓存 大文件 卸载"
        case .tools: modules.contains(.capture) ? "tools screenshot capture 贴图 截屏" : "tools"
        case .clipboard: "clipboard history paste 剪切板 复制 粘贴"
        case .awake, .stop: "sleep awake caffeine caffeinate 常亮"
        case .settings: "settings preferences permissions 偏好 权限"
        }
    }

    static func results(_ query: String, modules: Set<AppModule>, awake: Bool) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return allCases.filter { action in
            if let module = action.module, !modules.contains(module) { return false }
            if action == .awake && awake || action == .stop && !awake { return false }
            let text = action.title(modules) + " " + action.aliases(modules)
            return terms.allSatisfy { text.contains($0) }
        }
    }
}

@Observable @MainActor
final class ActionSearch {
    private(set) var isOpen = false
    var query = "" { didSet { selection = 0 } }
    private(set) var selection = 0

    func setOpen(_ open: Bool) {
        query = ""
        isOpen = open
    }

    var resultCount = 0

    func move(_ delta: Int) {
        selection = max(0, min(resultCount - 1, selection + delta))
    }

    func index(in results: [PanelAction]) -> Int? {
        results.isEmpty ? nil : min(selection, results.count - 1)
    }

    /// 仅接收当前面板发来的按键，中文输入法组词时把方向键和 Esc 留给输入法。
    func handle(_ event: NSEvent, composing: Bool) -> Bool {
        guard !composing else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "k" {
            if !event.isARepeat { setOpen(!isOpen) }
            return true
        }
        guard isOpen, flags.isEmpty else { return false }
        switch event.keyCode {
        case 53: setOpen(false)
        case 125: move(1)
        case 126: move(-1)
        default: return false
        }
        return true
    }
}

struct ActionSearchView: View {
    @Bindable var search: ActionSearch
    @Environment(ModuleRegistry.self) private var modules
    @Environment(ToolService.self) private var tools
    @FocusState private var focused: Bool
    let select: (PanelAction) -> Void

    private var results: [PanelAction] {
        PanelAction.results(search.query, modules: modules.enabledModules, awake: tools.caffeinating)
    }

    var body: some View {
        let actions = results
        let index = search.index(in: actions)
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索操作或页面", text: $search.query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        let current = results
                        if let i = search.index(in: current) { select(current[i]) }
                    }
                Button("取消") { search.setOpen(false) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(12)
            .background(SurfaceBackground())
            .padding(.bottom, 4)

            if actions.isEmpty {
                ContentUnavailableView("没有匹配的操作", systemImage: "magnifyingglass",
                                       description: Text("换个关键词，或在设置中检查模块开关。"))
            }
            ForEach(actions) { action in
                let selected = index.map { actions[$0] == action } ?? false
                Button { select(action) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: action.icon).frame(width: 20).foregroundStyle(Color.accentColor)
                        Text(action.title(modules.enabledModules))
                        Spacer()
                        if selected { Image(systemName: "return").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(selected ? Color.accentColor.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleHoverButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            SubtleDivider()
            Text("↑ ↓ 选择     ↩ 确认     Esc 返回").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .onChange(of: actions, initial: true) { _, items in
            search.resultCount = items.count
            search.move(0)
        }
        .onAppear { focused = true }
    }
}
