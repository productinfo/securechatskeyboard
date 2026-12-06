import XCTest
@testable import SecureChatKeyboard

final class KeyboardPressStateTests: XCTestCase {
    private final class Finger {}
    private let first = Finger()
    private let second = Finger()
    private var a: ObjectIdentifier { ObjectIdentifier(first) }
    private var b: ObjectIdentifier { ObjectIdentifier(second) }

    func testTapConfirmsOnceAndDuplicateBeginDoesNotConsumeIt() {
        var state = KeyboardPressState()
        XCTAssertNil(state.begin(a))
        state.select("q", for: a)
        XCTAssertNil(state.begin(a))
        XCTAssertEqual(state.end(a), "q")
        XCTAssertNil(state.end(a))
    }

    func testCancelProducesNoTextAndLateEventsCannotReviveIt() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        state.cancel(a)
        state.select("w", for: a)
        XCTAssertNil(state.end(a))
        XCTAssertFalse(state.isActive(a))
    }

    func testAccentReplacesPendingBaseWithoutEmittingIt() {
        for accent in ["á", "Á"] {
            var state = KeyboardPressState()
            XCTAssertNil(state.begin(a))
            state.select(accent == "á" ? "a" : "A", for: a)
            state.select(accent, for: a)
            XCTAssertEqual(state.end(a), accent)
            XCTAssertNil(state.end(a))
        }
    }

    func testRolloverPreservesDownOrderWhenUpsAreReversed() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        XCTAssertEqual(state.begin(b), "q")
        state.select("w", for: b)
        state.select("x", for: a)
        XCTAssertEqual(state.end(b), "w")
        XCTAssertNil(state.end(a))
    }

    func testConsumedFingerEndAndCancelDoNotEndOtherFinger() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        XCTAssertEqual(state.begin(b), "q")
        state.select("w", for: b)
        XCTAssertNil(state.end(a))
        state.cancel(a)
        XCTAssertEqual(state.pendingID, b)
        XCTAssertEqual(state.end(b), "w")
    }

    func testTwoFingersOnSameKeyRemainIndependent() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        XCTAssertEqual(state.begin(b), "q")
        state.select("q", for: b)
        XCTAssertEqual(state.end(b), "q")
        XCTAssertNil(state.end(a))
    }

    func testSlidingAndSpaceUseLatestSelection() {
        for selection in ["w", " "] {
            var state = KeyboardPressState()
            _ = state.begin(a)
            state.select("q", for: a)
            state.select(selection, for: a)
            XCTAssertEqual(state.end(a), selection)
        }
    }

    func testOutsideSelectionCanReturnOrEndWithoutText() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        state.select(nil, for: a)
        XCTAssertNil(state.end(a))
        _ = state.begin(a)
        state.select(nil, for: a)
        state.select("w", for: a)
        XCTAssertEqual(state.end(a), "w")
    }

    func testRolloverCommitsAccentButNotAnOutsideSelection() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("á", for: a)
        XCTAssertEqual(state.begin(b), "á")
        state.select(nil, for: b)
        XCTAssertNil(state.end(a))
        XCTAssertNil(state.begin(a))
        state.select("q", for: a)
        XCTAssertNil(state.end(b))
        XCTAssertEqual(state.end(a), "q")
    }

    func testCancelAllIsIdempotentAndAllowsFreshPress() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("a", for: a)
        state.cancelAll()
        state.cancelAll()
        state.select("á", for: a)
        XCTAssertNil(state.end(a))
        XCTAssertNil(state.begin(b))
        state.select("w", for: b)
        XCTAssertEqual(state.end(b), "w")
    }

    func testReentrantCancellationAfterRolloverDropsNewPendingPress() {
        var state = KeyboardPressState()
        _ = state.begin(a)
        state.select("q", for: a)
        let emitted = state.begin(b)
        XCTAssertEqual(emitted, "q")
        // The delegate changes destination while processing that emission.
        state.cancelAll()
        state.select("w", for: b)
        XCTAssertNil(state.end(b))
        XCTAssertNil(state.end(a))
    }

    func testDeleteCancellationBeforeInitialDelayAndFreshHold() {
        var state = KeyboardDeleteRepeatState()
        XCTAssertTrue(state.begin(a, at: 0))
        XCTAssertFalse(state.tick(a, at: 0.39))
        state.cancel()
        XCTAssertFalse(state.tick(a, at: 10))
        XCTAssertTrue(state.begin(b, at: 20))
        XCTAssertFalse(state.tick(a, at: 21))
        XCTAssertFalse(state.end(a))
        XCTAssertTrue(state.tick(b, at: 20.41))
        XCTAssertTrue(state.end(b))
        XCTAssertFalse(state.tick(b, at: 22))
    }

    func testDeleteEmitsAtMostOncePerTickWithNoCatchUpBatch() {
        var state = KeyboardDeleteRepeatState()
        XCTAssertTrue(state.begin(a, at: 0))
        XCTAssertFalse(state.begin(b, at: 0))
        XCTAssertTrue(state.tick(a, at: 2))
        XCTAssertFalse(state.tick(a, at: 2))
        XCTAssertTrue(state.tick(a, at: 100))
        XCTAssertFalse(state.tick(a, at: 100))
    }

    func testDeleteUsesOneInitialDelayBeforeAccelerating() {
        var state = KeyboardDeleteRepeatState()
        XCTAssertTrue(state.begin(a, at: 0))
        for time in [0.0, 0.25, 0.399] {
            XCTAssertFalse(state.tick(a, at: time))
        }
        XCTAssertTrue(state.tick(a, at: 0.4))
        XCTAssertFalse(state.tick(a, at: 0.4))
        XCTAssertFalse(state.tick(a, at: 0.494))
        XCTAssertTrue(state.tick(a, at: 0.496))
    }

    func testDeleteReentrantCancellationStopsRemainingAndLateTicks() {
        var state = KeyboardDeleteRepeatState()
        _ = state.begin(a, at: 0)
        var deletions = 0
        if state.tick(a, at: 2) {
            deletions += 1
            state.cancel()
        }
        if state.tick(a, at: 2) { deletions += 1 }
        if state.tick(a, at: 3) { deletions += 1 }
        XCTAssertEqual(deletions, 1)
        XCTAssertNil(state.holdID)
    }

    func testDeleteAcceleratesButKeepsMinimumInterval() {
        var state = KeyboardDeleteRepeatState()
        _ = state.begin(a, at: 0)
        XCTAssertTrue(state.tick(a, at: 0.66))
        XCTAssertFalse(state.tick(a, at: 0.75))
        XCTAssertTrue(state.tick(a, at: 0.76))
        for time in 1...30 {
            XCTAssertTrue(state.tick(a, at: Double(time)))
        }
        XCTAssertFalse(state.tick(a, at: 30.029))
        XCTAssertTrue(state.tick(a, at: 30.031))
    }
}
