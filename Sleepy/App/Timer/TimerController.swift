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
        case quittingApps
        case requestingShutdown
        case startFailed
        case expiryFailed
        case shutdownUnconfirmed

        var allowsStart: Bool {
            switch self {
            case .authorizing, .choosingDuration, .active, .quittingApps, .requestingShutdown: false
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

    private struct Countdown {
        let deadline: SuspendingClock.Instant
        let forceQuitApps: Bool
    }

    @Published private(set) var state: State = .idle

    private let now: () -> SuspendingClock.Instant
    private let shutdown: ShutdownRequesting
    private let appQuitter: AppQuitter
    private var countdown: Countdown?
    private var ticker: Timer?
    private var pendingStartID: UUID?
    private var shutdownTask: Task<Void, Never>?

    init(
        now: @escaping () -> SuspendingClock.Instant = { SuspendingClock().now },
        shutdown: ShutdownRequesting = SystemShutdown(),
        appQuitter: AppQuitter? = nil
    ) {
        self.now = now
        self.shutdown = shutdown
        self.appQuitter = appQuitter ?? AppQuitter()
    }

    deinit {
        ticker?.invalidate()
        shutdownTask?.cancel()
    }

    @discardableResult
    func start(duration: ShutdownDuration, forceQuitApps: Bool = false) async -> StartResult {
        await authorizeAndStart(forceQuitApps: forceQuitApps) { duration }
    }

    func start(forceQuitApps: Bool = false, choosingDuration: () async -> ShutdownDuration?) async -> StartResult {
        await authorizeAndStart(forceQuitApps: forceQuitApps) {
            state = .choosingDuration
            return await choosingDuration()
        }
    }

    private func authorizeAndStart(
        forceQuitApps: Bool,
        resolveDuration: () async -> ShutdownDuration?
    ) async -> StartResult {
        guard countdown == nil, pendingStartID == nil, shutdownTask == nil, !Task.isCancelled else { return .ignored }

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
            try await shutdown.requestAuthorization(askUserIfNeeded: true)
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

        countdown = Countdown(deadline: now() + .seconds(duration.seconds), forceQuitApps: forceQuitApps)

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
        guard let countdown else { return }

        let remaining = now().duration(to: countdown.deadline)
        guard remaining > .zero else {
            clearCountdown()
            shutdownTask = Task { [weak self, appQuitter, shutdown] in
                guard !Task.isCancelled else { return }

                let result: State
                do {
                    if countdown.forceQuitApps {
                        try await appQuitter.quitApps {
                            try await shutdown.requestAuthorization(askUserIfNeeded: false)
                        }
                        try Task.checkCancellation()
                        self?.state = .requestingShutdown
                    }
                    try Task.checkCancellation()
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
            state = countdown.forceQuitApps ? .quittingApps : .requestingShutdown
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
        countdown = nil
        ticker?.invalidate()
        ticker = nil
    }
}
