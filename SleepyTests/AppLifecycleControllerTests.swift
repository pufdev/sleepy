import AppKit
import ServiceManagement
import SwiftUI
import XCTest

@testable import Sleepy

final class AppLifecycleControllerTests: XCTestCase {
    @MainActor
    func testStatusItemPreservesTemplateArtworkAndKeepsItsAccessibleLabel() throws {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(statusItem) }

        let button = try XCTUnwrap(statusItem.button)
        let item = SystemStatusItem(statusItem: statusItem)
        let originalSize = NSSize(width: 36, height: 36)
        let image = NSImage(size: originalSize)
        image.isTemplate = true

        item.configureButton(title: "Sleepy", image: image, countdown: nil)

        let displayedImage = try XCTUnwrap(button.image)
        XCTAssertEqual(displayedImage.size, NSSize(width: 18, height: 18))
        XCTAssertTrue(displayedImage.isTemplate)
        XCTAssertEqual(image.size, originalSize)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.accessibilityLabel(), "Sleepy")

        item.configureButton(title: "Sleepy", image: image, countdown: "10:05")

        XCTAssertEqual(button.imagePosition, .imageLeft)
        XCTAssertEqual(button.title, "10:05")
        XCTAssertEqual(button.accessibilityLabel(), "Sleepy 10:05")

        item.configureButton(title: "Sleepy", image: nil, countdown: nil)

        XCTAssertNil(button.image)
        XCTAssertEqual(button.title, "Sleepy")
    }

    @MainActor
    func testStartCreatesStatusItemOnce() throws {
        let statusItemManager = FakeStatusItemManager()
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            loginItemService: FakeLoginItemService(),
            terminateApplication: {}
        )

        controller.start()
        controller.start()

        XCTAssertEqual(statusItemManager.makeStatusItemCallCount, 1)
        XCTAssertEqual(statusItemManager.statusItem.configureButtonTitles, ["Sleepy"])

        let menu = try XCTUnwrap(statusItemManager.statusItem.menu)
        XCTAssertNotNil(menu.items.first?.view)
        XCTAssertEqual(menu.items[1].title, "Cancel Timer")
        XCTAssertTrue(menu.items[1].isHidden)
        XCTAssertTrue(menu.items[2].isSeparatorItem)
        XCTAssertEqual(menu.items.filter(\.isSectionHeader).map(\.title), ["Duration", "Preferences"])

        let presets = menu.items.filter { $0.representedObject is TimerController.Preset }
        XCTAssertEqual(presets.map(\.title), ["1h", "1h30", "2h"])
        XCTAssertTrue(presets.allSatisfy { $0.isEnabled && $0.view == nil && $0.action != nil })
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        XCTAssertTrue(customTimer.isEnabled)
        XCTAssertNotNil(customTimer.action)
        let launchAtLogin = try XCTUnwrap(menu.item(withTitle: "Launch at Login"))
        XCTAssertTrue(launchAtLogin.isEnabled)
        XCTAssertEqual(launchAtLogin.state, .off)
        XCTAssertEqual(menu.items.last?.title, "Quit Sleepy")
    }

    @MainActor
    func testLaunchAtLoginReflectsSystemStateAtStartupAndTogglesRegistration() throws {
        let service = FakeLoginItemService(status: .enabled)
        let manager = FakeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, loginItemService: service)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Launch at Login"))
        let index = menu.index(of: preference)
        XCTAssertEqual(preference.state, .on)
        XCTAssertEqual(preference.badge?.stringValue, "✓")

        menu.performActionForItem(at: index)
        XCTAssertEqual(service.unregisterCount, 1)
        XCTAssertEqual(preference.state, .off)
        XCTAssertNil(preference.badge)

        menu.performActionForItem(at: index)
        XCTAssertEqual(service.registerCount, 1)
        XCTAssertEqual(preference.state, .on)
        XCTAssertEqual(preference.badge?.stringValue, "✓")

        service.status = .notFound
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertTrue(preference.isEnabled)
        XCTAssertEqual(preference.state, .off)
        XCTAssertNil(preference.badge)
        XCTAssertFalse(menu.items.contains { !$0.isHidden && $0.title == "Login item unavailable" })

        menu.performActionForItem(at: index)
        XCTAssertEqual(service.registerCount, 2)
        XCTAssertEqual(preference.state, .on)
        XCTAssertEqual(preference.badge?.stringValue, "✓")
    }

    @MainActor
    func testLaunchAtLoginPresentsApprovalAndRefreshesAfterSettingsChanges() throws {
        let service = FakeLoginItemService()
        service.registeredStatus = .requiresApproval
        let manager = FakeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, loginItemService: service)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Launch at Login"))
        menu.performActionForItem(at: menu.index(of: preference))

        XCTAssertEqual(preference.state, .mixed)
        XCTAssertEqual(preference.badge?.stringValue, "−")
        let settings = try XCTUnwrap(menu.item(withTitle: "Approve in Login Items Settings…"))
        XCTAssertFalse(settings.isHidden)
        menu.performActionForItem(at: menu.index(of: settings))
        XCTAssertEqual(service.openSettingsCount, 1)

        service.status = .enabled
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(preference.state, .on)
        XCTAssertTrue(settings.isHidden)

        service.status = .requiresApproval
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(preference.state, .mixed)
        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(service.unregisterCount, 1)
        XCTAssertEqual(preference.state, .off)
    }

    @MainActor
    func testLaunchAtLoginFailureDoesNotChangeTheDisplayedRegistration() throws {
        let service = FakeLoginItemService(status: .notFound)
        service.changeError = CocoaError(.featureUnsupported)
        let manager = FakeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, loginItemService: service)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Launch at Login"))
        menu.performActionForItem(at: menu.index(of: preference))
        menu.delegate?.menuNeedsUpdate?(menu)

        XCTAssertEqual(preference.state, .off)
        let feedback = try XCTUnwrap(menu.item(withTitle: "Couldn’t enable Launch at Login"))
        XCTAssertFalse(feedback.isHidden)

        service.status = .enabled
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(preference.state, .on)
        XCTAssertTrue(feedback.isHidden)

        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(preference.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Couldn’t disable Launch at Login")?.isHidden, false)

        service.status = .requiresApproval
        menu.delegate?.menuNeedsUpdate?(menu)
        let settings = try XCTUnwrap(menu.item(withTitle: "Approve in Login Items Settings…"))
        XCTAssertFalse(settings.isHidden)

        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(service.unregisterCount, 2)
        XCTAssertEqual(preference.state, .mixed)
        XCTAssertEqual(menu.item(withTitle: "Couldn’t disable Launch at Login")?.isHidden, false)
        XCTAssertEqual(settings.title, "Open Login Items Settings…")
        XCTAssertFalse(settings.isHidden)
    }

    @MainActor
    func testForceQuitWarningUsesTheBundledAppIcon() throws {
        let iconURL = try XCTUnwrap(Bundle.main.url(forResource: "AppIcon", withExtension: "icns"))
        let bundledIcon = try XCTUnwrap(NSImage(contentsOf: iconURL))
        let expectedImage = try XCTUnwrap(bundledIcon.tiffRepresentation)
        let previousIcon = NSApp.applicationIconImage
        NSApp.applicationIconImage = try XCTUnwrap(
            NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: nil)
        )
        defer { NSApp.applicationIconImage = previousIcon }

        let menuFactory = MenuShellMenuFactory(runAlert: { alert in
            XCTAssertEqual(alert.icon?.tiffRepresentation, expectedImage)
            return .alertFirstButtonReturn
        })
        XCTAssertFalse(menuFactory.confirmForceQuitApps(from: NSMenu()))
    }

    @MainActor
    func testForceQuitPreferenceWarnsBeforeEnablingAndAppliesToBothTimerChoices() async throws {
        var now = SuspendingClock().now
        var confirmEnable = false
        var warnings = 0
        var snapshots = 0
        let shutdown = FakeShutdown()
        let appQuitter = AppQuitter(runningApplications: {
            snapshots += 1
            return []
        })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)
        let defaults = try makeIsolatedDefaults()
        let manager = FakeStatusItemManager()
        let duration = try XCTUnwrap(TimerController.ShutdownDuration(minutesText: "1"))
        let menuFactory = MenuShellMenuFactory(runAlert: { alert in
            warnings += 1
            XCTAssertTrue(alert.informativeText.contains("lose unsaved work"))
            return confirmEnable ? .alertSecondButtonReturn : .alertFirstButtonReturn
        })
        func makeController() -> AppLifecycleController {
            AppLifecycleController(
                statusItemManager: manager,
                menuFactory: menuFactory,
                customTimerPopover: FakeCustomTimerPopover { _ in .start(duration) },
                timer: timer,
                defaults: defaults,
                loginItemService: FakeLoginItemService()
            )
        }

        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let menu = try XCTUnwrap(manager.statusItem.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Force-quit apps if needed"))
        XCTAssertEqual(preference.state, .off)
        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(preference.state, .off)
        confirmEnable = true
        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(preference.state, .on)
        XCTAssertEqual(warnings, 2)
        controller.stop()

        let relaunched = makeController()
        relaunched.start()
        defer { relaunched.stop() }
        let relaunchedMenu = try XCTUnwrap(manager.statusItem.menu)
        let restoredPreference = try XCTUnwrap(relaunchedMenu.item(withTitle: preference.title))
        XCTAssertEqual(restoredPreference.state, .on)

        for (title, seconds) in [("1h", Int64(3_600)), ("Custom Timer", 60)] {
            let item = try XCTUnwrap(relaunchedMenu.item(withTitle: title))
            relaunchedMenu.performActionForItem(at: relaunchedMenu.index(of: item))
            await waitForTimerState(.active(remainingSeconds: seconds), in: timer)
            XCTAssertFalse(restoredPreference.isEnabled)
            now += .seconds(seconds)
            timer.refresh()
            await waitForTimerState(.idle, in: timer)
            XCTAssertTrue(restoredPreference.isEnabled)
        }
        XCTAssertEqual(snapshots, 2)
        XCTAssertEqual(shutdown.authorizationCount, 2)
        XCTAssertEqual(shutdown.requestCount, 2)

        relaunchedMenu.performActionForItem(at: relaunchedMenu.index(of: restoredPreference))
        XCTAssertEqual(restoredPreference.state, .off)
        XCTAssertEqual(warnings, 2)
    }

    @MainActor
    func testNativeMenuStartsRefreshesAndCancelsATimer() async throws {
        var now = SuspendingClock().now
        let timer = TimerController(now: { now }, shutdown: FakeShutdown())
        let statusItemManager = FakeStatusItemManager()
        let defaults = try makeIsolatedDefaults()
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            timer: timer,
            defaults: defaults,
            terminateApplication: {}
        )
        controller.start()
        defer { controller.stop() }

        let idleIcon = try XCTUnwrap(statusItemManager.statusItem.configuredButtonImage)
        XCTAssertTrue(idleIcon.isTemplate)
        let menu = try XCTUnwrap(statusItemManager.statusItem.menu)
        let delegate = try XCTUnwrap(menu.delegate)
        let preset = try XCTUnwrap(menu.item(withTitle: "1h"))
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        let cancelTimer = try XCTUnwrap(menu.item(withTitle: "Cancel Timer"))
        menu.performActionForItem(at: menu.index(of: preset))

        await waitForTimerState(.active(remainingSeconds: 3_600), in: timer)
        let activeIcon = try XCTUnwrap(statusItemManager.statusItem.configuredButtonImage)
        XCTAssertTrue(activeIcon.isTemplate)
        XCTAssertFalse(activeIcon === idleIcon)
        XCTAssertEqual(statusItemManager.statusItem.configuredButtonCountdown, "1:00")
        let presets = menu.items.filter { $0.representedObject is TimerController.Preset }
        XCTAssertTrue(presets.allSatisfy { !$0.isEnabled })
        XCTAssertFalse(customTimer.isEnabled)
        XCTAssertFalse(cancelTimer.isHidden)
        XCTAssertTrue(cancelTimer.isEnabled)

        now += .seconds(60)
        delegate.menuWillOpen?(menu)

        XCTAssertEqual(timer.state, .active(remainingSeconds: 3_540))
        XCTAssertEqual(statusItemManager.statusItem.configuredButtonCountdown, "0:59")

        menu.performActionForItem(at: menu.index(of: cancelTimer))
        XCTAssertEqual(timer.state, .idle)
        XCTAssertTrue(statusItemManager.statusItem.configuredButtonImage === idleIcon)
        XCTAssertNil(statusItemManager.statusItem.configuredButtonCountdown)
        XCTAssertTrue(cancelTimer.isHidden)
        XCTAssertTrue(presets.allSatisfy(\.isEnabled))
        XCTAssertTrue(customTimer.isEnabled)
    }

    @MainActor
    func testCustomTimerWaitsForASelectionAndUsesTheSharedCountdown() async throws {
        var elapsed = Duration.zero
        func clock<Instant: InstantProtocol>(startingAt start: Instant) -> () -> Instant
        where Instant.Duration == Duration {
            { start.advanced(by: elapsed) }
        }
        let shutdown = FakeShutdown()
        let timer = TimerController(now: clock(startingAt: .now), shutdown: shutdown)
        let manager = FakeStatusItemManager()
        let workspaceNotifications = NotificationCenter()
        let presented = expectation(description: "Custom timer presented")
        var selection: CheckedContinuation<CustomTimerChoice, Never>?
        let popover = FakeCustomTimerPopover { anchor in
            XCTAssertTrue(anchor === manager.statusItem.popoverAnchor)
            return await withCheckedContinuation { continuation in
                selection = continuation
                presented.fulfill()
            }
        }
        let controller = AppLifecycleController(
            statusItemManager: manager,
            customTimerPopover: popover,
            workspaceNotifications: workspaceNotifications,
            timer: timer
        )
        controller.start()
        defer {
            selection?.resume(returning: .dismissed)
            controller.stop()
        }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        let cancelTimer = try XCTUnwrap(menu.item(withTitle: "Cancel Timer"))
        let presets = menu.items.filter { $0.representedObject is TimerController.Preset }
        menu.performActionForItem(at: menu.index(of: customTimer))

        await fulfillment(of: [presented], timeout: 2)
        XCTAssertEqual(timer.state, .choosingDuration)
        XCTAssertEqual(shutdown.authorizationCount, 1)
        XCTAssertTrue(presets.allSatisfy { !$0.isEnabled })
        XCTAssertTrue(cancelTimer.isHidden)

        elapsed += .seconds(60)
        workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(timer.state, .choosingDuration)

        let duration = try XCTUnwrap(TimerController.ShutdownDuration(minutesText: "37"))
        try XCTUnwrap(selection).resume(returning: .start(duration))
        selection = nil
        await waitForTimerState(.active(remainingSeconds: 2_220), in: timer)
        XCTAssertEqual(shutdown.authorizationCount, 1)
        XCTAssertEqual(manager.statusItem.menuOpenCount, 0)
        XCTAssertFalse(customTimer.isEnabled)
        XCTAssertTrue(presets.allSatisfy { !$0.isEnabled })
        XCTAssertFalse(cancelTimer.isHidden)

        elapsed += .seconds(60)
        workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(timer.state, .active(remainingSeconds: 2_160))

        menu.performActionForItem(at: menu.index(of: cancelTimer))
        elapsed += .seconds(2_160)
        timer.refresh()
        XCTAssertEqual(timer.state, .idle)
        XCTAssertEqual(shutdown.requestCount, 0)
        XCTAssertTrue(customTimer.isEnabled)
    }

    @MainActor
    func testDismissingCustomTimerRestoresPreviousState() async throws {
        let shutdown = FakeShutdown()
        shutdown.authorizationError = CocoaError(.featureUnsupported)
        let timer = TimerController(shutdown: shutdown)
        await timer.start(duration: .init(preset: .oneHour))
        XCTAssertEqual(timer.state, .startFailed)
        shutdown.authorizationError = nil

        let dismissed = expectation(description: "Custom timer dismissed")
        let popover = FakeCustomTimerPopover { _ in
            dismissed.fulfill()
            return .dismissed
        }
        let manager = FakeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, customTimerPopover: popover, timer: timer)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        menu.performActionForItem(at: menu.index(of: customTimer))

        await fulfillment(of: [dismissed], timeout: 2)
        await waitForTimerState(.startFailed, in: timer)
        XCTAssertEqual(shutdown.authorizationCount, 2)
        XCTAssertEqual(shutdown.requestCount, 0)
        XCTAssertTrue(customTimer.isEnabled)
        XCTAssertEqual(manager.statusItem.menuOpenCount, 0)
    }

    @MainActor
    func testEscapeFromCustomTimerPopoverReopensTheStatusMenuWithoutStarting() async throws {
        let shutdown = FakeShutdown()
        let timer = TimerController(shutdown: shutdown)
        let manager = NativeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, timer: timer)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        let popover = try await openCustomTimer(in: menu)
        let editor = try await focusedEditor(in: popover)
        XCTAssertTrue(editor.string.isEmpty)
        editor.insertText("35", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "35")
        editor.insertText("x", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "35")
        editor.insertText("6", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.string, "356")
        editor.insertText("1x2", replacementRange: NSRange(location: 0, length: 3))
        XCTAssertEqual(editor.string, "356")

        let menuReopened = expectMenuToReopenAndCloseIt(menu)
        let window = try XCTUnwrap(editor.window)
        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            ))
        NSApp.postEvent(escape, atStart: true)
        await fulfillment(of: [menuReopened], timeout: 3)
        await waitForTimerState(.idle, in: timer)
        XCTAssertFalse(popover.isShown)
        XCTAssertTrue(customTimer.isEnabled)
        XCTAssertEqual(shutdown.requestCount, 0)
    }

    @MainActor
    func testCustomTimerCancelReturnsToTheMenuAndReturnStartsTheTimer() async throws {
        let shutdown = FakeShutdown()
        let now = SuspendingClock.now
        let timer = TimerController(now: { now }, shutdown: shutdown)
        let manager = NativeStatusItemManager()
        let controller = AppLifecycleController(statusItemManager: manager, timer: timer)
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(manager.statusItem.menu)
        let popover = try await openCustomTimer(in: menu)
        let editor = try await focusedEditor(in: popover)
        let pastedDuration = NSPasteboard.withUniqueName()
        defer { pastedDuration.releaseGlobally() }
        XCTAssertTrue(pastedDuration.setString(" 35 ", forType: .string))
        XCTAssertTrue(editor.readSelection(from: pastedDuration, type: .string))
        XCTAssertEqual(editor.string, "35")
        let hostingController = try XCTUnwrap(popover.contentViewController as? NSHostingController<CustomTimerView>)
        let menuReopened = expectMenuToReopenAndCloseIt(menu)
        hostingController.rootView.onCancel()
        await fulfillment(of: [menuReopened], timeout: 3)
        await waitForTimerState(.idle, in: timer)

        let reopenedPopover = try await openCustomTimer(in: menu)
        let reopenedEditor = try await focusedEditor(in: reopenedPopover)
        XCTAssertTrue(reopenedEditor.string.isEmpty)
        reopenedEditor.insertText("1441", replacementRange: reopenedEditor.selectedRange())
        reopenedEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(reopenedPopover.isShown)
        XCTAssertEqual(timer.state, .choosingDuration)
        reopenedEditor.selectAll(nil)
        XCTAssertTrue(reopenedEditor.readSelection(from: pastedDuration, type: .string))
        XCTAssertEqual(reopenedEditor.string, "35")
        let unexpectedMenu = expectMenuToReopenAndCloseIt(menu)
        unexpectedMenu.isInverted = true
        reopenedEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await waitForTimerState(.active(remainingSeconds: 2_100), in: timer)
        await fulfillment(of: [unexpectedMenu], timeout: 0.2)
        XCTAssertFalse(reopenedPopover.isShown)
        XCTAssertEqual(shutdown.requestCount, 0)
    }

    @MainActor
    func testCustomTimerHelperShowsRangeOrShutdownTime() throws {
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)))
        let midday = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day))
        let lateEvening = try XCTUnwrap(calendar.date(bySettingHour: 23, minute: 50, second: 0, of: day))
        let range = "\(1.formatted())–\(1_440.formatted()) whole minutes"
        XCTAssertEqual(CustomTimerView.helperText(for: "", now: midday), range)
        XCTAssertEqual(CustomTimerView.helperText(for: "1441", now: midday), "Enter \(range).")
        let sameDayTime = midday.addingTimeInterval(35 * 60).formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(
            CustomTimerView.helperText(for: "35", now: midday),
            "Planned shutdown at \(sameDayTime)")
        let nextDayTime = lateEvening.addingTimeInterval(35 * 60).formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(
            CustomTimerView.helperText(for: "35", now: lateEvening),
            "Planned shutdown tomorrow at \(nextDayTime)")
    }

    @MainActor
    func testMenuBarCountdownIsVisibleByDefaultAndCanBeHidden() async throws {
        var now = SuspendingClock().now
        let timer = TimerController(now: { now }, shutdown: FakeShutdown())
        let statusItemManager = FakeStatusItemManager()
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            timer: timer,
            defaults: try makeIsolatedDefaults()
        )
        controller.start()
        defer { controller.stop() }

        let item = statusItemManager.statusItem
        let idleIcon = try XCTUnwrap(item.configuredButtonImage)
        XCTAssertTrue(idleIcon.isTemplate)
        XCTAssertNil(item.configuredButtonCountdown)
        let menu = try XCTUnwrap(item.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Hide countdown"))
        let preferenceIndex = menu.index(of: preference)
        XCTAssertTrue(preference.isEnabled)
        XCTAssertFalse(menu.showsStateColumn)
        XCTAssertEqual(preference.state, .off)
        XCTAssertNil(preference.badge)

        await timer.start(duration: .init(preset: .ninetyMinutes))
        XCTAssertEqual(item.configuredButtonCountdown, "1:30")
        let activeIcon = try XCTUnwrap(item.configuredButtonImage)
        XCTAssertTrue(activeIcon.isTemplate)
        XCTAssertFalse(activeIcon === idleIcon)

        now += .seconds(1)
        timer.refresh()
        XCTAssertEqual(item.configuredButtonCountdown, "1:30")
        XCTAssertEqual(item.configureButtonTitles.count, 2)

        now += .seconds(1_499)
        timer.refresh()
        XCTAssertEqual(item.configuredButtonCountdown, "1:05")

        menu.performActionForItem(at: preferenceIndex)
        XCTAssertEqual(preference.state, .on)
        XCTAssertNil(preference.onStateImage)
        XCTAssertEqual(preference.badge?.stringValue, "✓")
        XCTAssertNil(item.configuredButtonCountdown)
        XCTAssertTrue(item.configuredButtonImage === activeIcon)
        menu.performActionForItem(at: preferenceIndex)
        XCTAssertEqual(preference.state, .off)
        XCTAssertNil(preference.badge)
        XCTAssertEqual(item.configuredButtonCountdown, "1:05")

        now += .seconds(3_601)
        timer.refresh()
        XCTAssertEqual(item.configuredButtonCountdown, "0:05")

        now += .seconds(298)
        timer.refresh()
        XCTAssertEqual(item.configuredButtonCountdown, "0:01")

        let cancel = try XCTUnwrap(menu.item(withTitle: "Cancel Timer"))
        menu.performActionForItem(at: menu.index(of: cancel))
        XCTAssertNil(item.configuredButtonCountdown)
        XCTAssertTrue(item.configuredButtonImage === idleIcon)
        XCTAssertEqual(preference.state, .off)
    }

    @MainActor
    func testMenuBarCountdownAdvancesAutomaticallyWhileMenuIsClosed() async throws {
        let timeoutClock = ContinuousClock()
        let startedAt = SuspendingClock().now
        var now = startedAt
        let timer = TimerController(now: { now }, shutdown: FakeShutdown())
        let manager = NativeStatusItemManager()
        let controller = AppLifecycleController(
            statusItemManager: manager,
            timer: timer,
            defaults: try makeIsolatedDefaults()
        )
        controller.start()
        defer { controller.stop() }

        let button = try XCTUnwrap(manager.statusItem.button)
        let start = await timer.start(duration: .init(preset: .oneHour))
        XCTAssertEqual(start, .started)
        XCTAssertEqual(button.title, "1:00")

        let minuteChanges: [(Int64, String)] = [(61, "0:59"), (121, "0:58")]
        for (elapsedSeconds, expectedTitle) in minuteChanges {
            now = startedAt + .seconds(elapsedSeconds)
            let timeout = timeoutClock.now + .seconds(4)
            while button.title != expectedTitle, timeoutClock.now < timeout {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(timer.state, .active(remainingSeconds: 3_600 - elapsedSeconds))
            XCTAssertEqual(button.title, expectedTitle)
        }
    }

    @MainActor
    func testMenuBarCountdownRestoresOptOutAndClearsOnExpiry() async throws {
        let suiteName = "\(Self.self).\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let firstManager = FakeStatusItemManager()
        let firstController = AppLifecycleController(statusItemManager: firstManager, defaults: defaults)
        firstController.start()
        defer { firstController.stop() }
        let firstMenu = try XCTUnwrap(firstManager.statusItem.menu)
        let firstPreference = try XCTUnwrap(firstMenu.item(withTitle: "Hide countdown"))
        firstMenu.performActionForItem(at: firstMenu.index(of: firstPreference))
        firstController.stop()

        let restoredDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        var now = SuspendingClock().now
        let shutdown = FakeShutdown()
        let timer = TimerController(now: { now }, shutdown: shutdown)
        let restoredManager = FakeStatusItemManager()
        let restoredController = AppLifecycleController(
            statusItemManager: restoredManager,
            timer: timer,
            defaults: restoredDefaults
        )
        restoredController.start()
        defer { restoredController.stop() }

        let item = restoredManager.statusItem
        let idleIcon = try XCTUnwrap(item.configuredButtonImage)
        let restoredMenu = try XCTUnwrap(item.menu)
        let restoredPreference = try XCTUnwrap(restoredMenu.item(withTitle: "Hide countdown"))
        XCTAssertEqual(restoredPreference.state, .on)
        XCTAssertNil(restoredPreference.onStateImage)
        XCTAssertEqual(restoredPreference.badge?.stringValue, "✓")
        XCTAssertNil(item.configuredButtonCountdown)

        await timer.start(duration: .init(preset: .oneHour))
        XCTAssertNil(item.configuredButtonCountdown)
        let activeIcon = try XCTUnwrap(item.configuredButtonImage)
        XCTAssertFalse(activeIcon === idleIcon)
        timer.stop()
        restoredMenu.performActionForItem(at: restoredMenu.index(of: restoredPreference))

        for failsToRequest in [false, true] {
            shutdown.requestError = failsToRequest ? CocoaError(.featureUnsupported) : nil
            await timer.start(duration: .init(preset: .oneHour))
            XCTAssertEqual(item.configuredButtonCountdown, "1:00")

            now += .seconds(3_600)
            timer.refresh()

            await waitForTimerState(failsToRequest ? .expiryFailed : .idle, in: timer)
            XCTAssertNil(item.configuredButtonCountdown)
            XCTAssertTrue(item.configuredButtonImage === idleIcon)
        }
        XCTAssertEqual(shutdown.requestCount, 2)
    }

    @MainActor
    func testDeniedPermissionPreventsAppQuitsForEitherTimerChoice() async throws {
        var now = SuspendingClock().now
        var alertShown: XCTestExpectation?
        var response = NSApplication.ModalResponse.alertSecondButtonReturn
        var settingsOpenCount = 0
        let menuFactory = MenuShellMenuFactory(
            runAlert: { alert in
                if alert.buttons.last?.title == "Enable" { return .alertSecondButtonReturn }
                XCTAssertEqual(alert.buttons.map(\.title), ["Open System Settings", "Cancel"])
                XCTAssertNil(alert.accessoryView)
                alertShown?.fulfill()
                return response
            },
            openAutomationSettings: { settingsOpenCount += 1 }
        )
        let shutdown = FakeShutdown()
        shutdown.authorizationError = ShutdownError.permissionDenied
        let appQuitter = AppQuitter(runningApplications: {
            XCTFail("Denied authorization should leave apps untouched")
            return []
        })
        let timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)
        let statusItemManager = FakeStatusItemManager()
        let popover = FakeCustomTimerPopover { _ in
            XCTFail("The custom timer should stay closed when permission is denied")
            return .dismissed
        }
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            menuFactory: menuFactory,
            customTimerPopover: popover,
            timer: timer,
            defaults: try makeIsolatedDefaults()
        )
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(statusItemManager.statusItem.menu)
        let preference = try XCTUnwrap(menu.item(withTitle: "Force-quit apps if needed"))
        menu.performActionForItem(at: menu.index(of: preference))
        XCTAssertEqual(preference.state, .on)
        let preset = try XCTUnwrap(menu.item(withTitle: "1h30"))
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        for item in [preset, customTimer] {
            let previousOpenCount = settingsOpenCount
            for (button, expectedOpens) in [
                (NSApplication.ModalResponse.alertSecondButtonReturn, 0), (.alertFirstButtonReturn, 1),
            ] {
                response = button
                let permissionAlert = expectation(description: "Permission alert presented for \(item.title)")
                alertShown = permissionAlert
                menu.performActionForItem(at: menu.index(of: item))
                await fulfillment(of: [permissionAlert], timeout: 2)
                XCTAssertEqual(settingsOpenCount, previousOpenCount + expectedOpens)
                XCTAssertEqual(timer.state, .idle)
            }
        }

        now += .seconds(5_401)
        timer.refresh()
        let content = MenuShellContent(timerState: timer.state)
        XCTAssertEqual(content.timerStatusText, "No active timer")
        XCTAssertFalse(content.showsTimerError)
        XCTAssertEqual(shutdown.requestCount, 0)

        shutdown.authorizationError = nil
        menu.performActionForItem(at: menu.index(of: preset))
        await waitForTimerState(.active(remainingSeconds: 5_400), in: timer)
    }

    @MainActor
    func testStopRemovesExistingStatusItem() {
        let statusItemManager = FakeStatusItemManager()
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            terminateApplication: {}
        )

        controller.start()
        controller.stop()

        XCTAssertEqual(statusItemManager.removeStatusItemCallCount, 1)
        XCTAssertTrue(
            (statusItemManager.removedStatusItems.first as AnyObject?) === statusItemManager.statusItem
        )
    }

    @MainActor
    func testStopIsSafeWhenAlreadyStopped() {
        let statusItemManager = FakeStatusItemManager()
        let controller = AppLifecycleController(
            statusItemManager: statusItemManager,
            terminateApplication: {}
        )

        controller.stop()
        controller.start()
        controller.stop()
        controller.stop()

        XCTAssertEqual(statusItemManager.removeStatusItemCallCount, 1)
    }

    @MainActor
    func testWakeReconcilesRemainingTimeAndRequestsShutdownOnceAtDeadline() async throws {
        let fixture = TimerLifecycleFixture(defaults: try makeIsolatedDefaults())
        let timer = fixture.timer
        let controller = fixture.makeController()
        controller.start()
        defer { controller.stop() }

        let menu = try XCTUnwrap(fixture.manager.statusItem.menu)
        let preset = try XCTUnwrap(menu.item(withTitle: "1h"))
        let cancel = try XCTUnwrap(menu.item(withTitle: "Cancel Timer"))
        await timer.start(duration: .init(preset: .oneHour))

        fixture.advanceClock(.seconds(61))
        // Simulate sleep by leaving the awake-time clock unchanged until wake.
        fixture.postWake()

        XCTAssertEqual(timer.state, .active(remainingSeconds: 3_539))
        XCTAssertEqual(fixture.manager.statusItem.configuredButtonCountdown, "0:59")
        XCTAssertFalse(preset.isEnabled)
        XCTAssertFalse(cancel.isHidden)
        XCTAssertEqual(fixture.shutdown.requestCount, 0)

        fixture.advanceClock(.seconds(3_538))
        timer.refresh()
        XCTAssertEqual(timer.state, .active(remainingSeconds: 1))
        XCTAssertEqual(fixture.shutdown.requestCount, 0)

        // The awake-time deadline is reached just before sleeping, before another tick.
        fixture.advanceClock(.seconds(1))
        fixture.postWake()

        XCTAssertEqual(timer.state, .requestingShutdown)
        fixture.postWake()
        controller.menuWillOpen(menu)

        XCTAssertNil(fixture.manager.statusItem.configuredButtonCountdown)
        XCTAssertFalse(preset.isEnabled)
        XCTAssertTrue(cancel.isHidden)

        await waitForTimerState(.idle, in: timer)
        fixture.postWake()
        XCTAssertEqual(fixture.shutdown.requestCount, 1)
        XCTAssertTrue(preset.isEnabled)
    }

    @MainActor
    func testQuitDiscardsActiveTimerAndRelaunchStartsIdle() async throws {
        let fixture = TimerLifecycleFixture(defaults: try makeIsolatedDefaults())
        var terminateCount = 0
        let controller = fixture.makeController {
            XCTAssertEqual(fixture.timer.state, .idle)
            XCTAssertEqual(fixture.manager.removeStatusItemCallCount, 1)
            terminateCount += 1
        }
        controller.start()
        defer { controller.stop() }

        await fixture.timer.start(duration: .init(preset: .oneHour), forceQuitApps: true)
        let menu = try XCTUnwrap(fixture.manager.statusItem.menu)
        let quit = try XCTUnwrap(menu.item(withTitle: "Quit Sleepy"))
        menu.performActionForItem(at: menu.index(of: quit))
        XCTAssertEqual(terminateCount, 1)

        let relaunched = TimerLifecycleFixture(defaults: fixture.defaults)
        let relaunchedController = relaunched.makeController()
        relaunchedController.start()
        defer { relaunchedController.stop() }

        fixture.advanceClock(.seconds(3_601))
        fixture.postWake()
        relaunched.postWake()
        XCTAssertEqual(fixture.timer.state, .idle)
        XCTAssertEqual(relaunched.timer.state, .idle)
        XCTAssertEqual(fixture.shutdown.requestCount, 0)
        XCTAssertEqual(relaunched.shutdown.requestCount, 0)
        XCTAssertEqual(relaunched.manager.statusItem.menu?.item(withTitle: "1h")?.isEnabled, true)
        XCTAssertEqual(relaunched.manager.statusItem.menu?.item(withTitle: "Cancel Timer")?.isHidden, true)
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "\(Self.self).\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    @MainActor
    private func openCustomTimer(in menu: NSMenu) async throws -> NSPopover {
        let customTimer = try XCTUnwrap(menu.item(withTitle: "Custom Timer"))
        let shown = expectation(description: "Custom timer popover shown")
        let popovers = NotificationCenter.default.notifications(named: NSPopover.didShowNotification)
        let presentation = Task { @MainActor () -> NSPopover? in
            for await notification in popovers {
                if let popover = notification.object as? NSPopover {
                    shown.fulfill()
                    return popover
                }
            }
            return nil
        }
        menu.performActionForItem(at: menu.index(of: customTimer))
        await fulfillment(of: [shown], timeout: 3)
        presentation.cancel()
        let popover = await presentation.value
        return try XCTUnwrap(popover)
    }

    @MainActor
    private func focusedEditor(in popover: NSPopover) async throws -> NSTextView {
        let window = try XCTUnwrap(popover.contentViewController?.view.window)
        let timeout = ContinuousClock.now + .seconds(1)
        while !(window.firstResponder is NSTextView), ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try XCTUnwrap(window.firstResponder as? NSTextView)
    }

    private func expectMenuToReopenAndCloseIt(_ menu: NSMenu) -> XCTNSNotificationExpectation {
        let expectation = XCTNSNotificationExpectation(name: NSMenu.didBeginTrackingNotification, object: menu)
        expectation.handler = { _ in
            RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                menu.cancelTracking()
            }
            return true
        }
        return expectation
    }

}

