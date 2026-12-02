import AppKit

protocol StatusItemManaging {
    func makeStatusItem() -> StatusItemControlling
    func removeStatusItem(_ statusItem: StatusItemControlling)
}

protocol StatusItemControlling: AnyObject {
    var menu: NSMenu? { get set }
    var popoverAnchor: NSView? { get }

    func configureButton(title: String, image: NSImage?, countdown: String?)
    func openMenu()
}

final class SystemStatusItemManager: StatusItemManaging {
    func makeStatusItem() -> StatusItemControlling {
        SystemStatusItem(
            statusItem: NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        )
    }

    func removeStatusItem(_ statusItem: StatusItemControlling) {
        guard let systemStatusItem = statusItem as? SystemStatusItem else {
            assertionFailure("Unexpected status item implementation: \(type(of: statusItem))")
            return
        }

        NSStatusBar.system.removeStatusItem(systemStatusItem.statusItem)
    }
}

final class SystemStatusItem: StatusItemControlling {
    fileprivate let statusItem: NSStatusItem

    init(statusItem: NSStatusItem) {
        self.statusItem = statusItem
    }

    var menu: NSMenu? {
        get { statusItem.menu }
        set { statusItem.menu = newValue }
    }

    var popoverAnchor: NSView? { statusItem.button }

    func openMenu() {
        statusItem.button?.performClick(nil)
    }

    func configureButton(title: String, image: NSImage?, countdown: String?) {
        guard let button = statusItem.button else { return }

        let accessibleTitle = countdown.map { "\(title) \($0)" } ?? title
        button.setAccessibilityLabel(accessibleTitle)
        button.toolTip = title

        guard let artwork = image?.copy() as? NSImage else {
            button.image = nil
            button.imagePosition = .noImage
            button.title = accessibleTitle
            return
        }

        artwork.size = NSSize(width: 18, height: 18)
        button.title = countdown ?? ""
        button.image = artwork
        button.imagePosition = countdown == nil ? .imageOnly : .imageLeft
    }
}
