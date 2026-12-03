import AppKit
import Darwin

@MainActor
protocol ShutdownApplication {
    var processIdentifier: pid_t { get }
    var activationPolicy: NSApplication.ActivationPolicy { get }
    var bundleIdentifier: String? { get }
    var bundleURL: URL? { get }
    var isOwnedByCurrentUser: Bool { get }
    var isTerminated: Bool { get }
    func terminate() -> Bool
    func forceTerminate() -> Bool
}

@MainActor
struct AppQuitter {
    static let gracePeriodSeconds: Int64 = 20

    private static let sessionComponents: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.windowmanager",
    ]

    private let runningApplications: () -> [any ShutdownApplication]
    private let sleep: (Duration) async throws -> Void

    init(
        runningApplications: @escaping () -> [any ShutdownApplication] = { NSWorkspace.shared.runningApplications },
        sleep: @escaping (Duration) async throws -> Void = {
            try await Task.sleep(for: $0, clock: .suspending)
        }
    ) {
        self.runningApplications = runningApplications
        self.sleep = sleep
    }

    func quitApps(checkAuthorization: () async throws -> Void) async throws {
        try await checkAuthorization()
        try Task.checkCancellation()
        // Keep the AppKit instances so a replacement process is never looked up by PID.
        let apps = runningApplications().filter(Self.isEligible)
        guard !apps.isEmpty else { return }

        for app in apps {
            _ = app.terminate()
        }

        try await sleep(.seconds(Self.gracePeriodSeconds))
        try await checkAuthorization()
        try Task.checkCancellation()

        var forcedApps: [any ShutdownApplication] = []
        for app in apps where !app.isTerminated && app.isOwnedByCurrentUser {
            if app.forceTerminate() {
                forcedApps.append(app)
            }
        }

        // AppKit can return while a force-quit app is still exiting. Give the group up to one second.
        for _ in 0..<10 {
            guard forcedApps.contains(where: { !$0.isTerminated }) else { return }
            try await sleep(.milliseconds(100))
        }
    }

    private static func isEligible(_ app: any ShutdownApplication) -> Bool {
        guard app.activationPolicy == .regular, !app.isTerminated,
            app.processIdentifier > 0, app.processIdentifier != getpid(),
            let bundleURL = app.bundleURL?.standardizedFileURL,
            bundleURL.pathExtension.lowercased() == "app",
            !bundleURL.path.hasPrefix("/System/Library/")
        else { return false }

        if let bundleIdentifier = app.bundleIdentifier?.lowercased(), sessionComponents.contains(bundleIdentifier) {
            return false
        }
        return app.isOwnedByCurrentUser
    }
}

extension NSRunningApplication: ShutdownApplication {
    var isOwnedByCurrentUser: Bool {
        let uid = getuid()
        guard uid != 0 else { return false }

        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        // NSWorkspace supplies the GUI apps. Verify the process credentials before targeting one.
        return proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size
            && info.pbi_ruid == uid && info.pbi_uid == uid
    }
}
