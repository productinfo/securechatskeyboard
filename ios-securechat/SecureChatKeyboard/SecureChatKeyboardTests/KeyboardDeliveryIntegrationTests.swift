import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
#if !KEYBOARD_DELIVERY_PROBE
@testable import SecureChatKeyboard
#endif

// The standalone probe runs the same scenarios with the real KVC + KeyboardView.
// Only service replies, clipboard publication and the delayed Lock step are controlled.
@MainActor
final class DeliveryServiceFake {
    var requests: [SignalRequest] = []
    var completions: [SignalCompletion] = []

    func submit(_ request: SignalRequest, completion: @escaping SignalCompletion) {
        requests.append(request)
        completions.append(completion)
    }

    func reply(_ index: Int, _ result: Result<SignalResponse, SignalServiceError>,
               snapshot: SignalSnapshot) {
        completions[index](SignalReply(result: result, snapshot: snapshot))
    }
}

@MainActor
private final class ClipboardFake {
    var text: String?
    var count = 0
    var reads = 0
    var writes: [String] = []
    var onRead: (() -> Void)?
    var onWrite: (() -> Void)?
    var publishWrites = false

    var adapter: KeyboardClipboard {
        KeyboardClipboard(read: {
            self.reads += 1
            let captured = self.text
            self.onRead?()
            return captured
        }, write: {
            self.writes.append($0)
            self.text = $0
            if self.publishWrites { self.count += 1 }
            self.onWrite?()
        }, changeCount: { self.count })
    }

    func replace(_ text: String?) {
        self.text = text
        count += 1
    }
}

@MainActor
private final class DelayedStepFake {
    var steps: [@MainActor () -> Void] = []
    func schedule(_ step: @escaping @MainActor () -> Void) { steps.append(step) }
    func run() { steps.removeFirst()() }
}

/// Minimal delegate for the app target (which does not compile the extension controller).
/// The real-controller probe substitutes DeliveryTestController for normal fixtures.
@MainActor
private final class DeliveryOwnerFake: E2EEStripDelegate {
    var strip: E2EEStripView?
    private var gate = KeyboardDeliveryGate()
    private var observation = UUID()
    private var observedDocument: UUID?
    var documentID = UUID()
    var host = ""
    var insertions = 0
    var pending = false
    var beforeInsert: (() -> Void)?
    init(strip: E2EEStripView) { self.strip = strip }
    func prepare() { strip?.delegate = self }
    func appear() {
        observation = UUID()
        gate.setVisible(true)
        strip?.reloadAccount()
    }
    func disappear() {
        observation = UUID()
        gate.setVisible(false)
        pending = false
        strip?.deactivateAllInput()
    }
    func observeDocument() {
        if let observedDocument, observedDocument != documentID { observation = UUID() }
        observedDocument = documentID
        gate.invalidate()
    }
    func textCallback() { gate.invalidate() }
    func beginPending() { pending = true }
    func endPending() {
        let wasPending = pending
        pending = false
        if wasPending { insertText("q") }
    }
    func insertText(_ text: String) {
        gate.invalidate()
        if strip?.isInternalInputActive == true { strip?.secretInsertText(text) }
        else { host += text }
    }
    var canBeginOperation: Bool { gate.isVisible && !gate.isBusy && !pending }
    func deliveryContext() -> KeyboardDeliveryContext? {
        guard gate.isVisible, !pending else { return nil }
        return KeyboardDeliveryContext(documentID: documentID, observation: observation)
    }
    func isDeliveryContextCurrent(_ context: KeyboardDeliveryContext) -> Bool { deliveryContext() == context }
    func beginOperation() -> KeyboardDeliveryGate.Ticket? {
        guard !pending else { return nil }
        observedDocument = documentID
        return gate.begin(documentID: documentID)
    }
    func isOperationCurrent(_ ticket: KeyboardDeliveryGate.Ticket) -> Bool {
        gate.isValid(ticket, documentID: documentID)
    }
    func finishOperation(_ ticket: KeyboardDeliveryGate.Ticket, inserting text: String?) -> Bool {
        guard gate.finish(ticket, documentID: documentID), !pending else { return false }
        if let text {
            insertions += 1
            beforeInsert?()
            host += text
        }
        return true
    }
    func contextDidChange() { gate.invalidate() }
    func inputDestinationDidChange() { gate.invalidate(); pending = false }
    func requestHeightChange(expanded: Bool) { pending = false }
}

