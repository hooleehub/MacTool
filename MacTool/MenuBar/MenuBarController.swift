import AppKit
import SwiftUI

/// 自绘菜单栏状态项，替代 MenuBarExtra：支持悬停展开、编程控制面板开关与按需渲染。
/// 交互模型：
/// - 鼠标悬停 → 延迟 0.2s 展开“临时”面板，鼠标离开面板和图标 0.6s 后自动收起
/// - 点击图标 → 切换“固定”面板，固定后不随鼠标离开收起，点击图标/点击外部/Esc 关闭
/// - 临时面板里点击任意内容 → 升级为固定
/// - 点击关闭后抑制悬停直到鼠标移出图标
@MainActor
final class MenuBarController: NSObject {
    static let shared = MenuBarController()

    static let hoverOpenKey = "menuBarHoverOpen"

    enum PanelState {
        case closed, transient, pinned
    }

    private(set) var state: PanelState = .closed
    var onPanelVisibilityChanged: ((Bool) -> Void)?

    private var statusItem: NSStatusItem?
    private var renderTimer: Timer?
    private var mouseTimer: Timer?
    private var mouseInsideSince: Date?
    private var lastMouseInside = Date.distantPast
    /// 点击图标关闭后鼠标还停在图标上，不能让悬停立刻又展开；移出图标后解除抑制
    private var hoverSuppressed = false
    /// 点击后短时间内不再触发悬停展开，避免点击和悬停计时赛跑
    private var lastIconClick = Date.distantPast
    private var localMonitor: Any?
    private var globalMonitor: Any?

    /// 脏检查缓存：只有渲染项或屏幕缩放因子变化时才调用 ImageRenderer
    private var lastRenderedItems: [MenuBarMetricsStrip.Item]?
    private var lastRenderedScale: CGFloat = 0

    private weak var metrics: SystemMetrics?
    private weak var battery: BatteryService?
    private weak var staging: FileStagingStore?
    private weak var modules: ModuleRegistry?

    static var hoverOpenEnabled: Bool {
        UserDefaults.standard.object(forKey: hoverOpenKey) as? Bool ?? true
    }

