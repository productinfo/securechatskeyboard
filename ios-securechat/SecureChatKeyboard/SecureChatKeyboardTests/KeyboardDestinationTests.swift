import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import SecureChatKeyboard

@MainActor
struct KeyboardDestinationTests {
    private final class EncodingGesture: UILongPressGestureRecognizer {
        func begin() { state = .began }
    }

    private final class Delegate: E2EEStripDelegate {
        var destinationChanges = 0
        var contextChanges = 0
        var canBeginOperation: Bool { false }
        func deliveryContext() -> KeyboardDeliveryContext? { nil }
        func isDeliveryContextCurrent(_ context: KeyboardDeliveryContext) -> Bool { false }
        func beginOperation() -> KeyboardDeliveryGate.Ticket? { nil }
        func isOperationCurrent(_ ticket: KeyboardDeliveryGate.Ticket) -> Bool { false }
        func finishOperation(_ ticket: KeyboardDeliveryGate.Ticket, inserting text: String?) -> Bool { false }
        func contextDidChange() { contextChanges += 1 }
        func requestHeightChange(expanded: Bool) {}
        func inputDestinationDidChange() { destinationChanges += 1 }
    }

    @Test func secretFieldChangesDestinationButTypingDoesNot() {
        let strip = E2EEStripView(frame: .zero)
        let delegate = Delegate()
        strip.delegate = delegate
        #expect(!strip.isInternalInputActive)
        strip.perform(NSSelectorFromString("inputFieldTapped"))
        #expect(strip.isInternalInputActive)
        #expect(delegate.destinationChanges == 1)
        strip.secretInsertText("á🙂")
        strip.secretDeleteBackward()
        #expect(delegate.destinationChanges == 1)
        strip.deactivateAllInput()
        #expect(!strip.isInternalInputActive)
        #expect(delegate.destinationChanges == 2)
        strip.deactivateAllInput()
        #expect(delegate.destinationChanges == 2)
    }

    @Test func switchingContactFieldsNotifiesEvenThoughBothAreInternal() {
        let strip = E2EEStripView(frame: .zero)
        let delegate = Delegate()
        strip.delegate = delegate
        for action in ["firstNameFieldTapped", "lastNameFieldTapped", "inputFieldTapped"] {
            let before = delegate.destinationChanges
            strip.perform(NSSelectorFromString(action))
            #expect(strip.isInternalInputActive)
            #expect(delegate.destinationChanges > before)
            strip.secretInsertText("test")
            let after = delegate.destinationChanges
            strip.secretDeleteBackward()
            #expect(delegate.destinationChanges == after)
        }
        strip.deactivateAllInput()
        #expect(!strip.isInternalInputActive)
    }

    @Test func everyInternalTextAssignmentNotifiesWithoutChangingDestination() {
        for action in ["inputFieldTapped", "firstNameFieldTapped", "lastNameFieldTapped"] {
            let strip = E2EEStripView(frame: .zero)
            let delegate = Delegate()
            strip.delegate = delegate
            strip.perform(NSSelectorFromString(action))
            let destinations = delegate.destinationChanges
            #expect(delegate.contextChanges == 0)
            strip.secretInsertText("e\u{301}👩🏽‍💻")
            #expect(delegate.contextChanges == 1)
            strip.secretInsertText("!")
            strip.secretDeleteBackward()
            #expect(delegate.contextChanges == 3)
            // Assigning the same text must still be a revision.
            strip.secretInsertText("")
            #expect(delegate.contextChanges == 4)
            #expect(delegate.destinationChanges == destinations)
            #expect(strip.isInternalInputActive)
            strip.deactivateAllInput()
        }
    }

    @Test func navigationAndFormResetNotifyWithoutAnActiveField() {
        let strip = E2EEStripView(frame: .zero)
        let delegate = Delegate()
        strip.delegate = delegate
        for action in ["helpTapped", "helpBackTapped", "helpBackTapped", "addContactCancelTapped"] {
            let before = delegate.contextChanges
            strip.perform(NSSelectorFromString(action))
            #expect(delegate.contextChanges > before)
            #expect(delegate.destinationChanges == 0)
        }
    }

    @Test func encodingRoundTripNotifiesWithoutChangingDestination() {
        let strip = E2EEStripView(frame: .zero)
        let delegate = Delegate()
        strip.delegate = delegate
        let gesture = EncodingGesture()
        gesture.begin()
        for expected in 1...2 {
            strip.perform(NSSelectorFromString("encodingLongPress:"), with: gesture)
            #expect(delegate.contextChanges == expected)
            #expect(delegate.destinationChanges == 0)
        }
    }
}
