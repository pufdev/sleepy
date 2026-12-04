import AppKit
import Combine
import ServiceManagement

@MainActor
final class AppLifecycleController: NSObject, NSMenuDelegate {
    private static let showTimerInMenuBarKey = "showTimerInMenuBar"
    private static let forceQuitAppsKey = "forceQuitApps"

    private let statusItemManager: StatusItemManaging
    private let menuFactory: MenuShellMenuFactory
    private let customTimerPopover: CustomTimerPresenting
    private let workspaceNotifications: NotificationCenter
    private let terminateApplication: @MainActor () -> Void
    private let timer: TimerController
    private let defaults: UserDefaults
    private let loginItemService: LoginItemService
    @Published private var showTimerInMenuBar: Bool
    private var wakeObservation: AnyCancellable?
    private var statusItem: StatusItemControlling?
    private var timerMenu: MenuShellMenuFactory.TimerMenu?
    private var loginItemFailure: (state: LoginItemState, message: String)?
    private var timerSubscriptions = Set<AnyCancellable>()

    private var forceQuitApps: Bool { defaults.bool(forKey: Self.forceQuitAppsKey) }

    init(
        statusItemManager: StatusItemManaging = SystemStatusItemManager(),
        menuFactory: MenuShellMenuFactory = MenuShellMenuFactory(),
        customTimerPopover: CustomTimerPresenting? = nil,
        workspaceNotifications: NotificationCenter? = nil,
        timer: TimerController? = nil,
        defaults: UserDefaults = .standard,
        loginItemService: LoginItemService = SMAppService.mainApp,
        terminateApplication: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.statusItemManager = statusItemManager
        self.menuFactory = menuFactory
        self.customTimerPopover = customTimerPopover ?? CustomTimerPopover()
        self.workspaceNotifications = workspaceNotifications ?? NSWorkspace.shared.notificationCenter
        self.timer = timer ?? TimerController()
        self.defaults = defaults
        self.loginItemService = loginItemService
        self.showTimerInMenuBar = defaults.object(forKey: Self.showTimerInMenuBarKey) as? Bool ?? true
        self.terminateApplication = terminateApplication
        super.init()
    }

