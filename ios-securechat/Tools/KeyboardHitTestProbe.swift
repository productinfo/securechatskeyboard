import UIKit

// Standalone simulator probe: compile with KeyboardView.swift, KeyboardHitRegions.swift and KeyboardPressState.swift.
// Mirrors the keyboard delegate only; it never loads protocol state or accesses a host document.
@MainActor
protocol KeyboardViewDelegate: AnyObject {
    func insertText(_ text: String)
    func deleteBackward()
    func insertNewline()
    var needsInputModeSwitchKey: Bool { get }
    func advanceToNextInputMode()
}

@MainActor
private final class ProbeDelegate: KeyboardViewDelegate {
    var inserted: [String] = []
    let needsInputModeSwitchKey = true
    func insertText(_ text: String) { inserted.append(text) }
    func deleteBackward() {}
    func insertNewline() {}
    func advanceToNextInputMode() {}
}

@main
@MainActor
struct KeyboardHitTestProbe {
    static func main() {
        let delegate = ProbeDelegate()
        var sampleCount = 0
        let keyboard = KeyboardView(frame: .zero)
        keyboard.delegate = delegate
        precondition(keyboard.hitTest(.zero, with: nil) == nil)
        keyboard.updateAppearance(isDark: false, returnKeyType: .default)
        precondition(keyboard.hitTest(.zero, with: nil) == nil)
        for width: CGFloat in [320, 375, 430, 768, 430, 320, 768, 375, 320] {
            keyboard.frame = CGRect(x: 0, y: 0, width: width, height: 216)
            precondition(keyboard.hitTest(CGPoint(x: 0.25, y: 0.25), with: nil) == nil)
            for modeSwitch in [nil, "Numbers", "Symbols", "Numbers", "Letters"] as [String?] {
                if let modeSwitch {
                    guard let key = controls(in: keyboard).first(where: { $0.accessibilityLabel == modeSwitch }) else {
                        fatalError("Missing mode control: \(modeSwitch)")
                    }
                    invokeRegisteredActions(on: key, keyboard: keyboard)
                    precondition(keyboard.hitTest(CGPoint(x: 0.25, y: 0.25), with: nil) == nil)
                }
                keyboard.layoutIfNeeded()
                let keys = controls(in: keyboard)
                precondition(!keys.isEmpty)
                for key in keys {
                    precondition(abs(key.bounds.height - 43.5) < 0.51)
                }
                for y in stride(from: CGFloat(0.25), to: 216, by: 3) {
                    for x in stride(from: CGFloat(0.25), to: width, by: 3) {
                        let point = CGPoint(x: x, y: y)
                        guard let key = keyboard.hitTest(point, with: nil) as? UIControl else {
                            let frames = keys.map { "\($0.accessibilityLabel ?? "?"): \($0.convert($0.bounds, to: keyboard))" }
                            fatalError("Unassigned UIKit point: \(point), width \(width), mode \(modeSwitch ?? "initial")\n\(frames.joined(separator: "\n"))")
                        }
                        precondition(key.point(inside: keyboard.convert(point, to: key), with: nil))
                        precondition(keys.filter {
                            $0.point(inside: keyboard.convert(point, to: $0), with: nil)
                        }.count == 1)
                        sampleCount += 1
                    }
                }
                for point in [CGPoint(x: 0, y: -1), CGPoint(x: -1, y: 0),
                              CGPoint(x: width, y: 20), CGPoint(x: 20, y: 216)] {
                    precondition(keyboard.hitTest(point, with: nil) == nil)
                    precondition(keys.allSatisfy {
                        !$0.point(inside: keyboard.convert(point, to: $0), with: nil)
                    })
                }
            }
            keyboard.setShiftState(uppercase: false)
            let q = controls(in: keyboard).first { $0.accessibilityLabel == "q" }!
            let frame = q.convert(q.bounds, to: keyboard)
            let gap = CGPoint(x: frame.maxX + 1, y: frame.midY)
            let hit = keyboard.hitTest(gap, with: nil) as! UIControl
            precondition(hit === q)
            let before = delegate.inserted.count
            precondition(hit.accessibilityActivate())
            precondition(delegate.inserted.count == before + 1 && delegate.inserted.last == "q")
        }
        print("PASS: \(sampleCount) UIKit samples with exactly one pointInside owner, same-instance width/mode changes, before-layout nil, bounds and gap accessibility activation.")
        print("Direct selectors/accessibilityActivate are not UIControl event dispatch, physical touches or a VoiceOver test.")
    }

    private static func invokeRegisteredActions(on key: UIControl, keyboard: KeyboardView) {
        guard let actions = key.actions(forTarget: keyboard, forControlEvent: .touchDown), !actions.isEmpty else {
            fatalError("Selected key has no registered touchDown action")
        }
        // Invoke directly: this command-line probe does not run UIApplicationMain.
        for action in actions {
            _ = keyboard.perform(NSSelectorFromString(action), with: key)
        }
    }

    private static func controls(in view: UIView) -> [UIControl] {
        view.subviews.flatMap { child in
            (child as? UIControl).map { [$0] } ?? controls(in: child)
        }
    }
}
