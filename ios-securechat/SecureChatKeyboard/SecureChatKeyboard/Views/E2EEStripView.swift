import UIKit

// ---------------------------------------------------------------------------
// MARK: - Delegate
// ---------------------------------------------------------------------------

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

@MainActor
struct KeyboardClipboard {
    let read: @MainActor () -> String?
    let write: @MainActor (String) -> Void
    let changeCount: @MainActor () -> Int

    static var system: KeyboardClipboard {
        KeyboardClipboard(read: { UIPasteboard.general.string },
                          write: { UIPasteboard.general.string = $0 },
                          changeCount: { UIPasteboard.general.changeCount })
    }
}

// ---------------------------------------------------------------------------
// MARK: - FakeTextField (UILabel that behaves like a text field)
// ---------------------------------------------------------------------------

/// A UILabel styled to look like a UITextField.
/// Keyboard extensions cannot use real UITextFields for internal input
/// because they steal firstResponder from the host app's textDocumentProxy.
/// Instead, this label receives characters from KeyboardView via manual methods.
private class FakeTextField: UIView {

    private let textLabel = UILabel()
    private let placeholderLabel = UILabel()
    private let cursor = UIView()
    private var cursorTimer: Timer?
    var onActiveStateChanged: (() -> Void)?
    var onTextChanged: (() -> Void)?

    /// The placeholder text shown when empty.
    var placeholder: String = "" {
        didSet { placeholderLabel.text = placeholder }
    }

    /// The current text content.
    var text: String = "" {
        didSet {
            // Every assignment is a revision, including identical text and edit/undo.
            onTextChanged?()
            textLabel.text = text
            placeholderLabel.isHidden = !text.isEmpty
            accessibilityValue = text.isEmpty ? placeholder : text
        }
    }

    /// Whether this field is "active" (receiving key input).
    var isActive: Bool = false {
        didSet {
            if oldValue != isActive { onActiveStateChanged?() }
            cursor.isHidden = !isActive
            if isActive {
                layer.borderColor = UIColor.systemBlue.cgColor
                startCursorBlink()
                accessibilityTraits = [.staticText, .selected]
            } else {
                layer.borderColor = UIColor.systemGray4.cgColor
                stopCursorBlink()
                accessibilityTraits = .staticText
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = UIColor.systemGray5
        layer.cornerRadius = 6
        layer.borderWidth = 1.5
        layer.borderColor = UIColor.systemGray4.cgColor
        clipsToBounds = true

        // Accessibility: behave like a text field
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = "Secret message input"
        accessibilityHint = "Tap to start typing your encrypted message"

        // Placeholder
        placeholderLabel.text = "Type your secret message here"
        placeholderLabel.font = .systemFont(ofSize: 13)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)

        // Text
        textLabel.font = .systemFont(ofSize: 13)
        textLabel.textColor = .label
        textLabel.lineBreakMode = .byTruncatingHead
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.isAccessibilityElement = false
        addSubview(textLabel)

        // Cursor (blinking bar)
        cursor.backgroundColor = .systemBlue
        cursor.isHidden = true
        cursor.translatesAutoresizingMaskIntoConstraints = false
        cursor.isAccessibilityElement = false
        addSubview(cursor)

        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            textLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            textLabel.trailingAnchor.constraint(equalTo: cursor.leadingAnchor, constant: -1),

            cursor.widthAnchor.constraint(equalToConstant: 2),
            cursor.heightAnchor.constraint(equalToConstant: 16),
            cursor.centerYAnchor.constraint(equalTo: centerYAnchor),
            cursor.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])

        // Move cursor next to text
        textLabel.setContentHuggingPriority(.required, for: .horizontal)
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func insertCharacter(_ ch: String) {
        text += ch
    }

    func deleteLastCharacter() {
        guard !text.isEmpty else { return }
        text = String(text.dropLast())
    }

    private func startCursorBlink() {
        stopCursorBlink()
        cursor.alpha = 1
        cursorTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.cursor.alpha = self.cursor.alpha == 1 ? 0 : 1
        }
    }

    private func stopCursorBlink() {
        cursorTimer?.invalidate()
        cursorTimer = nil
        cursor.alpha = 0
    }
}

// ---------------------------------------------------------------------------
// MARK: - E2EEStripView
// ---------------------------------------------------------------------------

/// E2EE control strip — mirrors the Android layout exactly:
///
///   "No contact chosen"
///   [Type your secret message here          ]
///   [Chat]  [Lock]  [Envelope+Lock]  [Person]  [?]
///
/// Views:
///   0 - Main     : info + input field + 5 icon buttons
///   1 - AddContact: name fields + add/cancel
///   2 - ContactList: scrollable contacts with select/delete/verify
///   3 - Messages : chat history
///   4 - Help     : Q&A
///   5 - Verify   : fingerprint
class E2EEStripView: UIView {

    weak var delegate: E2EEStripDelegate?

    typealias Submit = @MainActor (SignalRequest, @escaping SignalCompletion) -> Void
    typealias Schedule = @MainActor (@escaping @MainActor () -> Void) -> Void

