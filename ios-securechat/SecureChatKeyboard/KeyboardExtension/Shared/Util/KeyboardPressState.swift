/// Text presses only. Earlier fingers are consumed on rollover and ignored until their end.
struct KeyboardPressState {
    private var activeIDs: Set<ObjectIdentifier> = []
    private(set) var pendingID: ObjectIdentifier?
    private(set) var selection: String?

    func isActive(_ id: ObjectIdentifier) -> Bool {
        activeIDs.contains(id)
    }

    /// The caller commits the returned text before capturing the new finger's casing/selection.
    mutating func begin(_ id: ObjectIdentifier) -> String? {
        guard activeIDs.insert(id).inserted else { return nil }
        let previous = selection
        pendingID = id
        selection = nil
        return previous
    }

    mutating func select(_ text: String?, for id: ObjectIdentifier) {
        guard pendingID == id else { return }
        selection = text
    }

    mutating func end(_ id: ObjectIdentifier) -> String? {
        activeIDs.remove(id)
        guard pendingID == id else { return nil }
        let text = selection
        pendingID = nil
        selection = nil
        return text
    }

    mutating func cancel(_ id: ObjectIdentifier) {
        activeIDs.remove(id)
        guard pendingID == id else { return }
        pendingID = nil
        selection = nil
    }

    mutating func cancelAll() {
        activeIDs.removeAll()
        pendingID = nil
        selection = nil
    }
}

/// One delete hold. Advance state before dispatching a delete, so cancellation can be reentrant.
struct KeyboardDeleteRepeatState {
    private(set) var holdID: ObjectIdentifier?
    private var startTime = 0.0
    private var lastDeleteTime = 0.0
    private var count = 0

    mutating func begin(_ id: ObjectIdentifier, at time: Double) -> Bool {
        guard holdID == nil else { return false }
        holdID = id
        startTime = time
        lastDeleteTime = time
        count = 0
        return true
    }

    mutating func tick(_ id: ObjectIdentifier, at time: Double) -> Bool {
        guard holdID == id else { return false }
        // Preserve the previous nominal 0.25s recognizer + 0.4s repeat startup delay.
        let delay = count == 0 ? 0.65 : max(0.03, 0.1 - Double(count) * 0.005)
        let previous = count == 0 ? startTime : lastDeleteTime
        guard time - previous >= delay else { return false }
        lastDeleteTime = time
        count += 1
        return true
    }

    mutating func end(_ id: ObjectIdentifier) -> Bool {
        guard holdID == id else { return false }
        cancel()
        return true
    }

    mutating func cancel() {
        holdID = nil
        count = 0
    }
}
