import Foundation
import XCTest
@testable import SecureChatKeyboard

#if DEBUG
@MainActor
final class SignalProtocolServiceTests: XCTestCase {
    func testUserFacingErrorsDoNotExposeBackendDetails() {
        let detail = "PRIVATE_PAYLOAD_OR_STORAGE_PATH"
        let errors: [SignalServiceError] = [
            .invalidInput(detail), .invalidEnvelope(detail), .decryptionFailed(detail),
            .codecFailed(detail), .resetFailed(detail)
        ]
        for error in errors {
            XCTAssertFalse(error.localizedDescription.isEmpty)
            XCTAssertFalse(error.localizedDescription.contains(detail))
        }
        XCTAssertTrue(SignalServiceError.resetFailed(detail).localizedDescription.contains("partially"))
        XCTAssertTrue(SignalServiceError.resetFailed(detail).localizedDescription.contains("blocked"))
    }

    func testLazyOwnershipFIFOFailureSnapshotAndMainCompletions() async {
        let started = expectation(description: "First operation entered the owner")
        let release = DispatchSemaphore(value: 0)
        var creations = 0
        let service = SignalProtocolService.testing { queue in
            dispatchPrecondition(condition: .onQueue(queue))
            dispatchPrecondition(condition: .notOnQueue(.main))
            XCTAssertFalse(Thread.isMainThread)
            creations += 1
            return RecordingBackend(queue: queue) {
                started.fulfill()
                release.wait()
            }
        }
        XCTAssertEqual(creations, 0, "Construction must not execute the backend factory")
        let completions = (0..<8).map { index in
            let completion = expectation(description: "Completion \(index)")
            completion.assertForOverFulfill = true
            return completion
        }
        var received: [Int] = []
        func submit(_ index: Int) {
            service.submit(.encrypt(
                text: "\(index)", to: SignalContactID(addressName: "synthetic", deviceId: 1), encoding: .raw
            )) { reply in
                dispatchPrecondition(condition: .onQueue(.main))
                XCTAssertTrue(Thread.isMainThread)
                received.append(index)
                XCTAssertEqual(reply.snapshot.messageCount, index + 1)
                if index == 1 {
                    guard case .failure(.codecFailed("synthetic encode failure")) = reply.result else {
                        XCTFail("Expected codec failure with the post-operation snapshot")
                        completions[index].fulfill()
                        return
                    }
                } else {
                    guard case .success(.encoded(let text)) = reply.result else {
                        XCTFail("The failure must not block later requests")
                        completions[index].fulfill()
                        return
                    }
                    XCTAssertEqual(text, "\(index)")
                }
                completions[index].fulfill()
            }
        }
        submit(0)
        await fulfillment(of: [started], timeout: 5)
        // The first synchronous backend call is held while the remaining work is submitted.
        for index in 1..<completions.count { submit(index) }
        release.signal()
        await fulfillment(of: completions, timeout: 5, enforceOrder: true)
        XCTAssertEqual(received, Array(0..<completions.count))
        XCTAssertEqual(creations, 1)
    }
}

private final class RecordingBackend: SignalProtocolBackend {
    private let queue: DispatchQueue
    private let firstEntered: () -> Void
    private var active = false
    private var count = 0

    init(queue: DispatchQueue, firstEntered: @escaping () -> Void) {
        self.queue = queue
        self.firstEntered = firstEntered
    }

    func handle(_ request: SignalRequest) -> SignalReply {
        dispatchPrecondition(condition: .onQueue(queue))
        dispatchPrecondition(condition: .notOnQueue(.main))
        XCTAssertFalse(Thread.isMainThread)
        XCTAssertFalse(active, "Backend operations must never overlap")
        active = true
        defer { active = false }
        if count == 0 { firstEntered() }
        guard case .encrypt(let text, _, _) = request else {
            preconditionFailure("Unexpected test request")
        }
        XCTAssertEqual(text, "\(count)", "Handle requests in submission order")
        count += 1
        let result: Result<SignalResponse, SignalServiceError> = count == 2
            ? .failure(.codecFailed("synthetic encode failure")) : .success(.encoded(text))
        return SignalReply(result: result, snapshot: SignalSnapshot(
            isInitialized: true, accountName: "synthetic", deviceId: 1, contacts: [], messageCount: count
        ))
    }
}
#endif
