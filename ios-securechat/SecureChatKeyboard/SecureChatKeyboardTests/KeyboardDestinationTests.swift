import Testing
import UIKit
@testable import SecureChatKeyboard

@MainActor
struct KeyboardDestinationTests {
    private final class Delegate: E2EEStripDelegate {
        var destinationChanges = 0
        func insertIntoHost(_ text: String) {}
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
}
