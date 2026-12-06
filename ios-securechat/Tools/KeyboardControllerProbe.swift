import UIKit

// Compile with KeyboardViewController.swift, KeyboardView.swift, KeyboardHitRegions.swift,
// KeyboardPressState.swift and KeyboardDeliveryGate.swift.
// The E2EE strip and document proxy below are disposable test doubles.
// This probe never loads the real manager, Keychain, App Group or a host document.
@MainActor
protocol E2EEStripDelegate: AnyObject {
    var canBeginOperation: Bool { get }
    func deliveryContext() -> KeyboardDeliveryContext?
    func isDeliveryContextCurrent(_ context: KeyboardDeliveryContext) -> Bool
    func beginOperation() -> KeyboardDeliveryGate.Ticket?
    func isOperationCurrent(_ ticket: KeyboardDeliveryGate.Ticket) -> Bool
    func finishOperation(_ ticket: KeyboardDeliveryGate.Ticket, inserting text: String?) -> Bool
    func contextDidChange()
    func requestHeightChange(expanded: Bool)
    func inputDestinationDidChange()
}

final class E2EEStripView: UIView {
    weak var delegate: E2EEStripDelegate?
    var isInternalInputActive = false
    private(set) var draft = ""
    private(set) var reloads = 0
    func reloadAccount() { reloads += 1 }
    func secretInsertText(_ text: String) { draft += text }
    func secretDeleteBackward() { if !draft.isEmpty { draft.removeLast() } }
    func deactivateAllInput() { isInternalInputActive = false }
    func setExpanded(_ expanded: Bool) {}
}

