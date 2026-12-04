import AppKit
import SwiftUI

final class MenuShellMenuFactory {
    @MainActor
    struct TimerMenu {
        let menu: NSMenu
        fileprivate let startItems: [NSMenuItem]
        fileprivate let cancelTimer: NSMenuItem
        fileprivate let forceQuitApps: NSMenuItem
        fileprivate let launchAtLogin: NSMenuItem
        fileprivate let loginItemFeedback: NSMenuItem
        fileprivate let loginItemsSettings: NSMenuItem

        func updateTimerControls(allowsStart: Bool, allowsCancellation: Bool) {
            for item in startItems {
                item.isEnabled = allowsStart
            }
            cancelTimer.isHidden = !allowsCancellation
            forceQuitApps.isEnabled = allowsStart
        }

        func updateLaunchAtLogin(state: LoginItemState, failure: String?) {
            launchAtLogin.state =
                switch state {
                case .enabled: .on
                case .notRegistered, .unavailable: .off
                case .requiresApproval: .mixed
                }
            let canChangeRegistration = state.isRegistered != nil
            launchAtLogin.isEnabled = canChangeRegistration

            loginItemFeedback.title = failure ?? "Login item unavailable"
            loginItemFeedback.isHidden = failure == nil && canChangeRegistration

            let requiresApproval = state == .requiresApproval
            loginItemsSettings.title =
                requiresApproval && failure == nil
                ? "Approve in Login Items Settings…"
                : "Open Login Items Settings…"
            loginItemsSettings.isHidden = !requiresApproval && failure == nil
        }
    }

    private let runAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse
    private let openAutomationSettings: @MainActor () -> Void

    init(
        runAlert: (@MainActor (NSAlert) -> NSApplication.ModalResponse)? = nil,
        openAutomationSettings: (@MainActor () -> Void)? = nil
    ) {
        self.runAlert = runAlert ?? Self.runModalAlert
        self.openAutomationSettings = openAutomationSettings ?? Self.openAutomationSettings
    }

    @MainActor
    func makeMenu(
        timer: TimerController,
        target: AnyObject,
        presetAction: Selector,
        customTimerAction: Selector,
        cancelTimerAction: Selector,
        hideCountdownAction: Selector,
        hideCountdown: Bool,
        forceQuitAppsAction: Selector,
        forceQuitApps: Bool,
        launchAtLoginAction: Selector,
        openLoginItemsSettingsAction: Selector,
        aboutAction: Selector,
        quitAction: Selector
    ) -> TimerMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.showsStateColumn = false

        let contentItem = NSMenuItem()
        let hostingView = NSHostingView(rootView: MenuShellView(timer: timer))
        hostingView.frame.size = hostingView.fittingSize
        contentItem.view = hostingView
        menu.addItem(contentItem)

        let cancelTimer = NSMenuItem(title: "Cancel Timer", action: cancelTimerAction, keyEquivalent: "")
        cancelTimer.target = target
        menu.addItem(cancelTimer)

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Duration"))

        let presets = TimerController.Preset.allCases.map { preset in
            let item = NSMenuItem(title: MenuShellContent.title(for: preset), action: presetAction, keyEquivalent: "")
            item.target = target
            item.representedObject = preset
            menu.addItem(item)
            return item
        }

        let customTimer = NSMenuItem(title: "Custom Timer", action: customTimerAction, keyEquivalent: "")
        customTimer.target = target
        menu.addItem(customTimer)

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Preferences"))

        let hideCountdownItem = CheckmarkedMenuItem(
            title: "Hide countdown",
            action: hideCountdownAction,
            keyEquivalent: ""
        )
        hideCountdownItem.target = target
        hideCountdownItem.onStateImage = nil
        hideCountdownItem.state = hideCountdown ? .on : .off
        menu.addItem(hideCountdownItem)

        let forceQuitAppsItem = CheckmarkedMenuItem(
            title: "Force-quit apps if needed",
            action: forceQuitAppsAction,
            keyEquivalent: ""
        )
        forceQuitAppsItem.target = target
        forceQuitAppsItem.onStateImage = nil
        forceQuitAppsItem.state = forceQuitApps ? .on : .off
        menu.addItem(forceQuitAppsItem)

        let launchAtLogin = CheckmarkedMenuItem(
            title: "Launch at Login",
            action: launchAtLoginAction,
            keyEquivalent: ""
        )
        launchAtLogin.target = target
        launchAtLogin.onStateImage = nil
        menu.addItem(launchAtLogin)

        let loginItemFeedback = NSMenuItem()
        loginItemFeedback.isEnabled = false
        menu.addItem(loginItemFeedback)

        let loginItemsSettings = NSMenuItem(title: "", action: openLoginItemsSettingsAction, keyEquivalent: "")
        loginItemsSettings.target = target
        menu.addItem(loginItemsSettings)

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(title: "About Sleepy", action: aboutAction, keyEquivalent: "")
        aboutItem.target = target
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(
            title: "Quit Sleepy",
            action: quitAction,
            keyEquivalent: "q"
        )
        quitItem.target = target
        menu.addItem(quitItem)

        return TimerMenu(
            menu: menu,
            startItems: presets + [customTimer],
            cancelTimer: cancelTimer,
            forceQuitApps: forceQuitAppsItem,
            launchAtLogin: launchAtLogin,
            loginItemFeedback: loginItemFeedback,
            loginItemsSettings: loginItemsSettings
        )
    }

    @MainActor
    func confirmForceQuitApps(from menu: NSMenu) -> Bool {
        menu.cancelTracking()
        let alert = Self.makeAlert()
        alert.messageText = "Enable force-quitting apps?"
        alert.informativeText = """
            When the timer ends, Sleepy asks ordinary apps in your session to quit. Apps still open after \
            \(AppQuitter.gracePeriodSeconds) seconds may be force-quit and lose unsaved work.
            """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Enable")
        return runAlert(alert) == .alertSecondButtonReturn
    }

    @MainActor
    func showPermissionDeniedAlert(from menu: NSMenu?) {
        menu?.cancelTracking()
        DispatchQueue.main.async { [runAlert, openAutomationSettings] in
            if runAlert(Self.makePermissionAlert()) == .alertFirstButtonReturn {
                openAutomationSettings()
            }
        }
    }

    @MainActor
    private static func makePermissionAlert() -> NSAlert {
        let alert = makeAlert()
        alert.messageText = "Shutdown permission required"
        alert.informativeText = "Sleepy needs permission to shut down your Mac when the timer ends."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    @MainActor
    private static func makeAlert() -> NSAlert {
        let alert = NSAlert()
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            alert.icon = NSImage(contentsOf: iconURL)
        }
        return alert
    }

    @MainActor
    private static func runModalAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }

    @MainActor
    private static func openAutomationSettings() {
        let workspace = NSWorkspace.shared
        let automationPane = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation")
        if let automationPane, workspace.open(automationPane) {
            return
        }

        if let settingsApp = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.open(settingsApp)
        }
    }
}

private final class CheckmarkedMenuItem: NSMenuItem {
    override var state: NSControl.StateValue {
        didSet {
            badge =
                switch state {
                case .on: NSMenuItemBadge(string: "✓")
                case .mixed: NSMenuItemBadge(string: "−")
                default: nil
                }
        }
    }
}
