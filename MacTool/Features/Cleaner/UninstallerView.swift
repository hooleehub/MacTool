import SwiftUI

struct UninstallerView: View {
    @Environment(AppUninstaller.self) private var uninstaller
    @State private var searchText = ""
    @State private var dropTargeted = false
    @State private var confirmAction: ConfirmKind? = nil

    enum ConfirmKind {
        case uninstall, cleanCachesOnly
    }

    private var filteredApps: [InstalledApp] {
        let base = searchText.isEmpty
            ? uninstaller.installedApps
            : uninstaller.installedApps.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || ($0.bundleID?.localizedCaseInsensitiveContains(searchText) ?? false)
            }
        return base.sorted { ($0.appSize ?? 0) > ($1.appSize ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let target = uninstaller.target {
                    targetCard(target)
                    if let confirm = confirmAction {
                        switch confirm {
                        case .cleanCachesOnly:
                            ConfirmBar(
                                message: "仅清理 \(target.name) 所选缓存（约 \(ByteFormatter.string(uninstaller.selectedCacheBytes))），保留应用本体。",
                                confirmTitle: "移入废纸篓",
                                destructive: false,
                                onConfirm: {
                                    withAnimation { confirmAction = nil }
                                    uninstaller.cleanTargetCachesOnly()
                                },
                                onCancel: { withAnimation { confirmAction = nil } }
                            )
                        case .uninstall:
                            ConfirmBar(
                                message: "\(target.name) 及所选残留（约 \(ByteFormatter.string(uninstaller.selectedBytes))）将移入废纸篓，可恢复。",
                                confirmTitle: "卸载",
                                onConfirm: {
                                    withAnimation { confirmAction = nil }
                                    uninstaller.uninstall()
                                },
                                onCancel: { withAnimation { confirmAction = nil } }
                            )
                        }
                    }
                } else {
                    appsInventoryView
                }

                if let message = uninstaller.message {
                    StatusBanner(text: message)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            uninstaller.load(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onAppear {
            uninstaller.scanInstalledApps()
        }
        .onChange(of: uninstaller.target?.appURL) { confirmAction = nil }
    }

    private var appsInventoryView: some View {
        VStack(spacing: 9) {
            // 顶部搜索与大窗口入口
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    TextField("搜索已安装软件（支持拖入 .app）", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Button { uninstaller.chooseApp() } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)
                .help("从访达选择其他 .app")
            }

            BentoCard(
                "已安装应用（\(filteredApps.count)）",
                systemImage: "app.badge.checkmark",
                iconTint: .blue,
                padding: 10,
                spacing: 4
            ) {
                HStack(spacing: 8) {
                    if uninstaller.computingSizes {
                        ProgressView().controlSize(.mini)
                    } else if uninstaller.totalAppsSize > 0 {
                        Text(ByteFormatter.string(uninstaller.totalAppsSize))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Button("大窗口") {
                        MenuBarWindow.dismiss()
                        CleanerManagerWindowController.shared.show(section: .apps)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(AppPalette.accent)
                }
            } content: {
                if uninstaller.loadingApps && uninstaller.installedApps.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在扫描已安装软件…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                } else if filteredApps.isEmpty {
                    Text(searchText.isEmpty ? "未检测到第三方应用，可直接把 .app 拖到这里" : "未找到匹配「\(searchText)」的应用")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 10)
                } else {
                    LazyVStack(spacing: 1) {
                        ForEach(filteredApps) { app in
                            Button {
                                uninstaller.select(app)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                        .resizable()
                                        .frame(width: 24, height: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(app.name)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if app.isRunning {
                                                Circle()
                                                    .fill(AppPalette.healthy)
                                                    .frame(width: 5.5, height: 5.5)
                                            }
                                        }
                                        HStack(spacing: 5) {
                                            if let ver = app.version {
                                                Text("v\(ver)")
                                                    .foregroundStyle(.tertiary)
                                            }
                                            Text(app.source.rawValue)
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.system(size: 10))
                                    }
                                    Spacer(minLength: 4)
                                    Text(app.appSize.map(ByteFormatter.string) ?? "…")
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 5)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))

                            if app.id != filteredApps.last?.id {
                                SubtleDivider().padding(.leading, 36)
                            }
                        }
                    }
                }
            }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AppPalette.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
            }
        }
    }

    private func targetCard(_ target: UninstallTarget) -> some View {
        BentoCard("应用详情与卸载", systemImage: "xmark.bin", iconTint: AppPalette.danger) {
            Button("返回列表") { uninstaller.reset() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(AppPalette.accent)
        } content: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: target.appURL.path))
                        .resizable()
                        .frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(target.name).font(.system(size: 13.5, weight: .semibold))
                            if let ver = target.version {
                                PillBadge(text: "v\(ver)")
                            }
                        }
                        Text(target.bundleID ?? "未知 Bundle ID")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(target.appSize.map(ByteFormatter.string) ?? "…")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                SubtleDivider()

                if uninstaller.scanning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在查找残留文件…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if target.leftovers.isEmpty {
                    Text("未发现残留文件")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    Text("残留文件（\(target.leftovers.count)）")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    VStack(spacing: 2) {
                        ForEach(Binding(
                            get: { uninstaller.target?.leftovers ?? [] },
                            set: { uninstaller.target?.leftovers = $0 }
                        )) { $item in
                            Button {
                                item.selected.toggle()
                            } label: {
                                HStack(spacing: 8) {
                                    SelectionCheck(selected: item.selected)
                                    Text(shortenPath(item.path))
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(item.isProtected ? "受保护" : item.size.map(ByteFormatter.string) ?? "--")
                                        .monospacedDigit()
                                        .foregroundStyle(item.isProtected ? .tertiary : .secondary)
                                }
                                .font(.system(size: 11.5))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SubtleHoverButtonStyle(cornerRadius: 6))
                            .help(item.isProtected
                                  ? "\(item.path)\n系统限制读取其他应用的数据，大小无法统计；如移除失败，可在「系统设置 > 隐私与安全性」中授予 MacTool 权限"
                                  : item.path)
                        }
                    }
                }

                SubtleDivider()

                if uninstaller.isTargetRunning {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AppPalette.warning)
                        Text("\(target.name) 正在运行")
                            .font(.caption)
                        Spacer()
                        Button("退出应用") { uninstaller.quitTarget() }
                            .controlSize(.small)
                    }
                }

                HStack(spacing: 6) {
                    Button("访达") { uninstaller.revealTarget() }
                        .controlSize(.small)
                    Spacer()
                    if uninstaller.working {
                        ProgressView().controlSize(.mini)
                    }
                    if uninstaller.selectedCacheBytes > 0 {
                        Button("清缓存") {
                            withAnimation { confirmAction = .cleanCachesOnly }
                        }
                        .controlSize(.small)
                        .disabled(uninstaller.scanning || uninstaller.working)
                    }
                    Button("卸载 \(ByteFormatter.string(uninstaller.selectedBytes))") {
                        withAnimation { confirmAction = .uninstall }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(AppPalette.danger)
                    .disabled(uninstaller.scanning || uninstaller.working || uninstaller.isTargetRunning)
                }
            }
        }
    }
}
