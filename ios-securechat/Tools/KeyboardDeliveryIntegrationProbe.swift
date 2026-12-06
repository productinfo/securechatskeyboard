import UIKit

// Compile with -D KEYBOARD_DELIVERY_PROBE, KeyboardDeliveryIntegrationTests.swift,
// the REAL Strip, KVC, KeyboardView, KeyboardHitRegions, KeyboardPressState and Gate.
// Supply the committed service value declarations and a trap-only service stub.
// No real service, manager, storage, FFI, Keychain, clipboard or host is linked.
@MainActor
private final class DeliveryDocument: NSObject, UITextDocumentProxy {
    var text = ""
    var insertions = 0
    var beforeEdit: (() -> Void)?
    var documentIdentifier = UUID()
    var hasText: Bool { !text.isEmpty }
    var documentContextBeforeInput: String? { text }
    let documentContextAfterInput: String? = nil
    let selectedText: String? = nil
    let documentInputMode: UITextInputMode? = nil
    func insertText(_ text: String) {
        insertions += 1
        beforeEdit?()
        self.text += text
    }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    func adjustTextPosition(byCharacterOffset offset: Int) {}
    func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
    func unmarkText() {}
}

@MainActor
final class DeliveryTestController: KeyboardViewController {
    private let document = DeliveryDocument()
    private let suppliedStrip: E2EEStripView
    private let finger = NSObject()
    private var keyboard: KeyboardView {
        inputView!.subviews.compactMap { $0 as? KeyboardView }.first!
    }

    init(strip: E2EEStripView) {
        suppliedStrip = strip
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Probe requires an injected strip") }
    override var textDocumentProxy: any UITextDocumentProxy { document }
    override func makeStrip() -> E2EEStripView { suppliedStrip }
    override func loadView() {
        view = UIInputView(frame: CGRect(x: 0, y: 0, width: 375, height: 332),
                           inputViewStyle: .keyboard)
    }
    func prepare() {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        keyboard.layoutIfNeeded()
    }
    func appear() { viewWillAppear(false) }
    func disappear() { viewWillDisappear(false) }
    func observeDocument() { selectionDidChange(nil) }
    func textCallback() { textWillChange(nil); textDidChange(nil) }
    var documentID: UUID {
        get { document.documentIdentifier }
        set { document.documentIdentifier = newValue }
    }
    var host: String { document.text }
    var insertions: Int { document.insertions }
    var pending: Bool { keyboard.hasPendingInput }
    var beforeInsert: (() -> Void)? {
        get { document.beforeEdit }
        set { document.beforeEdit = newValue }
    }
    func beginPending() {
        keyboard.setShiftState(uppercase: false)
        keyboard.textPressBegan(id: ObjectIdentifier(finger), at: qPoint)
        precondition(keyboard.hasPendingInput, "Probe must really create pending keyboard input")
    }
    func endPending() { keyboard.textPressEnded(id: ObjectIdentifier(finger), at: qPoint) }
    private var qPoint: CGPoint {
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        let key = views(keyboard).first { $0 is UIControl && $0.accessibilityLabel == "q" }!
        let frame = key.convert(key.bounds, to: keyboard)
        return CGPoint(x: frame.midX, y: frame.midY)
    }
}

@main
@MainActor
struct KeyboardDeliveryIntegrationProbe {
    static func main() throws {
        let suite = KeyboardDeliveryIntegrationTests()
        let cases: [(String, () throws -> Void)] = [
            ("inert construction / stale reload", suite.constructionIsInertAndStaleReloadStillUpdatesCache),
            ("busy / local and document revisions", suite.busyAndEveryContextRevisionRejectStaleDelivery),
            ("pending preflight / finish", suite.preflightAndFinishDoNotStealPendingCharacters),
            ("clipboard before delay / getter / completion", suite.clipboardChangesBeforeDelayDuringGetterAndBeforeReplyAreRejected),
            ("captured fallback / explicit Paste", suite.capturedFallbackAndExplicitPasteInvalidateWithoutPublishedCount),
            ("encrypt / invite clipboard guards", suite.encryptAndInviteCheckClipboardAndOnlyNavigateOnSuccess),
            ("proxy / clipboard setter reentrancy", suite.proxyAndClipboardSetterReentrancyPreserveNewContext),
            ("own insertion callbacks / count publication", suite.ownInsertionCallbacksAreAllowedAndImmediateCountIsConservative),
            ("duplicate completion / FIFO cache", suite.duplicateCompletionCannotReplayCacheOrReleaseAnotherJob),
            ("history / fingerprint / contact mutations", suite.contactHistoryFingerprintAndMutationsUseServiceValues),
            ("receive / accept / unavailable snapshot", suite.receiveAcceptErrorsAndUnavailableSnapshotsPreserveFields),
            ("weak view / original owner", suite.disappearingViewFinishesOriginalOwnerOnce),
            ("visible accept / invite errors preserve fields", suite.acceptAndInviteErrorsAreVisibleWithoutChangingFieldsOrMode),
            ("visible history / verification errors after reconciliation", suite.historyAndVerificationErrorsRemainVisibleAfterReconciliation),
            ("stale errors do not follow navigation / document", suite.staleOperationErrorsDoNotFollowNavigationOrDocumentChanges),
        ]
        for (name, run) in cases {
            do { try run() }
            catch { fatalError("FAIL: \(name): \(error)") }
            print("PASS: \(name)")
        }
        #if KEYBOARD_DELIVERY_PROBE
        print("PASS: \(cases.count) scenarios with real Strip + KVC + Keyboard + Gate (weak-view case uses a delegate fake).")
        #else
        print("PASS: \(cases.count) scenarios with real Strip + Gate and a delegate fake.")
        #endif
        print("Controlled service, clipboard and deferred steps. Stable IDs, not physical touches or VoiceOver coverage.")
    }
}
