import Foundation
import LibSignalClient
import XCTest
@testable import SecureChatKeyboard

#if DEBUG
@MainActor
final class SignalProtocolServiceBackendTests: XCTestCase {
    private func service(_ disk: SignalTestStorage) -> SignalProtocolService {
        SignalProtocolService.testing(storeFactory: {
            dispatchPrecondition(condition: .notOnQueue(.main))
            XCTAssertFalse(Thread.isMainThread)
            return disk.makeStore()
        }, eraseFactoryKeys: {})
    }

    private func send(_ request: SignalRequest, to service: SignalProtocolService) async throws -> SignalReply {
        var reply: SignalReply?
        let completed = expectation(description: "Owner completion")
        completed.assertForOverFulfill = true
        service.submit(request) {
            XCTAssertTrue(Thread.isMainThread)
            reply = $0
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 15)
        return try XCTUnwrap(reply)
    }

    private func success(_ reply: SignalReply) throws -> SignalResponse { try reply.result.get() }

    private func failure(_ reply: SignalReply, _ expected: SignalServiceError,
                         file: StaticString = #filePath, line: UInt = #line) {
        guard case .failure(let error) = reply.result else {
            return XCTFail("Expected \(expected)", file: file, line: line)
        }
        XCTAssertEqual(error, expected, file: file, line: line)
    }

    private func blocked(_ snapshot: SignalSnapshot, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(snapshot.isInitialized, file: file, line: line)
        XCTAssertNil(snapshot.accountName, file: file, line: line)
        XCTAssertNil(snapshot.deviceId, file: file, line: line)
        XCTAssertTrue(snapshot.contacts.isEmpty, file: file, line: line)
        XCTAssertEqual(snapshot.messageCount, 0, file: file, line: line)
    }

    private func encoded(_ reply: SignalReply) throws -> String {
        guard case .encoded(let text) = try success(reply) else {
            XCTFail("Expected encoded text")
            return ""
        }
        return text
    }

    private func invite(_ service: SignalProtocolService) async throws -> MessageEnvelope {
        let reply = try await send(.invite(encoding: .raw), to: service)
        return try RawEncoder().decode(encoded(reply))
    }

    private func id(_ envelope: MessageEnvelope) -> SignalContactID {
        SignalContactID(addressName: envelope.signalProtocolAddressName, deviceId: envelope.deviceId)
    }

