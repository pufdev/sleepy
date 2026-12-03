import AppKit
import Carbon
import Combine
import XCTest

@testable import Sleepy

final class TimerControllerTests: XCTestCase {
    @MainActor
    func testPresetsReportRemainingTimeFromTheirDeadlines() async {
        let durations: [(TimerController.Preset, Int64)] = [
            (.oneHour, 3_600),
            (.ninetyMinutes, 5_400),
            (.twoHours, 7_200),
        ]

        for (preset, seconds) in durations {
            var now = SuspendingClock().now
            let timer = TimerController(now: { now }, shutdown: FakeShutdown())

            await timer.start(duration: .init(preset: preset))
            XCTAssertEqual(timer.state, .active(remainingSeconds: seconds))

            now += .seconds(62)
            timer.refresh()
            XCTAssertEqual(timer.state, .active(remainingSeconds: seconds - 62))
        }
    }

    @MainActor
    func testCustomDurationAcceptsBothLimitsInWholeMinutes() {
        typealias ShutdownDuration = TimerController.ShutdownDuration
        XCTAssertEqual(ShutdownDuration(minutesText: "1")?.seconds, 60)
        XCTAssertEqual(ShutdownDuration(minutesText: "1440")?.seconds, 86_400)
        XCTAssertEqual(ShutdownDuration(minutesText: " 37 ")?.seconds, 2_220)
    }

    @MainActor
    func testCustomDurationRejectsInvalidAndOutOfRangeValues() {
        for input in ["", " ", "1.5", "an hour", "-1", "0", "1441", "999999999999999999999"] {
            XCTAssertNil(
                TimerController.ShutdownDuration(minutesText: input), "Unexpectedly accepted \(input.debugDescription)")
        }
    }

