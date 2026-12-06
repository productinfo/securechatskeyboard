import UIKit

// Compile with KeyboardView.swift, KeyboardHitRegions.swift and KeyboardPressState.swift.
// Uses stable object IDs and real UIKit views/timers, never fabricated UITouch objects.
@MainActor
protocol KeyboardViewDelegate: AnyObject {
    func insertText(_ text: String)
    func deleteBackward()
    func insertNewline()
    var needsInputModeSwitchKey: Bool { get }
    func advanceToNextInputMode()
}

@MainActor
private final class PressDelegate: KeyboardViewDelegate {
    var inserted: [String] = []
    var deletes = 0
    var newlines = 0
    var advances = 0
    var onInsert: (() -> Void)?
    var onDelete: (() -> Void)?
    var onReturn: (() -> Void)?
    var onAdvance: (() -> Void)?
    let needsInputModeSwitchKey = true
    func insertText(_ text: String) { inserted.append(text); onInsert?() }
    func deleteBackward() { deletes += 1; onDelete?() }
    func insertNewline() { newlines += 1; onReturn?() }
    func advanceToNextInputMode() { advances += 1; onAdvance?() }
}

private final class Finger {
    var id: ObjectIdentifier { ObjectIdentifier(self) }
}

@MainActor
private final class Fixture {
    let keyboard: KeyboardView
    let delegate = PressDelegate()

    init(width: CGFloat = 375, uppercase: Bool = false) {
        keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: width, height: 216))
        keyboard.delegate = delegate
        keyboard.updateAppearance(isDark: false, returnKeyType: .default)
        keyboard.setShiftState(uppercase: uppercase)
        keyboard.layoutIfNeeded()
    }

    func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    func key(_ label: String) -> UIControl {
        guard let key = views(in: keyboard).compactMap({ $0 as? UIControl })
            .first(where: { $0.accessibilityLabel == label }) else { fatalError("Missing probe key") }
        return key
    }

    func point(_ label: String) -> CGPoint {
        let frame = key(label).convert(key(label).bounds, to: keyboard)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    var timer: Timer? {
        Mirror(reflecting: keyboard).children.first { $0.label == "accentTimer" }?.value as? Timer
    }

    var link: CADisplayLink? {
        Mirror(reflecting: keyboard).children.first { $0.label == "deleteDisplayLink" }?.value as? CADisplayLink
    }

    var popup: UIView? {
        keyboard.subviews.first { $0.accessibilityLabel == "Accent options" }
    }

    var pressState: KeyboardPressState {
        guard let state = Mirror(reflecting: keyboard).children.first(where: { $0.label == "pressState" })?
            .value as? KeyboardPressState else { fatalError("Missing press state") }
        return state
    }

    func fireAccent() {
        guard let timer, timer.isValid else { fatalError("Missing accent timer") }
        timer.fire()
        precondition(popup != nil)
    }

    func accent(_ value: String) -> UIView {
        guard let popup, let label = views(in: popup).first(where: { $0.accessibilityLabel == value })
        else { fatalError("Missing accent option") }
        return label
    }

    func accentPoint(_ value: String) -> CGPoint {
        let label = accent(value)
        let frame = label.convert(label.bounds, to: keyboard)
        return CGPoint(x: frame.midX, y: frame.midY)
    }
}

@main
@MainActor
struct KeyboardPressProbe {
    static func main() {
        tapSlideCancel()
        rollover()
        accents()
        cancellationAndSpecials()
        accessibility()
        reentrantText()
        deleteHolds()
        reentrantDeleteBatch()
        reentrantTextBatch()
        reentrantEventAcrossKeys()
        specialKeyEventCancellation()
        print("PASS: text tap/slide/cancel, rollover and same-key fingers, casing/accents, popup bounds, accessible actions and reentrant cancellation.")
        print("PASS: delete cancel before repeat, single-delete ticks, stale IDs/links, fresh holds and reentrant down/tick cancellation; explicit clock values, no sleeps.")
        print("PASS: actual began router abandons text/delete batch after reentrant cancellation; remaining IDs stay inactive, late events are inert, new batches work.")
        print("PASS: shared event tokens reject later sub-batches across KeyViews, including special-key cancellation; a later event is accepted.")
        print("IDs enter the same press handlers used by KeyView; timers fire explicitly. This is not physical UITouch dispatch, display-link timing or manual VoiceOver coverage.")
    }

