@testable import MacTool
import AppKit
import ImageIO
import XCTest

@MainActor
final class Phase1ClipboardStagingTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacToolPhase1-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func makeSamplePNG(width: Int = 240, height: Int = 160, color: NSColor = .systemBlue) -> Data {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
        return image.pngData!
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "dev.lihao.MacTool.phase1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: - Clipboard 2.0

    func testDiskBackedImageDedupPersistenceAndOrphanGC() throws {
        let defaults = makeIsolatedDefaults()
        let storeURL = tempDir.appendingPathComponent("clipboard.json")
        let mediaDir = tempDir.appendingPathComponent("ClipboardMedia", isDirectory: true)

        let store = ClipboardStore(storeURL: storeURL, mediaDirectory: mediaDir, defaults: defaults)
        store.persist = true

        let png = makeSamplePNG(width: 200, height: 120)
        let item1 = try XCTUnwrap(store.addImageData(png, sourceAppBundleID: "com.apple.Preview", sourceAppName: "预览"))
        let item2 = try XCTUnwrap(store.addImageData(png, sourceAppBundleID: "com.apple.Preview", sourceAppName: "预览"))

        // 同内容图片应哈希去重，不重复写文件也不新增条目
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(item1.content, item2.content)
        XCTAssertNotNil(store.thumbnail(for: item1))
        XCTAssertNotNil(store.previewImage(for: item1))
        XCTAssertEqual(store.imageData(for: item1), png)

        let mediaFilesBefore = try FileManager.default.contentsOfDirectory(atPath: mediaDir.path)
        XCTAssertEqual(mediaFilesBefore.count, 1)

        // 立刻落盘，并用新实例恢复（验证图片跨重启保留）
        store.saveNow()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let restored = ClipboardStore(storeURL: storeURL, mediaDirectory: mediaDir, defaults: defaults, pasteboard: board)
        restored.start()
        defer { restored.stop() }
        XCTAssertEqual(restored.items.count, 1)
        XCTAssertTrue(restored.items[0].isImage)
        XCTAssertEqual(restored.items[0].sourceAppName, "预览")

        // 删除后孤儿图片文件应自动 GC
        restored.remove(restored.items[0])
        let mediaFilesAfter = try FileManager.default.contentsOfDirectory(atPath: mediaDir.path)
        XCTAssertTrue(mediaFilesAfter.isEmpty)
    }

    func testClipboardFiltersAndSmartDetectors() {
        let defaults = makeIsolatedDefaults()
        let store = ClipboardStore(
            storeURL: tempDir.appendingPathComponent("c2.json"),
            mediaDirectory: tempDir.appendingPathComponent("m2", isDirectory: true),
            defaults: defaults
        )

        store.add(.text("https://apple.com/macos"), sourceAppBundleID: "com.apple.Safari", sourceAppName: "Safari")
        store.add(.text("#3B82F6"), sourceAppBundleID: "com.figma.Desktop", sourceAppName: "Figma")
        store.add(.files(["/tmp/demo.pdf"]), sourceAppBundleID: "com.apple.finder", sourceAppName: "访达")
        store.addImageData(makeSamplePNG(), sourceAppName: "截图")
        store.togglePin(store.items[0]) // 置顶图片

        XCTAssertEqual(store.filtered("", filter: .all).count, 4)
        XCTAssertEqual(store.filtered("", filter: .text).count, 2)
        XCTAssertEqual(store.filtered("", filter: .image).count, 1)
        XCTAssertEqual(store.filtered("", filter: .file).count, 1)
        XCTAssertEqual(store.filtered("", filter: .pinned).count, 1)
        XCTAssertEqual(store.filtered("Safari").count, 1)

        let urlItem = store.items.first { $0.detectedURL != nil }
        XCTAssertEqual(urlItem?.detectedURL?.host, "apple.com")
        let colorItem = store.items.first { $0.detectedColor != nil }
        XCTAssertNotNil(colorItem)
        XCTAssertNil(ColorHexParser.parse("not-a-color"))
        XCTAssertNotNil(ColorHexParser.parse("#fff"))
        XCTAssertNotNil(ColorHexParser.parse("#11223380"))
    }

    func testClipboardIgnoredApps() {
        let defaults = makeIsolatedDefaults()
        let store = ClipboardStore(storeURL: tempDir.appendingPathComponent("c3.json"), defaults: defaults)

        XCTAssertTrue(store.isAppIgnored("com.1password.1password"))
        XCTAssertTrue(store.isAppIgnored("COM.1PASSWORD.1PASSWORD"))
        XCTAssertFalse(store.isAppIgnored("com.apple.Safari"))

        store.addIgnoredApp("com.googlecode.iterm2")
        XCTAssertTrue(store.isAppIgnored("com.googlecode.iterm2"))
        store.removeIgnoredApp("com.googlecode.iterm2")
        XCTAssertFalse(store.isAppIgnored("com.googlecode.iterm2"))
    }

    // MARK: - Staging 2.0

    func testStagingCreateZip() throws {
        let f1 = tempDir.appendingPathComponent("报告.txt")
        let f2 = tempDir.appendingPathComponent("notes.md")
        try Data("hello world".utf8).write(to: f1)
        try Data("# MacTool".utf8).write(to: f2)

        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        let zipURL = try StagingProcessor.createZip(from: [f1, f2], into: outDir)

        XCTAssertEqual(zipURL.pathExtension, "zip")
        let zipData = try Data(contentsOf: zipURL)
        // ZIP 魔数 PK\x03\x04
        XCTAssertGreaterThan(zipData.count, 22)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
    }

    func testStagingImageCompressionAndResize() throws {
        let source = tempDir.appendingPathComponent("big.png")
        try makeSamplePNG(width: 400, height: 200, color: .systemPurple).write(to: source)

        let outDir = tempDir.appendingPathComponent("imgOut", isDirectory: true)
        let result = try StagingProcessor.convertImage(at: source, format: .jpeg80, maxPixelDimension: 120, into: outDir)

        XCTAssertEqual(result.url.pathExtension, "jpg")
        XCTAssertGreaterThan(result.outputBytes, 0)

        let imgSource = try XCTUnwrap(CGImageSourceCreateWithURL(result.url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any])
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        XCTAssertEqual(width, 120)
        XCTAssertEqual(height, 60)
    }
}