    private var submit: Submit = { SignalProtocolService.shared.submit($0, completion: $1) }
    private var clipboard = KeyboardClipboard.system
    private var schedule: Schedule = { action in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: action)
    }
    private(set) var snapshot: SignalSnapshot?
    private var revision = UUID()
    private var pendingOperation: Operation?

    /// A completion receipt, not a second admission gate. The original controller stays weak.
    @MainActor
    private final class Operation {
        let ticket: KeyboardDeliveryGate.Ticket
        let revision: UUID
        let destination: KeyboardDeliveryContext
        let clipboardCount: Int?
        weak var owner: E2EEStripDelegate?
        private var completed = false

        init(ticket: KeyboardDeliveryGate.Ticket, revision: UUID,
             destination: KeyboardDeliveryContext, clipboardCount: Int?, owner: E2EEStripDelegate) {
            self.ticket = ticket
            self.revision = revision
            self.destination = destination
            self.clipboardCount = clipboardCount
            self.owner = owner
        }

        func claimCompletion() -> Bool {
            guard !completed else { return false }
            completed = true
            return true
        }
    }

    // -----------------------------------------------------------------------
    // State
    // -----------------------------------------------------------------------

    private enum ViewMode: Int { case main, addContact, contactList, messages, help, verify }
    private var currentMode: ViewMode = .main {
        didSet { invalidateContext() }
    }
    private var chosenContact: Contact? {
        didSet {
            invalidateContext()
            if oldValue != chosenContact { clearContactDetails() }
        }
    }
    private var currentEncodingMode: EncodingMode = .raw {
        didSet { invalidateContext() }
    }
    private var pendingEnvelope: MessageEnvelope? {
        didSet { invalidateContext() }
    }

    // -----------------------------------------------------------------------
    // 6 container views
    // -----------------------------------------------------------------------

    private let mainContainer       = UIView()
    private let addContactContainer = UIView()
    private let contactListContainer = UIView()
    private let messagesContainer   = UIView()
    private let helpContainer       = UIView()
    private let verifyContainer     = UIView()

    private var allContainers: [UIView] {
        [mainContainer, addContactContainer, contactListContainer,
         messagesContainer, helpContainer, verifyContainer]
    }

    // -----------------------------------------------------------------------
    // View 0 - Main (Android-like layout)
    // -----------------------------------------------------------------------

    private let infoLabel   = UILabel()
    private let inputField  = FakeTextField()

    // 5 icon buttons matching Android order:
    // [Chat/Messages] [Lock/Decrypt] [Envelope+Lock/Encrypt] [Person/Contacts] [?/Help]
    private let chatIconBtn     = UIButton(type: .system)   // 1 - message history
    private let lockIconBtn     = UIButton(type: .system)   // 2 - lock (decrypt clipboard / process invite)
    private let encryptIconBtn  = UIButton(type: .system)   // 3 - envelope+lock (encrypt typed msg)
    private let contactIconBtn  = UIButton(type: .system)   // 4 - person (contacts)
    private let helpIconBtn     = UIButton(type: .system)   // 5 - ? (help)

    // Paste button next to input field (reads clipboard immediately)
    private let pasteBtn        = UIButton(type: .system)

    // Hidden toggle for encoding mode (long press on encrypt icon)
    private var encodingLabel = UILabel()

    // -----------------------------------------------------------------------
    // View 1 - Add Contact
    // -----------------------------------------------------------------------

    private let addContactInfoLabel     = UILabel()
    private let firstNameField          = FakeTextField()
    private let lastNameField           = FakeTextField()
    private let addContactAddButton     = UIButton(type: .system)
    private let addContactCancelButton  = UIButton(type: .system)

    // -----------------------------------------------------------------------
    // View 2 - Contact List
    // -----------------------------------------------------------------------

    private let contactListInfoLabel  = UILabel()
    private let contactTableView      = UITableView()
    private let contactListBackButton = UIButton(type: .system)
    private let contactListInviteBtn  = UIButton(type: .system)

    // -----------------------------------------------------------------------
    // View 3 - Messages
    // -----------------------------------------------------------------------

    private let messagesInfoLabel    = UILabel()
    private let messagesTableView    = UITableView()
    private let messagesBackButton   = UIButton(type: .system)
    private let messagesDeleteButton = UIButton(type: .system)

    // -----------------------------------------------------------------------
    // View 4 - Help
    // -----------------------------------------------------------------------

    private let helpInfoLabel  = UILabel()
    private let helpTextView   = UITextView()
    private let helpBackButton = UIButton(type: .system)

    // -----------------------------------------------------------------------
    // View 5 - Verify
    // -----------------------------------------------------------------------

    private let verifyInfoLabel    = UILabel()
    private var codeLabels: [UILabel] = []
    private let verifyBackButton   = UIButton(type: .system)
    private let verifyConfirmButton = UIButton(type: .system)

    // -----------------------------------------------------------------------
    // Table data
    // -----------------------------------------------------------------------

    private var contactListData: [Contact] = []
    private var messagesData: [StorageMessage] = []

    // -----------------------------------------------------------------------
    // MARK: - Init
    // -----------------------------------------------------------------------

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildUI()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        buildUI()
    }

    convenience init(frame: CGRect, submit: @escaping Submit,
                     clipboard: KeyboardClipboard, schedule: @escaping Schedule) {
        self.init(frame: frame)
        self.submit = submit
        self.clipboard = clipboard
        self.schedule = schedule
    }

    private func buildUI() {
        backgroundColor = UIColor.secondarySystemBackground
        clipsToBounds = true

        // Accessibility: this is a container, not a single element
        isAccessibilityElement = false
        shouldGroupAccessibilityChildren = true
        accessibilityLabel = "SecureChat Controls"

        for c in allContainers {
            c.translatesAutoresizingMaskIntoConstraints = false
            c.isAccessibilityElement = false
            c.shouldGroupAccessibilityChildren = true
            addSubview(c)
            NSLayoutConstraint.activate([
                c.topAnchor.constraint(equalTo: topAnchor),
                c.leadingAnchor.constraint(equalTo: leadingAnchor),
                c.trailingAnchor.constraint(equalTo: trailingAnchor),
                c.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        buildMainView()
        buildAddContactView()
        buildContactListView()
        buildMessagesView()
        buildHelpView()
        buildVerifyView()
        for field in [inputField, firstNameField, lastNameField] {
            field.onActiveStateChanged = { [weak self] in
                self?.revision = UUID()
                self?.delegate?.inputDestinationDidChange()
            }
            field.onTextChanged = { [weak self] in
                self?.invalidateContext()
            }
        }
        showView(.main)
    }

    // ===========================  VIEW 0 - MAIN  ===========================

    private func buildMainView() {
        // Info label
        infoLabel.font = .systemFont(ofSize: 12, weight: .medium)
        infoLabel.textColor = .secondaryLabel
        infoLabel.text = "No contact chosen"
        infoLabel.textAlignment = .center
        infoLabel.isAccessibilityElement = true
        infoLabel.accessibilityLabel = "Status"
        infoLabel.accessibilityValue = "No contact chosen"
        infoLabel.accessibilityTraits = .staticText

        // Input field "Type your secret message here"
        // Uses FakeTextField (a UILabel) instead of UITextField because
        // keyboard extensions cannot host real text fields (steals firstResponder).
        let inputTap = UITapGestureRecognizer(target: self, action: #selector(inputFieldTapped))
        inputField.addGestureRecognizer(inputTap)
        inputField.isUserInteractionEnabled = true

        // Paste button — reads clipboard IMMEDIATELY into the input field
        // Solves the problem where apps with Face ID lock (e.g. WhatsApp) clear the
        // clipboard when switching away. User taps Paste right after switching to keyboard.
        let pasteConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        pasteBtn.setImage(UIImage(systemName: "doc.on.clipboard", withConfiguration: pasteConfig), for: .normal)
        pasteBtn.tintColor = .systemBlue
        pasteBtn.addTarget(self, action: #selector(pasteTapped), for: .touchUpInside)
        pasteBtn.accessibilityLabel = "Paste from clipboard"
        pasteBtn.accessibilityHint = "Paste clipboard content into the input field. Use this if Lock cannot read the clipboard."
        pasteBtn.setContentHuggingPriority(.required, for: .horizontal)
        pasteBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        // 5 icon buttons (matching Android)
        let iconSize: CGFloat = 22
        let iconConfig = UIImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)

        // 1 - Chat history (speech bubble)
        chatIconBtn.setImage(UIImage(systemName: "message.fill", withConfiguration: iconConfig), for: .normal)
        chatIconBtn.tintColor = .systemGray
        chatIconBtn.addTarget(self, action: #selector(chatTapped), for: .touchUpInside)
        chatIconBtn.accessibilityLabel = "Messages"
        chatIconBtn.accessibilityHint = "View message history with selected contact"

        // 2 - Lock (decrypt / process invite from clipboard)
        lockIconBtn.setImage(UIImage(systemName: "lock.fill", withConfiguration: iconConfig), for: .normal)
        lockIconBtn.tintColor = .systemGray
        lockIconBtn.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
        lockIconBtn.accessibilityLabel = "Decrypt"
        lockIconBtn.accessibilityHint = "Decrypt message or process invite from clipboard"

        // 3 - Envelope+Lock (encrypt typed message)
        encryptIconBtn.setImage(UIImage(systemName: "envelope.badge.shield.half.filled.fill", withConfiguration: iconConfig), for: .normal)
        encryptIconBtn.tintColor = .systemGray
        encryptIconBtn.addTarget(self, action: #selector(encryptTapped), for: .touchUpInside)
        encryptIconBtn.accessibilityLabel = "Encrypt"
        encryptIconBtn.accessibilityHint = "Encrypt typed message and paste into chat. Long press to change encoding mode"
        // Long press to toggle encoding
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(encodingLongPress(_:)))
        lp.minimumPressDuration = 0.5
        encryptIconBtn.addGestureRecognizer(lp)

        // 4 - Person (contacts)
        contactIconBtn.setImage(UIImage(systemName: "person.fill", withConfiguration: iconConfig), for: .normal)
        contactIconBtn.tintColor = .systemGray
        contactIconBtn.addTarget(self, action: #selector(contactsTapped), for: .touchUpInside)
        contactIconBtn.accessibilityLabel = "Contacts"
        contactIconBtn.accessibilityHint = "Manage contacts, send invitations"

        // 5 - Help
        helpIconBtn.setImage(UIImage(systemName: "questionmark.circle.fill", withConfiguration: iconConfig), for: .normal)
        helpIconBtn.tintColor = .systemGray
        helpIconBtn.addTarget(self, action: #selector(helpTapped), for: .touchUpInside)
        helpIconBtn.accessibilityLabel = "Help"
        helpIconBtn.accessibilityHint = "View instructions and information"

        // Small encoding mode indicator
        encodingLabel.font = .systemFont(ofSize: 8, weight: .bold)
        encodingLabel.textColor = .tertiaryLabel
        encodingLabel.text = "RAW"
        encodingLabel.textAlignment = .center
        encodingLabel.isAccessibilityElement = true
        encodingLabel.accessibilityLabel = "Encoding mode"
        encodingLabel.accessibilityValue = "RAW"

        // Layout: icon buttons row -- use fillEqually for reliable hit-testing
        let iconStack = UIStackView(arrangedSubviews: [chatIconBtn, lockIconBtn, encryptIconBtn, contactIconBtn, helpIconBtn])
        iconStack.axis = .horizontal
        iconStack.distribution = .fillEqually
        iconStack.alignment = .fill
        iconStack.spacing = 4

        // Input row: [input field] [paste button]
        let inputRow = UIStackView(arrangedSubviews: [inputField, pasteBtn])
        inputRow.axis = .horizontal
        inputRow.spacing = 6
        inputRow.alignment = .center

        // VStack: info, inputRow, icons, encoding label
        let vStack = UIStackView(arrangedSubviews: [infoLabel, inputRow, iconStack, encodingLabel])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false

        mainContainer.addSubview(vStack)
        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: mainContainer.topAnchor, constant: 4),
            vStack.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 10),
            vStack.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -10),
            vStack.bottomAnchor.constraint(lessThanOrEqualTo: mainContainer.bottomAnchor, constant: -2),
            inputField.heightAnchor.constraint(equalToConstant: 30),
            pasteBtn.widthAnchor.constraint(equalToConstant: 32),
            iconStack.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    // ========================  VIEW 1 - ADD CONTACT  ========================

    /// Which add-contact field is active (nil = none, routes keys to host app)
    private enum ActiveContactField { case firstName, lastName }
    private var activeContactField: ActiveContactField?

    private func buildAddContactView() {
        addContactInfoLabel.font = .systemFont(ofSize: 11, weight: .medium)
        addContactInfoLabel.textColor = .secondaryLabel
        addContactInfoLabel.text = "Add contact - tap a field to type"

        firstNameField.placeholder = "First name (required)"
        firstNameField.accessibilityLabel = "First name"
        firstNameField.accessibilityHint = "Required. Tap to type contact first name"
        let fnTap = UITapGestureRecognizer(target: self, action: #selector(firstNameFieldTapped))
        firstNameField.addGestureRecognizer(fnTap)
        firstNameField.isUserInteractionEnabled = true

        lastNameField.placeholder = "Last name (optional)"
        lastNameField.accessibilityLabel = "Last name"
        lastNameField.accessibilityHint = "Optional. Tap to type contact last name"
        let lnTap = UITapGestureRecognizer(target: self, action: #selector(lastNameFieldTapped))
        lastNameField.addGestureRecognizer(lnTap)
        lastNameField.isUserInteractionEnabled = true

        configBtn(addContactAddButton,    title: "Add",    size: 13, weight: .semibold, action: #selector(addContactConfirmTapped))
        configBtn(addContactCancelButton, title: "Cancel", size: 13, weight: .medium,   action: #selector(addContactCancelTapped))

        let row = hStack([firstNameField, lastNameField, addContactAddButton, addContactCancelButton], spacing: 6)
        firstNameField.heightAnchor.constraint(equalToConstant: 30).isActive = true
        lastNameField.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let vStack = UIStackView(arrangedSubviews: [addContactInfoLabel, row])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false
        addContactContainer.addSubview(vStack)
        pinFill(vStack, in: addContactContainer, h: 6, v: 4)
    }

    @objc private func firstNameFieldTapped() {
        activeContactField = .firstName
        firstNameField.isActive = true
        lastNameField.isActive = false
        deactivateSecretInput()
    }

    @objc private func lastNameFieldTapped() {
        activeContactField = .lastName
        firstNameField.isActive = false
        lastNameField.isActive = true
        deactivateSecretInput()
    }

    private func deactivateContactFields() {
        activeContactField = nil
        firstNameField.isActive = false
        lastNameField.isActive = false
    }

    // ======================  VIEW 2 - CONTACT LIST  =========================

    private func buildContactListView() {
        contactListInfoLabel.font = .systemFont(ofSize: 11, weight: .medium)
        contactListInfoLabel.textColor = .secondaryLabel
        contactListInfoLabel.text = "Choose your chat partner"

        contactTableView.register(ContactCell.self, forCellReuseIdentifier: ContactCell.reuseId)
        contactTableView.dataSource = self
        contactTableView.delegate   = self
        contactTableView.rowHeight  = 36
        contactTableView.separatorInset = .zero
        contactTableView.backgroundColor = .clear

        configBtn(contactListBackButton, title: "Back",   size: 13, weight: .medium,   action: #selector(contactListBackTapped))
        contactListBackButton.accessibilityLabel = "Back"
        contactListBackButton.accessibilityHint = "Return to main view"
        configBtn(contactListInviteBtn,  title: "Invite", size: 13, weight: .semibold, action: #selector(contactListInviteTapped))
        contactListInviteBtn.accessibilityLabel = "Send Invite"
        contactListInviteBtn.accessibilityHint = "Generate and send invitation to add you as a contact"

        let topRow = hStack([contactListInfoLabel, contactListBackButton, contactListInviteBtn], spacing: 8)
        let vStack = UIStackView(arrangedSubviews: [topRow, contactTableView])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false
        contactListContainer.addSubview(vStack)
        pinFill(vStack, in: contactListContainer, h: 6, v: 4)
    }

    // ========================  VIEW 3 - MESSAGES  ===========================

    private func buildMessagesView() {
        messagesInfoLabel.font = .systemFont(ofSize: 11, weight: .medium)
        messagesInfoLabel.textColor = .secondaryLabel
        messagesInfoLabel.text = "Messages"

        messagesTableView.register(MessageCell.self, forCellReuseIdentifier: MessageCell.reuseId)
        messagesTableView.dataSource = self
        messagesTableView.delegate   = self
        messagesTableView.rowHeight  = UITableView.automaticDimension
        messagesTableView.estimatedRowHeight = 30
        messagesTableView.separatorStyle = .none
        messagesTableView.backgroundColor = .clear

        configBtn(messagesBackButton,   title: "Back",   size: 13, weight: .medium, action: #selector(messagesBackTapped))
        messagesBackButton.accessibilityLabel = "Back"
        messagesBackButton.accessibilityHint = "Return to main view"
        configBtn(messagesDeleteButton, title: "Delete All", size: 13, weight: .medium, action: #selector(messagesDeleteTapped))
        messagesDeleteButton.setTitleColor(.systemRed, for: .normal)
        messagesDeleteButton.accessibilityLabel = "Delete All"
        messagesDeleteButton.accessibilityHint = "Delete all messages with this contact"

        let topRow = hStack([messagesInfoLabel, messagesDeleteButton, messagesBackButton], spacing: 8)
        let vStack = UIStackView(arrangedSubviews: [topRow, messagesTableView])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false
        messagesContainer.addSubview(vStack)
        pinFill(vStack, in: messagesContainer, h: 6, v: 4)
    }

    // ============================  VIEW 4 - HELP  ===========================

    private func buildHelpView() {
        helpInfoLabel.font = .systemFont(ofSize: 11, weight: .bold)
        helpInfoLabel.text = "Q&A"

        helpTextView.font = .systemFont(ofSize: 11)
        helpTextView.isEditable = false
        helpTextView.isScrollEnabled = true
        helpTextView.backgroundColor = .clear
        helpTextView.text = """
What is SecureChat Keyboard?
A keyboard that encrypts your messages locally using Signal Protocol (X3DH + Double Ratchet) with post-quantum Kyber-1024 (PQXDH). It works inside any messaging app (WhatsApp, Telegram, iMessage, etc.) and NEVER connects to the internet. All encryption happens on your device.

--- THE 5 ICONS ---

1. Chat bubble = Message history with selected contact
2. Lock = Smart decrypt (reads clipboard, detects invites or encrypted messages)
3. Envelope+Lock = Encrypt your typed message and paste it into the chat
4. Person = Contacts list (select, add, delete, verify, invite)
5. ? = This help screen

--- HOW TO ADD A CONTACT ---

Method A - You invite someone:
1. Tap the Person icon to open Contacts.
2. Tap "Invite" -- an invite text is copied to your clipboard.
3. Paste the invite into any messenger and send it to your contact.
4. Your contact must also have SecureChat Keyboard installed.
5. Your contact copies your invite, then taps the Lock icon.
6. They will be prompted to enter your name and tap "Add".
7. Done! You are now connected.

Method B - Someone invites you:
1. Copy the invite text that someone sent you.
2. Tap the Lock icon -- it will detect the invite automatically.
3. Enter the contact's name and tap "Add".
4. Done! The session is established.

--- HOW TO SELECT A CONTACT ---

1. Tap the Person icon to open Contacts.
2. Tap on a contact name to select them.
3. The info label at the top will show the selected contact's name.
4. You can now encrypt/decrypt messages with that contact.

--- HOW TO ENCRYPT A MESSAGE ---

1. Select a contact first (Person icon).
2. Type your secret message in the "Type your secret message here" field.
3. Tap the Envelope+Lock icon.
4. The encrypted text is automatically pasted into the active chat.
5. Send it normally through your messenger.

--- HOW TO DECRYPT A MESSAGE ---

1. Copy the encrypted message you received.
2. Tap the Lock icon.
3. The keyboard reads the clipboard, decrypts the message, and saves it to the chat history.
4. Tap the Chat bubble icon to see the decrypted conversation.

--- HOW TO VERIFY A CONTACT ---

1. Open Contacts (Person icon).
2. Tap "Verify" next to the contact's name.
3. A 12-block numeric code will appear.
4. Compare these numbers with your contact's device (in person or via video call).
5. If they match, tap "Verified" to confirm.

--- HOW TO DELETE MESSAGES ---

1. Tap the Chat bubble icon to open message history.
2. Tap "Delete All" (in red) to erase all messages with the selected contact.

--- HOW TO DELETE A CONTACT ---

1. Open Contacts (Person icon).
2. Swipe left on the contact name, or tap "Delete" next to their name.
3. This removes the contact and all associated encryption keys.

--- ENCODING MODES ---

Long-press the Envelope+Lock icon to cycle encoding:
- RAW: Standard encrypted output
- FAIRY: Disguises encrypted text as a fairy tale story
- B64: Base64 encoded output

--- IMPORTANT NOTES ---

- Both users must have SecureChat Keyboard installed.
- The keyboard never connects to the internet.
- All keys are stored in the iOS Keychain (Secure Enclave).
- Keys rotate automatically every 2 days.
- Full Access must be enabled for clipboard access.
- Lock leaves the clipboard unchanged to avoid erasing something newly copied. Its contents remain until you replace or clear them.

v4.0.0
"""

        configBtn(helpBackButton, title: "Back", size: 13, weight: .medium, action: #selector(helpBackTapped))

        let topRow = hStack([helpInfoLabel, helpBackButton], spacing: 8)
        let vStack = UIStackView(arrangedSubviews: [topRow, helpTextView])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false
        helpContainer.addSubview(vStack)
        pinFill(vStack, in: helpContainer, h: 6, v: 4)
    }

    // ===========================  VIEW 5 - VERIFY  ==========================

    private func buildVerifyView() {
        verifyInfoLabel.font = .systemFont(ofSize: 10, weight: .medium)
        verifyInfoLabel.textColor = .secondaryLabel
        verifyInfoLabel.numberOfLines = 2
        verifyInfoLabel.text = "Compare these numbers with your contact's device"

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 4
        grid.distribution = .fillEqually

        for _ in 0..<3 {
            var rowLabels: [UILabel] = []
            for _ in 0..<4 {
                let lbl = UILabel()
                lbl.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
                lbl.textAlignment = .center
                lbl.text = "00000"
                codeLabels.append(lbl)
                rowLabels.append(lbl)
            }
            let row = UIStackView(arrangedSubviews: rowLabels)
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            grid.addArrangedSubview(row)
        }

        configBtn(verifyBackButton,    title: "Back",   size: 13, weight: .medium,   action: #selector(verifyBackTapped))
        configBtn(verifyConfirmButton, title: "Verify", size: 13, weight: .semibold, action: #selector(verifyConfirmTapped))
        verifyConfirmButton.setTitleColor(.systemGreen, for: .normal)

        let topRow = hStack([verifyInfoLabel, verifyBackButton, verifyConfirmButton], spacing: 6)
        let vStack = UIStackView(arrangedSubviews: [topRow, grid])
        vStack.axis = .vertical
        vStack.spacing = 4
        vStack.translatesAutoresizingMaskIntoConstraints = false
        verifyContainer.addSubview(vStack)
        pinFill(vStack, in: verifyContainer, h: 6, v: 4)
    }

    // -----------------------------------------------------------------------
    // MARK: - View switching
    // -----------------------------------------------------------------------

    private func showView(_ mode: ViewMode, deactivateInput: Bool = true) {
        if deactivateInput { deactivateAllInput() }
        currentMode = mode
        let idx = mode.rawValue
        for (i, c) in allContainers.enumerated() { c.isHidden = (i != idx) }
        let needsExpand = (mode != .main)
        delegate?.requestHeightChange(expanded: needsExpand)
        // Accessibility: announce the view change
        let viewNames: [ViewMode: String] = [
            .main: "Main view",
            .addContact: "Add contact",
            .contactList: "Contact list",
            .messages: "Message history",
            .help: "Help",
            .verify: "Verify contact",
        ]
        if let name = viewNames[mode] {
            UIAccessibility.post(notification: .screenChanged, argument: name)
        }
    }

    // -----------------------------------------------------------------------
    // MARK: - Internal Input Routing (receives keys from KeyboardView)
    // -----------------------------------------------------------------------

    /// Whether any internal field is currently active (receiving key presses).
    /// When true, KeyboardViewController should route keys here instead of textDocumentProxy.
    var isInternalInputActive: Bool {
        return inputField.isActive || activeContactField != nil
    }

    /// Tap on the secret message field toggles it.
    @objc private func inputFieldTapped() {
        let wasActive = inputField.isActive
        deactivateContactFields()
        inputField.isActive = !wasActive
    }

    /// Called by KeyboardViewController when a key is pressed and internal input is active.
    func secretInsertText(_ text: String) {
        if inputField.isActive {
            inputField.insertCharacter(text)
        } else if let field = activeContactField {
            switch field {
            case .firstName: firstNameField.insertCharacter(text)
            case .lastName:  lastNameField.insertCharacter(text)
            }
        }
    }

    /// Called by KeyboardViewController when delete is pressed and internal input is active.
    func secretDeleteBackward() {
        if inputField.isActive {
            inputField.deleteLastCharacter()
        } else if let field = activeContactField {
            switch field {
            case .firstName: firstNameField.deleteLastCharacter()
            case .lastName:  lastNameField.deleteLastCharacter()
            }
        }
    }

    /// Deactivate the secret message input field.
    func deactivateSecretInput() {
        inputField.isActive = false
    }

    /// Deactivate ALL internal input fields.
    func deactivateAllInput() {
        inputField.isActive = false
        deactivateContactFields()
    }

    // -----------------------------------------------------------------------
    // MARK: - View 0 Actions (Main) — Android-like flows
    // -----------------------------------------------------------------------

    private func invalidateContext() {
        revision = UUID()
        delegate?.contextDidChange()
    }

    private func contactID(_ contact: Contact) -> SignalContactID {
        SignalContactID(addressName: contact.signalProtocolAddressName, deviceId: contact.deviceId)
    }

    private func startOperation(deactivateInput: Bool, usesClipboard: Bool = false) -> Operation? {
        guard pendingOperation == nil, let owner = delegate, owner.canBeginOperation else { return nil }
        if deactivateInput { deactivateAllInput() }
        guard let ticket = owner.beginOperation() else { return nil }
        guard let destination = owner.deliveryContext() else {
            _ = owner.finishOperation(ticket, inserting: nil)
            return nil
        }
        revision = UUID()
        let capturedRevision = revision
        let count = usesClipboard ? clipboard.changeCount() : nil
        let operation = Operation(ticket: ticket, revision: capturedRevision,
                                  destination: destination, clipboardCount: count, owner: owner)
        pendingOperation = operation
        return operation
    }

    private func clipboardIsCurrent(_ operation: Operation) -> Bool {
        guard let count = operation.clipboardCount else { return true }
        return clipboard.changeCount() == count
    }

    private func postDeliveryIsCurrent(_ operation: Operation, revision expected: UUID) -> Bool {
        clipboardIsCurrent(operation) && revision == expected
            && operation.owner?.isDeliveryContextCurrent(operation.destination) == true
    }

    private func abort(_ operation: Operation) {
        guard operation.claimCompletion() else { return }
        _ = operation.owner?.finishOperation(operation.ticket, inserting: nil)
        if pendingOperation === operation { pendingOperation = nil }
    }

    private func send(_ request: SignalRequest, operation: Operation) {
        guard clipboardIsCurrent(operation), revision == operation.revision,
              operation.owner?.isOperationCurrent(operation.ticket) == true else {
            invalidateContext()
            abort(operation)
            return
        }
        submit(request) { [weak self] reply in
            guard operation.claimCompletion() else { return }
            guard let self else {
                _ = operation.owner?.finishOperation(operation.ticket, inserting: nil)
                return
            }
            self.complete(request, reply: reply, operation: operation)
        }
    }

    private func complete(_ request: SignalRequest, reply: SignalReply, operation: Operation) {
        // The service delivers FIFO on main. Cache exactly once even when delivery became stale.
        snapshot = reply.snapshot
        var preservingStatus = false
        var failureFeedback: (mode: ViewMode, message: String)?
        defer {
            reconcileSnapshot(preservingStatus: preservingStatus)
            if let feedback = failureFeedback, currentMode == feedback.mode,
               operation.owner?.isDeliveryContextCurrent(operation.destination) == true {
                flashOperationError(feedback.message)
            }
            if pendingOperation === operation { pendingOperation = nil }
        }
        if !clipboardIsCurrent(operation) { invalidateContext() }
        let encoded: String?
        if case .success(.encoded(let text)) = reply.result { encoded = text } else { encoded = nil }
        guard operation.owner?.finishOperation(operation.ticket, inserting: encoded) == true,
              postDeliveryIsCurrent(operation, revision: operation.revision) else { return }
        switch reply.result {
        case .failure(let error):
            // Only accepted failures reach here. Reconcile sensitive data before showing feedback.
            failureFeedback = (currentMode, error.localizedDescription)
        case .success(.encoded(let text)):
            // Mark our write BEFORE entering a possibly reentrant setter; never adopt its new context.
            let writeRevision = UUID()
            revision = writeRevision
            delegate?.contextDidChange()
            guard postDeliveryIsCurrent(operation, revision: writeRevision) else { return }
            clipboard.write(text)
            // changeCount is published at event-loop boundaries, not an atomic compare-and-write.
            // If even our own write is already visible in count, conservatively retain the draft.
            guard postDeliveryIsCurrent(operation, revision: writeRevision) else { return }
            preservingStatus = true
            flashInfo("Encrypted & copied")
            guard postDeliveryIsCurrent(operation, revision: writeRevision) else { return }
            if case .encrypt = request { inputField.text = "" }
            if case .invite = request { showView(.main, deactivateInput: false) }
        case .success(let response):
            switch response {
            case .ownMessage, .sessionUpdated: preservingStatus = true
            default: break
            }
            apply(response, for: request)
        }
    }

    private func apply(_ response: SignalResponse, for request: SignalRequest) {
        switch response {
        case .done:
            if case .verifyContact = request { showView(.contactList, deactivateInput: false) }
        case .ownMessage:
            flashInfo("Own message (you sent this)")
        case .inviteToAccept(let envelope):
            showAddContact(envelope: envelope)
        case .sessionUpdated(let contact):
            flashInfo("Session with \(contact.displayName) updated")
        case .decrypted(let contact, _, let messages):
            chosenContact = contact
            displayMessages(messages, for: contact)
            showView(.messages, deactivateInput: false)
        case .contactAccepted(let contact, let plaintext, let messages):
            chosenContact = contact
            pendingEnvelope = nil
            firstNameField.text = ""
            lastNameField.text = ""
            if plaintext != nil {
                displayMessages(messages, for: contact)
                showView(.messages, deactivateInput: false)
            } else {
                showView(.main, deactivateInput: false)
            }
        case .messages(let contact, let items):
            displayMessages(items, for: contact)
            showView(.messages, deactivateInput: false)
        case .fingerprint(let contact, let groups):
            chosenContact = contact
            verifyInfoLabel.text = "Compare with \(contact.displayName)'s device"
            for (index, label) in codeLabels.enumerated() {
                label.text = index < groups.count ? groups[index] : "-----"
            }
            showView(.verify, deactivateInput: false)
        case .encoded:
            break // Host delivery is handled before any local context mutation.
        }
    }

    private func clearContactDetails() {
        messagesData = []
        messagesTableView.reloadData()
        messagesInfoLabel.text = "Messages"
        verifyInfoLabel.text = "Verification unavailable"
        for label in codeLabels { label.text = "-----" }
    }

    private func reconcileSnapshot(preservingStatus: Bool) {
        contactListData = snapshot?.isInitialized == true ? snapshot?.contacts ?? [] : []
        contactTableView.reloadData()
        if let current = chosenContact {
            let updated = contactListData.first { contactID($0) == contactID(current) }
            // Contact.== intentionally ignores name/verification metadata.
            if updated == nil || updated?.firstName != current.firstName
                || updated?.lastName != current.lastName || updated?.verified != current.verified {
                chosenContact = updated
            }
        }
        if snapshot?.isInitialized != true {
            clearContactDetails()
        } else if let contact = chosenContact {
            if currentMode == .messages { messagesInfoLabel.text = "Chat: \(contact.displayName)" }
            if currentMode == .verify { verifyInfoLabel.text = "Compare with \(contact.displayName)'s device" }
        }
        if !preservingStatus { updateInfoForChosenContact() }
    }

    func reloadAccount() {
        guard let operation = startOperation(deactivateInput: false) else { return }
        send(.reload, operation: operation)
    }

    /// Icon 1 - Chat history
    @objc private func chatTapped() {
        guard chosenContact != nil else {
            flashInfo("Select a contact first")
            return
        }
        guard let operation = startOperation(deactivateInput: true) else { return }
        guard let contact = chosenContact else { abort(operation); return }
        send(.messages(contactID(contact)), operation: operation)
    }

    /// Paste button: reads clipboard IMMEDIATELY into the FakeTextField.
    /// Use this when apps with Face ID lock (WhatsApp, banking apps) clear the clipboard
    /// upon switching away. Tap Paste right after switching to the keyboard.
    @objc private func pasteTapped() {
        invalidateContext()
        let capturedRevision = revision
        let destination = delegate?.deliveryContext()
        let count = clipboard.changeCount()
        let text = clipboard.read()
        guard clipboard.changeCount() == count, revision == capturedRevision,
              let destination, delegate?.isDeliveryContextCurrent(destination) == true else { return }
        guard let clipText = text, !clipText.isEmpty else { flashInfo("Clipboard empty"); return }
        inputField.text = clipText
        inputField.isActive = false
        // Explicit Paste keeps its clearing action; asynchronous receive never clears the clipboard.
        if clipboard.changeCount() == count, delegate?.isDeliveryContextCurrent(destination) == true {
            invalidateContext()
            clipboard.write("")
        }
        flashInfo("Pasted \(clipText.count) chars - tap Lock to process")
    }

    /// Icon 2 - Lock: smart action from clipboard OR from internal field
    /// Priority: 1) clipboard  2) internal input field content
    /// - If has encrypted message from known contact -> decrypt + show in history
    /// - If has invite (PreKeyResponse) -> show add contact
    /// - If both empty -> flash info
    @objc private func lockTapped() {
        guard let operation = startOperation(deactivateInput: true, usesClipboard: true) else { return }
        let fallback = inputField.text
        flashInfo("Reading...")
        // Scheduling only; the delay is not proof of clipboard permission.
        schedule { [weak self] in
            guard let self else {
                if operation.claimCompletion() {
                    _ = operation.owner?.finishOperation(operation.ticket, inserting: nil)
                }
                return
            }
            guard self.clipboardIsCurrent(operation),
                  operation.owner?.isOperationCurrent(operation.ticket) == true else {
                self.invalidateContext()
                self.abort(operation)
                return
            }
            let text = self.clipboard.read()
            guard self.clipboardIsCurrent(operation),
                  operation.owner?.isOperationCurrent(operation.ticket) == true else {
                self.invalidateContext()
                self.abort(operation)
                return
            }
            let source = text.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            self.send(.receive(text: source), operation: operation)
        }
    }

    /// Icon 3 - Envelope+Lock: encrypt typed message
    @objc private func encryptTapped() {
        guard chosenContact != nil else {
            flashInfo("Select a contact first")
            return
        }
        guard !inputField.text.isEmpty else {
            flashInfo("Type a message first")
            return
        }
        guard let operation = startOperation(deactivateInput: true, usesClipboard: true) else { return }
        guard let contact = chosenContact else { abort(operation); return }
        send(.encrypt(text: inputField.text, to: contactID(contact), encoding: currentEncodingMode),
             operation: operation)
    }

    /// Long press on encrypt icon -> toggle encoding mode
    @objc private func encodingLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        if currentEncodingMode == .raw {
            currentEncodingMode = .fairyTale
        } else {
            currentEncodingMode = .raw
        }
        let modeName = currentEncodingMode == .raw ? "RAW" : "FAIRY TALE"
        encodingLabel.text = modeName
        encodingLabel.accessibilityValue = modeName
        flashInfo("Encoding: \(currentEncodingMode == .raw ? "RAW" : "Fairy Tale")")
    }

    /// Icon 4 - Contacts
    @objc private func contactsTapped() {
        reloadContactList()
        showView(.contactList)
    }

    /// Icon 5 - Help
    @objc private func helpTapped() {
        showView(.help)
    }

    // -----------------------------------------------------------------------
    // MARK: - View 1 Actions (Add Contact)
    // -----------------------------------------------------------------------

    private func showAddContact(envelope: MessageEnvelope) {
        pendingEnvelope = envelope
        firstNameField.text = ""
        lastNameField.text = ""
        addContactInfoLabel.text = "New contact detected — enter a name"
        showView(.addContact, deactivateInput: false)
    }

    @objc private func addContactConfirmTapped() {
        guard !firstNameField.text.trimmingCharacters(in: .whitespaces).isEmpty else {
            addContactInfoLabel.text = "First name is required"
            return
        }
        guard let operation = startOperation(deactivateInput: true) else { return }
        guard let envelope = pendingEnvelope else {
            abort(operation)
            return
        }
        send(.acceptInvite(envelope: envelope, firstName: firstNameField.text, lastName: lastNameField.text),
             operation: operation)
    }

    @objc private func addContactCancelTapped() {
        pendingEnvelope = nil
        showView(.main)
    }

    // -----------------------------------------------------------------------
    // MARK: - View 2 Actions (Contact List)
    // -----------------------------------------------------------------------

    private func reloadContactList() {
        contactListData = snapshot?.isInitialized == true ? snapshot?.contacts ?? [] : []
        contactTableView.reloadData()
    }

    @objc private func contactListBackTapped() { showView(.main) }

    @objc private func contactListInviteTapped() {
        sendInvite()
    }

    private func selectContact(_ contact: Contact) {
        chosenContact = contact
        updateInfoForChosenContact()
        showView(.main)
    }

    private func removeContact(_ contact: Contact) {
        guard let operation = startOperation(deactivateInput: true) else { return }
        send(.removeContact(contactID(contact)), operation: operation)
    }

    private func verifyContact(_ contact: Contact) {
        guard let operation = startOperation(deactivateInput: true) else { return }
        send(.fingerprint(contactID(contact)), operation: operation)
    }

    private func sendInvite() {
        guard let operation = startOperation(deactivateInput: true, usesClipboard: true) else { return }
        send(.invite(encoding: currentEncodingMode), operation: operation)
    }

    // -----------------------------------------------------------------------
    // MARK: - View 3 Actions (Messages)
    // -----------------------------------------------------------------------

    private func displayMessages(_ messages: [StorageMessage], for contact: Contact) {
        messagesData = messages
        messagesInfoLabel.text = "Chat: \(contact.displayName)"
        messagesTableView.reloadData()
        if !messagesData.isEmpty {
            let last = IndexPath(row: messagesData.count - 1, section: 0)
            messagesTableView.scrollToRow(at: last, at: .bottom, animated: false)
        }
    }

    @objc private func messagesBackTapped() { showView(.main) }

    @objc private func messagesDeleteTapped() {
        guard let operation = startOperation(deactivateInput: true) else { return }
        guard let contact = chosenContact else { abort(operation); return }
        send(.deleteMessages(contactID(contact)), operation: operation)
    }

    // -----------------------------------------------------------------------
    // MARK: - View 4 (Help) & View 5 (Verify) Actions
    // -----------------------------------------------------------------------

    @objc private func helpBackTapped() { showView(.main) }

    @objc private func verifyBackTapped() { showView(.contactList) }

    @objc private func verifyConfirmTapped() {
        guard let operation = startOperation(deactivateInput: true) else { return }
        guard let contact = chosenContact else { abort(operation); return }
        send(.verifyContact(contactID(contact)), operation: operation)
    }

    // -----------------------------------------------------------------------
    // MARK: - Helpers
    // -----------------------------------------------------------------------

    private func updateInfoForChosenContact() {
        if snapshot?.isInitialized == false {
            infoLabel.text = "Protocol unavailable"
            infoLabel.accessibilityValue = infoLabel.text
        } else if let c = chosenContact {
            let text = "Contact: \(c.displayName)" + (c.verified ? " [verified]" : "")
            infoLabel.text = text
            infoLabel.accessibilityValue = text
        } else {
            infoLabel.text = "No contact chosen"
            infoLabel.accessibilityValue = "No contact chosen"
        }
    }

    private func flashOperationError(_ message: String) {
        let label: UILabel
        switch currentMode {
        case .main: flashInfo(message); return
        case .addContact: label = addContactInfoLabel
        case .contactList: label = contactListInfoLabel
        case .messages: label = messagesInfoLabel
        case .help: label = helpInfoLabel
        case .verify: label = verifyInfoLabel
        }
        label.text = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func flashInfo(_ msg: String) {
        infoLabel.text = msg
        infoLabel.accessibilityValue = msg
        // Announce status changes to VoiceOver
        UIAccessibility.post(notification: .announcement, argument: msg)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self else { return }
            if self.infoLabel.text == msg { self.updateInfoForChosenContact() }
        }
    }

    // -----------------------------------------------------------------------
    // MARK: - Layout helpers
    // -----------------------------------------------------------------------

    private func configBtn(_ btn: UIButton, title: String, size: CGFloat, weight: UIFont.Weight, action: Selector) {
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: size, weight: weight)
        btn.addTarget(self, action: action, for: .touchUpInside)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func hStack(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .horizontal
        s.spacing = spacing
        s.alignment = .center
        return s
    }

    private func pinFill(_ child: UIView, in parent: UIView, h: CGFloat, v: CGFloat) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: v),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: h),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -h),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -v),
        ])
    }

    // -----------------------------------------------------------------------
    // MARK: - Public
    // -----------------------------------------------------------------------

    func setExpanded(_ expanded: Bool) {
        // Input field always visible in main view now (like Android)
    }
}

// ===========================================================================
// MARK: - UITableViewDataSource & Delegate
// ===========================================================================

extension E2EEStripView: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if tableView === contactTableView { return contactListData.count }
        if tableView === messagesTableView { return messagesData.count }
        return 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView === contactTableView {
            let cell = tableView.dequeueReusableCell(withIdentifier: ContactCell.reuseId, for: indexPath) as! ContactCell
            let contact = contactListData[indexPath.row]
            cell.configure(contact: contact,
                           onDelete: { [weak self] in self?.removeContact(contact) },
                           onVerify: { [weak self] in self?.verifyContact(contact) })
            return cell
        }
        if tableView === messagesTableView {
            let cell = tableView.dequeueReusableCell(withIdentifier: MessageCell.reuseId, for: indexPath) as! MessageCell
            let msg = messagesData[indexPath.row]
            let isOwn = (msg.senderUUID == snapshot?.accountName)
            cell.configure(message: msg, isOwn: isOwn)
            return cell
        }
        return UITableViewCell()
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if tableView === contactTableView {
            selectContact(contactListData[indexPath.row])
        }
    }
}

// ===========================================================================
// MARK: - ContactCell
// ===========================================================================

private class ContactCell: UITableViewCell {
    static let reuseId = "ContactCell"
    private let nameLabel = UILabel()
    private let verifiedLabel = UILabel()
    private let deleteBtn = UIButton(type: .system)
    private let verifyBtn = UIButton(type: .system)
    private var onDelete: (() -> Void)?
    private var onVerify: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        verifiedLabel.font = .systemFont(ofSize: 11)
        deleteBtn.setTitle("X", for: .normal)
        deleteBtn.setTitleColor(.systemRed, for: .normal)
        deleteBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        deleteBtn.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        verifyBtn.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        verifyBtn.addTarget(self, action: #selector(verifyTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [nameLabel, verifiedLabel, verifyBtn, deleteBtn])
        stack.axis = .horizontal; stack.spacing = 8; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(contact: Contact, onDelete: @escaping () -> Void, onVerify: @escaping () -> Void) {
        self.onDelete = onDelete; self.onVerify = onVerify
        nameLabel.text = contact.displayName
        if contact.verified {
            verifiedLabel.text = "Verified"; verifiedLabel.textColor = .systemGreen
            verifyBtn.setTitle("View", for: .normal)
        } else {
            verifiedLabel.text = "Unverified"; verifiedLabel.textColor = .systemRed
            verifyBtn.setTitle("Verify", for: .normal)
        }

        // Accessibility
        let status = contact.verified ? "verified" : "unverified"
        accessibilityLabel = "\(contact.displayName), \(status)"
        accessibilityHint = "Tap to select this contact"
        deleteBtn.accessibilityLabel = "Delete \(contact.displayName)"
        verifyBtn.accessibilityLabel = contact.verified ? "View verification for \(contact.displayName)" : "Verify \(contact.displayName)"
    }
    @objc private func deleteTapped()  { onDelete?() }
    @objc private func verifyTapped()  { onVerify?() }
}

// ===========================================================================
// MARK: - MessageCell
// ===========================================================================

private class MessageCell: UITableViewCell {
    static let reuseId = "MessageCell"
    private let bubble = UILabel()
    private let timeLabel = UILabel()
    private var leadingC: NSLayoutConstraint!
    private var trailingC: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear; selectionStyle = .none
        bubble.font = .systemFont(ofSize: 12)
        bubble.numberOfLines = 0
        bubble.layer.cornerRadius = 8
        bubble.layer.masksToBounds = true
        bubble.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = .systemFont(ofSize: 9)
        timeLabel.textColor = .tertiaryLabel
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bubble)
        contentView.addSubview(timeLabel)

        leadingC  = bubble.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8)
        trailingC = bubble.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.75),
            timeLabel.topAnchor.constraint(equalTo: bubble.bottomAnchor, constant: 1),
            timeLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(message: StorageMessage, isOwn: Bool) {
        bubble.text = "  \(message.unencryptedMessage)  "
        let fmt = DateFormatter(); fmt.dateFormat = "dd.MM.yyyy HH:mm"
        let timeStr = fmt.string(from: message.timestamp)
        timeLabel.text = timeStr
        leadingC.isActive = false; trailingC.isActive = false
        if isOwn {
            trailingC.isActive = true
            bubble.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.2)
            bubble.textColor = .label
            timeLabel.textAlignment = .right
        } else {
            leadingC.isActive = true
            bubble.backgroundColor = UIColor.systemGray5
            bubble.textColor = .label
            timeLabel.textAlignment = .left
        }

        // Accessibility
        let sender = isOwn ? "You" : "Contact"
        isAccessibilityElement = true
        accessibilityLabel = "\(sender): \(message.unencryptedMessage), \(timeStr)"
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        leadingC.isActive = false; trailingC.isActive = false
    }
}
