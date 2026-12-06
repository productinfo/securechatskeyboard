import Testing
import XCTest
@testable import SecureChatKeyboard

struct E2EProtocolDiagnosticTests {
    @Test func disposableRunsCheckPQRejectionsUnicodeAndEveryEncoding() {
        let expected = [
            "Create disposable PQ peers",
            "Invalid Kyber signature rejected without session",
            "Signed PQ bundle produces first PreKey ciphertext",
            "Missing Kyber private key rejected without session",
            "Unicode PreKey decrypt equality",
            "Unicode Whisper reply equality",
        ] + ["RAW", "Base64", "Fairy"].flatMap { encoder in
            ["invite", "PreKey", "Whisper"].map { "\(encoder) \($0) equality and type" }
        }
        // A second run must work with fresh stores, without any account or reset.
        for _ in 0..<2 {
            let result = E2EProtocolTest.run()
            #expect(result.passed, Comment(rawValue: result.log))
            let checked = result.log.split(separator: "\n").filter { $0.hasPrefix("PASS: ") }
            #expect(checked.map(String.init) == expected.map { "PASS: \($0)" })
            #expect(result.log.hasSuffix("=== ALL CHECKS PASSED ==="))
        }
    }
}

@MainActor
final class E2EProtocolDiagnosticAsyncTests: XCTestCase {
    func testBackgroundDiagnosticCompletesOnceOnMain() async {
        let completed = expectation(description: "Diagnostic returned to main")
        completed.assertForOverFulfill = true
        var delivered = false
        E2EProtocolTest.runAsync { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(result.passed, result.log)
            delivered = true
            completed.fulfill()
        }
        XCTAssertFalse(delivered, "The UI caller must not run the diagnostic inline")
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertTrue(delivered)
    }
}