private final class FakeLoginItemService: LoginItemService {
    var status: SMAppService.Status
    var registeredStatus: SMAppService.Status = .enabled
    var changeError: Error?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    private(set) var openSettingsCount = 0

    init(status: SMAppService.Status = .notRegistered) {
        self.status = status
    }

    func register() throws {
        registerCount += 1
        if let changeError { throw changeError }
        status = registeredStatus
    }

    func unregister() throws {
        unregisterCount += 1
        if let changeError { throw changeError }
        status = .notRegistered
    }

    func openLoginItemsSettings() {
        openSettingsCount += 1
    }
}

private final class NativeStatusItemManager: StatusItemManaging {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    func makeStatusItem() -> StatusItemControlling {
        SystemStatusItem(statusItem: statusItem)
    }

    func removeStatusItem(_ statusItem: StatusItemControlling) {
        NSStatusBar.system.removeStatusItem(self.statusItem)
    }
}

private final class FakeStatusItemManager: StatusItemManaging {
    let statusItem = FakeStatusItem()
    private(set) var makeStatusItemCallCount = 0
    private(set) var removeStatusItemCallCount = 0
    private(set) var removedStatusItems: [StatusItemControlling] = []

    func makeStatusItem() -> StatusItemControlling {
        makeStatusItemCallCount += 1
        return statusItem
    }