    private func storedFiles(_ disk: SignalTestStorage) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: disk.directory, includingPropertiesForKeys: nil) {
            files[url.lastPathComponent] = try Data(contentsOf: url)
        }
        return files
    }

    func testUninitializedAndFailedReloadDenyAllOrdinaryOperations() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        disk.failReads = true
        let owner = service(disk)
        let initial = try await send(.snapshot, to: owner)
        _ = try success(initial)
        blocked(initial.snapshot)
        let reload = try await send(.reload, to: owner)
        failure(reload, .reloadFailed)
        blocked(reload.snapshot)
        let envelope = MessageEnvelope(ciphertextMessage: Data([1]), ciphertextType: 2,
                                       signalProtocolAddressName: "unknown", deviceId: 1)
        let contact = id(envelope)
        let requests: [SignalRequest] = [
            .encrypt(text: "blocked", to: contact, encoding: .raw), .invite(encoding: .raw),
            .receive(text: try RawEncoder().encode(envelope)),
            .acceptInvite(envelope: envelope, firstName: "Unknown", lastName: ""),
            .removeContact(contact), .verifyContact(contact), .messages(contact),
            .deleteMessages(contact), .fingerprint(contact)
        ]
        for request in requests {
            let reply = try await send(request, to: owner)
            failure(reply, .notInitialized)
            blocked(reply.snapshot)
        }
        XCTAssertEqual(disk.writes, 0)
        XCTAssertEqual(disk.deletes, 0)
    }

    func testRoundTripCodecsOwnMessagesCurrentContactsAndHistory() async throws {
        let aliceDisk = try SignalTestStorage()
        defer { aliceDisk.cleanUp() }
        let bobDisk = try SignalTestStorage()
        defer { bobDisk.cleanUp() }
        let alice = service(aliceDisk)
        let bob = service(bobDisk)
        _ = try success(await send(.reload, to: alice))
        _ = try success(await send(.reload, to: bob))
        let aliceInvite = try await invite(alice)
        let bobInvite = try await invite(bob)
        let unknown = try await send(.receive(text: "Before " + RawEncoder().encode(bobInvite) + " after"), to: alice)
        guard case .inviteToAccept(let pending) = try success(unknown) else {
            return XCTFail("An unknown invite must remain a value for the name form")
        }
        XCTAssertEqual(pending, bobInvite)
        XCTAssertTrue(unknown.snapshot.contacts.isEmpty)
        _ = try success(await send(.acceptInvite(envelope: pending, firstName: " Bob ", lastName: ""), to: alice))
        _ = try success(await send(.acceptInvite(envelope: aliceInvite, firstName: "Alice", lastName: ""), to: bob))
        failure(try await send(.acceptInvite(envelope: pending, firstName: "Again", lastName: ""), to: alice),
                .duplicateContact)

        for mode in EncodingMode.allCases {
            let plaintext = "Hola, mañana: ñ, 👩🏽‍💻\n第二行 \(mode.rawValue)"
            let encrypted = try await send(.encrypt(text: plaintext, to: id(bobInvite), encoding: mode), to: alice)
            let text = try encoded(encrypted)
            let own = try await send(.receive(text: text), to: alice)
            guard case .ownMessage = try success(own) else { return XCTFail("Expected own-message classification") }
            XCTAssertEqual(own.snapshot.messageCount, encrypted.snapshot.messageCount)
            let received = try await send(.receive(text: text), to: bob)
            guard case .decrypted(let sender, let clear, let messages) = try success(received) else {
                return XCTFail("Expected decrypted value")
            }
            XCTAssertEqual(sender.signalProtocolAddressName, aliceInvite.signalProtocolAddressName)
            XCTAssertEqual(clear, plaintext)
            XCTAssertEqual(messages.last?.unencryptedMessage, plaintext)
            XCTAssertEqual(messages.count, received.snapshot.messageCount)
        }
        let reply = try encoded(await send(.encrypt(text: "Reply", to: id(aliceInvite), encoding: .raw), to: bob))
        _ = try success(await send(.receive(text: reply), to: alice))
        let verified = try await send(.verifyContact(id(bobInvite)), to: alice)
        _ = try success(verified)
        XCTAssertTrue(try XCTUnwrap(verified.snapshot.contacts.first).verified)
        var copy = verified.snapshot.contacts
        copy[0].verified = false
        let current = try await send(.snapshot, to: alice)
        XCTAssertTrue(try XCTUnwrap(current.snapshot.contacts.first).verified)
        let fingerprint = try await send(.fingerprint(id(bobInvite)), to: alice)
        guard case .fingerprint(_, let groups) = try success(fingerprint) else {
            return XCTFail("Expected fingerprint")
        }
        XCTAssertEqual(groups.count, 12)
        let wrongDevice = SignalContactID(addressName: bobInvite.signalProtocolAddressName, deviceId: 2)
        failure(try await send(.encrypt(text: "wrong device", to: wrongDevice, encoding: .raw), to: alice),
                .unknownContact)
        let messages = try await send(.messages(id(bobInvite)), to: alice)
        guard case .messages(_, let items) = try success(messages) else { return XCTFail("Expected history") }
        XCTAssertEqual(items.count, 4)
        let deleted = try await send(.deleteMessages(id(bobInvite)), to: alice)
        guard case .messages(_, let empty) = try success(deleted) else { return XCTFail("Expected empty history") }
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(deleted.snapshot.messageCount, 0)
        _ = try success(await send(.removeContact(id(bobInvite)), to: alice))
        let writes = aliceDisk.writes
        failure(try await send(.encrypt(text: "stale contact", to: id(bobInvite), encoding: .raw), to: alice),
                .unknownContact)
        XCTAssertEqual(aliceDisk.writes, writes)
    }

    func testMalformedEnvelopesAreRejectedBeforeMutation() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        _ = try success(await send(.reload, to: owner))
        _ = try success(await send(.reload, to: remote))
        let valid = try await invite(remote)
        XCTAssertEqual(valid.preKeyResponse?.kyberPreKeyId, 0, "Zero is a valid Kyber ID")
        let mutations: [(inout MessageEnvelope) -> Void] = [
            { $0.signalProtocolAddressName = "" }, { $0.deviceId = -1 }, { $0.deviceId = 128 },
            { $0.preKeyResponse?.devices = [] },
            { $0.preKeyResponse?.devices[0].deviceId = 2 },
            { $0.preKeyResponse?.devices[0].registrationId = 0 },
            { $0.preKeyResponse?.devices[0].registrationId = 16384 },
            { $0.preKeyResponse?.devices[0].signedPreKey.keyId = -1 },
            { $0.preKeyResponse?.devices[0].preKey.keyId = -1 },
            { $0.preKeyResponse?.kyberPreKeyId = -1 },
            { $0.preKeyResponse?.kyberPreKeyId = nil },
            { $0.preKeyResponse?.kyberPubKey = nil },
            { $0.preKeyResponse?.kyberSignature = nil },
            { $0.ciphertextMessage = Data([1]); $0.ciphertextType = -1 },
            { $0.ciphertextMessage = Data([1]); $0.ciphertextType = 256 }
        ]
        let writes = disk.writes
        for mutate in mutations {
            var bad = valid
            mutate(&bad)
            for request in [
                SignalRequest.receive(text: try RawEncoder().encode(bad)),
                .acceptInvite(envelope: bad, firstName: "Bad", lastName: "")
            ] {
                let reply = try await send(request, to: owner)
                guard case .failure = reply.result else { return XCTFail("Invalid envelope was accepted") }
                XCTAssertTrue(reply.snapshot.contacts.isEmpty)
                XCTAssertEqual(reply.snapshot.messageCount, 0)
            }
        }
        failure(try await send(.acceptInvite(envelope: valid, firstName: "   ", lastName: ""), to: owner),
                .invalidContact)
        let brokenText = try await send(.receive(text: "} noise {"), to: owner)
        guard case .failure(.codecFailed) = brokenText.result else { return XCTFail("Expected safe decode failure") }
        let unknown = MessageEnvelope(ciphertextMessage: Data([1]), ciphertextType: 2,
                                      signalProtocolAddressName: "unknown", deviceId: 1)
        failure(try await send(.receive(text: RawEncoder().encode(unknown)), to: owner), .unknownContact)
        failure(try await send(.removeContact(SignalContactID(addressName: "", deviceId: -1)), to: owner),
                .invalidContact)
        XCTAssertEqual(disk.writes, writes)
    }

    func testMixedInviteAcceptanceAndKnownMixedReceive() async throws {
        let aliceDisk = try SignalTestStorage()
        defer { aliceDisk.cleanUp() }
        let bobDisk = try SignalTestStorage()
        defer { bobDisk.cleanUp() }
        let alice = service(aliceDisk)
        let bob = service(bobDisk)
        _ = try success(await send(.reload, to: alice))
        _ = try success(await send(.reload, to: bob))
        let aliceInvite = try await invite(alice)
        let bobInvite = try await invite(bob)
        _ = try success(await send(.acceptInvite(envelope: bobInvite, firstName: "Bob", lastName: ""), to: alice))
        let first = try encoded(await send(.encrypt(text: "mixed invite", to: id(bobInvite), encoding: .raw), to: alice))
        var mixed = try RawEncoder().decode(first)
        mixed.preKeyResponse = aliceInvite.preKeyResponse
        let classified = try await send(.receive(text: RawEncoder().encode(mixed)), to: bob)
        guard case .inviteToAccept(let pending) = try success(classified) else {
            return XCTFail("Unknown mixed sender must require contact acceptance")
        }
        let accepted = try await send(.acceptInvite(envelope: pending, firstName: "Alice", lastName: ""), to: bob)
        guard case .contactAccepted(_, let plaintext, let messages) = try success(accepted) else {
            return XCTFail("Expected accepted contact and optional decryption")
        }
        XCTAssertEqual(plaintext, "mixed invite")
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(accepted.snapshot.messageCount, 1)

        let reply = try encoded(await send(.encrypt(text: "mixed reply", to: id(aliceInvite), encoding: .raw), to: bob))
        var knownMixed = try RawEncoder().decode(reply)
        knownMixed.preKeyResponse = bobInvite.preKeyResponse
        let received = try await send(.receive(text: RawEncoder().encode(knownMixed)), to: alice)
        guard case .decrypted(_, let clear, let history) = try success(received) else {
            return XCTFail("Expected known mixed message decryption")
        }
        XCTAssertEqual(clear, "mixed reply")
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(received.snapshot.messageCount, 2)
    }

    func testStoredKyberSignatureIsRejectedBeforeInviteEncoding() async throws {
        try await checkStoredInvalidSignature(kyber: true)
    }

    func testStoredSignedPreKeySignatureIsRejectedBeforeInviteEncoding() async throws {
        try await checkStoredInvalidSignature(kyber: false)
    }

    private func checkStoredInvalidSignature(kyber: Bool) async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let owner = service(disk)
        let initial = try await send(.reload, to: owner)
        _ = try success(initial)
        // Mutate only this disposable store while its owner has no pending request.
        let store = disk.makeStore()
        let invalidSignature = Data(repeating: 0, count: 64)
        if kyber {
            var records = store.loadKyberPreKeys()
            let saved = try XCTUnwrap(records.last)
            let original = try KyberPreKeyRecord(bytes: saved.record)
            let altered = try KyberPreKeyRecord(
                id: original.id, timestamp: original.timestamp,
                keyPair: original.keyPair(), signature: invalidSignature
            )
            XCTAssertEqual(altered.id, original.id)
            XCTAssertEqual(try altered.publicKey().serialize(), try original.publicKey().serialize())
            XCTAssertEqual(altered.signature, invalidSignature)
            records[records.count - 1] = SerializableKyberPreKey(
                id: saved.id, record: altered.serialize(), timestamp: saved.timestamp, used: saved.used
            )
            try store.saveKyberPreKeys(records)
        } else {
            var records = store.loadSignedPreKeys()
            let saved = try XCTUnwrap(records.first)
            let original = try SignedPreKeyRecord(bytes: saved.record)
            let altered = try SignedPreKeyRecord(
                id: original.id, timestamp: original.timestamp,
                privateKey: original.privateKey(), signature: invalidSignature
            )
            XCTAssertEqual(altered.id, original.id)
            XCTAssertEqual(try altered.publicKey().serialize(), try original.publicKey().serialize())
            XCTAssertEqual(altered.signature, invalidSignature)
            records[0] = SerializableSignedPreKey(
                id: saved.id, record: altered.serialize(), timestamp: saved.timestamp
            )
            try store.saveSignedPreKeys(records)
        }
        let files = try storedFiles(disk)
        let keys = disk.keys
        let writes = disk.writes
        let deletes = disk.deletes
        let reloaded = try await send(.reload, to: owner)
        _ = try success(reloaded)
        XCTAssertTrue(reloaded.snapshot.isInitialized, "Record loading remains structural")
        XCTAssertEqual(reloaded.snapshot.accountName, initial.snapshot.accountName)
        for mode in EncodingMode.allCases {
            let reply = try await send(.invite(encoding: mode), to: owner)
            failure(reply, .invalidBundleSignature)
            XCTAssertTrue(reply.snapshot.isInitialized)
            XCTAssertTrue(reply.snapshot.contacts.isEmpty)
            XCTAssertEqual(reply.snapshot.messageCount, 0)
        }
        XCTAssertEqual(try storedFiles(disk), files)
        XCTAssertEqual(disk.keys, keys)
        XCTAssertEqual(disk.writes, writes)
        XCTAssertEqual(disk.deletes, deletes)
    }

    func testInvalidInviteSignaturesFailBeforeClassificationOrContactCreation() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        _ = try success(await send(.reload, to: owner))
        _ = try success(await send(.reload, to: remote))
        let valid = try await invite(remote)
        XCTAssertEqual(valid.preKeyResponse?.kyberPreKeyId, 0)
        let files = try storedFiles(disk)
        let keys = disk.keys
        let writes = disk.writes
        let deletes = disk.deletes
        for length in [64, 0, 1, 63, 65] {
            for kyber in [true, false] {
                var invalid = valid
                let signature = Data(repeating: 0, count: length)
                if kyber { invalid.preKeyResponse?.kyberSignature = signature }
                else { invalid.preKeyResponse?.devices[0].signedPreKey.signature = signature }
                for request in [
                    SignalRequest.receive(text: try RawEncoder().encode(invalid)),
                    .acceptInvite(envelope: invalid, firstName: "Remote", lastName: "")
                ] {
                    let reply = try await send(request, to: owner)
                    failure(reply, .invalidBundleSignature)
                    XCTAssertTrue(reply.snapshot.contacts.isEmpty)
                    XCTAssertEqual(reply.snapshot.messageCount, 0)
                    XCTAssertEqual(try storedFiles(disk), files)
                    XCTAssertEqual(disk.keys, keys)
                    XCTAssertEqual(disk.writes, writes)
                    XCTAssertEqual(disk.deletes, deletes)
                }
            }
        }
        // Valid signatures with ID zero still reach the name form without creating a session.
        let classified = try await send(.receive(text: RawEncoder().encode(valid)), to: owner)
        guard case .inviteToAccept(let pending) = try success(classified) else {
            return XCTFail("A valid PQ invite was rejected")
        }
        XCTAssertEqual(pending, valid)
        XCTAssertEqual(try storedFiles(disk), files)
    }

    func testMalformedBundleKeysFailBeforeClassificationOrContactCreation() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        _ = try success(await send(.reload, to: owner))
        _ = try success(await send(.reload, to: remote))
        let valid = try await invite(remote)
        let mutations: [(inout MessageEnvelope) -> Void] = [
            { $0.preKeyResponse?.identityKey = Data([0]) },
            { $0.preKeyResponse?.devices[0].signedPreKey.publicKey = Data([0]) },
            { $0.preKeyResponse?.kyberPubKey = Data([0]) }
        ]
        let files = try storedFiles(disk)
        let writes = disk.writes
        for mutate in mutations {
            var invalid = valid
            mutate(&invalid)
            for request in [
                SignalRequest.receive(text: try RawEncoder().encode(invalid)),
                .acceptInvite(envelope: invalid, firstName: "Remote", lastName: "")
            ] {
                let reply = try await send(request, to: owner)
                failure(reply, .invalidBundleKey)
                XCTAssertTrue(reply.snapshot.contacts.isEmpty)
                XCTAssertEqual(reply.snapshot.messageCount, 0)
                XCTAssertEqual(try storedFiles(disk), files)
                XCTAssertEqual(disk.writes, writes)
            }
        }
    }

    func testAcceptInviteReportsDecryptFailureWithoutHidingPartialChanges() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        _ = try success(await send(.reload, to: owner))
        _ = try success(await send(.reload, to: remote))
        var bad = try await invite(remote)
        bad.ciphertextMessage = Data([1])
        bad.ciphertextType = 2
        let store = disk.makeStore()
        XCTAssertTrue(store.loadSessions().isEmpty)
        let reply = try await send(.acceptInvite(envelope: bad, firstName: "Remote", lastName: ""), to: owner)
        guard case .failure(.decryptionFailed) = reply.result else {
            return XCTFail("Invalid ciphertext must not publish contactAccepted")
        }
        XCTAssertEqual(reply.snapshot.contacts.count, 1)
        XCTAssertEqual(reply.snapshot.messageCount, 0)
        XCTAssertFalse(store.loadSessions().isEmpty, "The valid mixed bundle already established a session")
        XCTAssertEqual(store.loadContacts(), reply.snapshot.contacts)
        XCTAssertTrue(store.loadMessages().isEmpty)
    }

    func testFailedReloadSanitizesPreviouslyLoadedStateAndMissingOutgoingPQIsRejected() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        _ = try success(await send(.reload, to: owner))
        _ = try success(await send(.reload, to: remote))
        let invitation = try await invite(remote)
        _ = try success(await send(.acceptInvite(envelope: invitation, firstName: "Remote", lastName: ""), to: owner))
        let outgoing = try await send(.encrypt(text: "existing history", to: id(invitation), encoding: .raw), to: owner)
        _ = try success(outgoing)
        XCTAssertEqual(outgoing.snapshot.messageCount, 1)
        let writes = disk.writes
        disk.failReads = true
        failure(try await send(.invite(encoding: .raw), to: owner), .missingPostQuantumKey)
        let reload = try await send(.reload, to: owner)
        failure(reload, .reloadFailed)
        blocked(reload.snapshot)
        for request in [
            SignalRequest.removeContact(id(invitation)), .verifyContact(id(invitation)),
            .deleteMessages(id(invitation)), .encrypt(text: "stale", to: id(invitation), encoding: .raw)
        ] {
            let reply = try await send(request, to: owner)
            failure(reply, .notInitialized)
            blocked(reply.snapshot)
        }
        XCTAssertEqual(disk.writes, writes)
        XCTAssertEqual(disk.deletes, 0)
    }

    func testResetFailureDiscardsOldManagerAndSuccessfulResetCreatesFreshAccount() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let remoteDisk = try SignalTestStorage()
        defer { remoteDisk.cleanUp() }
        let owner = service(disk)
        let remote = service(remoteDisk)
        let initial = try await send(.reload, to: owner)
        _ = try success(initial)
        _ = try success(await send(.reload, to: remote))
        let invitation = try await invite(remote)
        _ = try success(await send(.acceptInvite(envelope: invitation, firstName: "Remote", lastName: ""), to: owner))
        _ = try success(await send(.encrypt(text: "old history", to: id(invitation), encoding: .raw), to: owner))
        let oldName = try XCTUnwrap(initial.snapshot.accountName)
        let writes = disk.writes
        disk.failDeletes = true
        let failed = try await send(.resetConfirmed(.allData), to: owner)
        guard case .failure(.resetFailed) = failed.result else { return XCTFail("Wipe error was hidden") }
        blocked(failed.snapshot)
        blocked(try await send(.snapshot, to: owner).snapshot)
        failure(try await send(.invite(encoding: .raw), to: owner), .notInitialized)
        XCTAssertEqual(disk.writes, writes, "Never initialize after a failed wipe")
        disk.failDeletes = false
        let fresh = try await send(.resetConfirmed(.allData), to: owner)
        _ = try success(fresh)
        XCTAssertTrue(fresh.snapshot.isInitialized)
        XCTAssertNotEqual(fresh.snapshot.accountName, oldName)
        XCTAssertTrue(fresh.snapshot.contacts.isEmpty)
        XCTAssertEqual(fresh.snapshot.messageCount, 0)
        failure(try await send(.encrypt(text: "old contact", to: id(invitation), encoding: .raw), to: owner),
                .unknownContact)
    }

    func testResetStopsAfterIntermediateFileFailureOrFactoryCleanupFailure() async throws {
        let unavailable = try SignalTestStorage()
        defer { unavailable.cleanUp() }
        var eraseCalls = 0
        let noContainer = SignalProtocolService.testing(
            storeFactory: { unavailable.makeStore(containerAvailable: false) },
            eraseFactoryKeys: { eraseCalls += 1 }
        )
        let partial = try await send(.resetConfirmed(.factory), to: noContainer)
        guard case .failure(.resetFailed) = partial.result else { return XCTFail("Expected file-stage failure") }
        blocked(partial.snapshot)
        XCTAssertEqual(unavailable.deletes, 1, "The preceding fake Keychain wipe completed")
        XCTAssertEqual(unavailable.writes, 0)
        XCTAssertEqual(eraseCalls, 0)

        enum CleanupFailure: Error { case synthetic }
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let owner = SignalProtocolService.testing(
            storeFactory: { disk.makeStore() },
            eraseFactoryKeys: { eraseCalls += 1; throw CleanupFailure.synthetic }
        )
        _ = try success(await send(.reload, to: owner))
        let writes = disk.writes
        let failed = try await send(.resetConfirmed(.factory), to: owner)
        guard case .failure(.resetFailed) = failed.result else { return XCTFail("Expected factory cleanup failure") }
        blocked(failed.snapshot)
        XCTAssertTrue(disk.keys.isEmpty, "Do not pretend the failed reset rolled back its preceding wipe")
        XCTAssertEqual(disk.writes, writes)
        XCTAssertEqual(eraseCalls, 1)
    }

    func testResetInitializationFailureCannotReportSuccess() async throws {
        let disk = try SignalTestStorage()
        defer { disk.cleanUp() }
        let owner = service(disk)
        _ = try success(await send(.reload, to: owner))
        disk.failWrites = true
        let failed = try await send(.resetConfirmed(.allData), to: owner)
        failure(failed, .resetFailed("Account initialization failed"))
        blocked(failed.snapshot)
    }
}
#endif
