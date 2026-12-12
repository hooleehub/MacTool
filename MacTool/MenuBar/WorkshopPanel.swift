import AppKit
import SwiftUI

/// 工作台面板窗口：无边框、不激活 App（前台应用保持焦点），贴在菜单栏图标下方。
@MainActor
final class WorkshopPanelController {
    static let shared = WorkshopPanelController()

    let search = ActionSearch()
    private var panel: KeyablePanel?
    let size = NSSize(width: 380, height: 560)

    var panelFrame: CGRect {
        panel?.frame ?? .zero
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    /// 面板内容只装一次，environment 注入在创建时完成
    func install(content: AnyView) {
        // 不能用 .popUpMenu（吞掉对图标的点击），不能加 .transient（点击状态项短暂激活后失活会被系统藏起）
        let panel = PanelKit.makePanel(.init(size: size, level: .statusBar, transient: false, movable: false))
        panel.keyHandler = { [weak panel, search] event in
            let composing = (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true
            if composing { return false }
            if search.handle(event, composing: composing) { return true }
            // 未处于搜索状态时，Esc 才关闭面板
            if event.keyCode == 53 {
                Task { @MainActor in MenuBarController.shared.closePanel() }
                return true
            }
            return false
        }
        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
    }

    /// anchor 是菜单栏图标的屏幕坐标；没有就用鼠标所在屏幕顶部居中
    func show(anchor: CGRect?) {
        guard let panel else { return }
        panel.setFrameOrigin(PanelKit.originBelowMenuBar(anchor: anchor, size: size))
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    func openSearch() {
        panel?.makeKey()
        search.setOpen(true)
    }

    func close() {
        search.setOpen(false)
        panel?.orderOut(nil)
    }
}