    func start() {
        guard statusItem == nil else {
            return
        }

        let item = statusItemManager.makeStatusItem()
        let idleIcon = NSImage(named: "MenuBarIcon")
        let activeIcon = NSImage(named: "MenuBarActiveIcon") ?? idleIcon
        let timerMenu = menuFactory.makeMenu(
            timer: timer,
            target: self,
            presetAction: #selector(presetSelected(_:)),
            customTimerAction: #selector(customTimerSelected(_:)),
            cancelTimerAction: #selector(cancelTimerSelected(_:)),
            hideCountdownAction: #selector(hideCountdownSelected(_:)),
            hideCountdown: !showTimerInMenuBar,
            forceQuitAppsAction: #selector(forceQuitAppsSelected(_:)),
            forceQuitApps: forceQuitApps,
            launchAtLoginAction: #selector(launchAtLoginSelected(_:)),
            openLoginItemsSettingsAction: #selector(openLoginItemsSettings(_:)),
            aboutAction: #selector(aboutSelected(_:)),
            quitAction: #selector(quitSelected(_:))
        )
        self.timerMenu = timerMenu
        refreshLaunchAtLogin()
        timer.$state
            .map { ($0.allowsStart, $0.allowsCancellation) }
            .removeDuplicates(by: ==)
            .sink { allowsStart, allowsCancellation in
                timerMenu.updateTimerControls(allowsStart: allowsStart, allowsCancellation: allowsCancellation)
            }
            .store(in: &timerSubscriptions)

        let statusButtonPresentation = timer.$state.combineLatest($showTimerInMenuBar)
            .map { StatusButtonPresentation(state: $0, showsCountdown: $1) }
            .removeDuplicates()
        statusButtonPresentation
            .sink { [weak item] presentation in
                item?.configureButton(
                    title: "Sleepy",
                    image: presentation.isActive ? activeIcon : idleIcon,
                    countdown: presentation.countdown
                )
            }
            .store(in: &timerSubscriptions)
        timerMenu.menu.delegate = self
        item.menu = timerMenu.menu
        statusItem = item

        let wakeObserver = workspaceNotifications.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak timer] _ in
            MainActor.assumeIsolated {
                timer?.refresh()
            }
        }
        wakeObservation = AnyCancellable { [workspaceNotifications] in
            workspaceNotifications.removeObserver(wakeObserver)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        timer.refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshLaunchAtLogin()
    }

    func stop() {
        guard let existingStatusItem = statusItem else {
            return
        }

        wakeObservation = nil
        timerSubscriptions.removeAll()
        timer.stop()
        customTimerPopover.dismiss()
        statusItemManager.removeStatusItem(existingStatusItem)
        self.statusItem = nil
        timerMenu = nil
        loginItemFailure = nil
    }

    @objc private func presetSelected(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? TimerController.Preset else { return }
        startTimer(from: sender) { timer, forceQuitApps in
            await timer.start(duration: .init(preset: preset), forceQuitApps: forceQuitApps)
        }
    }

    @objc private func customTimerSelected(_ sender: NSMenuItem) {
        sender.menu?.cancelTracking()
        startTimer(from: sender) { [weak self] timer, forceQuitApps in
            guard let self, let item = self.statusItem, let anchor = item.popoverAnchor else { return .ignored }
            var choice = CustomTimerChoice.dismissed
            let result = await timer.start(forceQuitApps: forceQuitApps) {
                choice = await self.customTimerPopover.chooseDuration(relativeTo: anchor)
                guard case .start(let duration) = choice else { return nil }
                return duration
            }
            if case .returnToMenu = choice, self.statusItem === item {
                item.openMenu()
            }
            return result
        }
    }

    private func startTimer(
        from sender: NSMenuItem,
        start: @escaping @MainActor (TimerController, Bool) async -> TimerController.StartResult
    ) {
        Task { [weak self, weak menu = sender.menu] in
            guard let self, let menu, statusItem?.menu === menu else { return }
            if await start(timer, forceQuitApps) == .permissionDenied, statusItem?.menu === menu {
                menuFactory.showPermissionDeniedAlert(from: menu)
            }
        }
    }

    @objc private func cancelTimerSelected(_ sender: NSMenuItem) {
        timer.stop()
    }

    @objc private func hideCountdownSelected(_ sender: NSMenuItem) {
        let shouldShowTimer = !showTimerInMenuBar
        defaults.set(shouldShowTimer, forKey: Self.showTimerInMenuBarKey)
        sender.state = shouldShowTimer ? .off : .on
        showTimerInMenuBar = shouldShowTimer
    }

    @objc private func forceQuitAppsSelected(_ sender: NSMenuItem) {
        guard let menu = sender.menu, statusItem?.menu === menu, timer.state.allowsStart else { return }

        let enable = sender.state == .off
        if enable {
            guard menuFactory.confirmForceQuitApps(from: menu), statusItem?.menu === menu, timer.state.allowsStart
            else { return }
        }
        defaults.set(enable, forKey: Self.forceQuitAppsKey)
        sender.state = enable ? .on : .off
    }

    @objc private func launchAtLoginSelected(_ sender: NSMenuItem) {
        let enable = sender.state == .off
        loginItemFailure = nil
        let state = LoginItemState(status: loginItemService.status)
        guard let isRegistered = state.isRegistered, isRegistered != enable else {
            refreshLaunchAtLogin()
            return
        }

        do {
            if enable {
                try loginItemService.register()
            } else {
                try loginItemService.unregister()
            }
            refreshLaunchAtLogin()
        } catch {
            refreshLaunchAtLogin(failedToSetRegistrationTo: enable)
        }
    }

    private func refreshLaunchAtLogin(failedToSetRegistrationTo requestedRegistration: Bool? = nil) {
        let state = LoginItemState(status: loginItemService.status)
        if loginItemFailure?.state != state {
            loginItemFailure = nil
        }
        if let requestedRegistration, state.isRegistered != requestedRegistration {
            let message = requestedRegistration ? "Couldn’t enable Launch at Login" : "Couldn’t disable Launch at Login"
            loginItemFailure = (state, message)
        }
        timerMenu?.updateLaunchAtLogin(state: state, failure: loginItemFailure?.message)
    }

    @objc private func openLoginItemsSettings(_ sender: NSMenuItem) {
        loginItemService.openLoginItemsSettings()
    }

    @objc private func aboutSelected(_ sender: NSMenuItem) {
        sender.menu?.cancelTracking()
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(sender)
    }

    @objc private func quitSelected(_ sender: Any?) {
        stop()
        terminateApplication()
    }
}

enum LoginItemState: Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case unavailable

    init(status: SMAppService.Status) {
        self =
            switch status {
            // macOS can report .notFound before the main app first registers.
            case .notRegistered, .notFound: .notRegistered
            case .enabled: .enabled
            case .requiresApproval: .requiresApproval
            @unknown default: .unavailable
            }
    }

    var isRegistered: Bool? {
        switch self {
        case .notRegistered: false
        case .enabled, .requiresApproval: true
        case .unavailable: nil
        }
    }
}

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openLoginItemsSettings()
}

extension SMAppService: LoginItemService {
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

private struct StatusButtonPresentation: Equatable {
    let isActive: Bool
    let countdown: String?

    init(state: TimerController.State, showsCountdown: Bool) {
        guard case .active(let remainingSeconds) = state else {
            isActive = false
            countdown = nil
            return
        }

        isActive = true
        guard showsCountdown else {
            countdown = nil
            return
        }

        let remainingMinutes = remainingSeconds / 60 + (remainingSeconds % 60 == 0 ? 0 : 1)
        countdown = String(format: "%lld:%02lld", remainingMinutes / 60, remainingMinutes % 60)
    }
}
