import Foundation

struct MenuShellContent: Equatable {
    let timerStatusText: String
    let showsTimerError: Bool

    init(timerState: TimerController.State) {
        switch timerState {
        case .idle:
            timerStatusText = "No active timer"
            showsTimerError = false
        case .authorizing:
            timerStatusText = "Checking shutdown permission…"
            showsTimerError = false
        case .choosingDuration:
            timerStatusText = "Choose a custom duration…"
            showsTimerError = false
        case .active(let remainingSeconds):
            let countdown = String(
                format: "%lld:%02lld:%02lld",
                remainingSeconds / 3_600,
                remainingSeconds / 60 % 60,
                remainingSeconds % 60
            )
            timerStatusText = "Shutdown in \(countdown)"
            showsTimerError = false
        case .quittingApps:
            timerStatusText = "Closing apps before shutdown…"
            showsTimerError = false
        case .requestingShutdown:
            timerStatusText = "Requesting shutdown…"
            showsTimerError = false
        case .startFailed:
            timerStatusText = "Couldn’t start the timer."
            showsTimerError = true
        case .expiryFailed:
            timerStatusText = "Couldn’t request shutdown."
            showsTimerError = true
        case .shutdownUnconfirmed:
            timerStatusText = "Couldn’t confirm the shutdown request."
            showsTimerError = true
        }
    }

    static func title(for preset: TimerController.Preset) -> String {
        switch preset {
        case .oneHour: "1h"
        case .ninetyMinutes: "1h30"
        case .twoHours: "2h"
        }
    }
}
