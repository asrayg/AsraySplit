import UIKit
import XCTest
@testable import AsraySplit

final class AppIconTests: XCTestCase {
    func testChoicesRoundTripThroughTheirIconNames() {
        XCTAssertNil(AppIconChoice.standard.alternateIconName)
        for choice in AppIconChoice.allCases {
            XCTAssertEqual(AppIconChoice(alternateIconName: choice.alternateIconName), choice)
        }
        XCTAssertEqual(AppIconChoice(alternateIconName: "AppIcon-Removed"), .standard, "an icon dropped from a later build falls back to the default")
    }

    /// The unit tests run inside the app, so Bundle.main is the built app: every choice must be compiled in.
    func testEveryAlternateIconIsInTheBuiltApp() throws {
        let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any], "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES missing")
        let expected = Set(AppIconChoice.allCases.compactMap(\.alternateIconName))
        XCTAssertEqual(Set(alternates.keys), expected)
    }

    func testEveryChoiceHasAPreview() {
        for choice in AppIconChoice.allCases {
            XCTAssertNotNil(UIImage(named: choice.previewImageName), "missing \(choice.previewImageName)")
        }
    }
}
