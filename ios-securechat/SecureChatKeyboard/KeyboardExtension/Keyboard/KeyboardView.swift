import UIKit

// =============================================================================
// MARK: - KeyView (ultra-lightweight key: CALayer shadows, zero implicit animations)
// =============================================================================

/// High-performance key control optimized for minimal input latency.
///
/// Performance optimizations over standard UIButton:
/// 1. Pre-computed shadowPath eliminates per-frame offscreen rendering (~9ms saved for 30 keys)
/// 2. CATransaction.setDisableActions kills CoreAnimation's default 0.25s implicit animation
/// 3. layer.shouldRasterize = true lets GPU cache the composited key as a bitmap
/// 4. isOpaque = true skips unnecessary alpha blending
/// 5. Icon UIImageView is reused (not recreated) on shift state changes
/// 6. Immediate press feedback is independent of text confirmation
private class KeyView: UIControl {

    let label = UILabel()
    var keyValue: String = ""
    var unshiftedValue: String = ""
    var isSpecial: Bool = false
    var isDelete: Bool = false

    weak var keyboardView: KeyboardView?

    /// Visual feedback colors (set externally before display)
    var normalBg: UIColor = .white {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = normalBg.cgColor
            CATransaction.commit()
        }
    }
    var pressedBg: UIColor = UIColor.systemGray3

    /// Reusable icon image view — created once, updated in-place
    private var iconView: UIImageView?

    override init(frame: CGRect) {
        super.init(frame: frame)

        // --- Label (centered via autoresizing, cheaper than constraints) ---
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(label)

        // --- Layer performance ---
        layer.cornerRadius = 5.5
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0.5
        isOpaque = true
        layer.shouldRasterize = true
        layer.rasterizationScale = UIScreen.main.scale

        // Text/delete keys opt into multi-touch; other specials retain UIControl tracking.
        isExclusiveTouch = false
        isMultipleTouchEnabled = false

        // Accessibility
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Label fills bounds (autoresizingMask handles this, but ensure frame on first layout)
        label.frame = bounds
        // Pre-compute shadowPath — this is THE critical optimization.
        // Without it, CoreAnimation renders shadows offscreen every single frame.
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        keyboardView?.invalidateHitRegions()
    }

    // Use the same ownership rule for UIControl tracking and keyboard-level routing.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let keyboardView else { return false }
        return keyboardView.hitKey(at: convert(point, to: keyboardView)) === self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let keyboardView,
              let timestamp = event?.timestamp ?? touches.map(\.timestamp).min(),
              keyboardView.beginPressEvent(timestamp: timestamp) else { return }
        // Register the event before special-key actions dispatched by UIControl can cancel it.
        guard !isSpecial || isDelete else { return super.touchesBegan(touches, with: event) }
        let samples = touches.map {
            KeyboardView.PressSample(id: ObjectIdentifier($0), point: $0.location(in: keyboardView),
                                     timestamp: $0.timestamp)
        }
        keyboardView.pressesBegan(samples, kind: isDelete ? .delete : .text, eventTimestamp: timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isSpecial || isDelete else { return super.touchesMoved(touches, with: event) }
        guard let keyboardView else { return }
        for touch in touches {
            if isDelete {
                keyboardView.deletePressMoved(id: ObjectIdentifier(touch), at: touch.location(in: keyboardView))
            } else {
                keyboardView.textPressMoved(id: ObjectIdentifier(touch), at: touch.location(in: keyboardView))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isSpecial || isDelete else { return super.touchesEnded(touches, with: event) }
        guard let keyboardView else { return }
        for touch in touches {
            if isDelete {
                keyboardView.deletePressEnded(id: ObjectIdentifier(touch))
            } else {
                keyboardView.textPressEnded(id: ObjectIdentifier(touch), at: touch.location(in: keyboardView))
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isSpecial || isDelete else { return super.touchesCancelled(touches, with: event) }
        for touch in touches {
            if isDelete {
                keyboardView?.deletePressEnded(id: ObjectIdentifier(touch))
            } else {
                keyboardView?.textPressCancelled(id: ObjectIdentifier(touch))
            }
        }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled, isUserInteractionEnabled else { return false }
        return keyboardView?.activateKey(self) ?? false
    }

    @objc func accentTimerFired(_ timer: Timer) {
        keyboardView?.accentTimerFired(timer)
    }

    // Instant visual feedback — zero-duration color swap via CATransaction
    override var isHighlighted: Bool {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.backgroundColor = (isHighlighted ? pressedBg : normalBg).cgColor
            CATransaction.commit()
        }
    }

    func configure(text: String, value: String, font: UIFont, textColor: UIColor,
                   bg: UIColor, pressed: UIColor, shadow: Float, isDark: Bool) {
        label.text = text
        label.font = font
        label.textColor = textColor
        keyValue = value
        pressedBg = pressed

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = shadow
        layer.backgroundColor = bg.cgColor
        CATransaction.commit()

        normalBg = bg
        accessibilityLabel = text.isEmpty ? value : text
    }

    /// Set or update the icon image. Reuses existing UIImageView if present.
    func setImage(_ systemName: String, pointSize: CGFloat, tint: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let image = UIImage(systemName: systemName, withConfiguration: config)

        if let existing = iconView {
            existing.image = image
            existing.tintColor = tint
        } else {
            let iv = UIImageView(image: image)
            iv.tintColor = tint
            iv.contentMode = .center
            iv.isUserInteractionEnabled = false
            iv.isAccessibilityElement = false
            iv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            iv.frame = bounds
            addSubview(iv)
            iconView = iv
        }
        label.isHidden = true
        iconView?.isHidden = false

        let a11yMap: [String: String] = [
            "shift": "Shift", "shift.fill": "Shift",
            "capslock.fill": "Caps Lock", "delete.left": "Delete",
            "globe": "Next Keyboard", "face.smiling": "Emoji",
        ]
        if let mapped = a11yMap[systemName] { accessibilityLabel = mapped }
    }

    /// Show label, hide icon (for keys that switch between icon and text)
    func showLabel() {
        label.isHidden = false
        iconView?.isHidden = true
    }
}

// =============================================================================
// MARK: - KeyboardView
// =============================================================================

/// Native-feeling iOS keyboard with Spanish (ES) layout.
///
/// Performance architecture:
/// - KeyView uses pre-computed shadowPath (eliminates offscreen rendering)
/// - CATransaction.setDisableActions(true) on all visual state changes (zero implicit animation)
/// - shouldRasterize = true on keys (GPU caches composited bitmap)
/// - isOpaque = true everywhere (skips alpha blending)
/// - Label uses autoresizingMask instead of Auto Layout constraints (fewer constraint solves)
/// - Icon UIImageView is reused, not recreated, on shift changes
/// - Delete repeat uses CADisplayLink (frame-synced, jitter-free) instead of Timer
/// - In-place label updates for shift (no view hierarchy rebuild)
class KeyboardView: UIView {

    weak var delegate: KeyboardViewDelegate?

    // -------------------------------------------------------------------------
    // MARK: - Keyboard Mode
    // -------------------------------------------------------------------------

    private enum KeyboardMode { case letters, numbers, symbols }

    private var mode: KeyboardMode = .letters
    private var isUppercase = true
    private var isCapsLock = false

    // -------------------------------------------------------------------------
    // MARK: - Layout Data (Spanish)
    // -------------------------------------------------------------------------

    private let letterRows: [[String]] = [
        ["q","w","e","r","t","y","u","i","o","p"],
        ["a","s","d","f","g","h","j","k","l","\u{00F1}"],
        ["z","x","c","v","b","n","m"],
    ]
    private let numberRows: [[String]] = [
        ["1","2","3","4","5","6","7","8","9","0"],
        ["-","/",":",";","(",")","$","&","@","\""],
        [".",",","?","!","'"],
    ]
    private let symbolRows: [[String]] = [
        ["[","]","{","}","#","%","^","*","+","="],
        ["_","\\","|","~","<",">","\u{20AC}","\u{00A3}","\u{00A5}","\u{2022}"],
        [".",",","?","!","'"],
    ]

    private let accentMap: [String: [String]] = [
        "a": ["a","\u{00E1}","\u{00E0}","\u{00E4}","\u{00E2}","\u{00E3}","\u{00E5}","\u{00E6}"],
        "e": ["e","\u{00E9}","\u{00E8}","\u{00EB}","\u{00EA}"],
        "i": ["i","\u{00ED}","\u{00EC}","\u{00EF}","\u{00EE}"],
        "o": ["o","\u{00F3}","\u{00F2}","\u{00F6}","\u{00F4}","\u{00F5}","\u{00F8}"],
        "u": ["u","\u{00FA}","\u{00F9}","\u{00FC}","\u{00FB}"],
        "n": ["n","\u{00F1}"],
        "c": ["c","\u{00E7}"],
        "s": ["s","\u{00DF}"],
    ]

    // -------------------------------------------------------------------------
    // MARK: - Appearance
    // -------------------------------------------------------------------------

    private var isDarkMode = false
    private var currentReturnKeyType: UIReturnKeyType = .default

    private var keyBg: UIColor      { isDarkMode ? UIColor(white: 0.42, alpha: 1) : .white }
    private var keyPressed: UIColor  { isDarkMode ? UIColor(white: 0.55, alpha: 1) : UIColor(white: 0.82, alpha: 1) }
    private var keyText: UIColor     { isDarkMode ? .white : .black }
    private var specialBg: UIColor   { isDarkMode ? UIColor(white: 0.30, alpha: 1) : UIColor(red: 0.68, green: 0.70, blue: 0.73, alpha: 1) }
    private var specialPressed: UIColor { isDarkMode ? UIColor(white: 0.42, alpha: 1) : UIColor(white: 0.58, alpha: 1) }
    private var boardBg: UIColor     { isDarkMode ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.82, green: 0.84, blue: 0.86, alpha: 1) }
    private var shadowAlpha: Float   { isDarkMode ? 0.35 : 0.25 }

    private var returnBg: UIColor {
        switch currentReturnKeyType {
        case .go, .search, .send: return .systemBlue
        default: return specialBg
        }
    }
    private var returnText: UIColor {
        switch currentReturnKeyType {
        case .go, .search, .send: return .white
        default: return keyText
        }
    }
    private var returnTitle: String {
        switch currentReturnKeyType {
        case .go: return "ir"
        case .search: return "buscar"
        case .send: return "enviar"
        case .next: return "sig."
        case .done: return "OK"
        case .join: return "unirse"
        case .route: return "ruta"
        case .emergencyCall: return "SOS"
        default: return "intro"
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Key storage (for in-place label updates -- avoids full rebuild)
    // -------------------------------------------------------------------------

    private var charKeysByRow: [[KeyView]] = [[], [], []]
    private var shiftKey: KeyView?
    private var deleteKey: KeyView?
    private var modeToggleKey: KeyView?
    private var symbolToggleKey: KeyView?
    private var spaceKey: KeyView?
    private var periodKey: KeyView?
    private var returnKey: KeyView?
    private var globeKey: KeyView?

    private let containerStack = UIStackView()
    private var hitKeysByRow: [[KeyView]] = []
    private var hitRegions: KeyboardHitRegions?
    private var hitLayoutBounds: CGRect?
    private var accentOverlay: AccentPopupView?
    private var isBuilt = false
    private var pressState = KeyboardPressState()
    private var pendingKey: KeyView?
    private var pendingUppercase = false
    private var accentTimer: Timer?
    private var touchCancellationGeneration: UInt64 = 0
    private var beganEvent: (timestamp: TimeInterval, generation: UInt64)?

    // -------------------------------------------------------------------------
    // MARK: - Delete repeat (CADisplayLink -- frame-synced, jitter-free)
    // -------------------------------------------------------------------------

    private var deleteDisplayLink: CADisplayLink?
    private var deleteState = KeyboardDeleteRepeatState()

    var hasPendingInput: Bool {
        pressState.pendingID != nil || deleteState.holdID != nil
    }

    // -------------------------------------------------------------------------
    // MARK: - Init
    // -------------------------------------------------------------------------

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        clipsToBounds = true
        isOpaque = true

        // Accessibility
        isAccessibilityElement = false
        shouldGroupAccessibilityChildren = true
        accessibilityLabel = "SecureChat Keyboard"

        containerStack.axis = .vertical
        containerStack.distribution = .fillEqually
        containerStack.spacing = 11
        containerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(containerStack)
        NSLayoutConstraint.activate([
            containerStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            containerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            containerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            containerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let hitLayoutBounds, hitLayoutBounds != bounds { cancelActiveTouches() }
        hitLayoutBounds = bounds
        invalidateHitRegions()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelActiveTouches() }
    }

    fileprivate func invalidateHitRegions() {
        hitRegions = nil
    }

    private func rebuildHitRegions() {
        // Descendants may finish layout after KeyboardView.layoutSubviews returns.
        // Capture their final frames on the next lookup, never force layout from an event.
        hitKeysByRow = containerStack.arrangedSubviews.map { row in
            row.subviews.compactMap { $0 as? KeyView }.sorted { $0.frame.minX < $1.frame.minX }
        }
        hitRegions = KeyboardHitRegions(bounds: bounds, keyFrames: hitKeysByRow.map { row in
            row.map { $0.convert($0.bounds, to: self) }
        })
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point), let hit = super.hitTest(point, with: event) else { return nil }
        // Preserve overlays (including their accessibility controls) above the keys.
        if hit !== self && !hit.isDescendant(of: containerStack) { return hit }
        // Route across row/stack gaps here: a child's expanded pointInside cannot cross its parent.
        return hitKey(at: point)
    }

    fileprivate func hitKey(at point: CGPoint) -> KeyView? {
        guard hitLayoutBounds == bounds, bounds.contains(point) else { return nil }
        if hitRegions == nil { rebuildHitRegions() }
        guard let position = hitRegions?.key(at: point) else { return nil }
        let key = hitKeysByRow[position.row][position.column]
        let row = containerStack.arrangedSubviews[position.row]
        guard [self, containerStack, row, key].allSatisfy({
            !$0.isHidden && $0.isUserInteractionEnabled && $0.alpha > 0.01
        }) else { return nil }
        return key
    }

    // -------------------------------------------------------------------------
    // MARK: - Full rebuild (ONLY on mode change: letters/numbers/symbols)
    // -------------------------------------------------------------------------

    private func buildKeyboard() {
        hitRegions = nil
        hitLayoutBounds = nil
        hitKeysByRow = []
        containerStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        charKeysByRow = [[], [], []]
        shiftKey = nil; deleteKey = nil; symbolToggleKey = nil
        backgroundColor = boardBg

        let rows: [[String]]
        switch mode {
        case .letters:  rows = letterRows
        case .numbers:  rows = numberRows
        case .symbols:  rows = symbolRows
        }

        for (ri, row) in rows.enumerated() {
            let rv = UIView()
            rv.translatesAutoresizingMaskIntoConstraints = false
            containerStack.addArrangedSubview(rv)
            buildRow(row, rowIndex: ri, in: rv)
        }

        let bv = UIView()
        bv.translatesAutoresizingMaskIntoConstraints = false
        containerStack.addArrangedSubview(bv)
        buildBottomRow(in: bv)

        isBuilt = true
        applyAppearance()
        setNeedsLayout()
    }

    // -------------------------------------------------------------------------
    // MARK: - In-place label update (shift/case -- instant, NO rebuild)
    // -------------------------------------------------------------------------

    private func updateLabelsForCase() {
        guard mode == .letters else { return }
        // Batch all visual changes in a single CATransaction with no animations
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (ri, row) in letterRows.enumerated() {
            for (ci, key) in row.enumerated() {
                guard ci < charKeysByRow[ri].count else { continue }
                let display = isUppercase ? key.uppercased() : key
                charKeysByRow[ri][ci].label.text = display
                charKeysByRow[ri][ci].keyValue = display
                charKeysByRow[ri][ci].accessibilityLabel = display
            }
        }
        // Update shift icon in-place (no view recreation)
        if let sk = shiftKey {
            let name = isCapsLock ? "capslock.fill" : (isUppercase ? "shift.fill" : "shift")
            sk.setImage(name, pointSize: 18, tint: keyText)
            let bg = isCapsLock ? keyBg : specialBg
            sk.layer.backgroundColor = bg.cgColor
            sk.normalBg = bg
        }
        CATransaction.commit()
    }

    // -------------------------------------------------------------------------
    // MARK: - Row builders
    // -------------------------------------------------------------------------

    private func buildRow(_ keys: [String], rowIndex: Int, in container: UIView) {
        var views: [UIView] = []
        let spacing: CGFloat = 6

        // Left special key on row 2
        if rowIndex == 2 {
            if mode == .letters {
                let sk = makeSpecialKey()
                sk.setImage(isUppercase ? "shift.fill" : "shift", pointSize: 18, tint: keyText)
                sk.addTarget(self, action: #selector(shiftTapped), for: .touchDown)
                let dblTap = UITapGestureRecognizer(target: self, action: #selector(capsLockTapped))
                dblTap.numberOfTapsRequired = 2
                sk.addGestureRecognizer(dblTap)
                shiftKey = sk
                views.append(sk)
            } else {
                let t = (mode == .numbers) ? "#+=" : "123"
                let sk = makeSpecialKey()
                sk.configure(text: t, value: t,
                             font: .systemFont(ofSize: 15, weight: .medium),
                             textColor: keyText, bg: specialBg, pressed: specialPressed,
                             shadow: shadowAlpha, isDark: isDarkMode)
                sk.accessibilityLabel = (mode == .numbers) ? "Symbols" : "Numbers"
                sk.accessibilityHint = "Switch keyboard mode"
                sk.addTarget(self, action: #selector(symbolToggleTapped), for: .touchDown)
                symbolToggleKey = sk
                views.append(sk)
            }
        }

        // Character keys
        for key in keys {
            let display = (mode == .letters && isUppercase) ? key.uppercased() : key
            let kv = makeCharKey(display: display, value: display, lowered: key)
            charKeysByRow[rowIndex].append(kv)
            views.append(kv)
        }

        // Delete on right of row 2
        if rowIndex == 2 {
            let dk = makeSpecialKey()
            dk.isDelete = true
            dk.isMultipleTouchEnabled = true
            dk.setImage("delete.left", pointSize: 18, tint: keyText)
            deleteKey = dk
            views.append(dk)
        }

        layoutRow(views, rowIndex: rowIndex, container: container, spacing: spacing)
    }

    private func buildBottomRow(in container: UIView) {
        let spacing: CGFloat = 6
        var views: [UIView] = []

        // Mode toggle (123 / ABC)
        let mt = makeSpecialKey()
        let modeTitle = (mode == .letters) ? "123" : "ABC"
        mt.configure(text: modeTitle, value: modeTitle,
                     font: .systemFont(ofSize: 16, weight: .regular),
                     textColor: keyText, bg: specialBg, pressed: specialPressed,
                     shadow: shadowAlpha, isDark: isDarkMode)
        mt.accessibilityLabel = (mode == .letters) ? "Numbers" : "Letters"
        mt.accessibilityHint = "Switch keyboard mode"
        mt.addTarget(self, action: #selector(numberToggleTapped), for: .touchDown)
        modeToggleKey = mt
        views.append(mt)

        // Globe / emoji
        let gk = makeSpecialKey()
        if delegate?.needsInputModeSwitchKey == true {
            gk.setImage("globe", pointSize: 17, tint: keyText)
            gk.addTarget(self, action: #selector(globeTapped), for: .touchDown)
        } else {
            gk.setImage("face.smiling", pointSize: 17, tint: keyText)
        }
        globeKey = gk
        views.append(gk)

        // Space bar
        let sp = makeCharKey(display: "", value: " ", lowered: "")
        sp.accessibilityLabel = "Space"
        let langLabel = UILabel()
        langLabel.text = "ES"
        langLabel.font = .systemFont(ofSize: 14, weight: .regular)
        langLabel.textColor = keyText.withAlphaComponent(0.35)
        langLabel.textAlignment = .center
        langLabel.isUserInteractionEnabled = false
        langLabel.isAccessibilityElement = false
        langLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        langLabel.frame = sp.bounds
        sp.addSubview(langLabel)
        spaceKey = sp
        views.append(sp)

        periodKey = nil

        // Return
        let rk = makeSpecialKey()
        rk.accessibilityLabel = "Return"
        rk.configure(text: "", value: "return",
                     font: .systemFont(ofSize: 16, weight: .medium),
                     textColor: returnText, bg: returnBg, pressed: specialPressed,
                     shadow: shadowAlpha, isDark: isDarkMode)
        switch currentReturnKeyType {
        case .go, .search, .send, .next, .done, .join, .route, .emergencyCall:
            rk.showLabel()
            rk.label.text = returnTitle
        default:
            rk.setImage("return.left", pointSize: 18, tint: returnText)
        }
        rk.addTarget(self, action: #selector(returnTapped), for: .touchDown)
        returnKey = rk
        views.append(rk)

        layoutBottomRow(views, container: container, spacing: spacing)
    }

    // -------------------------------------------------------------------------
    // MARK: - Layout helpers
    // -------------------------------------------------------------------------

    private func layoutRow(_ views: [UIView], rowIndex: Int, container: UIView, spacing: CGFloat) {
        guard !views.isEmpty else { return }
        views.forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview($0)
            $0.topAnchor.constraint(equalTo: container.topAnchor).isActive = true
            $0.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
        }

        let leftInset: CGFloat = (rowIndex == 1 && mode == .letters) ? 12 : 0

        if rowIndex == 2 {
            let specialW: CGFloat = 44
            let chars = Array(views.dropFirst().dropLast())
            let first = views.first!
            let last = views.last!

            first.leadingAnchor.constraint(equalTo: container.leadingAnchor).isActive = true
            first.widthAnchor.constraint(equalToConstant: specialW).isActive = true
            last.trailingAnchor.constraint(equalTo: container.trailingAnchor).isActive = true
            last.widthAnchor.constraint(equalToConstant: specialW).isActive = true

            if let c0 = chars.first {
                c0.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: spacing).isActive = true
            }
            if let cN = chars.last {
                cN.trailingAnchor.constraint(equalTo: last.leadingAnchor, constant: -spacing).isActive = true
            }
            for i in 1..<chars.count {
                chars[i].leadingAnchor.constraint(equalTo: chars[i-1].trailingAnchor, constant: spacing).isActive = true
                chars[i].widthAnchor.constraint(equalTo: chars[0].widthAnchor).isActive = true
            }
        } else {
            views[0].leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leftInset).isActive = true
            views.last!.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -leftInset).isActive = true
            for i in 1..<views.count {
                views[i].leadingAnchor.constraint(equalTo: views[i-1].trailingAnchor, constant: spacing).isActive = true
                views[i].widthAnchor.constraint(equalTo: views[0].widthAnchor).isActive = true
            }
        }
    }

    private func layoutBottomRow(_ views: [UIView], container: UIView, spacing: CGFloat) {
        guard views.count == 4 else { return }
        views.forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview($0)
            $0.topAnchor.constraint(equalTo: container.topAnchor).isActive = true
            $0.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
        }
        let mBtn = views[0], gBtn = views[1], sBar = views[2], rBtn = views[3]

        mBtn.leadingAnchor.constraint(equalTo: container.leadingAnchor).isActive = true
        mBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true

        gBtn.leadingAnchor.constraint(equalTo: mBtn.trailingAnchor, constant: spacing).isActive = true
        gBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true

        sBar.leadingAnchor.constraint(equalTo: gBtn.trailingAnchor, constant: spacing).isActive = true

        rBtn.leadingAnchor.constraint(equalTo: sBar.trailingAnchor, constant: spacing).isActive = true
        rBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor).isActive = true
        rBtn.widthAnchor.constraint(equalToConstant: 53).isActive = true
    }

    // -------------------------------------------------------------------------
    // MARK: - Key factories
    // -------------------------------------------------------------------------

    private func makeCharKey(display: String, value: String, lowered: String) -> KeyView {
        let kv = KeyView()
        kv.keyboardView = self
        kv.unshiftedValue = lowered.isEmpty ? value : lowered
        kv.isMultipleTouchEnabled = true
        kv.configure(text: display, value: value,
                     font: .systemFont(ofSize: 25, weight: .light),
                     textColor: keyText, bg: keyBg, pressed: keyPressed,
                     shadow: shadowAlpha, isDark: isDarkMode)

        return kv
    }

    private func makeSpecialKey() -> KeyView {
        let kv = KeyView()
        kv.keyboardView = self
        kv.isSpecial = true
        kv.pressedBg = specialPressed

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        kv.layer.backgroundColor = specialBg.cgColor
        kv.layer.shadowColor = UIColor.black.cgColor
        kv.layer.shadowOpacity = shadowAlpha
        CATransaction.commit()

        kv.normalBg = specialBg
        return kv
    }

    // -------------------------------------------------------------------------
    // MARK: - Apply appearance in-place (no rebuild)
    // -------------------------------------------------------------------------

    private func applyAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        backgroundColor = boardBg
        for row in charKeysByRow {
            for kv in row {
                let bg = kv.isSpecial ? specialBg : keyBg
                kv.normalBg = bg
                kv.pressedBg = kv.isSpecial ? specialPressed : keyPressed
                kv.label.textColor = keyText
                kv.layer.shadowOpacity = shadowAlpha
            }
        }
        for sk in [shiftKey, deleteKey, modeToggleKey, symbolToggleKey, globeKey] {
            guard let sk = sk else { continue }
            sk.normalBg = specialBg
            sk.pressedBg = specialPressed
            sk.layer.backgroundColor = specialBg.cgColor
            sk.tintColor = keyText
            sk.label.textColor = keyText
            sk.layer.shadowOpacity = shadowAlpha
        }
        if let sk = shiftKey, isCapsLock {
            sk.normalBg = keyBg
            sk.layer.backgroundColor = keyBg.cgColor
        }
        if let sp = spaceKey {
            sp.normalBg = keyBg
            sp.pressedBg = keyPressed
            sp.layer.backgroundColor = keyBg.cgColor
        }
        if let pk = periodKey {
            pk.normalBg = keyBg
            pk.pressedBg = keyPressed
            pk.label.textColor = keyText
        }
        if let rk = returnKey {
            rk.normalBg = returnBg
            rk.layer.backgroundColor = returnBg.cgColor
            rk.label.textColor = returnText
            rk.label.text = returnTitle
        }

        CATransaction.commit()
    }

    // -------------------------------------------------------------------------
    // MARK: - Text presses (selection on down/move, confirmation on up/rollover)
    // -------------------------------------------------------------------------

    struct PressSample {
        let id: ObjectIdentifier
        let point: CGPoint
        let timestamp: TimeInterval
    }

    enum PressKind { case text, delete }

    func beginPressEvent(timestamp: TimeInterval) -> Bool {
        if let beganEvent, timestamp <= beganEvent.timestamp {
            return timestamp == beganEvent.timestamp && beganEvent.generation == touchCancellationGeneration
        }
        beganEvent = (timestamp, touchCancellationGeneration)
        return true
    }

    func pressesBegan(_ samples: [PressSample], kind: PressKind, eventTimestamp: TimeInterval) {
        guard beginPressEvent(timestamp: eventTimestamp) else { return }
        let generation = touchCancellationGeneration
        for sample in samples.sorted(by: { $0.timestamp < $1.timestamp }) {
            // A reentrant destination cancellation invalidates the remainder of this UIKit batch.
            guard generation == touchCancellationGeneration else { return }
            switch kind {
            case .text:
                textPressBegan(id: sample.id, at: sample.point)
            case .delete:
                deletePressBegan(id: sample.id, at: sample.point, timestamp: sample.timestamp)
            }
        }
    }

    func textPressBegan(id: ObjectIdentifier, at point: CGPoint) {
        guard !pressState.isActive(id), let key = hitKey(at: point), !key.isSpecial else { return }
        let previous = pressState.begin(id)
        clearPendingFeedback()
        commitText(previous)
        // Rollover may have consumed one-shot shift; capture the next finger only afterwards.
        guard pressState.pendingID == id else { return }
        pendingUppercase = mode == .letters && isUppercase
        textPressMoved(id: id, at: point)
    }

    func textPressMoved(id: ObjectIdentifier, at point: CGPoint) {
        guard pressState.pendingID == id else { return }
        guard hitLayoutBounds == bounds else {
            cancelActiveTouches()
            return
        }
        guard bounds.contains(point) else {
            clearPendingFeedback()
            pressState.select(nil, for: id)
            return
        }
        if let popup = accentOverlay {
            popup.highlightAccent(at: convert(point, to: popup))
            pressState.select(popup.selectedAccent(), for: id)
            return
        }
        let hit = hitKey(at: point)
        let key = hit?.isSpecial == false ? hit : nil
        if pendingKey !== key {
            clearPendingFeedback()
            pendingKey = key
            key?.isHighlighted = true
            if let key, accentMap[key.unshiftedValue] != nil {
                let timer = Timer(timeInterval: 0.35, target: key,
                                  selector: #selector(KeyView.accentTimerFired(_:)), userInfo: nil, repeats: false)
                accentTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        let text = key.map { pendingUppercase ? $0.unshiftedValue.uppercased() : $0.unshiftedValue }
        pressState.select(text, for: id)
    }

    func textPressEnded(id: ObjectIdentifier, at point: CGPoint) {
        if pressState.pendingID == id {
            textPressMoved(id: id, at: point)
            let text = pressState.end(id)
            clearPendingFeedback()
            commitText(text)
        } else {
            _ = pressState.end(id)
        }
    }

    func textPressCancelled(id: ObjectIdentifier) {
        if pressState.pendingID == id { clearPendingFeedback() }
        pressState.cancel(id)
    }

    private func clearPendingFeedback() {
        accentTimer?.invalidate()
        accentTimer = nil
        pendingKey?.isHighlighted = false
        pendingKey = nil
        hideAccentPopup()
    }

    private func cancelPendingText() {
        pressState.cancelAll()
        clearPendingFeedback()
    }

    func cancelActiveTouches() {
        touchCancellationGeneration &+= 1
        cancelPendingText()
        stopDeleteRepeat()
        for row in containerStack.arrangedSubviews {
            for key in row.subviews.compactMap({ $0 as? KeyView }) {
                key.isHighlighted = false
                // Discard any pending shift double-tap along with the active presses.
                for recognizer in key.gestureRecognizers ?? [] {
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                }
            }
        }
    }

    private func commitText(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        delegate?.insertText(text)

        // Auto-lowercase after typing (unless caps lock)
        if isUppercase && !isCapsLock && mode == .letters {
            isUppercase = false
            updateLabelsForCase()
        }
    }

    fileprivate func activateKey(_ key: KeyView) -> Bool {
        guard key.isDescendant(of: self), !key.isHidden else { return false }
        if !key.isSpecial {
            cancelActiveTouches()
            commitText(key.keyValue)
        } else if key === shiftKey {
            shiftTapped(key)
        } else if key === deleteKey {
            deleteTapped(key)
        } else if key === modeToggleKey {
            numberToggleTapped(key)
        } else if key === symbolToggleKey {
            symbolToggleTapped(key)
        } else if key === returnKey {
            returnTapped(key)
        } else if key === globeKey, delegate?.needsInputModeSwitchKey == true {
            globeTapped(key)
        } else {
            return false
        }
        return true
    }

    @objc private func shiftTapped(_ sender: KeyView) {
        isUppercase.toggle()
        isCapsLock = false
        updateLabelsForCase()
    }

    @objc private func capsLockTapped() {
        isCapsLock = true
        isUppercase = true
        updateLabelsForCase()
    }

    @objc private func deleteTapped(_ sender: KeyView) {
        cancelActiveTouches()
        delegate?.deleteBackward()
    }

    // -------------------------------------------------------------------------
    // MARK: - Delete hold (one delete per eligible display-link tick)
    // -------------------------------------------------------------------------

    func deletePressBegan(id: ObjectIdentifier, at point: CGPoint, timestamp: TimeInterval) {
        guard let key = hitKey(at: point), key === deleteKey,
              deleteState.begin(id, at: timestamp) else { return }
        cancelPendingText()
        key.isHighlighted = true
        let link = CADisplayLink(target: self, selector: #selector(deleteDisplayLinkFired(_:)))
        deleteDisplayLink = link
        link.add(to: .main, forMode: .common)
        // No arming/restart after the delegate: it may cancel reentrantly on a destination change.
        delegate?.deleteBackward()
    }

    func deletePressMoved(id: ObjectIdentifier, at point: CGPoint) {
        guard deleteState.holdID == id else { return }
        if hitKey(at: point) !== deleteKey { stopDeleteRepeat() }
    }

    func deletePressEnded(id: ObjectIdentifier) {
        guard deleteState.end(id) else { return }
        stopDeleteRepeat()
    }

    private func stopDeleteRepeat() {
        deleteDisplayLink?.invalidate()
        deleteDisplayLink = nil
        deleteState.cancel()
        deleteKey?.isHighlighted = false
    }

    @objc private func deleteDisplayLinkFired(_ link: CADisplayLink) {
        guard deleteDisplayLink === link, let id = deleteState.holdID else { return }
        deleteRepeatTick(id: id, timestamp: link.timestamp)
    }

    func deleteRepeatTick(id: ObjectIdentifier, timestamp: TimeInterval) {
        guard deleteDisplayLink != nil, deleteState.tick(id, at: timestamp) else { return }
        delegate?.deleteBackward()
    }

    @objc private func returnTapped(_ sender: KeyView) {
        let highlighted = sender.isHighlighted
        cancelActiveTouches()
        sender.isHighlighted = highlighted
        delegate?.insertNewline()
    }

    @objc private func numberToggleTapped(_ sender: KeyView) {
        cancelActiveTouches()
        if mode == .letters {
            mode = .numbers
        } else {
            mode = .letters
            isUppercase = true
            isCapsLock = false
        }
        buildKeyboard()
    }

    @objc private func symbolToggleTapped(_ sender: KeyView) {
        cancelActiveTouches()
        mode = (mode == .numbers) ? .symbols : .numbers
        buildKeyboard()
    }

    @objc private func globeTapped(_ sender: KeyView) {
        cancelActiveTouches()
        delegate?.advanceToNextInputMode()
    }

    // -------------------------------------------------------------------------
    // MARK: - Accent Long Press
    // -------------------------------------------------------------------------

    fileprivate func accentTimerFired(_ timer: Timer) {
        guard timer === accentTimer, let id = pressState.pendingID, let key = pendingKey,
              var accents = accentMap[key.unshiftedValue] else { return }
        guard hitLayoutBounds == bounds else {
            cancelActiveTouches()
            return
        }
        accentTimer = nil
        if pendingUppercase { accents = accents.map { $0.uppercased() } }
        showAccentPopup(from: key, accents: accents)
        pressState.select(accents.first, for: id)
    }

    private func showAccentPopup(from key: KeyView, accents: [String]) {
        hideAccentPopup()
        guard bounds.width > 8, bounds.height > 8 else { return }
        let popup = AccentPopupView(accents: accents, keyBg: keyBg, keyText: keyText, isDark: isDarkMode) { [weak self] popup, text in
            guard let self, self.accentOverlay === popup else { return false }
            self.cancelActiveTouches()
            self.commitText(text)
            return true
        }
        let frame = key.convert(key.bounds, to: self)
        let width = min(CGFloat(accents.count) * 36 + 8, bounds.width - 8)
        let height = min(52, bounds.height - 8)
        let x = min(max(frame.midX - width / 2, bounds.minX + 4), bounds.maxX - width - 4)
        let above = frame.minY - height - 4
        let y = above >= bounds.minY + 4 ? above : min(frame.maxY + 4, bounds.maxY - height - 4)
        popup.frame = CGRect(x: x, y: y, width: width, height: height)
        accentOverlay = popup
        addSubview(popup)
        popup.layoutIfNeeded()
    }

    private func hideAccentPopup() {
        accentOverlay?.removeFromSuperview()
        accentOverlay = nil
    }

    // -------------------------------------------------------------------------
    // MARK: - Public API
    // -------------------------------------------------------------------------

    func updateAppearance(isDark: Bool, returnKeyType: UIReturnKeyType) {
        let changed = (isDarkMode != isDark) || (currentReturnKeyType != returnKeyType)
        isDarkMode = isDark
        currentReturnKeyType = returnKeyType
        if !isBuilt {
            buildKeyboard()
        } else if changed {
            applyAppearance()
        }
    }

    func setShiftState(uppercase: Bool) {
        guard mode == .letters, !isCapsLock else { return }
        if isUppercase != uppercase {
            isUppercase = uppercase
            updateLabelsForCase()
        }
    }

    // -------------------------------------------------------------------------
    // MARK: - Cleanup
    // -------------------------------------------------------------------------

    deinit {
        accentTimer?.invalidate()
        stopDeleteRepeat()
    }
}

// =============================================================================
// MARK: - AccentPopupView
// =============================================================================

private class AccentLabel: UILabel {
    var activate: (() -> Bool)?

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        return activate()
    }
}

private class AccentPopupView: UIView {

    private var accentLabels: [UILabel] = []
    private let accents: [String]
    private let keyText: UIColor
    private var highlightedIndex: Int = -1

    init(accents: [String], keyBg: UIColor, keyText: UIColor, isDark: Bool,
         onSelect: @escaping (AccentPopupView, String) -> Bool) {
        self.accents = accents
        self.keyText = keyText
        super.init(frame: .zero)
        backgroundColor = keyBg
        layer.cornerRadius = 8
        // The owning finger selects by coordinates; other fingers still hit the keyboard below.
        isUserInteractionEnabled = false

        // Pre-computed shadow path for accent popup
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 4

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 0
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        for a in accents {
            let lbl = AccentLabel()
            lbl.activate = { [weak self] in
                guard let self else { return false }
                return onSelect(self, a)
            }
            lbl.text = a
            lbl.textAlignment = .center
            lbl.font = .systemFont(ofSize: 22, weight: .regular)
            lbl.textColor = keyText
            lbl.layer.cornerRadius = 5
            lbl.layer.masksToBounds = true
            lbl.isAccessibilityElement = true
            lbl.accessibilityLabel = a
            lbl.accessibilityTraits = .keyboardKey
            stack.addArrangedSubview(lbl)
            accentLabels.append(lbl)
        }

        isAccessibilityElement = false
        accessibilityLabel = "Accent options"
        highlightedIndex = 0
        accentLabels.first?.backgroundColor = .systemBlue
        accentLabels.first?.textColor = .white
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Pre-compute shadow path once layout is known
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    func highlightAccent(at point: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, lbl) in accentLabels.enumerated() {
            let f = lbl.convert(lbl.bounds, to: self)
            if f.contains(point) {
                if highlightedIndex != i {
                    if highlightedIndex >= 0 && highlightedIndex < accentLabels.count {
                        accentLabels[highlightedIndex].backgroundColor = .clear
                        accentLabels[highlightedIndex].textColor = keyText
                    }
                    lbl.backgroundColor = .systemBlue
                    lbl.textColor = .white
                    highlightedIndex = i
                }
                CATransaction.commit()
                return
            }
        }
        CATransaction.commit()
    }

    func selectedAccent() -> String? {
        guard highlightedIndex >= 0 && highlightedIndex < accents.count else {
            return accents.first
        }
        return accents[highlightedIndex]
    }
}
