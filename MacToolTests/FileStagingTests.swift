@testable import MacTool
import XCTest

@MainActor
final class FileStagingTests: XCTestCase {
    private var tempDir: URL!
    private var savedStoreDir: URL!

    override func setUp() {
        super.setUp()
        savedStoreDir = FileStagingStore.storeDirectory
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        FileStagingStore.storeDirectory = tempDir
    }

    override func tearDown() {
        FileStagingStore.storeDirectory = savedStoreDir
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func makeFile(_ name: String) -> URL {
        let url = tempDir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data("test".utf8))
        return url
    }

    func testAddDedupesAndPutsFirst() {
        let store = FileStagingStore(loadPersisted: false)
        let a = makeFile("a.txt")
        let b = makeFile("b.txt")
        store.add(urls: [a])
        store.add(urls: [b])
        store.add(urls: [a]) // 重复添加应去重并置顶
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.items[0].path, a.path)
        XCTAssertEqual(store.items[1].path, b.path)
    }

    func testAddCopyingIntoStoreCopiesAndMarksOwned() throws {
        let store = FileStagingStore(loadPersisted: false)
        let source = makeFile("shot.png")
        store.addCopyingIntoStore(source)
        XCTAssertEqual(store.items.count, 1)
        let item = store.items[0]
        XCTAssertTrue(item.owned)
        XCTAssertNotEqual(item.path, source.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.path), "副本应真实存在")
        XCTAssertTrue(item.path.contains("Staging"), "副本应在 Staging 目录")
    }

    func testRemoveOwnedDeletesFile() {
        let store = FileStagingStore(loadPersisted: false)
        let source = makeFile("shot.png")
        store.addCopyingIntoStore(source)
        let item = store.items[0]
        store.remove(item)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.path), "owned 文件应一并删除")
    }

    func testRemoveReferencedKeepsFile() {
        let store = FileStagingStore(loadPersisted: false)
        let file = makeFile("keep.txt")
        store.add(urls: [file])
        store.remove(store.items[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "引用的用户文件不能删")
    }

    func testClearOnlyDeletesOwned() {
        let store = FileStagingStore(loadPersisted: false)
        let userFile = makeFile("user.txt")
        store.add(urls: [userFile])
        store.addCopyingIntoStore(makeFile("shot.png"))
        let ownedPath = store.items.first { $0.owned }!.path
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedPath))
    }

    func testPersistenceRoundtrip() {
        let file = makeFile("persist.txt")
        do {
            let store = FileStagingStore(loadPersisted: false)
            store.add(urls: [file])
        }
        // 新实例从磁盘恢复
        let restored = FileStagingStore()
        XCTAssertEqual(restored.items.count, 1)
        XCTAssertEqual(restored.items[0].path, file.path)
    }

    func testLoadDropsMissingFiles() {
        let file = makeFile("willdelete.txt")
        do {
            let store = FileStagingStore(loadPersisted: false)
            store.add(urls: [file])
        }
        try? FileManager.default.removeItem(at: file)
        let restored = FileStagingStore()
        XCTAssertTrue(restored.items.isEmpty, "文件已不存在的引用应在加载时丢弃")
    }

    func testIgnoresNonFileURLs() {
        let store = FileStagingStore(loadPersisted: false)
        store.add(urls: [URL(string: "https://example.com")!])
        XCTAssertTrue(store.items.isEmpty)
    }
}
