import XCTest

@testable import Sleepy

final class MenuShellContentTests: XCTestCase {
    func testIdleMenuExposesIdleTimerStatus() {
        XCTAssertEqual(MenuShellContent(timerState: .idle).timerStatusText, "No active timer")
    }

    func testActiveMenuShowsRemainingTime() {
        let content = MenuShellContent(timerState: .active(remainingSeconds: 3_538))

        XCTAssertEqual(content.timerStatusText, "Shutdown in 0:58:58")
    }

    func testActiveMenuFormatsLongerPresetCountdowns() {
        let ninetyMinutes = MenuShellContent(timerState: .active(remainingSeconds: 5_400))
        let twoHours = MenuShellContent(timerState: .active(remainingSeconds: 7_200))

        XCTAssertEqual(ninetyMinutes.timerStatusText, "Shutdown in 1:30:00")
        XCTAssertEqual(twoHours.timerStatusText, "Shutdown in 2:00:00")
    }

    func testPowerErrorsAreVisible() {
        let startFailure = MenuShellContent(timerState: .startFailed)
        let expiryFailure = MenuShellContent(timerState: .expiryFailed)
        let shutdownUnconfirmed = MenuShellContent(timerState: .shutdownUnconfirmed)

        XCTAssertEqual(startFailure.timerStatusText, "Couldn’t start the timer.")
        XCTAssertTrue(startFailure.showsTimerError)

        XCTAssertEqual(expiryFailure.timerStatusText, "Couldn’t request shutdown.")
        XCTAssertTrue(expiryFailure.showsTimerError)
        XCTAssertEqual(shutdownUnconfirmed.timerStatusText, "Couldn’t confirm the shutdown request.")
        XCTAssertTrue(shutdownUnconfirmed.showsTimerError)
    }
}