    private static func tapSlideCancel() {
        let f = Fixture(), finger = Finger()
        let q = f.point("q"), w = f.point("w")
        precondition(f.key("q").isMultipleTouchEnabled)
        precondition(f.key("q").actions(forTarget: f.keyboard, forControlEvent: .touchDown) == nil)
        f.keyboard.textPressBegan(id: finger.id, at: q)
        precondition(f.delegate.inserted.isEmpty && f.key("q").isHighlighted)
        f.keyboard.textPressEnded(id: finger.id, at: q)
        f.keyboard.textPressEnded(id: finger.id, at: q)
        precondition(f.delegate.inserted == ["q"] && !f.key("q").isHighlighted)
        f.keyboard.textPressBegan(id: finger.id, at: q)
        f.keyboard.textPressMoved(id: finger.id, at: w)
        precondition(!f.key("q").isHighlighted && f.key("w").isHighlighted)
        f.keyboard.textPressEnded(id: finger.id, at: w)
        precondition(f.delegate.inserted == ["q", "w"])
        f.keyboard.textPressBegan(id: finger.id, at: f.point("Space"))
        f.keyboard.textPressEnded(id: finger.id, at: f.point("Space"))
        precondition(f.delegate.inserted == ["q", "w", " "])
        let before = f.delegate.inserted
        f.keyboard.textPressBegan(id: finger.id, at: q)
        f.keyboard.textPressCancelled(id: finger.id)
        f.keyboard.textPressMoved(id: finger.id, at: w)
        f.keyboard.textPressEnded(id: finger.id, at: w)
        precondition(f.delegate.inserted == before)
        f.keyboard.textPressBegan(id: finger.id, at: q)
        f.keyboard.textPressEnded(id: finger.id, at: CGPoint(x: 20, y: -1))
        precondition(f.delegate.inserted == before)
        f.keyboard.textPressBegan(id: finger.id, at: q)
        f.keyboard.textPressMoved(id: finger.id, at: CGPoint(x: -1, y: 20))
        f.keyboard.textPressMoved(id: finger.id, at: w)
        f.keyboard.textPressEnded(id: finger.id, at: w)
        precondition(f.delegate.inserted == before + ["w"])
    }

    private static func rollover() {
        let f = Fixture(), first = Finger(), second = Finger()
        let q = f.point("q"), w = f.point("w")
        f.keyboard.textPressBegan(id: first.id, at: q)
        f.keyboard.textPressBegan(id: second.id, at: w)
        precondition(f.delegate.inserted == ["q"])
        f.keyboard.textPressMoved(id: first.id, at: CGPoint(x: -1, y: -1))
        f.keyboard.textPressCancelled(id: first.id)
        precondition(f.key("w").isHighlighted)
        f.keyboard.textPressEnded(id: second.id, at: w)
        f.keyboard.textPressEnded(id: first.id, at: q)
        precondition(f.delegate.inserted == ["q", "w"])
        f.keyboard.textPressBegan(id: first.id, at: q)
        f.keyboard.textPressBegan(id: second.id, at: q)
        f.keyboard.textPressEnded(id: first.id, at: q)
        precondition(f.key("q").isHighlighted)
        f.keyboard.textPressEnded(id: second.id, at: q)
        precondition(f.delegate.inserted == ["q", "w", "q", "q"])
        let upper = Fixture(uppercase: true)
        let bigQ = upper.point("Q"), bigW = upper.point("W")
        upper.keyboard.textPressBegan(id: first.id, at: bigQ)
        precondition(upper.delegate.inserted.isEmpty && upper.key("W").accessibilityLabel == "W")
        upper.keyboard.textPressBegan(id: second.id, at: bigW)
        upper.keyboard.textPressEnded(id: second.id, at: bigW)
        upper.keyboard.textPressEnded(id: first.id, at: bigQ)
        precondition(upper.delegate.inserted == ["Q", "w"])
    }

