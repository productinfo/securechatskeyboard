import Foundation

/// Delivery eligibility for one pending operation per view, not cancellation of worker or ratchet work.
/// The caller owns one authoritative instance and serializes access. It must invalidate every
/// observed document, field, draft, contact, encoding, navigation or clipboard change.
/// External IDs cannot detect unobserved changes, including a document round trip.
struct KeyboardDeliveryGate {
    struct Ticket: Equatable {
        fileprivate let operationID = UUID()
        fileprivate let contextGeneration: UUID
        fileprivate let documentID: UUID
    }

    private(set) var isVisible = false
    private var contextGeneration = UUID()
    private var activeTicket: Ticket?

    var isBusy: Bool { activeTicket != nil }

    mutating func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        invalidate()
    }

    /// Invalidates delivery without freeing the pending operation or preventing further edits.
    mutating func invalidate() {
        contextGeneration = UUID()
    }

    mutating func begin(documentID: UUID) -> Ticket? {
        guard isVisible, activeTicket == nil else { return nil }
        let ticket = Ticket(contextGeneration: contextGeneration, documentID: documentID)
        activeTicket = ticket
        return ticket
    }

    /// Read-only check immediately before a delayed read. Delivery still requires finish.
    func isValid(_ ticket: Ticket, documentID: UUID) -> Bool {
        activeTicket == ticket
            && isVisible
            && ticket.contextGeneration == contextGeneration
            && ticket.documentID == documentID
    }

    /// Call for every completion, including failure. Consumes only the active ticket and frees
    /// the slot before returning delivery eligibility; old or duplicate completions do nothing.
    mutating func finish(_ ticket: Ticket, documentID: UUID) -> Bool {
        guard activeTicket == ticket else { return false }
        let valid = isValid(ticket, documentID: documentID)
        activeTicket = nil
        return valid
    }
}

/// Read-only post-delivery context; it does not reopen or validate a consumed ticket.
struct KeyboardDeliveryContext: Equatable {
    let documentID: UUID
    let observation: UUID
}
