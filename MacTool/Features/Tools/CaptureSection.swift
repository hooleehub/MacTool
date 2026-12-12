import SwiftUI

/// 工具页的截图与贴图 Bento 卡
struct CaptureSection: View {
    @Environment(ScreenCaptureService.self) private var capture
    @AppStorage(ScreenshotHotKey.storageKey) private var hotKey = ScreenshotHotKey.defaultValue
    @State private var permitted = ScreenCaptureService.hasPermission
    private let pins = PinController.shared

    var body: some View {
        BentoCard("截图与贴图", systemImage: "camera.viewfinder", iconTint: AppPalette.accent) {
            if hotKey != .off {
                PillBadge(text: hotKey.title)
                    .help("按 \(hotKey.title) 随时开始区域截图")
            }
        } content: {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    ForEach(CaptureMode.allCases) { mode in
                        Button { capture.capture(mode) } label: {
                            VStack(spacing: 5) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .frame(height: 20)
                                Text(mode.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 9))
                        .help(help(for: mode))
                    }
                }
                .disabled(capture.capturing)

                SubtleDivider()

                HStack(spacing: 8) {
                    Menu {
                        ForEach([3, 5, 10], id: \.self) { seconds in
                            Button("\(seconds) 秒后全屏截图") { capture.capture(.screen, delay: seconds) }
                        }
                    } label: {
                        Label("延时", systemImage: "timer")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .disabled(capture.capturing)

                    Button {
                        capture.pinClipboardImage()
                    } label: {
                        Label("贴图剪贴板", systemImage: "pin")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                    }
                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 10))

                    Spacer()

                    if pins.count > 0 {
                        Button("关闭贴图(\(pins.count))") { pins.closeAll() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppPalette.danger)
                    }

                    Button {
                        let folder = CaptureActions.saveFolder
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(5)
                            .background(Color.primary.opacity(0.055), in: Circle())
                    }
                    .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 12))
                    .help("打开截图保存位置")
                }

                if !permitted {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AppPalette.warning)
                        Text("需要「录屏」权限")
                            .foregroundStyle(AppPalette.warning)
                        Spacer()
                        Button("去授权") { capture.requestPermission() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(AppPalette.accent)
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(AppPalette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                if let message = capture.message {
                    StatusBanner(text: message)
                }
            }
        }
        .onAppear { permitted = ScreenCaptureService.hasPermission }
    }

    private func help(for mode: CaptureMode) -> String {
        switch mode {
        case .region: return "拖动选择区域；按空格切换为窗口选择，Esc 取消"
        case .window: return "点击要截取的窗口；按空格切换为区域选择"
        case .screen: return "截取鼠标所在的屏幕"
        }
    }
}
