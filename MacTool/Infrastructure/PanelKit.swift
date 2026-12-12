import AppKit
import SwiftUI

/// 无边框 + 不激活的浮窗默认不能成为 key window，输入框收不到键盘；
/// 放开 `canBecomeKey` 并允许提前拦截导航/关闭按键。
final class KeyablePanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
}

/// 统一浮窗配置工厂与多屏坐标计算，消除各浮窗控制器的重复模板代码
@MainActor
enum PanelKit {
    struct Configuration {
        var size: NSSize
        var level: NSWindow.Level = .floating
        var transient: Bool = true
        var movable: Bool = false
    }

    static func makePanel(_ config: Configuration) -> KeyablePanel {
        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: config.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = config.level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = config.movable
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if config.transient {
            behavior.insert(.transient)
        }
        panel.collectionBehavior = behavior
        return panel
    }

    /// 菜单栏状态项下方锚点定位（自动限制在目标屏幕可见区域内）
    static func originBelowMenuBar(anchor: CGRect?, size: NSSize, margin: CGFloat = 6, gap: CGFloat = 4) -> NSPoint {
        let fallbackScreen = screenUnderMouse()
        let screen: NSScreen?
        if let anchor {
            screen = NSScreen.screens.first(where: { NSMouseInRect(NSPoint(x: anchor.midX, y: anchor.midY), $0.frame, false) }) ?? fallbackScreen
        } else {
            screen = fallbackScreen
        }
        guard let visible = screen?.visibleFrame else { return .zero }
        if let anchor {
            let x = min(max(anchor.midX - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
            let y = min(anchor.minY - size.height - gap, visible.maxY - size.height - margin)
            return NSPoint(x: x, y: max(y, visible.minY + margin))
        }
        let x = visible.midX - size.width / 2
        let y = visible.maxY - size.height - margin
        return NSPoint(x: x, y: max(y, visible.minY + margin))
    }

    /// 鼠标附近弹窗定位（用于剪贴板等快捷键呼出面板）
    static func originNearMouse(size: NSSize, margin: CGFloat = 8, verticalGap: CGFloat = 12) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let visible = screenUnderMouse()?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let x = min(max(mouse.x - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
        let y = min(max(mouse.y - size.height - verticalGap, visible.minY + margin), visible.maxY - size.height - margin)
        return NSPoint(x: x, y: y)
    }

    /// 鼠标所在屏幕右下角浮窗定位（用于截图预览浮窗）
    static func originBottomRight(size: NSSize, margin: CGFloat = 16) -> NSPoint {
        let visible = screenUnderMouse()?.visibleFrame ?? NSRect(origin: .zero, size: size)
        return NSPoint(x: visible.maxX - size.width - margin, y: visible.minY + margin)
    }

    static func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}
