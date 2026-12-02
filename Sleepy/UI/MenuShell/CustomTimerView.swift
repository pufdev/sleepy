import AppKit
import SwiftUI

struct CustomTimerView: View {
    let onStart: (TimerController.ShutdownDuration) -> Void
    let onCancel: () -> Void

    @State private var minutesText = ""

    private var duration: TimerController.ShutdownDuration? {
        .init(minutesText: minutesText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Custom Timer", systemImage: "timer")
                .font(.headline)
                .labelStyle(.titleAndIcon)

            VStack(alignment: .leading, spacing: 5) {
                Text("Duration")
                    .font(.callout.weight(.medium))
                    .accessibilityHidden(true)

                HStack {
                    MinutesField(text: $minutesText, onSubmit: start)

                    Text("minutes")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }

                TimelineView(.everyMinute) { context in
                    Text(Self.helperText(for: minutesText, now: context.date))
                        .font(.callout)
                        .foregroundStyle(!minutesText.isEmpty && duration == nil ? Color.red : Color.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Start", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(duration == nil)
            }
        }
        .padding(16)
        .frame(width: 288)
    }

    private func start() {
        guard let duration else { return }
        onStart(duration)
    }

    static func helperText(for minutesText: String, now: Date) -> String {
        if let duration = TimerController.ShutdownDuration(minutesText: minutesText) {
            let shutdownTime = now.addingTimeInterval(TimeInterval(duration.seconds))
            let calendar = Calendar.current
            let time = shutdownTime.formatted(date: .omitted, time: .shortened)
            if calendar.isDate(shutdownTime, inSameDayAs: now) {
                return "Planned shutdown at \(time)"
            }
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                calendar.isDate(shutdownTime, inSameDayAs: tomorrow)
            {
                return "Planned shutdown tomorrow at \(time)"
            }
            let dateAndTime = shutdownTime.formatted(date: .abbreviated, time: .shortened)
            return "Planned shutdown on \(dateAndTime)"
        }

        let range = TimerController.ShutdownDuration.customMinutesRange
        let allowed = "\(range.lowerBound.formatted())–\(range.upperBound.formatted()) whole minutes"
        return minutesText.isEmpty ? allowed : "Enter \(allowed)."
    }
}

private struct MinutesField: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = InitiallyFocusedTextField(string: text)
        field.bezelStyle = .roundedBezel
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.setAccessibilityLabel("Duration in minutes")
        field.formatter = DigitsFormatter()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.field = self
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(field: self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: MinutesField

        init(field: MinutesField) {
            self.field = field
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let editor = (notification.object as? NSTextField)?.currentEditor() else { return }
            field.text = editor.string
        }

        @objc func submit(_ sender: NSTextField) {
            field.onSubmit()
        }
    }

    private final class InitiallyFocusedTextField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.initialFirstResponder = self
            window?.makeFirstResponder(self)
        }
    }

    private final class DigitsFormatter: Formatter {
        private static let nonDigits = CharacterSet(charactersIn: "0123456789").inverted

        override func string(for obj: Any?) -> String? {
            obj as? String
        }

        override func getObjectValue(
            _ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
            for string: String,
            errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
        ) -> Bool {
            guard let digits = Self.digits(in: string) else { return false }
            obj?.pointee = digits as NSString
            return true
        }

        override func isPartialStringValid(
            _ partialString: AutoreleasingUnsafeMutablePointer<NSString>,
            proposedSelectedRange: NSRangePointer?,
            originalString: String,
            originalSelectedRange: NSRange,
            errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?
        ) -> Bool {
            let input = partialString.pointee as String
            guard let digits = Self.digits(in: input) else { return false }
            if input == digits { return true }
            guard !digits.isEmpty else { return false }

            if let proposedSelectedRange {
                let digitRange = (input as NSString).range(of: digits, options: .literal)
                let selection = proposedSelectedRange.pointee
                let start = min(max(selection.location - digitRange.location, 0), digitRange.length)
                let end = min(max(NSMaxRange(selection) - digitRange.location, start), digitRange.length)
                proposedSelectedRange.pointee = NSRange(location: start, length: end - start)
            }
            partialString.pointee = digits as NSString
            // AppKit applies the replacement string and selection when validation returns false.
            return false
        }

        private static func digits(in value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.rangeOfCharacter(from: nonDigits) == nil ? trimmed : nil
        }
    }
}
