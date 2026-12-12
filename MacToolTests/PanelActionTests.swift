@testable import MacTool
import AppKit
import XCTest

@MainActor
final class PanelActionTests: XCTestCase {
    func testAliasesRespectModulesAndState() {
        let enabled = Set(AppModule.allCases)
        func matches(_ q: String, _ modules: Set<AppModule>, awake: Bool = false) -> [PanelAction] {
            PanelAction.results(q, modules: modules, awake: awake)
        }
        XCTAssertEqual(matches("  CPU 内存 ", enabled), [.monitor])
        XCTAssertEqual(matches("scReenShot", enabled), [.tools])
        XCTAssertEqual(matches("暂存", enabled), [.workbench])
        XCTAssertEqual(matches("剪切板", enabled), [.clipboard])
        XCTAssertEqual(matches("awake", enabled, awake: true), [.stop])
        XCTAssertEqual(matches("防休眠", enabled), [.awake])
        XCTAssertEqual(matches(" ", []), [.workbench, .tools, .awake, .settings])
        for term in ["staging", "截图", "剪贴板", "CPU", "电池", "清理", "推出", "锁屏", "清空", "退出"] {
            XCTAssertTrue(matches(term, []).isEmpty)
        }
        XCTAssertTrue(matches("清空废纸篓", enabled).isEmpty)
    }

    func testPanelKeysAndComposition() throws {
        let search = ActionSearch()
        func key(_ code: UInt16, _ composing: Bool = false) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: code == 40 ? .command : [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: code))
            return search.handle(event, composing: composing)
        }
        XCTAssertFalse(try key(53))
        XCTAssertTrue(try key(40))
        XCTAssertTrue(search.isOpen)
        search.resultCount = 2
        XCTAssertTrue(try key(125))
        XCTAssertTrue(try key(125))
        XCTAssertEqual(search.selection, 1)
        XCTAssertTrue(try key(126))
        XCTAssertEqual(search.selection, 0)
        XCTAssertTrue(try key(125))
        search.query = "cpu"
        XCTAssertEqual(search.selection, 0)
        XCTAssertNil(search.index(in: []))
        XCTAssertFalse(try key(53, true))
        XCTAssertTrue(search.isOpen)
        XCTAssertTrue(try key(53))
        XCTAssertFalse(search.isOpen)
        XCTAssertEqual(search.query, "")
    }
}