    @MainActor
    func testDeadlineRequestsShutdownExactlyOnce() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let appQuitter = AppQuitter(runningApplications: {
            XCTFail("The default timer should leave apps for macOS to close")
            return []
        })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .oneHour))
        now += .milliseconds(3_599_999)
        timer.refresh()
        XCTAssertEqual(timer.state, .active(remainingSeconds: 1))
        XCTAssertEqual(shutdown.requestCount, 0)

        now += .milliseconds(1)
        timer.refresh()
        timer.refresh()
        await waitForTimerState(.idle, in: timer)
        XCTAssertEqual(shutdown.requestCount, 1)
        XCTAssertEqual(shutdown.quietAuthorizationCount, 0)
    }

    @MainActor
    func testOptInGivesAppsOneGracePeriodBeforeForceQuittingAndRequestingShutdown() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let first = FakeShutdownApplication()
        let second = FakeShutdownApplication()
        let replacement = FakeShutdownApplication()
        second.processIdentifier += 1
        var runningApps = [first, second]
        let appQuitter = AppQuitter(
            runningApplications: { runningApps },
            sleep: { duration in
                if duration < .seconds(20) {
                    XCTAssertEqual(second.forceQuitCount, 1)
                    XCTAssertEqual(shutdown.requestCount, 0)
                    second.isTerminated = true
                    return
                }
                XCTAssertEqual(duration, .seconds(20))
                XCTAssertEqual(first.quitCount, 1)
                XCTAssertEqual(second.quitCount, 1)
                XCTAssertEqual(first.forceQuitCount, 0)
                XCTAssertEqual(second.forceQuitCount, 0)
                XCTAssertEqual(shutdown.requestCount, 0)
                first.isTerminated = true
                runningApps = [replacement, second]
            }
        )
        shutdown.onRequest = {
            XCTAssertEqual(first.forceQuitCount, 0)
            XCTAssertEqual(second.forceQuitCount, 1)
            XCTAssertTrue(second.isTerminated)
        }
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .oneHour), forceQuitApps: true)
        XCTAssertEqual(shutdown.authorizationCount, 1)
        XCTAssertEqual(first.quitCount, 0)
        XCTAssertEqual(second.quitCount, 0)

        now += .seconds(3_600)
        timer.refresh()
        XCTAssertEqual(timer.state, .quittingApps)
        await waitForTimerState(.idle, in: timer)

        XCTAssertEqual(replacement.quitCount, 0)
        XCTAssertEqual(replacement.forceQuitCount, 0)
        XCTAssertEqual(shutdown.requestCount, 1)
        XCTAssertEqual(shutdown.quietAuthorizationCount, 2)
    }

    @MainActor
    func testRevokedAuthorizationBeforeExpiryPreventsAllAppQuits() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let appQuitter = AppQuitter(runningApplications: {
            XCTFail("An unauthorized timer should leave apps untouched")
            return []
        })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .oneHour), forceQuitApps: true)
        shutdown.quietAuthorizationError = ShutdownError.permissionDenied

        now += .seconds(3_600)
        timer.refresh()
        await waitForTimerState(.expiryFailed, in: timer)

        XCTAssertEqual(shutdown.authorizationCount, 1)
        XCTAssertEqual(shutdown.requestCount, 0)
    }

    @MainActor
    func testRevokedAuthorizationDuringGracePreventsForceQuitAndShutdown() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let app = FakeShutdownApplication()
        let appQuitter = AppQuitter(
            runningApplications: { [app] },
            sleep: { _ in shutdown.quietAuthorizationError = ShutdownError.permissionDenied }
        )
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .oneHour), forceQuitApps: true)
        now += .seconds(3_600)
        timer.refresh()
        await waitForTimerState(.expiryFailed, in: timer)

        XCTAssertEqual(app.quitCount, 1)
        XCTAssertEqual(app.forceQuitCount, 0)
        XCTAssertEqual(shutdown.authorizationCount, 1)
        XCTAssertEqual(shutdown.requestCount, 0)
    }

    @MainActor
    func testOptInSkipsSleepySessionComponentsAndAppsOwnedByOtherUsers() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let sleepy = FakeShutdownApplication()
        sleepy.processIdentifier = ProcessInfo.processInfo.processIdentifier
        let finder = FakeShutdownApplication()
        finder.bundleIdentifier = "com.apple.finder"
        let systemApp = FakeShutdownApplication()
        systemApp.bundleURL = URL(fileURLWithPath: "/System/Library/CoreServices/Component.app")
        let accessory = FakeShutdownApplication()
        accessory.activationPolicy = .accessory
        let otherUserApp = FakeShutdownApplication()
        otherUserApp.isOwnedByCurrentUser = false
        let excluded = [sleepy, finder, systemApp, accessory, otherUserApp]
        let normalApp = FakeShutdownApplication()
        normalApp.bundleURL = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let appQuitter = AppQuitter(runningApplications: { excluded + [normalApp] }, sleep: { _ in })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .oneHour), forceQuitApps: true)
        now += .seconds(3_600)
        timer.refresh()
        await waitForTimerState(.idle, in: timer)

        XCTAssertTrue(excluded.allSatisfy { $0.quitCount == 0 && $0.forceQuitCount == 0 })
        XCTAssertEqual(normalApp.quitCount, 1)
        XCTAssertEqual(normalApp.forceQuitCount, 1)
        XCTAssertEqual(shutdown.requestCount, 1)
    }

    @MainActor
    func testSelectingAnyPresetWhileActiveKeepsOnlyTheOriginalDeadline() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let timer = TimerController(now: { now }, shutdown: shutdown)

        await timer.start(duration: .init(preset: .oneHour))
        now += .seconds(60)
        for preset in TimerController.Preset.allCases {
            await timer.start(duration: .init(preset: preset))
        }
        timer.refresh()

        XCTAssertEqual(timer.state, .active(remainingSeconds: 3_540))
        XCTAssertEqual(shutdown.authorizationCount, 1)

        now += .seconds(3_540)
        timer.refresh()
        await waitForTimerState(.idle, in: timer)
        XCTAssertEqual(shutdown.requestCount, 1)

        now += .seconds(7_200)
        timer.refresh()
        XCTAssertEqual(shutdown.requestCount, 1)
    }

    @MainActor
    func testFailedStartCanBeRetried() async {
        let shutdown = FakeShutdown()
        let timer = TimerController(shutdown: shutdown)
        shutdown.authorizationError = CocoaError(.featureUnsupported)

        await timer.start(duration: .init(preset: .oneHour))
        XCTAssertEqual(timer.state, .startFailed)

        shutdown.authorizationError = nil
        await timer.start(duration: .init(preset: .oneHour))
        XCTAssertEqual(timer.state, .active(remainingSeconds: 3_600))
    }

    @MainActor
    func testShutdownFailureIsVisibleWithoutRepeatingTheRequest() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let timer = TimerController(now: { now }, shutdown: shutdown)
        shutdown.requestError = CocoaError(.featureUnsupported)

        await timer.start(duration: .init(preset: .oneHour))
        now += .seconds(3_600)
        timer.refresh()
        timer.refresh()

        await waitForTimerState(.expiryFailed, in: timer)
        XCTAssertEqual(shutdown.requestCount, 1)
    }

    @MainActor
    func testStoppingTheTimerPreventsAppQuitsAndShutdown() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let appQuitter = AppQuitter(runningApplications: {
            XCTFail("Cancelling the timer should leave apps untouched")
            return []
        })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)

        await timer.start(duration: .init(preset: .ninetyMinutes), forceQuitApps: true)
        timer.stop()
        XCTAssertEqual(timer.state, .idle)

        now += .seconds(5_401)
        timer.refresh()

        XCTAssertEqual(timer.state, .idle)
        XCTAssertEqual(shutdown.requestCount, 0)
    }

    @MainActor
    func testStartingAfterCancellationUsesOnlyTheNewDeadline() async {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let timer = TimerController(now: { now }, shutdown: shutdown)

        await timer.start(duration: .init(preset: .oneHour))
        now += .seconds(60)
        timer.stop()
        await timer.start(duration: .init(preset: .twoHours))

        now += .seconds(3_540)
        timer.refresh()
        XCTAssertEqual(timer.state, .active(remainingSeconds: 3_660))
        XCTAssertEqual(shutdown.requestCount, 0)

        now += .seconds(3_660)
        timer.refresh()
        await waitForTimerState(.idle, in: timer)
        XCTAssertEqual(shutdown.requestCount, 1)
    }

    @MainActor
    func testPendingAuthorizationRejectsAnotherStartAndCannotRestartAfterStop() async throws {
        let shutdown = FakeShutdown()
        let timer = TimerController(shutdown: shutdown)
        var finishAuthorization: CheckedContinuation<Void, Never>?
        let authorizationStarted = expectation(description: "Authorization started")
        shutdown.onAuthorization = {
            await withCheckedContinuation { continuation in
                finishAuthorization = continuation
                authorizationStarted.fulfill()
            }
        }

        let firstStart = Task { await timer.start(duration: .init(preset: .oneHour)) }
        await fulfillment(of: [authorizationStarted], timeout: 2)
        let finish = try XCTUnwrap(finishAuthorization)
        XCTAssertEqual(timer.state, .authorizing)
        XCTAssertFalse(timer.state.allowsStart)

        let anotherStart = await timer.start(duration: .init(preset: .twoHours))
        XCTAssertEqual(anotherStart, .ignored)
        XCTAssertEqual(shutdown.authorizationCount, 1)

        timer.stop()
        finish.resume()
        let stoppedStart = await firstStart.value
        XCTAssertEqual(stoppedStart, .ignored)
        XCTAssertEqual(timer.state, .idle)

        shutdown.onAuthorization = nil
        let retry = await timer.start(duration: .init(preset: .twoHours))
        XCTAssertEqual(retry, .started)
        XCTAssertEqual(timer.state, .active(remainingSeconds: 7_200))
    }

    @MainActor
    func testExpiryWaitsForOneReplyAndReportsATimeoutAsUnconfirmed() async throws {
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let timer = TimerController(now: { now }, shutdown: shutdown)
        var finishRequest: CheckedContinuation<Void, Never>?
        let requestSent = expectation(description: "Shutdown request sent")
        shutdown.requestError = ShutdownError.replyTimedOut
        shutdown.onRequest = {
            await withCheckedContinuation { continuation in
                finishRequest = continuation
                requestSent.fulfill()
            }
        }

        await timer.start(duration: .init(preset: .oneHour))
        now += .seconds(3_600)
        timer.refresh()
        await fulfillment(of: [requestSent], timeout: 2)
        let finish = try XCTUnwrap(finishRequest)
        XCTAssertEqual(timer.state, .requestingShutdown)
        XCTAssertFalse(timer.state.allowsCancellation)
        let anotherStart = await timer.start(duration: .init(preset: .twoHours))
        XCTAssertEqual(anotherStart, .ignored)
        timer.refresh()
        XCTAssertEqual(shutdown.requestCount, 1)

        finish.resume()
        await waitForTimerState(.shutdownUnconfirmed, in: timer)
        XCTAssertTrue(timer.state.allowsStart)
        XCTAssertEqual(shutdown.requestCount, 1)
    }

    func testMacShutdownEventTargetsTheSystemProcess() throws {
        let shutdown = SystemShutdown()
        let event = try shutdown.makeShutdownEvent()

        XCTAssertEqual(event.eventClass, kCoreEventClass)
        XCTAssertEqual(event.eventID, kAEShutDown)
        let target = try XCTUnwrap(event.attributeDescriptor(forKeyword: keyAddressAttr))
        XCTAssertEqual(target.descriptorType, typeProcessSerialNumber)
        var systemProcess = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kSystemProcess))
        XCTAssertEqual(target.data, withUnsafeBytes(of: &systemProcess) { Data($0) })
    }

    func testShutdownReplyPropagatesTheReceiverError() throws {
        let reply = NSAppleEventDescriptor(
            eventClass: kCoreEventClass,
            eventID: kAEAnswer,
            targetDescriptor: .currentProcess(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        try SystemShutdown.checkShutdownReply(reply)

        reply.setParam(NSAppleEventDescriptor(int32: Int32(userCanceledErr)), forKeyword: keyErrorNumber)
        XCTAssertThrowsError(try SystemShutdown.checkShutdownReply(reply)) { error in
            XCTAssertEqual((error as NSError).domain, NSOSStatusErrorDomain)
            XCTAssertEqual((error as NSError).code, Int(userCanceledErr))
        }
    }
}

@MainActor
private final class FakeShutdownApplication: ShutdownApplication {
    var processIdentifier: pid_t = 100
    var activationPolicy: NSApplication.ActivationPolicy = .regular
    var bundleIdentifier: String? = "example.App"
    var bundleURL: URL? = URL(fileURLWithPath: "/Applications/Example.app")
    var isOwnedByCurrentUser = true
    var isTerminated = false
    private(set) var quitCount = 0
    private(set) var forceQuitCount = 0

    func terminate() -> Bool {
        quitCount += 1
        return true
    }

    func forceTerminate() -> Bool {
        forceQuitCount += 1
        return true
    }
}

@MainActor
final class FakeShutdown: ShutdownRequesting {
    var authorizationError: Error?
    var quietAuthorizationError: Error?
    var requestError: Error?
    var onAuthorization: (() async -> Void)?
    var onRequest: (() async -> Void)?
    private(set) var authorizationCount = 0
    private(set) var quietAuthorizationCount = 0
    private(set) var requestCount = 0

    func requestAuthorization(askUserIfNeeded: Bool) async throws {
        guard askUserIfNeeded else {
            quietAuthorizationCount += 1
            if let quietAuthorizationError { throw quietAuthorizationError }
            return
        }
        authorizationCount += 1
        await onAuthorization?()
        if let authorizationError { throw authorizationError }
    }

    func requestShutdown() async throws {
        requestCount += 1
        await onRequest?()
        if let requestError { throw requestError }
    }
}

extension XCTestCase {
    @MainActor
    func waitForTimerState(_ expected: TimerController.State, in timer: TimerController) async {
        let reachedState = expectation(description: "Timer state is \(expected)")
        let observation = timer.$state.filter { $0 == expected }.prefix(1).sink { _ in reachedState.fulfill() }
        await fulfillment(of: [reachedState], timeout: 2)
        observation.cancel()
    }
}