    func removeStatusItem(_ statusItem: StatusItemControlling) {
        removeStatusItemCallCount += 1
        removedStatusItems.append(statusItem)
    }
}

private final class FakeStatusItem: StatusItemControlling {
    var menu: NSMenu?
    let popoverAnchor: NSView? = NSView()
    private(set) var menuOpenCount = 0
    private(set) var configureButtonTitles: [String] = []
    private(set) var configuredButtonImage: NSImage?
    private(set) var configuredButtonCountdown: String?

    func configureButton(title: String, image: NSImage?, countdown: String?) {
        configureButtonTitles.append(title)
        configuredButtonImage = image
        configuredButtonCountdown = countdown
    }

    func openMenu() {
        menuOpenCount += 1
    }
}

@MainActor
private struct FakeCustomTimerPopover: CustomTimerPresenting {
    let choose: (NSView) async -> CustomTimerChoice

    func chooseDuration(relativeTo anchor: NSView) async -> CustomTimerChoice {
        await choose(anchor)
    }

    func dismiss() {}
}

@MainActor
private struct TimerLifecycleFixture {
    let defaults: UserDefaults
    let manager = FakeStatusItemManager()
    let shutdown = FakeShutdown()
    let timer: TimerController
    let advanceClock: (Duration) -> Void
    private let workspaceNotifications = NotificationCenter()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        var now = SuspendingClock().now
        let appQuitter = AppQuitter(runningApplications: {
            XCTFail("The lifecycle fixture should leave apps untouched")
            return []
        })
        timer = TimerController(now: { now }, shutdown: shutdown, appQuitter: appQuitter)
        advanceClock = { now += $0 }
    }

    func makeController(terminateApplication: @escaping @MainActor () -> Void = {}) -> AppLifecycleController {
        AppLifecycleController(
            statusItemManager: manager,
            workspaceNotifications: workspaceNotifications,
            timer: timer,
            defaults: defaults,
            loginItemService: FakeLoginItemService(),
            terminateApplication: terminateApplication
        )
    }

    func postWake() {
        workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)
    }
}
