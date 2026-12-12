import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UserNotifications

/// 系统权限体检中心：集中展示并引导录屏、辅助功能、通知与访达自动化权限
@Observable
@MainActor
final class PermissionCenter {
    enum NotificationState: Equatable {
        case unknown, authorized, denied, notDetermined

        var title: String {
            switch self {
            case .unknown: return "检测中"
            case .authorized: return "已授权"
            case .denied: return "未开启"
            case .notDetermined: return "未请求"
            }
        }

        var isGranted: Bool { self == .authorized }
    }

    private(set) var screenRecording = false
    private(set) var accessibility = false
    private(set) var notifications: NotificationState = .unknown

    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let screenRecordingSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    static let notificationsSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
    static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    var missingCoreCount: Int {
        var count = 0
        if !screenRecording { count += 1 }
        if !accessibility { count += 1 }
        if notifications == .denied { count += 1 }
        return count
    }

    func refresh() {
        screenRecording = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            let state: NotificationState
            switch settings.authorizationStatus {
            case .authorized, .provisional: state = .authorized
            case .denied: state = .denied
            case .notDetermined: state = .notDetermined
            @unknown default: state = .unknown
            }
            self?.notifications = state
        }
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(Self.screenRecordingSettingsURL)
        }
        refresh()
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
        refresh()
    }

    func requestNotifications() {
        if notifications == .denied {
            NSWorkspace.shared.open(Self.notificationsSettingsURL)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func openAutomationSettings() {
        NSWorkspace.shared.open(Self.automationSettingsURL)
    }
}
