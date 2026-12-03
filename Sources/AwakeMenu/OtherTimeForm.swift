#if os(macOS)
import AppKit

/// The For/Until form Amphetamine puts beside Other Time/Until.
/// Hours and minutes are a duration in For, and a clock time in Until.
@MainActor
final class OtherTimeForm: NSView {
    var onContinue: (@MainActor (_ until: Bool, _ hours: Int, _ minutes: Int) -> Bool)?

    private let mode = NSSegmentedControl(labels: ["For", "Until"], trackingMode: .selectOne, target: nil, action: nil)
    private let hoursField = NSTextField()
    private let minutesField = NSTextField()
    private let hoursLabel = NSTextField(labelWithString: "hours")
    private let minutesLabel = NSTextField(labelWithString: "minutes")
    private let continueButton = NSButton(title: "Continue", target: nil, action: nil)
    private let line = NSBox()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 210))
        mode.segmentCount = 2
        mode.setLabel("For", forSegment: 0)
        mode.setLabel("Until", forSegment: 1)
        mode.selectedSegment = 0
        mode.setContentHuggingPriority(.defaultLow, for: .horizontal)
        mode.setAccessibilityIdentifier("awake.otherTime.mode")
        hoursField.setAccessibilityIdentifier("awake.otherTime.hours")
        minutesField.setAccessibilityIdentifier("awake.otherTime.minutes")
        continueButton.setAccessibilityIdentifier("awake.otherTime.continue")

        for field in [hoursField, minutesField] {
            field.stringValue = "0"
            field.alignment = .center
            field.font = .systemFont(ofSize: 16)
            field.isBezeled = true
            field.bezelStyle = .roundedBezel
            field.isEditable = true
            field.isSelectable = true
        }
        for label in [hoursLabel, minutesLabel] {
            label.alignment = .center
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textColor = .labelColor
        }
        line.boxType = .separator
        continueButton.bezelStyle = .rounded
        continueButton.keyEquivalent = "\r"
        continueButton.target = self
        continueButton.action = #selector(continuePressed)

        for view in [mode, hoursField, hoursLabel, line, minutesField, minutesLabel, continueButton] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 200, height: 210)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        perform(#selector(focusHours), with: nil, afterDelay: 0)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        mode.frame = NSRect(x: 12, y: height - 36, width: width - 24, height: 24)
        hoursField.frame = NSRect(x: (width - 56) / 2, y: height - 72, width: 56, height: 24)
        hoursLabel.frame = NSRect(x: 12, y: height - 94, width: width - 24, height: 18)
        line.frame = NSRect(x: 12, y: height - 104, width: width - 24, height: 1)
        minutesField.frame = NSRect(x: (width - 56) / 2, y: height - 140, width: 56, height: 24)
        minutesLabel.frame = NSRect(x: 12, y: height - 162, width: width - 24, height: 18)
        continueButton.frame = NSRect(x: 12, y: 12, width: width - 24, height: 32)
    }

    @objc private func focusHours() {
        window?.makeFirstResponder(hoursField)
        hoursField.selectText(nil)
    }

    @objc private func continuePressed() {
        guard let hours = wholeNumber(hoursField.stringValue), let minutes = wholeNumber(minutesField.stringValue) else {
            NSSound.beep()
            return
        }
        let until = mode.selectedSegment == 1
        if onContinue?(until, hours, minutes) == true {
            enclosingMenuItem?.menu?.cancelTracking()
        } else {
            NSSound.beep()
        }
    }

    private func wholeNumber(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return 0 }
        guard let value = Int(text), value >= 0 else { return nil }
        return value
    }
}
#endif