    private static func accents() {
        for uppercase in [false, true] {
            let f = Fixture(uppercase: uppercase), first = Finger(), second = Finger()
            let base = f.point(uppercase ? "A" : "a")
            f.keyboard.textPressBegan(id: first.id, at: base)
            precondition(f.delegate.inserted.isEmpty)
            if uppercase { f.keyboard.setShiftState(uppercase: false) }
            f.fireAccent()
            precondition(f.delegate.inserted.isEmpty)
            let chosen = uppercase ? "Á" : "á"
            let point = f.accentPoint(chosen)
            f.keyboard.textPressMoved(id: first.id, at: point)
            if uppercase {
                f.keyboard.textPressEnded(id: first.id, at: point)
                precondition(f.delegate.inserted == [chosen])
            } else {
                f.keyboard.textPressBegan(id: second.id, at: f.point("w"))
                f.keyboard.textPressEnded(id: second.id, at: f.point("w"))
                f.keyboard.textPressEnded(id: first.id, at: point)
                precondition(f.delegate.inserted == [chosen, "w"])
            }
            precondition(f.popup == nil)
        }
        for width: CGFloat in [320, 375, 430, 768] {
            let f = Fixture(width: width), finger = Finger()
            for base in ["a", "e", "o"] {
                f.keyboard.textPressBegan(id: finger.id, at: f.point(base))
                f.fireAccent()
                precondition(f.keyboard.bounds.contains(f.popup!.frame))
                precondition(f.popup!.frame.minX >= 4 && f.popup!.frame.minY >= 4)
                f.keyboard.textPressEnded(id: finger.id, at: CGPoint(x: 1, y: -1))
                precondition(f.delegate.inserted.isEmpty && f.popup == nil)
            }
        }
        let f = Fixture(), finger = Finger()
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        let oldTimer = f.timer!
        f.keyboard.textPressMoved(id: finger.id, at: f.point("e"))
        precondition(!oldTimer.isValid && f.timer !== oldTimer)
        oldTimer.fire()
        precondition(f.popup == nil)
        f.keyboard.cancelActiveTouches()
        precondition(f.timer == nil)
    }

    private static func cancellationAndSpecials() {
        let f = Fixture(), finger = Finger()
        for label in ["Delete", "return", "Numbers", "Next Keyboard"] {
            f.keyboard.textPressBegan(id: finger.id, at: f.point("q"))
            f.keyboard.textPressMoved(id: finger.id, at: f.point(label))
            f.keyboard.textPressEnded(id: finger.id, at: f.point(label))
        }
        precondition(f.delegate.inserted.isEmpty && f.delegate.deletes == 0 &&
                     f.delegate.newlines == 0 && f.delegate.advances == 0)
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        let timer = f.timer!
        precondition(f.key("Numbers").accessibilityActivate())
        f.keyboard.textPressEnded(id: finger.id, at: CGPoint(x: 30, y: 80))
        timer.fire()
        precondition(f.popup == nil && f.delegate.inserted.isEmpty)
        f.keyboard.layoutIfNeeded()
        precondition(f.key("Letters").accessibilityActivate())
        f.keyboard.layoutIfNeeded()
        f.keyboard.setShiftState(uppercase: false)
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        f.keyboard.cancelActiveTouches()
        f.keyboard.cancelActiveTouches()
        f.keyboard.textPressEnded(id: finger.id, at: f.point("a"))
        precondition(f.delegate.inserted.isEmpty && f.timer == nil && !f.key("a").isHighlighted)
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        f.keyboard.didMoveToWindow() // Exercise the nil-window hook without UIApplicationMain.
        f.keyboard.textPressEnded(id: finger.id, at: f.point("a"))
        precondition(f.delegate.inserted.isEmpty && f.timer == nil)
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        f.fireAccent()
        f.keyboard.frame.size.width = 320
        f.keyboard.textPressEnded(id: finger.id, at: CGPoint(x: 30, y: 80))
        precondition(f.delegate.inserted.isEmpty && f.popup == nil)
    }

    private static func accessibility() {
        let f = Fixture(), finger = Finger()
        precondition(f.key("q").accessibilityActivate())
        precondition(f.key("Space").accessibilityActivate())
        precondition(f.delegate.inserted == ["q", " "])
        precondition(f.key("Shift").accessibilityActivate())
        precondition(f.key("Q").accessibilityActivate())
        precondition(f.delegate.inserted == ["q", " ", "Q"])
        f.keyboard.textPressBegan(id: finger.id, at: f.point("a"))
        f.fireAccent()
        let option = f.accent("á")
        precondition(option.accessibilityActivate())
        precondition(!option.accessibilityActivate())
        f.keyboard.textPressEnded(id: finger.id, at: f.point("a"))
        precondition(f.delegate.inserted == ["q", " ", "Q", "á"])
        f.delegate.onDelete = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        f.delegate.onReturn = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        f.delegate.onAdvance = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        precondition(f.key("Delete").accessibilityActivate())
        precondition(f.key("return").accessibilityActivate())
        precondition(f.key("Next Keyboard").accessibilityActivate())
        precondition(f.delegate.deletes == 1 && f.delegate.newlines == 1 && f.delegate.advances == 1)
    }

    private static func reentrantText() {
        let f = Fixture(), first = Finger(), second = Finger()
        let q = f.point("q"), w = f.point("w")
        f.delegate.onInsert = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        f.keyboard.textPressBegan(id: first.id, at: q)
        f.keyboard.textPressBegan(id: second.id, at: w)
        f.keyboard.textPressEnded(id: second.id, at: w)
        f.keyboard.textPressEnded(id: first.id, at: q)
        precondition(f.delegate.inserted == ["q"] && !f.key("w").isHighlighted)
        f.keyboard.textPressBegan(id: first.id, at: q)
        f.keyboard.textPressEnded(id: first.id, at: q)
        precondition(f.delegate.inserted == ["q", "q"])
    }

