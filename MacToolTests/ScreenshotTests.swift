import ImageIO
import XCTest

/// 测试只读检查发布素材，生成操作必须显式调用 scripts/screenshots.sh。
final class ScreenshotTests: XCTestCase {
    func testPublishedScreenshotsDecode() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Screenshots")
        for name in ["workbench", "monitor", "battery", "cleaner", "tools", "screenclean", "menubar"] {
            let url = directory.appendingPathComponent(name + ".png")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), name)
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png", name)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), name)
            if name == "menubar" {
                XCTAssertGreaterThan(image.width, image.height, name)
            } else {
                XCTAssertGreaterThanOrEqual(image.width, 380, name)
                XCTAssertEqual(image.width * 560, image.height * 380, name)
            }
        }
    }
}
