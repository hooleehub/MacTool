# MacTool

macOS 菜单栏常驻的实用工具应用(SwiftUI,最低系统 macOS 15,Apple Silicon)。

## 功能模块

- **菜单栏**: CPU / GPU / 内存 / 网速 / 电量 任意组合,渲染为两行模板图片
- **监控**: CPU(用户/系统、负载、每核、Top5 进程)、GPU、内存(App/联动/压缩/交换、Top5 进程)、磁盘(容量+读写速度)、网络(速率曲线、本机/公网 IP、累计流量)、运行时长;右键进程可结束
- **监控附加**: 网络测速、复制 IP、阈值通知(CPU/内存/磁盘)
- **电池**: 电量、循环次数、健康度、温度/电压/功率,80% 充电提醒、低电量提醒、蓝牙设备电量
- **清理**: 垃圾清理(缓存/日志/DerivedData/npm 等,移入废纸篓)、应用卸载(扫描 ~/Library 残留)、大文件查找
- **工具**: 截图(区域/窗口/全屏/延时,预览浮窗:贴图/复制/OCR/标注/保存,贴图可缩放)、锁屏、擦屏模式(全屏纯色盖所有显示器,吞掉按键方便擦键盘)、Finder 隐藏文件、隐藏桌面图标、深色模式、推出外置磁盘、重启 Dock/访达、定时防休眠、清空废纸篓、剪贴板历史(文本/文件/图片,搜索置顶,全局快捷键弹窗)

## 构建与验证

```bash
# 编译(Debug,产物在 .derivedData/Build/Products/Debug/MacTool.app)
xcodebuild -project MacTool.xcodeproj -scheme MacTool -configuration Debug -derivedDataPath .derivedData build

# 测试
xcodebuild -project MacTool.xcodeproj -scheme MacTool -configuration Debug -derivedDataPath .derivedData test

# 运行
open .derivedData/Build/Products/Debug/MacTool.app
```

打包分发:

```bash
./scripts/package.sh            # -> build/MacTool-<版本>.dmg(arm64+x86_64 通用,ad-hoc 签名)
swift scripts/make-icon.swift   # 重新生成 AppIcon
```

没有 Developer ID 证书,DMG 未公证:接收者首次打开需在「系统设置 > 隐私与安全性」点「仍要打开」,
或执行 `xattr -dr com.apple.quarantine /Applications/MacTool.app`(DMG 内附安装说明)。
版本号改 project.pbxproj 中的 `MARKETING_VERSION`。

工程使用 Xcode 16+ 同步文件夹(PBXFileSystemSynchronizedRootGroup),新增源码文件无需改 project.pbxproj。

## 约定

- UI 文案用中文;标识符用英文
- 清理操作一律走 `FileManager.trashItem`(移入废纸篓),不可直接 `removeItem`
- 服务层为 `@Observable @MainActor` 类,通过 `.environment(...)` 注入(含 `AppSettings`);Mach/IOKit 采样放后台(`MetricsSampler` actor / `BatteryReader`),主线程只 `apply` 快照
- 未启用 App Sandbox(需要访问系统指标与用户库目录);签名为本地运行(ad-hoc)
- 0.6 起弃用 `MenuBarExtra`:自绘 `NSStatusItem` + `KeyablePanel`(`MenuBarController` / `WorkshopPanel`),因为只有这样才能悬停展开、编程控制开关。菜单栏图标仍是 `ImageRenderer` 渲染的 isTemplate 图片(见 `MenuBarMetricsStrip`),1s 定时重渲
- 状态项走 WindowServer 场景(macOS 26 架构),一堆坑:
  - tracking area 的 mouseEntered/Exited **不派发**,悬停检测只能轮询 `NSEvent.mouseLocation`(0.15s 定时器,拖动文件时轮询照样有效,拖文件悬停自动展开面板靠这个)
  - 垫自定义 hit 视图拦截 mouseDown **时灵时不灵**,点击必须用 `button.target/action` 官方通道
  - 图标点击在事件监听器眼里是"别的进程"的,全局监视器会命中,必须按坐标排除图标/面板区域(否则和开关切换打架,先关后开)
  - 面板 `.transient` collectionBehavior 会在 App 短暂激活后失活时把面板藏起来;`.popUpMenu` level 会吞掉对外点击;用 `.statusBar` level + 无 transient
  - 完全静止的合成 CGEvent 点击会被系统吞掉(测试时要微抖 1px);真机鼠标有微移动不受影响
