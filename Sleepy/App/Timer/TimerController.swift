import Combine
import Foundation

@MainActor
final class TimerController: ObservableObject {
    enum Preset: Int64, CaseIterable {
        case oneHour = 3_600
        case ninetyMinutes = 5_400
        case twoHours = 7_200
    }

    struct ShutdownDuration {
        static let customMinutesRange: ClosedRange<Int64> = 1...1_440
        let seconds: Int64

        init(preset: Preset) {
            seconds = preset.rawValue
        }

        init?(minutesText: String) {
            let input = minutesText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let minutes = Int64(input), Self.customMinutesRange.contains(minutes) else { return nil }
            seconds = minutes * 60
        }
    }

    enum State: Equatable {
        case idle
        case authorizing
        case choosingDuration
        case active(remainingSeconds: Int64)
        case requestingShutdown
        case startFailed
        case expiryFailed
        case shutdownUnconfirmed

        var allowsStart: Bool {
            switch self {
            case .authorizing, .choosingDuration, .active, .requestingShutdown: false
            case .idle, .startFailed, .expiryFailed, .shutdownUnconfirmed: true
            }
        }

        var allowsCancellation: Bool {
            if case .active = self { return true }
            return false
        }
    }

    enum StartResult: Equatable {
        case started
        case ignored
        case permissionDenied
        case failed
    }

    @Published private(set) var state: State = .idle

    private let now: () -> SuspendingClock.Instant
    private let shutdown: ShutdownRequesting
    private var deadline: SuspendingClock.Instant?
    private var ticker: Timer?
    private var pendingStartID: UUID?
    private var shutdownTask: Task<Void, Never>?

    init(
        now: @escaping () -> SuspendingClock.Instant = { SuspendingClock().now },
        shutdown: ShutdownRequesting = SystemShutdown()
    ) {
        self.now = now
        self.shutdown = shutdown
    }

    deinit {
        ticker?.invalidate()
        shutdownTask?.cancel()
    }

    @discardableResult
    func start(duration: ShutdownDuration) async -> StartResult {
        await authorizeAndStart { duration }
    }

    func start(choosingDuration: () async -> ShutdownDuration?) async -> StartResult {
        await authorizeAndStart {
            state = .choosingDuration
            return await choosingDuration()
        }
    }

    private func authorizeAndStart(resolveDuration: () async -> ShutdownDuration?) async -> StartResult {
        guard deadline == nil, pendingStartID == nil, shutdownTask == nil, !Task.isCancelled else { return .ignored }

        let previousState = state
        let id = UUID()
        pendingStartID = id
        defer {
            if pendingStartID == id {
                pendingStartID = nil
            }
        }
        state = .authorizing

        let authorization: Result<Void, Error>
        do {
            try await shutdown.requestAuthorization()
            authorization = .success(())
        } catch {
            authorization = .failure(error)
        }

        guard pendingStartID == id else { return .ignored }

        guard !Task.isCancelled else {
            state = previousState
            return .ignored
        }

        switch authorization {
        case .failure(ShutdownError.permissionDenied):
            state = .idle
            return .permissionDenied
        case .failure:
            state = .startFailed
            return .failed
        case .success:
            break
        }

        let selectedDuration = await resolveDuration()
        guard pendingStartID == id else { return .ignored }
        guard let duration = selectedDuration, !Task.isCancelled else {
            state = previousState
            return .ignored
        }

        deadline = now() + .seconds(duration.seconds)

        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        self.ticker = ticker
        RunLoop.main.add(ticker, forMode: .common)
        state = .active(remainingSeconds: duration.seconds)
        return .started
    }

    func refresh() {
        guard let deadline else { return }

        let remaining = now().duration(to: deadline)
        guard remaining > .zero else {
            clearCountdown()
            shutdownTask = Task { [weak self, shutdown] in
                guard !Task.isCancelled else { return }

                let result: State
                do {
                    try await shutdown.requestShutdown()
                    result = .idle
                } catch ShutdownError.replyTimedOut {
                    result = .shutdownUnconfirmed
                } catch {
                    result = .expiryFailed
                }

                guard let self, !Task.isCancelled else { return }
                self.shutdownTask = nil
                self.state = result
            }
            state = .requestingShutdown
            return
        }

        let (seconds, attoseconds) = remaining.components
        let updatedState = State.active(remainingSeconds: seconds + (attoseconds > 0 ? 1 : 0))
        if state != updatedState {
            state = updatedState
        }
    }

    func stop() {
        pendingStartID = nil
        shutdownTask?.cancel()
        shutdownTask = nil
        clearCountdown()
        state = .idle
    }

    private func clearCountdown() {
        deadline = nil
        ticker?.invalidate()
        ticker = nil
    }
}
