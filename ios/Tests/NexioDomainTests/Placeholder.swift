import XCTest
@testable import NexioDomain
final class Placeholder: XCTestCase {
    func testMsg() {
        // The text follows the app language; pin it so the test does not depend on the phone's language.
        AppLanguage.override = "en"
        defer { AppLanguage.override = nil }
        XCTAssertEqual(Msg.somethingWentWrong(), "Something went wrong.")
    }
}