#if !KEYBOARD_DELIVERY_PROBE
private typealias DeliveryTestController = DeliveryOwnerFake
#endif

@MainActor
struct KeyboardDeliveryIntegrationTests {
    private static let alice = Contact(firstName: "Alice", lastName: "", signalProtocolAddressName: "alice", deviceId: 1)
    private static let bob = Contact(firstName: "Bob", lastName: "", signalProtocolAddressName: "bob", deviceId: 2)

    private static func snapshot(_ sequence: Int = 0, contacts: [Contact]? = nil,
                                 initialized: Bool = true) -> SignalSnapshot {
        SignalSnapshot(isInitialized: initialized, accountName: initialized ? "me" : nil,
                       deviceId: initialized ? 1 : nil,
                       contacts: initialized ? contacts ?? [alice, bob] : [], messageCount: sequence)
    }

    private static func value<T>(_ name: String, in object: Any) -> T {
        Mirror(reflecting: object).children.first { $0.label == name }!.value as! T
    }

    private static func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private static func isVisibleThroughAncestors(_ view: UIView) -> Bool {
        var ancestor: UIView? = view
        while let current = ancestor {
            if current.isHidden { return false }
            ancestor = current.superview
        }
        return true
    }

    private final class EncodingGesture: UILongPressGestureRecognizer {
        func begin() { state = .began }
    }

    @MainActor
    private final class Fixture {
        let service = DeliveryServiceFake()
        let clipboard = ClipboardFake()
        let delayed = DelayedStepFake()
        let strip: E2EEStripView
        let controller: DeliveryTestController