    private static func deleteHolds() {
        let f = Fixture(), first = Finger(), second = Finger()
        let point = f.point("Delete")
        // A destination cancellation during the initial deletion must prevent any later arming.
        f.delegate.onDelete = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        f.keyboard.deletePressBegan(id: first.id, at: point, timestamp: 0)
        precondition(f.delegate.deletes == 1 && f.link == nil)
        f.keyboard.deleteRepeatTick(id: first.id, timestamp: 2)
        f.keyboard.deletePressEnded(id: first.id)
        precondition(f.delegate.deletes == 1)
        f.delegate.onDelete = nil
        f.keyboard.deletePressBegan(id: second.id, at: point, timestamp: 10)
        precondition(f.delegate.deletes == 2 && f.key("Delete").isHighlighted)
        let oldLink = f.link!
        f.keyboard.deleteRepeatTick(id: first.id, timestamp: 11)
        f.keyboard.deletePressEnded(id: first.id)
        precondition(f.link === oldLink && f.delegate.deletes == 2)
        f.keyboard.deleteRepeatTick(id: second.id, timestamp: 10.64)
        precondition(f.delegate.deletes == 2)
        // Even after 1.5s, this tick must dispatch exactly one delete and stop on reentry.
        f.delegate.onDelete = { [weak keyboard = f.keyboard] in keyboard?.cancelActiveTouches() }
        f.keyboard.deleteRepeatTick(id: second.id, timestamp: 12)
        precondition(f.delegate.deletes == 3 && f.link == nil && !f.key("Delete").isHighlighted)
        f.keyboard.deleteRepeatTick(id: second.id, timestamp: 13)
        _ = f.keyboard.perform(NSSelectorFromString("deleteDisplayLinkFired:"), with: oldLink)
        precondition(f.delegate.deletes == 3)
        f.delegate.onDelete = nil
        f.keyboard.deletePressBegan(id: first.id, at: point, timestamp: 20)
        f.keyboard.deletePressEnded(id: second.id)
        _ = f.keyboard.perform(NSSelectorFromString("deleteDisplayLinkFired:"), with: oldLink)
        precondition(f.delegate.deletes == 4 && f.link != nil)
        f.keyboard.deleteRepeatTick(id: first.id, timestamp: 20.66)
        precondition(f.delegate.deletes == 5)
        f.keyboard.deletePressMoved(id: first.id, at: f.point("q"))
        f.keyboard.deleteRepeatTick(id: first.id, timestamp: 21)
        precondition(f.delegate.deletes == 5 && f.link == nil)
        f.keyboard.deletePressEnded(id: first.id)
    }

    private static func reentrantDeleteBatch() {
        let f = Fixture(), first = Finger(), second = Finger(), fresh = Finger()
        let point = f.point("Delete")
        f.delegate.onDelete = { [weak keyboard = f.keyboard, weak delegate = f.delegate] in
            // Models the first delegate call noticing a new destination; later calls would proceed.
            if delegate?.deletes == 1 { keyboard?.cancelActiveTouches() }
        }
        f.keyboard.pressesBegan([
            .init(id: second.id, point: point, timestamp: 2),
            .init(id: first.id, point: point, timestamp: 1),
        ], kind: .delete, eventTimestamp: 2)
        precondition(f.delegate.deletes == 1, "Delete batch resumed after cancellation")
        precondition(f.link == nil && !f.key("Delete").isHighlighted)
        for finger in [first, second] {
            f.keyboard.deleteRepeatTick(id: finger.id, timestamp: 3)
            f.keyboard.deletePressEnded(id: finger.id)
        }
        precondition(f.delegate.deletes == 1 && f.link == nil)
        f.keyboard.pressesBegan([.init(id: fresh.id, point: point, timestamp: 10)], kind: .delete, eventTimestamp: 10)
        precondition(f.delegate.deletes == 2 && f.link != nil)
        f.keyboard.deletePressEnded(id: second.id)
        f.keyboard.deleteRepeatTick(id: second.id, timestamp: 11)
        f.keyboard.deleteRepeatTick(id: fresh.id, timestamp: 10.66)
        precondition(f.delegate.deletes == 3 && f.link != nil)
        f.keyboard.deletePressEnded(id: fresh.id)
        precondition(f.link == nil)
    }

