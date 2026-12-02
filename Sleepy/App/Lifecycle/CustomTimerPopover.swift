import AppKit
import SwiftUI

enum CustomTimerChoice {
    case start(TimerController.ShutdownDuration)
    case returnToMenu
    case dismissed
}

@MainActor
protocol CustomTimerPresenting {
    func chooseDuration(relativeTo anchor: NSView) async -> CustomTimerChoice
    func dismiss()
}

@MainActor
final class CustomTimerPopover: NSObject, CustomTimerPresenting, NSPopoverDelegate {
    private struct Presentation {
        let popover: NSPopover
        let continuation: CheckedContinuation<CustomTimerChoice, Never>
        let escapeMonitor: Any?
        var choice: CustomTimerChoice = .dismissed
    }

    private var presentation: Presentation?

    private var popoverWindow: NSWindow? {
        presentation?.popover.contentViewController?.view.window
    }

    func chooseDuration(relativeTo anchor: NSView) async -> CustomTimerChoice {
        guard anchor.window != nil, presentation == nil else { return .dismissed }

        return await withCheckedContinuation { continuation in
            let popover = NSPopover()
            popover.behavior = .transient
            popover.delegate = self
            popover.contentViewController = NSHostingController(
                rootView: CustomTimerView(
                    onStart: { [weak self] in self?.close(with: .start($0)) },
                    onCancel: { [weak self] in self?.close(with: .returnToMenu) }
                )
            )
            // Handle Escape before AppKit dismisses the transient popover.
            let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.charactersIgnoringModifiers == "\u{1b}",
                    let self,
                    let window = self.popoverWindow,
                    (event.window ?? NSApp.keyWindow) === window
                else { return event }
                self.close(with: .returnToMenu)
                return nil
            }
            presentation = Presentation(popover: popover, continuation: continuation, escapeMonitor: escapeMonitor)

            NSApp.activate()
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            if !popover.isShown { finish() }
        }
    }

    func dismiss() {
        presentation?.popover.close()
    }

    private func close(with choice: CustomTimerChoice) {
        guard let popover = presentation?.popover, popover.isShown else { return }
        presentation?.choice = choice
        popover.close()
    }

    func popoverDidShow(_ notification: Notification) {
        guard let popover = presentation?.popover, notification.object as? NSPopover === popover else { return }
        popoverWindow?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = presentation?.popover, notification.object as? NSPopover === popover else { return }
        finish()
    }

    private func finish() {
        guard let presentation else { return }
        self.presentation = nil
        if let escapeMonitor = presentation.escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        presentation.continuation.resume(returning: presentation.choice)
    }
}