        init(appear: Bool = true) {
            strip = E2EEStripView(frame: .zero, submit: service.submit,
                                 clipboard: clipboard.adapter, schedule: delayed.schedule)
            controller = DeliveryTestController(strip: strip)
            controller.prepare()
            if appear { controller.appear() }
        }
        func loaded() { reply(.done) }
        func reply(_ response: SignalResponse, sequence: Int = 0, contacts: [Contact]? = nil) {
            service.reply(service.requests.count - 1, .success(response),
                          snapshot: snapshot(sequence, contacts: contacts))
        }
        func tap(_ action: String) { strip.perform(NSSelectorFromString(action)) }
        func type(_ text: String) {
            if !strip.isInternalInputActive { tap("inputFieldTapped") }
            controller.insertText(text)
        }
        func select(_ row: Int = 0) {
            let table: UITableView = value("contactTableView", in: strip)
            strip.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
        }
        func contactButton(_ label: String, row: Int) throws {
            let table: UITableView = value("contactTableView", in: strip)
            let cell = strip.tableView(table, cellForRowAt: IndexPath(row: row, section: 0))
            _ = try #require(descendants(cell).first { $0.accessibilityLabel == label } as? UIButton)
            // Same cell target, without requiring UIApplication's event loop in the standalone probe.
            cell.perform(NSSelectorFromString(label.hasPrefix("Delete ") ? "deleteTapped" : "verifyTapped"))
        }
        var draft: String {
            let field: UIView = value("inputField", in: strip)
            return value("text", in: field)
        }
        func fieldText(_ name: String) -> String {
            let field: UIView = value(name, in: strip)
            return value("text", in: field)
        }
        var chosen: Contact? { value("chosenContact", in: strip) }
        var messages: [StorageMessage] { value("messagesData", in: strip) }
        var contacts: [Contact] { value("contactListData", in: strip) }
        var envelope: MessageEnvelope? { value("pendingEnvelope", in: strip) }
        var mode: String {
            String(describing: value("currentMode", in: strip) as Any)
        }
        var status: String? {
            let label: UILabel = value("infoLabel", in: strip)
            return label.text
        }
        func requireVisibleError(_ error: SignalServiceError, mode expectedMode: String) throws {
            try #require(mode == expectedMode)
            let labels = descendants(strip).compactMap { $0 as? UILabel }
                .filter { $0.text == error.localizedDescription }
            try #require(!labels.isEmpty, "Operation error text must exist in a UILabel")
            try #require(labels.contains { isVisibleThroughAncestors($0) },
                         "Operation error UILabel exists but is hidden by itself or an ancestor")
        }
        var codes: [String] {
            let labels: [UILabel] = value("codeLabels", in: strip)
            return labels.map { $0.text ?? "" }
        }
    }

    @Test func constructionIsInertAndStaleReloadStillUpdatesCache() throws {
        let f = Fixture(appear: false)
        try #require(f.service.requests.isEmpty && f.clipboard.reads == 0 && f.clipboard.writes.isEmpty)
        f.controller.appear()
        try #require(f.service.requests.count == 1)
        guard case .reload = f.service.requests[0] else { throw Failure.wrongRequest }
        f.type("e\u{301}👩🏽‍💻")
        try #require(!f.controller.canBeginOperation)
        f.reply(.done, sequence: 1)
        try #require(f.strip.snapshot?.messageCount == 1 && f.contacts.count == 2)
        try #require(f.draft == "e\u{301}👩🏽‍💻" && f.strip.isInternalInputActive)
        try #require(f.mode == "main" && f.controller.canBeginOperation)
    }

    @Test func busyAndEveryContextRevisionRejectStaleDelivery() throws {
        for change in ["undo", "same", "contact", "encoding", "navigation", "document", "visibility"] {
            let f = Fixture()
            f.loaded()
            f.select()
            f.type("e\u{301}👩🏽‍💻")
            f.tap("encryptTapped")
            f.tap("encryptTapped")
            try #require(f.service.requests.count == 2)
            guard case .encrypt(let text, let id, let encoding) = f.service.requests[1] else { throw Failure.wrongRequest }
            try #require(text == f.draft && id.addressName == "alice" && id.deviceId == 1 && encoding == .raw)
            switch change {
            case "undo":
                f.type("!")
                f.strip.secretDeleteBackward()
            case "same": f.type("")
            case "contact": f.select(1)
            case "encoding":
                let gesture = EncodingGesture()
                gesture.begin()
                for _ in 0..<2 { f.strip.perform(NSSelectorFromString("encodingLongPress:"), with: gesture) }
            case "navigation": f.tap("helpTapped"); f.tap("helpBackTapped")
            case "document": f.controller.documentID = UUID()
            default: f.controller.disappear(); f.controller.appear()
            }
            f.reply(.encoded("stale"), sequence: 2)
            try #require(f.strip.snapshot?.messageCount == 2)
            try #require(f.controller.host.isEmpty && f.clipboard.writes.isEmpty)
            try #require(f.draft == "e\u{301}👩🏽‍💻" && f.controller.canBeginOperation)
            if change == "contact" { try #require(f.chosen?.signalProtocolAddressName == "bob") }
            f.tap("encryptTapped")
            try #require(f.service.requests.count == 3)
            f.reply(.encoded("fresh"))
            try #require(f.controller.host == "fresh" && f.draft.isEmpty)
        }
    }

    @Test func preflightAndFinishDoNotStealPendingCharacters() throws {
        for pendingBeforeBegin in [true, false] {
            let f = Fixture()
            f.loaded()
            f.select()
            f.type("draft")
            if !pendingBeforeBegin { f.tap("encryptTapped"); f.tap("inputFieldTapped") }
            f.controller.beginPending()
            f.tap("encryptTapped")
            try #require(f.controller.pending && f.strip.isInternalInputActive)
            try #require(f.service.requests.count == (pendingBeforeBegin ? 1 : 2))
            if !pendingBeforeBegin { f.reply(.encoded("stale")) }
            try #require(f.controller.pending && f.draft == "draft" && f.controller.host.isEmpty)
            f.controller.endPending()
            try #require(f.draft == "draftq" && f.controller.canBeginOperation)
            f.tap("encryptTapped")
            f.reply(.encoded("fresh"))
            try #require(f.controller.host == "fresh" && f.draft.isEmpty)
        }
    }

    @Test func clipboardChangesBeforeDelayDuringGetterAndBeforeReplyAreRejected() throws {
        for when in 0..<3 {
            let f = Fixture()
            f.loaded()
            f.type("fallback")
            f.clipboard.text = "cipher"
            f.tap("lockTapped")
            if when == 0 { f.clipboard.replace("new") }
            if when == 1 { f.clipboard.onRead = { f.clipboard.replace("new") } }
            f.delayed.run()
            if when == 2 {
                guard case .receive(let text) = f.service.requests.last else { throw Failure.wrongRequest }
                try #require(text == "cipher")
                f.clipboard.replace("new")
                f.reply(.inviteToAccept(Self.invite))
            }
            try #require(f.service.requests.count == (when == 2 ? 2 : 1))
            try #require(f.controller.host.isEmpty && f.clipboard.writes.isEmpty)
            try #require(f.draft == "fallback" && f.mode == "main" && f.envelope == nil)
            try #require(f.controller.canBeginOperation)
            f.clipboard.onRead = nil
            f.tap("lockTapped")
            f.delayed.run()
            f.reply(.ownMessage)
            try #require(f.clipboard.text == "new" && f.clipboard.writes.isEmpty)
        }
    }

    @Test func capturedFallbackAndExplicitPasteInvalidateWithoutPublishedCount() throws {
        let f = Fixture()
        f.loaded()
        f.type("fallback")
        f.tap("lockTapped")
        f.delayed.run()
        guard case .receive(let text) = f.service.requests.last else { throw Failure.wrongRequest }
        try #require(text == "fallback")
        f.tap("pasteTapped") // Empty clipboard, unchanged count; still invalidates pending receive.
        f.reply(.inviteToAccept(Self.invite))
        try #require(f.mode == "main" && f.draft == "fallback" && f.envelope == nil)
        f.tap("lockTapped")
        f.type("new")
        let reads = f.clipboard.reads
        f.delayed.run()
        try #require(f.clipboard.reads == reads && f.service.requests.count == 2)
        try #require(f.draft == "fallbacknew" && f.controller.canBeginOperation)
        f.select()
        f.tap("encryptTapped")
        f.clipboard.text = "explicit paste"
        f.tap("pasteTapped")
        try #require(f.clipboard.count == 0 && f.clipboard.writes == [""])
        f.reply(.encoded("stale"))
        try #require(f.draft == "explicit paste" && f.controller.host.isEmpty)
    }

    @Test func encryptAndInviteCheckClipboardAndOnlyNavigateOnSuccess() throws {
        for invite in [false, true] {
            let f = Fixture()
            f.loaded()
            f.select()
            f.type("draft")
            if invite { f.tap("contactsTapped") }
            let action = invite ? "contactListInviteTapped" : "encryptTapped"
            f.tap(action)
            try #require(f.mode == (invite ? "contactList" : "main"))
            f.clipboard.replace("new copy")
            f.reply(.encoded("stale"))
            try #require(f.controller.host.isEmpty && f.clipboard.text == "new copy")
            try #require(f.mode == (invite ? "contactList" : "main") && f.draft == "draft")
            f.tap(action)
            f.reply(.encoded("fresh"))
            try #require(f.controller.host == "fresh" && f.clipboard.writes == ["fresh"])
            try #require(f.mode == "main" && f.draft == (invite ? "draft" : ""))
        }
    }

    @Test func proxyAndClipboardSetterReentrancyPreserveNewContext() throws {
        for setter in [false, true] {
            for change in ["draft", "undo", "contact", "document", "roundTrip", "visibility", "pending"] {
                let f = Fixture()
                f.loaded()
                f.select()
                f.type("draft")
                f.tap("encryptTapped")
                let reenter = {
                    switch change {
                    case "draft": f.type("NEW")
                    case "undo": f.type("!"); f.strip.secretDeleteBackward()
                    case "contact": f.select(1)
                    case "document": f.controller.documentID = UUID()
                    case "roundTrip":
                        let original = f.controller.documentID
                        f.controller.documentID = UUID()
                        f.controller.observeDocument()
                        f.controller.documentID = original
                        f.controller.observeDocument()
                    case "visibility": f.controller.disappear(); f.controller.appear()
                    default: f.controller.beginPending()
                    }
                }
                if setter { f.clipboard.onWrite = reenter } else { f.controller.beforeInsert = reenter }
                f.reply(.encoded("cipher"))
                try #require(f.controller.host == "cipher" && f.controller.insertions == 1)
                try #require(f.clipboard.writes == (setter ? ["cipher"] : []))
                try #require(f.draft == (change == "draft" ? "draftNEW" : "draft"))
                if change == "contact" { try #require(f.chosen?.signalProtocolAddressName == "bob") }
                if change == "pending" { try #require(f.controller.pending) }
                f.controller.beforeInsert = nil
                f.clipboard.onWrite = nil
                f.controller.disappear()
            }
        }
    }

    @Test func ownInsertionCallbacksAreAllowedAndImmediateCountIsConservative() throws {
        for publish in [false, true] {
            let f = Fixture()
            f.loaded()
            f.select()
            f.type("draft")
            f.controller.beforeInsert = { f.controller.textCallback() }
            f.clipboard.publishWrites = publish
            f.tap("encryptTapped")
            f.reply(.encoded("cipher"))
            try #require(f.controller.host == "cipher" && f.clipboard.writes == ["cipher"])
            try #require(f.draft == (publish ? "draft" : ""))
            f.controller.beforeInsert = nil
        }
    }

    @Test func duplicateCompletionCannotReplayCacheOrReleaseAnotherJob() throws {
        let f = Fixture()
        f.loaded()
        f.select()
        f.type("draft")
        f.tap("encryptTapped")
        f.type("new")
        f.reply(.encoded("stale"), sequence: 10)
        f.tap("encryptTapped")
        f.service.reply(1, .success(.encoded("duplicate")), snapshot: Self.snapshot(999, contacts: []))
        try #require(f.strip.snapshot?.messageCount == 10 && f.contacts.count == 2)
        try #require(!f.controller.canBeginOperation && f.controller.host.isEmpty)
        f.reply(.encoded("fresh"), sequence: 11)
        f.service.reply(1, .success(.encoded("late")), snapshot: Self.snapshot(1000, contacts: []))
        try #require(f.strip.snapshot?.messageCount == 11 && f.controller.host == "fresh")
        try #require(f.controller.insertions == 1 && f.clipboard.writes == ["fresh"])
    }

    @Test func contactHistoryFingerprintAndMutationsUseServiceValues() throws {
        let f = Fixture()
        f.loaded()
        f.select()
        f.type("keep")
        let message = StorageMessage(contactUUID: "alice", senderUUID: "me", recipientUUID: "alice",
                                     timestamp: Date(timeIntervalSince1970: 0), unencryptedMessage: "hello")
        f.tap("chatTapped")
        guard case .messages(let id) = f.service.requests.last else {
            throw Failure.unexpectedRequest("messages", String(describing: f.service.requests.last))
        }
        try #require(id.addressName == "alice" && f.mode == "main")
        f.reply(.messages(contact: Self.alice, items: [message]))
        try #require(f.mode == "messages" && f.messages == [message])
        let table: UITableView = Self.value("messagesTableView", in: f.strip)
        let cell = f.strip.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        try #require(cell.accessibilityLabel?.hasPrefix("You: hello") == true)
        f.tap("messagesDeleteTapped")
        guard case .deleteMessages = f.service.requests.last else {
            throw Failure.unexpectedRequest("deleteMessages", String(describing: f.service.requests.last))
        }
        try #require(f.messages.count == 1)
        f.reply(.messages(contact: Self.alice, items: []))
        try #require(f.messages.isEmpty && f.draft == "keep")
        f.tap("contactsTapped")
        try f.contactButton("Verify Bob", row: 1)
        guard case .fingerprint(let fingerprintID) = f.service.requests.last else {
            throw Failure.unexpectedRequest("fingerprint", String(describing: f.service.requests.last))
        }
        try #require(fingerprintID.addressName == "bob" && fingerprintID.deviceId == 2 && f.mode == "contactList")
        var bob = Self.bob
        bob.firstName = "Robert"
        let groups = (0..<12).map { String(format: "%05d", $0) }
        f.select()
        f.reply(.fingerprint(contact: Self.bob, groups: groups), sequence: 19, contacts: [Self.alice, bob])
        try #require(f.chosen == Self.alice && f.mode == "main" && f.contacts[1].firstName == "Robert")
        try #require(f.codes.allSatisfy { $0 == "-----" })
        f.tap("contactsTapped")
        try f.contactButton("Verify Robert", row: 1)
        f.reply(.fingerprint(contact: Self.bob, groups: groups), sequence: 20, contacts: [Self.alice, bob])
        try #require(f.mode == "verify" && f.codes == groups && f.chosen?.firstName == "Robert")
        f.tap("verifyConfirmTapped")
        guard case .verifyContact(let verifiedID) = f.service.requests.last else {
            throw Failure.unexpectedRequest("verifyContact", String(describing: f.service.requests.last))
        }
        try #require(verifiedID == fingerprintID && f.mode == "verify")
        bob.verified = true
        f.reply(.done, sequence: 21, contacts: [Self.alice, bob])
        try #require(f.mode == "contactList" && f.chosen?.verified == true && f.contacts[1].verified)
        try f.contactButton("Delete Robert", row: 1)
        guard case .removeContact(let deletedID) = f.service.requests.last else {
            throw Failure.unexpectedRequest("removeContact", String(describing: f.service.requests.last))
        }
        try #require(deletedID == fingerprintID && f.contacts.count == 2)
        f.reply(.done, sequence: 22, contacts: [Self.alice])
        try #require(f.chosen == nil && f.contacts.count == 1 && f.draft == "keep")
        try #require(f.codes.allSatisfy { $0 == "-----" })
    }

    @Test func receiveAcceptErrorsAndUnavailableSnapshotsPreserveFields() throws {
        for hasPlaintext in [false, true] {
            let f = Fixture()
            f.loaded()
            f.type("keep")
            f.clipboard.text = "invite"
            for response in [SignalResponse.ownMessage, .sessionUpdated(Self.alice)] {
                f.tap("lockTapped")
                f.delayed.run()
                f.reply(response)
                try #require(f.draft == "keep" && f.mode == "main" && f.chosen == nil)
                try #require(f.clipboard.text == "invite" && f.clipboard.writes.isEmpty)
            }
            f.tap("lockTapped")
            f.delayed.run()
            f.reply(.inviteToAccept(Self.invite))
            try #require(f.mode == "addContact" && f.envelope == Self.invite)
            f.tap("firstNameFieldTapped")
            f.controller.insertText("Alice")
            f.tap("lastNameFieldTapped")
            f.controller.insertText("Example")
            f.tap("addContactConfirmTapped")
            guard case .acceptInvite(let envelope, let first, let last) = f.service.requests.last else { throw Failure.wrongRequest }
            try #require(envelope == Self.invite && first == "Alice" && last == "Example")
            f.service.reply(f.service.requests.count - 1, .failure(.invalidBundleSignature), snapshot: Self.snapshot())
            try #require(f.mode == "addContact" && f.envelope == Self.invite)
            try #require(f.fieldText("firstNameField") == "Alice" && f.fieldText("lastNameField") == "Example")
            try f.requireVisibleError(.invalidBundleSignature, mode: "addContact")
            f.tap("addContactConfirmTapped")
            f.reply(.contactAccepted(contact: Self.alice, plaintext: hasPlaintext ? "hello" : nil, messages: []))
            try #require(f.mode == (hasPlaintext ? "messages" : "main") && f.envelope == nil)
            try #require(f.fieldText("firstNameField").isEmpty && f.fieldText("lastNameField").isEmpty)
            try #require(f.draft == "keep" && f.clipboard.text == "invite" && f.clipboard.writes.isEmpty)
            f.tap("lockTapped")
            f.delayed.run()
            f.reply(.decrypted(contact: Self.bob, plaintext: "hi", messages: []))
            try #require(f.chosen == Self.bob && f.mode == "messages")
            f.strip.reloadAccount()
            f.tap("firstNameFieldTapped")
            f.controller.insertText("new field")
            f.service.reply(f.service.requests.count - 1, .failure(.reloadFailed),
                            snapshot: Self.snapshot(initialized: false))
            try #require(f.contacts.isEmpty && f.messages.isEmpty && f.chosen == nil)
            try #require(f.codes.allSatisfy { $0 == "-----" })
            try #require(f.fieldText("firstNameField") == "new field" && f.draft == "keep")
            try #require(f.status == "Protocol unavailable" && f.strip.isInternalInputActive)
            f.strip.reloadAccount()
            f.service.reply(f.service.requests.count - 1, .failure(.reloadFailed),
                            snapshot: Self.snapshot(initialized: false))
            try f.requireVisibleError(.reloadFailed, mode: "messages")
            try #require(f.fieldText("firstNameField") == "new field" && f.draft == "keep")
        }
    }

    @Test func disappearingViewFinishesOriginalOwnerOnce() throws {
        for waitingForRead in [false, true] {
            let service = DeliveryServiceFake()
            let clipboard = ClipboardFake()
            let delayed = DelayedStepFake()
            weak var released: E2EEStripView?
            let (owner, finish): (DeliveryOwnerFake, @MainActor () -> Void) = autoreleasepool {
                let strip = E2EEStripView(frame: .zero, submit: service.submit,
                                         clipboard: clipboard.adapter, schedule: delayed.schedule)
                let owner = DeliveryOwnerFake(strip: strip)
                owner.prepare()
                owner.appear()
                let finish: @MainActor () -> Void
                if waitingForRead {
                    service.reply(0, .success(.done), snapshot: Self.snapshot())
                    strip.perform(NSSelectorFromString("lockTapped"))
                    finish = delayed.steps[0]
                } else {
                    finish = { service.reply(0, .success(.done), snapshot: Self.snapshot()) }
                }
                released = strip
                owner.strip = nil
                return (owner, finish)
            }
            try #require(released == nil && !owner.canBeginOperation)
            finish()
            try #require(owner.canBeginOperation)
            let ticket = try #require(owner.beginOperation())
            finish()
            try #require(owner.isOperationCurrent(ticket) && !owner.canBeginOperation)
            try #require(owner.finishOperation(ticket, inserting: nil))
        }
    }

    @Test func acceptAndInviteErrorsAreVisibleWithoutChangingFieldsOrMode() throws {
        for accepting in [true, false] {
            for initialized in [true, false] {
                let f = Fixture()
                f.loaded()
                f.type("keep draft")
                if accepting {
                    f.clipboard.text = "invite"
                    f.tap("lockTapped")
                    f.delayed.run()
                    f.reply(.inviteToAccept(Self.invite))
                    f.tap("firstNameFieldTapped")
                    f.controller.insertText("Alice")
                    f.tap("lastNameFieldTapped")
                    f.controller.insertText("Example")
                    f.tap("addContactConfirmTapped")
                    guard case .acceptInvite = f.service.requests.last else { throw Failure.wrongRequest }
                } else {
                    f.tap("contactsTapped")
                    f.tap("contactListInviteTapped")
                    guard case .invite = f.service.requests.last else { throw Failure.wrongRequest }
                }
                let error: SignalServiceError = initialized
                    ? (accepting ? .invalidBundleSignature : .inviteFailed) : .notInitialized
                f.service.reply(f.service.requests.count - 1, .failure(error),
                                snapshot: Self.snapshot(initialized: initialized))
                try #require(f.draft == "keep draft" && f.controller.host.isEmpty && f.clipboard.writes.isEmpty)
                try #require(f.fieldText("firstNameField") == (accepting ? "Alice" : ""))
                try #require(f.fieldText("lastNameField") == (accepting ? "Example" : ""))
                try #require(f.envelope == (accepting ? Self.invite : nil))
                try #require(f.controller.canBeginOperation)
                if !initialized {
                    try #require(f.contacts.isEmpty && f.messages.isEmpty && f.chosen == nil)
                    try #require(f.status == "Protocol unavailable")
                }
                try f.requireVisibleError(error, mode: accepting ? "addContact" : "contactList")
            }
        }
    }

    @Test func historyAndVerificationErrorsRemainVisibleAfterReconciliation() throws {
        for action in ["deleteMessages", "fingerprint", "verifyContact"] {
            for initialized in [true, false] {
                let f = Fixture()
                f.loaded()
                f.select()
                f.type("keep draft")
                let message = StorageMessage(contactUUID: "alice", senderUUID: "alice", recipientUUID: "me",
                                             timestamp: Date(timeIntervalSince1970: 0), unencryptedMessage: "private history")
                let groups = Array(repeating: "12345", count: 12)
                if action == "deleteMessages" {
                    f.tap("chatTapped")
                    f.reply(.messages(contact: Self.alice, items: [message]))
                    f.tap("messagesDeleteTapped")
                    guard case .deleteMessages = f.service.requests.last else { throw Failure.wrongRequest }
                } else {
                    f.tap("contactsTapped")
                    try f.contactButton("Verify Alice", row: 0)
                    if action == "verifyContact" {
                        f.reply(.fingerprint(contact: Self.alice, groups: groups))
                        f.tap("verifyConfirmTapped")
                        guard case .verifyContact = f.service.requests.last else { throw Failure.wrongRequest }
                    } else {
                        guard case .fingerprint = f.service.requests.last else { throw Failure.wrongRequest }
                    }
                }
                var renamed = Self.alice
                renamed.firstName = "Alicia"
                let error: SignalServiceError = initialized ? .invalidContact : .notInitialized
                f.service.reply(f.service.requests.count - 1, .failure(error),
                                snapshot: Self.snapshot(30, contacts: [renamed, Self.bob], initialized: initialized))
                try #require(f.draft == "keep draft" && f.controller.host.isEmpty && f.clipboard.writes.isEmpty)
                try #require(f.strip.snapshot?.messageCount == 30 && f.controller.canBeginOperation)
                if initialized {
                    try #require(f.chosen?.firstName == "Alicia")
                    if action == "deleteMessages" { try #require(f.messages == [message]) }
                    if action == "verifyContact" { try #require(f.codes == groups) }
                } else {
                    try #require(f.contacts.isEmpty && f.messages.isEmpty && f.chosen == nil)
                    try #require(f.codes.allSatisfy { $0 == "-----" })
                    try #require(f.status == "Protocol unavailable")
                }
                let expectedMode = action == "deleteMessages" ? "messages" : (action == "verifyContact" ? "verify" : "contactList")
                try f.requireVisibleError(error, mode: expectedMode)
            }
        }
    }

    @Test func staleOperationErrorsDoNotFollowNavigationOrDocumentChanges() throws {
        for change in ["navigation", "roundTrip", "document"] {
            let f = Fixture()
            f.loaded()
            f.type("keep draft")
            f.tap("contactsTapped")
            f.tap("contactListInviteTapped")
            if change == "navigation" {
                f.tap("helpTapped")
            } else if change == "roundTrip" {
                f.tap("contactListBackTapped")
                f.tap("contactsTapped")
            } else {
                f.controller.documentID = UUID()
            }
            let error = SignalServiceError.inviteFailed
            f.service.reply(f.service.requests.count - 1, .failure(error), snapshot: Self.snapshot(31))
            try #require(f.mode == (change == "navigation" ? "help" : "contactList"))
            try #require(f.draft == "keep draft" && f.controller.canBeginOperation)
            try #require(f.strip.snapshot?.messageCount == 31)
            let labels = Self.descendants(f.strip).compactMap { $0 as? UILabel }
            try #require(!labels.contains { $0.text == error.localizedDescription })
        }
    }

    private static var invite: MessageEnvelope {
        var envelope = MessageEnvelope(preKeyResponse: PreKeyResponseData(identityKey: Data(), devices: []),
                                       signalProtocolAddressName: "alice", deviceId: 1)
        envelope.timestamp = 0 // Opaque service value: the UI must not decode or validate this bundle.
        return envelope
    }

    private enum Failure: Error {
        case wrongRequest
        case unexpectedRequest(String, String)
    }
}