@MainActor
private final class Document: NSObject, UITextDocumentProxy {
    var text = ""
    var beforeEdit: (() -> Void)?
    var documentIdentifier = UUID()
    var hasText: Bool { !text.isEmpty }
    var documentContextBeforeInput: String? { text }
    let documentContextAfterInput: String? = nil
    let selectedText: String? = nil
    let documentInputMode: UITextInputMode? = nil
    func insertText(_ text: String) { beforeEdit?(); self.text += text }
    func deleteBackward() { beforeEdit?(); if !text.isEmpty { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

private final class Controller: KeyboardViewController {
    let document = Document()
    override var textDocumentProxy: any UITextDocumentProxy { document }
    override func loadView() {
        // Supply the input view normally provided by the keyboard extension host.
        view = UIInputView(frame: CGRect(x: 0, y: 0, width: 375, height: 332),
                           inputViewStyle: .keyboard)
    }
}

@main
@MainActor
struct KeyboardControllerProbe {
    static func main() {
        let controller = Controller()
        controller.loadViewIfNeeded()
        let builtStrip = controller.inputView?.subviews.compactMap { $0 as? E2EEStripView }.first
        precondition(builtStrip?.reloads == 0)
        controller.viewWillAppear(false)
        guard let keyboard = controller.inputView?.subviews.compactMap({ $0 as? KeyboardView }).first,
              let strip = controller.inputView?.subviews.compactMap({ $0 as? E2EEStripView }).first else {
            fatalError("Controller did not construct its input views")
        }
        controller.view.layoutIfNeeded()
        keyboard.layoutIfNeeded()
        keyboard.setShiftState(uppercase: false)
        let q = point("q", in: keyboard)
        let delete = point("Delete", in: keyboard)
        let first = NSObject(), second = NSObject(), third = NSObject()
        let a = ObjectIdentifier(first), b = ObjectIdentifier(second), c = ObjectIdentifier(third)
        precondition(strip.reloads == 1)

        strip.isInternalInputActive = true
        controller.insertText("secret")
        precondition(strip.draft == "secret" && controller.document.text.isEmpty)
        keyboard.textPressBegan(id: a, at: q)
        precondition(!controller.canBeginOperation && controller.beginOperation() == nil)
        controller.inputDestinationDidChange()
        precondition(controller.finishOperation(begin(controller), inserting: "ciphertext"))
        keyboard.textPressEnded(id: a, at: q)
        precondition(strip.draft == "secret" && controller.document.text == "ciphertext")
        strip.isInternalInputActive = false
        controller.insertText("A")
        precondition(controller.document.text == "ciphertextA")

        let staleActions: [() -> Void] = [
            { controller.insertText("stale") },
            { controller.deleteBackward() },
            { controller.insertNewline() }
        ]
        for action in staleActions {
            controller.document.documentIdentifier = UUID()
            let before = controller.document.text
            action()
            precondition(controller.document.text == before)
            controller.insertText("b")
            precondition(controller.document.text == before + "b")
        }

        let before = controller.document.text
        keyboard.textPressBegan(id: a, at: q)
        controller.document.documentIdentifier = UUID()
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        keyboard.textPressEnded(id: a, at: q)
        precondition(controller.document.text == before)
        keyboard.textPressBegan(id: a, at: q)
        controller.document.documentIdentifier = UUID()
        controller.selectionWillChange(nil)
        controller.selectionDidChange(nil)
        keyboard.textPressEnded(id: a, at: q)
        precondition(controller.document.text == before)

        keyboard.textPressBegan(id: a, at: q)
        controller.inputDestinationDidChange()
        keyboard.textPressEnded(id: a, at: q)
        precondition(controller.document.text == before)
        keyboard.textPressBegan(id: a, at: q)
        controller.textWillChange(nil)
        controller.textDidChange(nil)
        keyboard.textPressEnded(id: a, at: q)
        precondition(controller.document.text == before + "q")

        // Change A -> B before down is delivered: neither the initial delete nor late ticks may edit B.
        controller.document.documentIdentifier = UUID()
        controller.document.text = "B untouched"
        keyboard.pressesBegan([
            .init(id: a, point: delete, timestamp: 0),
            .init(id: b, point: delete, timestamp: 0),
        ], kind: .delete, eventTimestamp: 0)
        for id in [a, b] {
            keyboard.deleteRepeatTick(id: id, timestamp: 2)
            keyboard.deletePressEnded(id: id)
        }
        precondition(controller.document.text == "B untouched")

        // A fresh hold works; a later switch during repeat invalidates the entire old hold/link.
        keyboard.pressesBegan([.init(id: b, point: delete, timestamp: 10)], kind: .delete, eventTimestamp: 10)
        precondition(controller.document.text == "B untouche")
        let oldLink = Mirror(reflecting: keyboard).children.first { $0.label == "deleteDisplayLink" }?.value as! CADisplayLink
        controller.document.documentIdentifier = UUID()
        controller.document.text = "C untouched"
        keyboard.deleteRepeatTick(id: b, timestamp: 12)
        keyboard.deleteRepeatTick(id: b, timestamp: 13)
        _ = keyboard.perform(NSSelectorFromString("deleteDisplayLinkFired:"), with: oldLink)
        keyboard.deletePressEnded(id: b)
        precondition(controller.document.text == "C untouched")
        keyboard.pressesBegan([.init(id: a, point: delete, timestamp: 20)], kind: .delete, eventTimestamp: 20)
        precondition(controller.document.text == "C untouche")
        keyboard.deleteRepeatTick(id: a, timestamp: 20.41)
        precondition(controller.document.text == "C untouch")
        keyboard.deletePressEnded(id: a)

        // Different KeyViews can dispatch sub-batches of the same UIKit event.
        controller.document.documentIdentifier = UUID()
        controller.document.text = "D untouched"
        keyboard.pressesBegan([.init(id: a, point: delete, timestamp: 30)], kind: .delete, eventTimestamp: 30)
        keyboard.pressesBegan([.init(id: b, point: q, timestamp: 30)], kind: .text, eventTimestamp: 30)
        keyboard.textPressEnded(id: b, at: q)
        keyboard.deletePressEnded(id: a)
        precondition(controller.document.text == "D untouched")
        keyboard.pressesBegan([.init(id: a, point: q, timestamp: 31)], kind: .text, eventTimestamp: 31)
        keyboard.textPressEnded(id: a, at: q)
        precondition(controller.document.text == "D untouchedq")

        // Rollover notices a changed document during the first item of a multi-finger text batch.
        keyboard.pressesBegan([.init(id: a, point: q, timestamp: 40)], kind: .text, eventTimestamp: 40)
        controller.document.documentIdentifier = UUID()
        controller.document.text = "E untouched"
        keyboard.pressesBegan([
            .init(id: b, point: q, timestamp: 41),
            .init(id: c, point: q, timestamp: 41),
        ], kind: .text, eventTimestamp: 41)
        for id in [a, b, c] { keyboard.textPressEnded(id: id, at: q) }
        precondition(controller.document.text == "E untouched")
        keyboard.pressesBegan([.init(id: c, point: q, timestamp: 42)], kind: .text, eventTimestamp: 42)
        keyboard.textPressEnded(id: c, at: q)
        precondition(controller.document.text == "E untouchedq")

        strip.isInternalInputActive = true
        keyboard.textPressBegan(id: a, at: q)
        controller.viewWillDisappear(false)
        keyboard.textPressEnded(id: a, at: q)
        precondition(!strip.isInternalInputActive && controller.document.text == "E untouchedq")
        precondition(strip.draft == "secret")
        print("PASS: real controller + keyboard discard stale text/delete, whole batches and same-event sub-batches; reject pending ticks/links, allow fresh events, route ciphertext and cancel changed destinations.")
        checkDelivery()
        print("Uses a fake strip and document proxy; no protocol backend. Stable touch IDs, not physical touches or a real host.")
    }

    private static func checkDelivery() {
        let controller = Controller()
        controller.loadViewIfNeeded()
        precondition(controller.beginOperation() == nil)
        controller.viewWillAppear(false)
        guard let keyboard = controller.inputView?.subviews.compactMap({ $0 as? KeyboardView }).first,
              let strip = controller.inputView?.subviews.compactMap({ $0 as? E2EEStripView }).first else {
            fatalError("Missing delivery probe views")
        }
        controller.view.layoutIfNeeded()
        keyboard.layoutIfNeeded()
        let finger = NSObject()
        let id = ObjectIdentifier(finger)
        let delete = point("Delete", in: keyboard)

        strip.isInternalInputActive = true
        controller.insertText("secret")
        let first = begin(controller)
        precondition(controller.beginOperation() == nil)
        precondition(controller.isOperationCurrent(first))
        precondition(controller.isOperationCurrent(first))
        precondition(controller.finishOperation(first, inserting: "ciphertext"))
        precondition(!controller.finishOperation(first, inserting: "duplicate"))
        precondition(strip.draft == "secret" && controller.document.text == "ciphertext")
        let current = begin(controller)
        precondition(!controller.finishOperation(first, inserting: "late"))
        precondition(controller.beginOperation() == nil)
        precondition(controller.isOperationCurrent(current))
        precondition(controller.finishOperation(current, inserting: nil))
        precondition(!controller.finishOperation(current, inserting: nil))
        precondition(controller.document.text == "ciphertext")

        // A document mismatch is rejected even without a text/selection callback.
        let staleDocument = begin(controller)
        controller.document.documentIdentifier = UUID()
        precondition(!controller.finishOperation(staleDocument, inserting: "wrong document"))
        precondition(controller.document.text == "ciphertext")
        let newDocument = begin(controller)
        precondition(!controller.finishOperation(staleDocument, inserting: nil))
        precondition(controller.beginOperation() == nil)
        precondition(controller.finishOperation(newDocument, inserting: nil))

        let originalDocument = controller.document.documentIdentifier
        let roundTrip = begin(controller)
        controller.document.documentIdentifier = UUID()
        precondition(!controller.isOperationCurrent(roundTrip))
        controller.document.documentIdentifier = originalDocument
        controller.selectionDidChange(nil)
        precondition(!controller.isOperationCurrent(roundTrip))
        precondition(controller.beginOperation() == nil)
        precondition(!controller.finishOperation(roundTrip, inserting: "round trip"))
        precondition(controller.document.text == "ciphertext")

        // Same-document callbacks invalidate tickets but allow the pending character to finish.
        strip.isInternalInputActive = false
        let callbacks: [() -> Void] = [
            { controller.textWillChange(nil) }, { controller.textDidChange(nil) },
            { controller.selectionWillChange(nil) }, { controller.selectionDidChange(nil) },
            { controller.contextDidChange() }
        ]
        for callback in callbacks {
            keyboard.setShiftState(uppercase: false)
            let q = point("q", in: keyboard)
            let ticket = begin(controller)
            let before = controller.document.text
            keyboard.textPressBegan(id: id, at: q)
            callback()
            precondition(!controller.isOperationCurrent(ticket))
            precondition(keyboard.hasPendingInput)
            precondition(!controller.finishOperation(ticket, inserting: "stale"))
            keyboard.textPressEnded(id: id, at: q)
            precondition(controller.document.text == before + "q")
        }

        // Own edits must invalidate before the proxy is called, not only after callbacks arrive.
        let edits: [() -> Void] = [
            { controller.insertText("typed") }, { controller.deleteBackward() },
            { controller.insertNewline() }
        ]
        for edit in edits {
            let ticket = begin(controller)
            var invalidAtEdit = false
            controller.document.beforeEdit = { invalidAtEdit = !controller.isOperationCurrent(ticket) }
            edit()
            controller.document.beforeEdit = nil
            precondition(invalidAtEdit && !controller.isOperationCurrent(ticket))
            let afterEdit = controller.document.text
            precondition(!controller.finishOperation(ticket, inserting: "stale"))
            precondition(controller.document.text == afterEdit)
        }
        let internalEdits: [() -> Void] = [
            { controller.insertText("typed") }, { controller.deleteBackward() },
            { controller.insertNewline() }
        ]
        for edit in internalEdits {
            strip.isInternalInputActive = true
            let ticket = begin(controller)
            edit()
            precondition(!controller.isOperationCurrent(ticket))
            precondition(!controller.finishOperation(ticket, inserting: nil))
        }

        // An internal destination change also invalidates the operation and cancels held input.
        keyboard.setShiftState(uppercase: false)
        let q = point("q", in: keyboard)
        let destination = begin(controller)
        keyboard.textPressBegan(id: id, at: q)
        controller.inputDestinationDidChange()
        precondition(!keyboard.hasPendingInput && !controller.isOperationCurrent(destination))
        precondition(!controller.finishOperation(destination, inserting: nil))
        keyboard.textPressEnded(id: id, at: q)

        // A finish consumes its job without stealing an unconfirmed character, even for nil output.
        strip.isInternalInputActive = true
        for output in [String?.some("premature ciphertext"), nil] {
            keyboard.setShiftState(uppercase: false)
            let ticket = begin(controller)
            let draft = strip.draft
            let host = controller.document.text
            keyboard.textPressBegan(id: id, at: q)
            precondition(controller.beginOperation() == nil)
            precondition(controller.isOperationCurrent(ticket))
            precondition(!controller.finishOperation(ticket, inserting: output))
            precondition(!controller.isOperationCurrent(ticket) && keyboard.hasPendingInput)
            precondition(strip.draft == draft && controller.document.text == host)
            keyboard.textPressEnded(id: id, at: q)
            precondition(strip.draft == draft + "q" && controller.document.text == host)
            precondition(controller.finishOperation(begin(controller), inserting: nil))
        }

        strip.isInternalInputActive = false
        controller.document.text = "delete"
        let heldDelete = begin(controller)
        keyboard.deletePressBegan(id: id, at: delete, timestamp: 100)
        precondition(controller.beginOperation() == nil && keyboard.hasPendingInput)
        precondition(!controller.finishOperation(heldDelete, inserting: "stale"))
        precondition(keyboard.hasPendingInput && controller.document.text == "delet")
        keyboard.deleteRepeatTick(id: id, timestamp: 100.41)
        precondition(controller.document.text == "dele")
        keyboard.deletePressEnded(id: id)
        precondition(!keyboard.hasPendingInput)

        let hidden = begin(controller)
        controller.viewWillDisappear(false)
        precondition(controller.beginOperation() == nil && !controller.isOperationCurrent(hidden))
        precondition(!controller.finishOperation(hidden, inserting: "hidden"))
        controller.viewWillAppear(false)
        let reappearing = begin(controller)
        controller.viewWillDisappear(false)
        controller.viewWillAppear(false)
        precondition(controller.beginOperation() == nil && !controller.isOperationCurrent(reappearing))
        precondition(!controller.finishOperation(reappearing, inserting: "reappeared"))
        precondition(controller.finishOperation(begin(controller), inserting: nil))
        precondition(controller.document.text == "dele")
        controller.viewWillDisappear(false)
        print("PASS: delivery authority rejects hidden/busy/stale operations, observes document/context revisions, inserts into host exactly once, consumes nil completions and preserves pending text/delete input.")
    }

    private static func begin(_ controller: Controller) -> KeyboardDeliveryGate.Ticket {
        guard let ticket = controller.beginOperation() else { fatalError("Expected accepted operation") }
        return ticket
    }

    private static func point(_ label: String, in keyboard: KeyboardView) -> CGPoint {
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        guard let key = views(keyboard).first(where: { $0 is UIControl && $0.accessibilityLabel == label }) else {
            fatalError("Missing keyboard control: \(label)")
        }
        let frame = key.convert(key.bounds, to: keyboard)
        return CGPoint(x: frame.midX, y: frame.midY)
    }
}
