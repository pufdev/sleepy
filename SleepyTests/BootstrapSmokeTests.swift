import XCTest

@testable import Sleepy

final class BootstrapSmokeTests: XCTestCase {
    @MainActor
    func testAppDelegateCanBeConstructed() {
        XCTAssertNotNil(AppDelegate())
    }
}
