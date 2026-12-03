import Carbon
import Foundation

protocol ShutdownRequesting {
    @MainActor func requestAuthorization(askUserIfNeeded: Bool) async throws
    @MainActor func requestShutdown() async throws
}

enum ShutdownError: Error {
    case permissionDenied
    case replyTimedOut
}

struct SystemShutdown: ShutdownRequesting {
    private static let eventQueue = DispatchQueue(label: "dev.sleepy.shutdown-events", qos: .userInitiated)

    func requestAuthorization(askUserIfNeeded: Bool) async throws {
        try await Self.performOnEventQueue {
            let target = try loginWindowTarget()
            let status = AEDeterminePermissionToAutomateTarget(
                target.aeDesc, kCoreEventClass, kAEShutDown, askUserIfNeeded
            )
            if status == errAEEventNotPermitted || status == errAEEventWouldRequireUserConsent {
                throw ShutdownError.permissionDenied
            }
            try Self.requireSuccess(status)
        }
    }

    func requestShutdown() async throws {
        try await Self.performOnEventQueue {
            let event = try makeShutdownEvent()
            let reply: NSAppleEventDescriptor
            do {
                reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 10)
            } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == Int(errAETimeout)
            {
                throw ShutdownError.replyTimedOut
            }
            try Self.checkShutdownReply(reply)
        }
    }

    static func checkShutdownReply(_ reply: NSAppleEventDescriptor) throws {
        let status = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? noErr
        try requireSuccess(status)
    }

    func makeShutdownEvent() throws -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: kCoreEventClass,
            eventID: kAEShutDown,
            targetDescriptor: try loginWindowTarget(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
    }

    private func loginWindowTarget() throws -> NSAppleEventDescriptor {
        var systemProcess = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kSystemProcess))
        guard
            let target = NSAppleEventDescriptor(
                descriptorType: typeProcessSerialNumber,
                bytes: &systemProcess,
                length: MemoryLayout<ProcessSerialNumber>.size
            )
        else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(memFullErr))
        }
        return target
    }

    private static func requireSuccess(_ status: OSStatus) throws {
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    private static func performOnEventQueue(_ operation: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            eventQueue.async {
                continuation.resume(with: Result(catching: operation))
            }
        }
    }
}
