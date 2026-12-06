import UIKit

// Compile with KeyboardViewController.swift, KeyboardView.swift and its two state helpers.
// The E2EE strip, protocol backend and document proxy below are disposable test doubles.
// This probe never loads the real manager, Keychain, App Group or a host document.
@MainActor
final class SignalProtocolManager {
    static let shared = SignalProtocolManager()
    private(set) var reloads = 0
    func reloadAccount() { reloads += 1 }
}

@MainActor
protocol E2EEStripDelegate: AnyObject {
    func insertIntoHost(_ text: String)
    func requestHeightChange(expanded: Bool)
    func inputDestinationDidChange()
}

final class E2EEStripView: UIView {
    weak var delegate: E2EEStripDelegate?
    var isInternalInputActive = false
    private(set) var draft = ""
    func secretInsertText(_ text: String) { draft += text }
    func secretDeleteBackward() { if !draft.isEmpty { draft.removeLast() } }
    func deactivateAllInput() { isInternalInputActive = false }
    func setExpanded(_ expanded: Bool) {}
}

@MainActor
private final class Document: NSObject, UITextDocumentProxy {
    var text = ""
    var documentIdentifier = UUID()
    var hasText: Bool { !text.isEmpty }
    var documentContextBeforeInput: String? { text }
    let documentContextAfterInput: String? = nil
    let selectedText: String? = nil
    let documentInputMode: UITextInputMode? = nil
    func insertText(_ text: String) { self.text += text }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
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
        precondition(SignalProtocolManager.shared.reloads == 1)

        strip.isInternalInputActive = true
        controller.insertText("secret")
        precondition(strip.draft == "secret" && controller.document.text.isEmpty)
        keyboard.textPressBegan(id: a, at: q)
        controller.insertIntoHost("ciphertext")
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
        keyboard.deleteRepeatTick(id: a, timestamp: 20.66)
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
        print("Uses fake protocol, strip and document proxy; stable touch IDs, not physical touches or a real host.")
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