- 面板交互模型:悬停开=临时(鼠标离开图标+面板 0.6s 收起),点击开=固定(不随鼠标离开收起,再点图标/点外部/Esc 关),临时面板里点内容升级为固定,点击关闭后抑制悬停直到鼠标移出图标
- 面板内容不用 SwiftUI 场景的 `openSettings`(手工托管的 NSHostingView 拿不到),用 `NSApp.sendAction(Selector(("showSettingsWindow:")))`
- 面板内**不要用 `confirmationDialog` / `.alert`**,二次确认用内联的 `ConfirmBar`
- `~/.Trash` 受 TCC 保护读不到,清倒废纸篓走访达 AppleScript(需"自动化 > 访达"授权)
- 菜单栏显示项用 `@AppStorage("menuBarShow_*")`;`@EnvironmentObject` 在 label 中不会可靠刷新
- App 启动时会结束同 Bundle ID 的旧实例(单实例),调试时同时 `open` 和 Xcode Run 不会出现两个图标
- 启动的子进程要绑定 App 生命周期(如 `caffeinate -w <pid>`),避免 App 退出后残留
- 捕获子进程输出时先 `readDataToEndOfFile` 再 `waitUntilExit`(输出 >64KB 会死锁)
- 单实例保护在 XCTest 宿主中跳过(`XCTestConfigurationFilePath`),否则并行测试会互相结束
- 电池:新系统 AppleSmartBattery 的容量在 `BatteryData` 子字典,顶层 `MaxCapacity` 是百分比(见 `BatteryMath`);部分机型不提供温度
- 充电策略(充电上限/优化充电)读 `/Library/Preferences/com.apple.powerd.charging.plist`:`policies` 是 NSKeyedArchive,类名 `ChargeCtrlPolicy`,字段 `reason`/`soclimit`/`terminated` 等(见 `BatteryCare.swift`,`@objc` 同名类顶替解码);只能读不能写,改充电上限要 SMC 特权 helper,跳转系统设置用 `x-apple.systempreferences:com.apple.preference.battery`
- 锁屏用 login.framework 的 `SACLockScreenImmediate`(dlsym),旧的 CGSession 工具已被系统移除
- 全局快捷键用 Carbon `RegisterEventHotKey`(`GlobalHotKey`,无需权限),每种用途一个 `HotKeySlot`,预设枚举实现 `HotKeyPreset`,回调放 `GlobalHotKey.shared.actions[slot]`;剪贴板弹窗是 `.nonactivatingPanel` 的 `KeyablePanel`,导航键在 `sendEvent` 里拦截;自动粘贴模拟 ⌘V 需辅助功能权限(ad-hoc 签名每次重编译后权限可能失效,需重新勾选)
- 擦屏模式(`ScreenCleanController`):每屏一个 `.borderless` 窗口铺满 `screen.frame`,level 用 `.screenSaver` 才能盖住菜单栏;多屏共享一个 model 同步换色;要 `NSApp.activate()` 才收得到按键,`sendEvent` 里吞掉所有 keyDown(⌘Q 也不会走到菜单),退出时 `NSApp.deactivate()` 交还焦点
- 截图(`ScreenCaptureService`)调用 `/usr/sbin/screencapture`(`-i` 区域、`-i -W` 窗口、`-D n` 全屏,`-T` 延时仅全屏),录屏权限算在本 App 头上,先 `CGPreflightScreenCaptureAccess`,授权后需重开 App(ad-hoc 签名重编译后可能失效);截图前要 `MenuBarWindow.dismiss()` 收起面板;先写到临时目录 `MacToolCaptures/`(启动时清理 1 天前的),再按设置复制/保存;预览浮窗 `CapturePreviewController`、贴图 `PinController`(`.nonactivatingPanel`,AppKit 视图处理拖动/滚轮缩放/右键菜单);OCR 用 Vision `VNRecognizeTextRequest`
- 剪贴板忽略 `org.nspasteboard.ConcealedType` 等敏感标记;持久化只存文本/文件(`~/Library/Application Support/MacTool/clipboard.json`,0600)
- 暂存架(`FileStagingStore`):用户文件只存引用,截图等本 App 产物复制进 `Application Support/MacTool/Staging/`(owned,移除时一并删);持久化 `staging.json`;`storeDirectory` 是 static var 方便测试重定向。SwiftUI `.draggable` 拖文件到访达不可靠,拖出用 AppKit 自实现(`FileDragSource`,hitTest 吃掉事件+mouseDragged 起手)
- 通知统一走 `Notifier.post`;阈值提醒用 `ThresholdTrigger`(持续时长 + 回落重新布防),开关 key 为 `alert_*`;截图/测试实例用 `alertsEnabled: false`
- 测速用 `/usr/bin/networkQuality -c`(吞吐量单位是 bit/s);蓝牙电量解析 `system_profiler SPBluetoothDataType -json`(慢,仅电池页可见时轮询)
- 视觉自查:`ImageRenderer` 画不了 ScrollView/GroupBox,离屏截图用 `NSHostingView` + `cacheDisplay`。**但 XCTest 宿主里 cacheDisplay 渲染不出文字**(只有形状)——独立二进制里就正常。设计迭代用独立 harness:`swiftc $(fd -e swift . MacTool | grep -v MacToolApp.swift) main.swift` 编译全部源码(除 App 入口)成独立可执行,`MainActor.assumeIsolated` 包业务代码,渲染保真度与真机一致(圆角/材质/字体/2x 全对)
- 卡片质感:面板上浮层卡片用 `Color(nsColor: .controlBackgroundColor)` + 暗色补 `.white.opacity(0.06)` 薄叠层(否则暗色下和材质底拉不开)
