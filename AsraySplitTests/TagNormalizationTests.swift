@testable import AsraySplit
import XCTest

/// Tags must match the server rule `^[a-z0-9][a-z0-9_-]{0,31}$` (20261217000100_scenario_fuzz_fixes).
final class TagNormalizationTests: XCTestCase {
    func testMatchesServerRule() {
        XCTAssertEqual(ExpenseEditorModel.normalizedTag("Late Night"), "late-night")
        XCTAssertEqual(ExpenseEditorModel.normalizedTag("Café"), "cafe")
        XCTAssertEqual(ExpenseEditorModel.normalizedTag("  -_beach  "), "beach")
        XCTAssertEqual(ExpenseEditorModel.normalizedTag("dinner!!"), "dinner")
        XCTAssertNil(ExpenseEditorModel.normalizedTag("東京"))
        XCTAssertNil(ExpenseEditorModel.normalizedTag("---"))
        XCTAssertEqual(ExpenseEditorModel.normalizedTag(String(repeating: "a", count: 40))?.count, 32)
        for raw in ["Late Night", "Café", "a_b-c", "Ünïcødé 2026"] {
            let tag = ExpenseEditorModel.normalizedTag(raw) ?? ""
            XCTAssertNotNil(tag.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression), raw)
        }
    }
}