    func install(metrics: SystemMetrics, battery: BatteryService, staging: FileStagingStore, modules: ModuleRegistry) {
        self.metrics = metrics
        self.battery = battery
        self.staging = staging
        self.modules = modules

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        guard let button = item.button else { return }

        // 点击走系统按钮官方 action 通道，最可靠
        button.target = self
        button.action = #selector(statusItemClicked)

        renderLabel(force: true)
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.renderLabel() }
        }
        timer.tolerance = 0.25
        renderTimer = timer

        syncMouseTimer()
    }

    func setHoverOpenEnabled(_ enabled: Bool) {
        if !enabled {
            mouseInsideSince = nil
            hoverSuppressed = false
        }
        syncMouseTimer()
    }

    func refreshLabelNow() {
        renderLabel(force: true)
    }

    // MARK: - 状态切换

    func openPanel(_ newState: PanelState) {
        guard state == .closed else { return }
        state = newState
        lastMouseInside = Date()
        WorkshopPanelController.shared.show(anchor: buttonScreenFrame())
        installClickMonitors()
        syncMouseTimer()
        onPanelVisibilityChanged?(true)
    }

    func closePanel() {
        guard state != .closed else { return }
        state = .closed
        removeClickMonitors()
        WorkshopPanelController.shared.close()
        syncMouseTimer()
        onPanelVisibilityChanged?(false)
    }

    var panelVisible: Bool { state != .closed }

    @objc private func statusItemClicked() {
        lastIconClick = Date()
        if state == .closed {
            openPanel(.pinned)
        } else {
            hoverSuppressed = true
            closePanel()
        }
    }

    // MARK: - 悬停检测（按需启停定时器）

    private func syncMouseTimer() {
        let needsPolling = Self.hoverOpenEnabled || state == .transient
        if needsPolling {
            guard mouseTimer == nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollMouse() }
            }
            timer.tolerance = 0.05
            mouseTimer = timer
        } else {
            mouseTimer?.invalidate()
            mouseTimer = nil
            mouseInsideSince = nil
        }
    }

    /// 0.15s 轮询一次鼠标位置，在软件里实现悬停：
    /// - 在图标上停留 0.2s → 展开临时面板（拖着文件悬停也一样，露出暂存架）
    /// - 临时面板：鼠标离开图标和面板 0.6s → 自动收起
    private func pollMouse() {
        guard let buttonFrame = buttonScreenFrame() else { return }
        let mouse = NSEvent.mouseLocation
        let insideButton = buttonFrame.contains(mouse)

        if state == .closed {
            if !insideButton {
                mouseInsideSince = nil
                hoverSuppressed = false
                return
            }
            let isDragging = (NSEvent.pressedMouseButtons & 1) != 0
            // 拖着文件经过菜单栏图标时（即使关闭普通悬停展开，也若启用暂存架则极速展开工作台方便投放）
            let allowOpen = Self.hoverOpenEnabled || (isDragging && (modules?.isEnabled(.staging) ?? true))
            guard allowOpen, !hoverSuppressed,
                  Date().timeIntervalSince(lastIconClick) > 0.4 else { return }
            if mouseInsideSince == nil { mouseInsideSince = Date() }
            let delay: TimeInterval = isDragging ? 0.08 : 0.2
            if let since = mouseInsideSince, Date().timeIntervalSince(since) >= delay {
                mouseInsideSince = nil
                if isDragging, modules?.isEnabled(.staging) ?? true {
                    UserDefaults.standard.set(MenuBarView.Tab.workbench.rawValue, forKey: "panelTab")
                }
                openPanel(.transient)
            }
            return
        }

        let insidePanel = panelFrame().contains(mouse)
        if insideButton || insidePanel {
            lastMouseInside = Date()
        } else if state == .transient, Date().timeIntervalSince(lastMouseInside) > 0.6 {
            closePanel()
        }
    }

    // MARK: - 点击外部收起 / 点击内容固定

    private func installClickMonitors() {
        removeClickMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in self?.handleLocalClick(event) }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let mouse = NSEvent.mouseLocation
                if let buttonFrame = self.buttonScreenFrame(), buttonFrame.contains(mouse) { return }
                if self.panelFrame().contains(mouse) { return }
                self.closePanel()
            }
        }
    }

    private func handleLocalClick(_ event: NSEvent) {
        guard state != .closed else { return }
        let mouse = NSEvent.mouseLocation
        if panelFrame().contains(mouse) {
            // 在临时面板里点了内容，升级为固定
            if state == .transient {
                state = .pinned
                syncMouseTimer()
            }
        } else if let buttonFrame = buttonScreenFrame(), buttonFrame.contains(mouse) {
            // 图标上的点击由 button action 处理
        } else {
            closePanel()
        }
    }

    private func removeClickMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    // MARK: - 几何

    private func panelFrame() -> CGRect {
        WorkshopPanelController.shared.panelFrame
    }

    private func buttonScreenFrame() -> CGRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        let frameInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }

    // MARK: - 菜单栏图标渲染（带内容脏检查）

    private func stripItems() -> [MenuBarMetricsStrip.Item] {
        guard let metrics else { return [] }
        let defaults = UserDefaults.standard
        let monitorEnabled = modules?.isEnabled(.monitor) ?? true
        let batteryEnabled = modules?.isEnabled(.battery) ?? true

        func show(_ metric: MenuBarMetric) -> Bool {
            defaults.object(forKey: metric.storageKey) as? Bool ?? metric.defaultEnabled
        }

        var result: [MenuBarMetricsStrip.Item] = []
        if monitorEnabled {
            if show(.cpu) { result.append(.init(top: "CPU", bottom: metrics.cpuPercentText)) }
            if show(.gpu) { result.append(.init(top: "GPU", bottom: metrics.gpuPercentText)) }
            if show(.memory) { result.append(.init(top: "内存", bottom: metrics.memPercentText)) }
            if show(.network) {
                result.append(.init(
                    top: "↑ " + ByteFormatter.compactRate(metrics.netUpBps),
                    bottom: "↓ " + ByteFormatter.compactRate(metrics.netDownBps),
                    style: .stacked
                ))
            }
        }
        if batteryEnabled, show(.battery), let battery {
            result.append(.init(top: "电量", bottom: battery.percentText))
        }
        return result
    }

    /// 只有显示项文本或屏幕缩放变化时才调用 ImageRenderer，避免每秒无意义重绘
    private func renderLabel(force: Bool = false) {
        guard let button = statusItem?.button else { return }
        let items = stripItems()
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if !force, items == lastRenderedItems, scale == lastRenderedScale {
            return
        }
        lastRenderedItems = items
        lastRenderedScale = scale

        if items.isEmpty {
            button.image = NSImage(systemSymbolName: "wrench.and.screwdriver.fill", accessibilityDescription: "MacTool")
            button.image?.isTemplate = true
            return
        }
        let renderer = ImageRenderer(content: MenuBarMetricsStrip(items: items))
        renderer.scale = scale
        guard let image = renderer.nsImage else { return }
        image.isTemplate = true
        button.image = image
    }
}

/// 菜单栏图标内容：每项占一格，上方小字名 + 下方数值；网速用上下两行等大小字
struct MenuBarMetricsStrip: View {
    struct Item: Equatable {
        enum Style: Equatable { case labeled, stacked }
        let top: String
        let bottom: String
        var style: Style = .labeled
    }

    let items: [Item]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                switch item.style {
                case .labeled:
                    VStack(spacing: -1) {
                        Text(item.top)
                            .font(.system(size: 8, weight: .medium))
                        Text(item.bottom)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .fixedSize()
                    }
                    // 最小宽度按 "88%" 预留，数字变化时不抖动；"100%" 时自动变宽不截断
                    .frame(minWidth: 26)
                case .stacked:
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.top)
                        Text(item.bottom)
                    }
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .fixedSize()
                    .frame(minWidth: 40, alignment: .leading)
                }
            }
        }
        .foregroundStyle(.black)
        .frame(height: 22)
    }
}
