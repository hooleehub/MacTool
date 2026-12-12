@testable import MacTool
import XCTest

final class StagingShelfSearchTests: XCTestCase {
    private func item(_ path: String) -> FileStagingStore.Item {
        .init(path: path, owned: false)
    }

    func testSearchHandlesNamesExtensionsAndMultipleTerms() {
        let draft = item("/fixtures/预算草稿.PDF")
        let report = item("/fixtures/预算报告.pdf")
        let plan = item("/fixtures/时间计划.xlsx")
        let inputs = [draft, plan, report]
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "  pdf  预算 ", selectedIDs: []).visible, [draft, report])
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "报告", selectedIDs: []).visible, [report])
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "fixtures", selectedIDs: []).visible, [])
    }

    func testUnselectedBatchTargetsRespectActiveFilter() {
        let pdf = item("/fixtures/预算.pdf")
        let png = item("/fixtures/示例.png")
        let inputs = [pdf, png]
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "png", selectedIDs: []).targets, [png])
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "absent", selectedIDs: []).targets, [])
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "   ", selectedIDs: []).targets, inputs)
    }

    func testHiddenSelectionNeverParticipatesOrFallsBackToBatch() {
        let pdf = item("/fixtures/预算.pdf")
        let png = item("/fixtures/示例.png")
        let inputs = [pdf, png]
        let mixed = StagingShelfResults(items: inputs, query: "png", selectedIDs: [pdf.id, png.id])
        XCTAssertEqual(mixed.selected, [png])
        XCTAssertEqual(mixed.targets, [png])
        XCTAssertEqual(StagingShelfResults(items: inputs, query: "png", selectedIDs: [pdf.id]).targets, [])
    }
}
