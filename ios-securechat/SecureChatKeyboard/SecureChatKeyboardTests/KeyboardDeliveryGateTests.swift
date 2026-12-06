import Foundation
import XCTest
@testable import SecureChatKeyboard

final class KeyboardDeliveryGateTests: XCTestCase {
    private let a = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    private let b = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))

    func testHiddenGateRejectsBegin() {
        var gate = KeyboardDeliveryGate()
        XCTAssertFalse(gate.isVisible)
        XCTAssertNil(gate.begin(documentID: a))
        gate.invalidate()
        XCTAssertNil(gate.begin(documentID: b))
        XCTAssertFalse(gate.isBusy)
    }

    func testVisibleGateAcceptsOnlyOneOperation() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.isVisible)
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        XCTAssertNil(gate.begin(documentID: b))
        XCTAssertTrue(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.finish(ticket, documentID: a))
    }

    func testFinishConsumesOnceAndAllowsDistinctTicketInSameContext() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(ticket, documentID: a))
        XCTAssertFalse(gate.isBusy)
        XCTAssertFalse(gate.isValid(ticket, documentID: a))
        XCTAssertFalse(gate.finish(ticket, documentID: a))
        let next = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertNotEqual(next, ticket)
        XCTAssertTrue(gate.finish(next, documentID: a))
    }

    func testLateCompletionCannotReleaseNewOperation() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let old = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(old, documentID: a))
        let current = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertFalse(gate.isValid(old, documentID: a))
        XCTAssertFalse(gate.finish(old, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: b))
        XCTAssertTrue(gate.isValid(current, documentID: a))
        XCTAssertTrue(gate.finish(current, documentID: a))
    }

    func testValidationDoesNotConsumeOrInvalidateTicket() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.isValid(ticket, documentID: a))
        XCTAssertFalse(gate.isValid(ticket, documentID: b))
        XCTAssertTrue(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(ticket, documentID: a))
    }

    func testContextInvalidationRetainsBusyUntilStaleFinish() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        gate.invalidate()
        XCTAssertFalse(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        XCTAssertFalse(gate.finish(ticket, documentID: a))
        XCTAssertFalse(gate.isBusy)
        let next = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(next, documentID: a))
    }

    func testDraftCanBeEditedWhileBusyButUndoCannotRestoreDelivery() throws {
        for original in ["draft", "á🙂", "e\u{301}👩🏽‍💻"] {
            var gate = KeyboardDeliveryGate()
            gate.setVisible(true)
            let ticket = try XCTUnwrap(gate.begin(documentID: a))
            var draft = original
            draft += "🧑🏽‍💻"
            gate.invalidate()
            XCTAssertTrue(gate.isBusy)
            XCTAssertFalse(gate.isValid(ticket, documentID: a))
            draft.removeLast()
            gate.invalidate()
            XCTAssertEqual(draft, original)
            XCTAssertTrue(gate.isBusy)
            XCTAssertNil(gate.begin(documentID: a))
            XCTAssertFalse(gate.isValid(ticket, documentID: a))
            XCTAssertFalse(gate.finish(ticket, documentID: a))
            let next = try XCTUnwrap(gate.begin(documentID: a))
            XCTAssertTrue(gate.finish(next, documentID: a))
        }
    }

    func testDisappearReappearInvalidatesEvenInSameDocument() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        gate.setVisible(false)
        XCTAssertFalse(gate.isVisible)
        XCTAssertFalse(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        gate.setVisible(true)
        XCTAssertTrue(gate.isVisible)
        XCTAssertFalse(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        XCTAssertFalse(gate.finish(ticket, documentID: a))
        let next = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(next, documentID: a))
    }

    func testFinishWhileHiddenReleasesSlotWithoutAllowingDelivery() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        gate.setVisible(false)
        XCTAssertFalse(gate.finish(ticket, documentID: a))
        XCTAssertFalse(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        gate.setVisible(true)
        let next = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertTrue(gate.finish(next, documentID: a))
    }

    func testDocumentRoundTripCannotRestoreDelivery() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        var documentID = a
        let ticket = try XCTUnwrap(gate.begin(documentID: documentID))
        documentID = b
        gate.invalidate()
        XCTAssertFalse(gate.isValid(ticket, documentID: documentID))
        documentID = a
        gate.invalidate()
        XCTAssertFalse(gate.isValid(ticket, documentID: documentID))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: documentID))
        XCTAssertFalse(gate.finish(ticket, documentID: documentID))
        let next = try XCTUnwrap(gate.begin(documentID: documentID))
        XCTAssertTrue(gate.finish(next, documentID: documentID))
    }

    func testUnobservedDocumentMismatchRejectsFinishAndFreesSlot() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        XCTAssertFalse(gate.isValid(ticket, documentID: b))
        XCTAssertTrue(gate.isBusy)
        XCTAssertFalse(gate.finish(ticket, documentID: b))
        XCTAssertFalse(gate.isBusy)
        let next = try XCTUnwrap(gate.begin(documentID: b))
        XCTAssertTrue(gate.finish(next, documentID: b))
    }

    func testInvalidatedOldCompletionCannotReleaseNewOperation() throws {
        var gate = KeyboardDeliveryGate()
        gate.setVisible(true)
        let old = try XCTUnwrap(gate.begin(documentID: a))
        gate.invalidate()
        XCTAssertFalse(gate.finish(old, documentID: a))
        let current = try XCTUnwrap(gate.begin(documentID: b))
        XCTAssertFalse(gate.finish(old, documentID: a))
        XCTAssertFalse(gate.finish(old, documentID: b))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(documentID: a))
        XCTAssertTrue(gate.isValid(current, documentID: b))
        XCTAssertTrue(gate.finish(current, documentID: b))
    }

    func testTicketFromAnotherGateCannotConsumeCurrentOperation() throws {
        var gate = KeyboardDeliveryGate()
        var other = KeyboardDeliveryGate()
        gate.setVisible(true)
        other.setVisible(true)
        let ticket = try XCTUnwrap(gate.begin(documentID: a))
        let foreign = try XCTUnwrap(other.begin(documentID: a))
        XCTAssertNotEqual(ticket, foreign)
        XCTAssertFalse(gate.isValid(foreign, documentID: a))
        XCTAssertFalse(gate.finish(foreign, documentID: a))
        XCTAssertTrue(gate.isBusy)
        XCTAssertTrue(gate.isValid(ticket, documentID: a))
        XCTAssertTrue(other.isValid(foreign, documentID: a))
        XCTAssertTrue(gate.finish(ticket, documentID: a))
        XCTAssertTrue(other.finish(foreign, documentID: a))
    }
}
