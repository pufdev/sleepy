import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let lifecycleController = AppLifecycleController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        lifecycleController.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        lifecycleController.stop()
    }
}
