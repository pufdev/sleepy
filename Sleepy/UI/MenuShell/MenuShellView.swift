import SwiftUI

struct MenuShellView: View {
    @ObservedObject var timer: TimerController

    var body: some View {
        let content = MenuShellContent(timerState: timer.state)

        VStack(alignment: .leading, spacing: 4) {
            Text("Shutdown Timer")
                .font(.headline)
            Text(content.timerStatusText)
                .foregroundStyle(content.showsTimerError ? Color.red : Color.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: 260, alignment: .leading)
    }
}
