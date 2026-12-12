import AppKit
import SwiftUI

/// 手工托管的设置窗口控制器：
/// macOS 14+ 起 SwiftUI Settings 场景不再响应旧的 `showSettingsWindow:` selector，
/// 且工作台面板是手工托管的 NSHostingView（拿不到 `@Environment(\.openSettings)`），
/// 直接用标准 NSWindow 承载 SettingsView，确保在 LSUIElement 菜单栏应用下始终可靠弹出并获得焦点。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show() {
        let win = ensureWindow()
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        if !win.isVisible {
            centerOnActiveScreen(win)
        }
        // LSUIElement 应用从非激活面板触发时，需要显式抢占前台焦点，否则窗口会被盖在其他应用后面
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        AppServices.shared.permissions.refresh()
    }

    func close() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let hosting = NSHostingController(
            rootView: SettingsView().withAppServices(AppServices.shared)
        )
        let win = NSWindow(contentViewController: hosting)
        win.title = "MacTool 设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.setContentSize(NSSize(width: 560, height: 470))
        win.delegate = self
        self.window = win
        return win
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        guard let visible = PanelKit.screenUnderMouse()?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.midY - size.height / 2
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