    private static func reentrantTextBatch() {
        let f = Fixture(), pending = Finger(), first = Finger(), second = Finger(), fresh = Finger()
        let q = f.point("q"), w = f.point("w"), e = f.point("e")
        f.keyboard.pressesBegan([.init(id: pending.id, point: q, timestamp: 0)], kind: .text, eventTimestamp: 0)
        f.delegate.onInsert = { [weak keyboard = f.keyboard, weak delegate = f.delegate] in
            if delegate?.inserted.count == 1 { keyboard?.cancelActiveTouches() }
        }
        f.keyboard.pressesBegan([
            .init(id: second.id, point: e, timestamp: 2),
            .init(id: first.id, point: w, timestamp: 1),
        ], kind: .text, eventTimestamp: 2)
        precondition(f.delegate.inserted == ["q"])
        precondition(f.pressState.pendingID == nil, "Text batch revived a pending press after cancellation")
        precondition(!f.pressState.isActive(first.id) && !f.pressState.isActive(second.id))
        precondition(f.timer == nil && !f.key("w").isHighlighted && !f.key("e").isHighlighted)
        for finger in [pending, first, second] {
            f.keyboard.textPressMoved(id: finger.id, at: e)
            f.keyboard.textPressEnded(id: finger.id, at: e)
        }
        precondition(f.delegate.inserted == ["q"] && f.timer == nil)
        f.keyboard.pressesBegan([.init(id: fresh.id, point: w, timestamp: 10)], kind: .text, eventTimestamp: 10)
        f.keyboard.textPressEnded(id: second.id, at: e)
        precondition(f.pressState.pendingID == fresh.id && f.key("w").isHighlighted)
        f.keyboard.textPressEnded(id: fresh.id, at: w)
        precondition(f.delegate.inserted == ["q", "w"])
    }

    private static func reentrantEventAcrossKeys() {
        let f = Fixture(), deletion = Finger(), text = Finger(), fresh = Finger()
        f.delegate.onDelete = { [weak keyboard = f.keyboard, weak delegate = f.delegate] in
            if delegate?.deletes == 1 { keyboard?.cancelActiveTouches() }
        }
        // Two KeyViews dispatch sub-batches from the same UIEvent.
        f.keyboard.pressesBegan([
            .init(id: deletion.id, point: f.point("Delete"), timestamp: 1),
        ], kind: .delete, eventTimestamp: 1)
        f.keyboard.pressesBegan([
            .init(id: text.id, point: f.point("a"), timestamp: 1),
        ], kind: .text, eventTimestamp: 1)
        precondition(f.delegate.deletes == 1 && f.link == nil)
        precondition(!f.pressState.isActive(text.id) && f.timer == nil,
                     "A second KeyView revived the cancelled UIEvent")
        f.keyboard.textPressEnded(id: text.id, at: f.point("a"))
        precondition(f.delegate.inserted.isEmpty)
        f.keyboard.pressesBegan([
            .init(id: fresh.id, point: f.point("w"), timestamp: 2),
        ], kind: .text, eventTimestamp: 2)
        // An older event may not reset the accepted event baseline.
        precondition(!f.keyboard.beginPressEvent(timestamp: 1))
        f.keyboard.textPressEnded(id: text.id, at: f.point("a"))
        f.keyboard.deletePressEnded(id: deletion.id)
        f.keyboard.textPressEnded(id: fresh.id, at: f.point("w"))
        precondition(f.delegate.inserted == ["w"])
    }

    private static func specialKeyEventCancellation() {
        for label in ["return", "Numbers", "Next Keyboard"] {
            let f = Fixture(), cancelled = Finger(), fresh = Finger()
            // Same pre-registration KeyView performs BEFORE calling super for a special key.
            precondition(f.keyboard.beginPressEvent(timestamp: 1))
            precondition(f.key(label).accessibilityActivate())
            f.keyboard.layoutIfNeeded()
            let character = label == "Numbers" ? "1" : "q"
            let point = f.point(character)
            f.keyboard.pressesBegan([
                .init(id: cancelled.id, point: point, timestamp: 1),
            ], kind: .text, eventTimestamp: 1)
            precondition(!f.pressState.isActive(cancelled.id), "Special-key cancellation did not invalidate its UIEvent")
            f.keyboard.textPressEnded(id: cancelled.id, at: point)
            precondition(f.delegate.inserted.isEmpty)
            f.keyboard.pressesBegan([
                .init(id: fresh.id, point: point, timestamp: 2),
            ], kind: .text, eventTimestamp: 2)
            f.keyboard.textPressEnded(id: fresh.id, at: point)
            precondition(f.delegate.inserted == [character])
        }
    }
}
