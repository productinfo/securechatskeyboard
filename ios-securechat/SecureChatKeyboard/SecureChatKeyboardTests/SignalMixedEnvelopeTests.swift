import Foundation
import Security
import XCTest
@testable import SecureChatKeyboard

/// Real protocol/FFI, dictionary-backed Keychain and disposable encrypted files.
final class SignalMixedEnvelopeTests: XCTestCase {
    func testInvalidMixedBundleCannotConsumeAnOtherwiseValidCiphertext() throws {
        let aliceDisk = try SignalTestStorage()
        defer { aliceDisk.cleanUp() }
        let bobDisk = try SignalTestStorage()
        defer { bobDisk.cleanUp() }
        let alice = SignalProtocolManager(store: aliceDisk.makeStore())
        let bobStore = bobDisk.makeStore()
        let bob = SignalProtocolManager(store: bobStore)
        alice.initialize()
        bob.initialize()
        let aliceInvite = try XCTUnwrap(alice.createPreKeyResponseEnvelope())
        let bobInvite = try XCTUnwrap(bob.createPreKeyResponseEnvelope())
        let bobContact = try alice.addContact(
            firstName: "Bob", lastName: "", addressName: bobInvite.signalProtocolAddressName, deviceId: 1
        )
        let aliceContact = try bob.addContact(
            firstName: "Alice", lastName: "", addressName: aliceInvite.signalProtocolAddressName, deviceId: 1
        )
        XCTAssertTrue(alice.processPreKeyResponse(envelope: bobInvite, contact: bobContact))
        let first = try XCTUnwrap(alice.encrypt(message: "establish PQ", for: bobContact))
        XCTAssertEqual(try bob.decrypt(envelope: first, from: aliceContact), "establish PQ")
        let reply = try XCTUnwrap(bob.encrypt(message: "acknowledged", for: aliceContact))
        XCTAssertEqual(try alice.decrypt(envelope: reply, from: bobContact), "acknowledged")

        for missingKey in [true, false] {
            let plaintext = missingKey ? "missing Kyber" : "altered signature"
            let valid = try XCTUnwrap(alice.encrypt(message: plaintext, for: bobContact))
            XCTAssertEqual(valid.ciphertextType, 2, "Regression requires an established-session ciphertext")
            var mixed = valid
            mixed.preKeyResponse = aliceInvite.preKeyResponse
            if missingKey {
                mixed.preKeyResponse?.kyberPubKey = nil
            } else {
                mixed.preKeyResponse?.kyberSignature = Data(repeating: 0, count: 64)
            }
            let history = bob.messages
            let sessions = bobStore.loadSessions()
            XCTAssertThrowsError(try bob.decrypt(envelope: mixed, from: aliceContact)) { error in
                guard case ProtocolError.decryptionFailed(let message) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual(message, "Invalid pre-key response")
            }
            XCTAssertEqual(bob.messages, history)
            XCTAssertEqual(bobStore.loadSessions(), sessions)
            // Proves the rejected mixed message did not consume the ratchet message.
            XCTAssertEqual(try bob.decrypt(envelope: valid, from: aliceContact), plaintext)
            XCTAssertEqual(bob.messages.count, history.count + 1)
        }
    }

    func testValidMixedEnvelopeStillDecrypts() throws {
        let aliceDisk = try SignalTestStorage()
        defer { aliceDisk.cleanUp() }
        let bobDisk = try SignalTestStorage()
        defer { bobDisk.cleanUp() }
        let alice = SignalProtocolManager(store: aliceDisk.makeStore())
        let bob = SignalProtocolManager(store: bobDisk.makeStore())
        alice.initialize()
        bob.initialize()
        let aliceInvite = try XCTUnwrap(alice.createPreKeyResponseEnvelope())
        let bobInvite = try XCTUnwrap(bob.createPreKeyResponseEnvelope())
        let bobContact = try alice.addContact(
            firstName: "Bob", lastName: "", addressName: bobInvite.signalProtocolAddressName, deviceId: 1
        )
        let aliceContact = try bob.addContact(
            firstName: "Alice", lastName: "", addressName: aliceInvite.signalProtocolAddressName, deviceId: 1
        )
        XCTAssertTrue(alice.processPreKeyResponse(envelope: bobInvite, contact: bobContact))
        var mixed = try XCTUnwrap(alice.encrypt(message: "valid mixed PQ", for: bobContact))
        mixed.preKeyResponse = aliceInvite.preKeyResponse
        XCTAssertEqual(try bob.decrypt(envelope: mixed, from: aliceContact), "valid mixed PQ")
        XCTAssertEqual(bob.messages.count, 1)
    }
}

/// Test-only dependency used by protocol and owner tests; never calls SecItem APIs.
final class SignalTestStorage {
    let directory: URL
    var keys: [String: Data] = [:]
    var failReads = false
    var failWrites = false
    var failDeletes = false
    var writes = 0
    var deletes = 0

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode/SignalOwner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func makeStore(containerAvailable: Bool = true) -> SignalStoreManager {
        let keychain = KeychainHelper(
            copyMatching: { [self] query, result in
                if failReads { return errSecInteractionNotAllowed }
                let key = (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
                guard let bytes = keys[key] else { return errSecItemNotFound }
                result?.pointee = bytes as NSData
                return errSecSuccess
            },
            updateItem: { [self] query, attributes in
                writes += 1
                if failWrites { return errSecInteractionNotAllowed }
                let key = (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
                guard keys[key] != nil else { return errSecItemNotFound }
                guard let bytes = (attributes as NSDictionary)[kSecValueData] as? Data else {
                    return errSecParam
                }
                keys[key] = bytes
                return errSecSuccess
            },
            addItem: { [self] query, _ in
                writes += 1
                if failWrites { return errSecInteractionNotAllowed }
                let values = query as NSDictionary
                let key = values[kSecAttrAccount] as? String ?? ""
                guard keys[key] == nil else { return errSecDuplicateItem }
                guard let bytes = values[kSecValueData] as? Data else { return errSecParam }
                keys[key] = bytes
                return errSecSuccess
            },
            deleteItem: { [self] query in
                deletes += 1
                if failDeletes { return errSecInteractionNotAllowed }
                if let key = (query as NSDictionary)[kSecAttrAccount] as? String {
                    keys.removeValue(forKey: key)
                } else {
                    keys.removeAll()
                }
                return errSecSuccess
            }
        )
        return SignalStoreManager(
            keychain: keychain,
            storage: AppGroupStorage(containerURL: containerAvailable ? directory : nil, keychain: keychain)
        )
    }

    func cleanUp(file: StaticString = #filePath, line: UInt = #line) {
        do { try FileManager.default.removeItem(at: directory) }
        catch { XCTFail("Disposable fixture cleanup failed: \(error)", file: file, line: line) }
    }
}
