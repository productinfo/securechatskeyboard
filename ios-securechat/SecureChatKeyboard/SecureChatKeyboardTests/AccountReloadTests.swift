import Foundation
import LibSignalClient
import Security
import Testing
@testable import SecureChatKeyboard

/// Uses dictionaries and disposable files; never initializes the shared manager.
struct AccountReloadTests {
    private enum ReadFailure: Error { case unavailable }

    private func intData(_ value: Int32) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }

    private func account(staleSignedCounter: Bool = false) throws -> (keys: [String: Data], files: [String: Data]) {
        let identity = IdentityKeyPair.generate()
        let signedPrivate = PrivateKey.generate()
        let signed = try SignedPreKeyRecord(
            id: 0, timestamp: 1, privateKey: signedPrivate,
            signature: identity.privateKey.generateSignature(message: signedPrivate.publicKey.serialize())
        )
        let kem = KEMKeyPair.generate()
        let kyber = try KyberPreKeyRecord(
            id: 0, timestamp: 1, keyPair: kem,
            signature: identity.privateKey.generateSignature(message: kem.publicKey.serialize())
        )
        let encoder = JSONEncoder()
        var metadata = PreKeyMetadata()
        metadata.nextSignedPreKeyId = 1
        metadata.nextOneTimePreKeyId = PreKeyMetadata.oneTimePreKeyCount
        metadata.isSignedPreKeyRegistered = true
        metadata.scheduleNextSignedPreKeyRefresh()
        metadata.scheduleNextKyberPreKeyRefresh()
        var signedRecords = [SerializableSignedPreKey(id: 0, record: signed.serialize(), timestamp: 1)]
        if staleSignedCounter {
            let nextPrivate = PrivateKey.generate()
            let nextSigned = try SignedPreKeyRecord(
                id: 1, timestamp: 2, privateKey: nextPrivate,
                signature: identity.privateKey.generateSignature(message: nextPrivate.publicKey.serialize())
            )
            signedRecords.append(SerializableSignedPreKey(id: 1, record: nextSigned.serialize(), timestamp: 2))
            metadata.nextSignedPreKeyRefreshTime = 0
        }
        return (
            [
                "signal.accountName": Data("11111111-1111-4111-8111-111111111111".utf8),
                "signal.accountDeviceId": intData(1),
                "signal.localRegistrationId": intData(111),
                "signal.identityKeyPair": identity.serialize()
            ],
            [
                "signal_prekeys.json": try encoder.encode([SerializablePreKey]()),
                "signal_signed_prekeys.json": try encoder.encode(signedRecords),
                "signal_kyber_prekeys.json": try encoder.encode([
                    SerializableKyberPreKey(id: 0, record: kyber.serialize(), timestamp: 1)
                ]),
                "signal_contacts.json": try encoder.encode([Contact]()),
                "signal_messages.json": try encoder.encode([StorageMessage]()),
                "signal_metadata.json": try encoder.encode(metadata)
            ]
        )
    }

    @Test func onlyCompletelyAbsentAccountAllowsInitialization() throws {
        #expect(try SignalStoreManager.readAccount(loadKey: { _ in nil }, loadFile: { _ in nil }) == nil)
        #expect(throws: AccountReadError.self) {
            try SignalStoreManager.readAccount(
                loadKey: { $0 == "signal.identityKeyPair" ? Data([1]) : nil }, loadFile: { _ in nil }
            )
        }
        #expect(throws: AccountReadError.self) {
            try SignalStoreManager.readAccount(
                loadKey: { _ in nil }, loadFile: { $0 == "signal_contacts.json" ? Data("[]".utf8) : nil }
            )
        }
    }

    @Test func unavailableKeychainOrFileIsNotAnEmptyAccount() {
        #expect(throws: ReadFailure.self) {
            try SignalStoreManager.readAccount(
                loadKey: { _ in throw ReadFailure.unavailable }, loadFile: { _ in nil }
            )
        }
        #expect(throws: ReadFailure.self) {
            try SignalStoreManager.readAccount(
                loadKey: { _ in nil }, loadFile: { _ in throw ReadFailure.unavailable }
            )
        }
    }

    @Test func requiredFilesCannotDisappearOrDecodeAsEmpty() throws {
        let data = try account()
        for filename in data.files.keys {
            var files = data.files
            files.removeValue(forKey: filename)
            #expect(throws: AccountReadError.self) {
                try SignalStoreManager.readAccount(loadKey: { data.keys[$0] }, loadFile: { files[$0] })
            }
            files[filename] = Data("corrupt".utf8)
            #expect(throws: DecodingError.self) {
                try SignalStoreManager.readAccount(loadKey: { data.keys[$0] }, loadFile: { files[$0] })
            }
        }
    }

    @Test func invalidIdentifiersFailWithoutIntegerTraps() throws {
        let data = try account()
        for key in ["signal.accountDeviceId", "signal.localRegistrationId"] {
            for value in [Int32(-1), 0, Int32.max] {
                var keys = data.keys
                keys[key] = intData(value)
                #expect(throws: AccountReadError.self) {
                    try SignalStoreManager.readAccount(loadKey: { keys[$0] }, loadFile: { data.files[$0] })
                }
            }
        }
    }

    @Test func restoresIdentityAndKyberWithoutChangingInput() throws {
        let data = try account()
        let saved = try #require(try SignalStoreManager.readAccount(
            loadKey: { data.keys[$0] }, loadFile: { data.files[$0] }
        ))
        let restored = try SignalProtocolManager.restoreProtocolStore(from: saved)
        let context = NullContext()
        #expect(try restored.identityKeyPair(context: context).serialize() == data.keys["signal.identityKeyPair"])
        #expect(try restored.loadKyberPreKey(id: 0, context: context).serialize() == saved.kyberPreKeys[0].record)
        #expect(saved.sessions.isEmpty)
        #expect(saved.preKeys.isEmpty) // Exhausted one-time ECC prekeys do not imply an absent account.
    }

    @Test func staleSignedCounterPreservesIdentityAndBothStoredKeys() throws {
        let data = try account(staleSignedCounter: true)
        let saved = try #require(try SignalStoreManager.readAccount(
            loadKey: { data.keys[$0] }, loadFile: { data.files[$0] }
        ))
        #expect(saved.metadata.activeSignedPreKeyId == 0)
        #expect(saved.metadata.nextSignedPreKeyId == 2)
        let restored = try SignalProtocolManager.restoreProtocolStore(from: saved)
        let context = NullContext()
        #expect(try restored.identityKeyPair(context: context).serialize() == data.keys["signal.identityKeyPair"])
        for key in saved.signedPreKeys {
            #expect(try restored.loadSignedPreKey(id: UInt32(key.id), context: context).serialize() == key.record)
        }
        let persistedMetadata = try JSONDecoder().decode(
            PreKeyMetadata.self, from: #require(data.files["signal_metadata.json"])
        )
        #expect(persistedMetadata.activeSignedPreKeyId == 0)
        #expect(persistedMetadata.nextSignedPreKeyId == 1)
    }

    @Test func corruptSessionIsRejectedRatherThanSkipped() throws {
        var data = try account()
        data.files["signal_sessions.json"] = try JSONEncoder().encode([
            "22222222-2222-4222-8222-222222222222.1": Data("invalid session".utf8)
        ])
        let saved = try #require(try SignalStoreManager.readAccount(
            loadKey: { data.keys[$0] }, loadFile: { data.files[$0] }
        ))
        #expect(throws: (any Error).self) {
            try SignalProtocolManager.restoreProtocolStore(from: saved)
        }
    }

    @Test func invalidPreKeyCountersAndRecordIdsAreRejected() throws {
        let data = try account()
        for value in [Int32(-1), Int32.max] {
            var files = data.files
            var metadata = try JSONDecoder().decode(PreKeyMetadata.self, from: files["signal_metadata.json"]!)
            metadata.nextSignedPreKeyId = value
            metadata.nextSignedPreKeyRefreshTime = 0
            files["signal_metadata.json"] = try JSONEncoder().encode(metadata)
            #expect(throws: AccountReadError.self) {
                try SignalStoreManager.readAccount(loadKey: { data.keys[$0] }, loadFile: { files[$0] })
            }
        }
        for value in [Int32(-1), Int32.max] {
            var files = data.files
            files["signal_kyber_prekeys.json"] = try JSONEncoder().encode([
                SerializableKyberPreKey(id: value, record: Data(), timestamp: 1)
            ])
            #expect(throws: AccountReadError.self) {
                try SignalStoreManager.readAccount(loadKey: { data.keys[$0] }, loadFile: { files[$0] })
            }
        }
    }

    @Test func preKeySuccessorsNeverWrap() throws {
        #expect(try SignalProtocolManager.nextPreKeyId(after: -1) == 0)
        #expect(try SignalProtocolManager.nextPreKeyId(after: 0) == 1)
        for id in [Int32.min, -2, Int32.max - 1, Int32.max] {
            #expect(throws: AccountReadError.self) {
                try SignalProtocolManager.nextPreKeyId(after: id)
            }
        }
    }

    @Test func invalidContactDeviceIdsAreRejected() throws {
        let data = try account()
        for id in [Int32(-1), 0, 128, Int32.max] {
            var files = data.files
            files["signal_contacts.json"] = try JSONEncoder().encode([
                Contact(firstName: "Test", lastName: "", signalProtocolAddressName: "alice.example", deviceId: id)
            ])
            #expect(throws: AccountReadError.self) {
                try SignalStoreManager.readAccount(loadKey: { data.keys[$0] }, loadFile: { files[$0] })
            }
        }
    }

    @Test func dottedAddressNamesArePreserved() throws {
        var data = try account()
        let identity = IdentityKeyPair.generate().identityKey
        data.files["signal_identities.json"] = try JSONEncoder().encode(["alice.example.1": identity.serialize()])
        let saved = try #require(try SignalStoreManager.readAccount(
            loadKey: { data.keys[$0] }, loadFile: { data.files[$0] }
        ))
        let restored = try SignalProtocolManager.restoreProtocolStore(from: saved)
        let address = try ProtocolAddress(name: "alice.example", deviceId: 1)
        #expect(try restored.identity(for: address, context: NullContext())?.serialize() == identity.serialize())
    }

    /// storage.proto field 2 only: valid protobuf/public key, deliberately missing private key.
    private func publicOnlyRecord(_ publicKey: Data) -> Data {
        var record = Data([0x12])
        var length = publicKey.count
        while length >= 128 {
            record.append(UInt8(length & 0x7f) | 0x80)
            length >>= 7
        }
        record.append(UInt8(length))
        record.append(publicKey)
        return record
    }

    @Test func emptyOrPrivateKeyLessRecordsCannotActivateAccount() throws {
        let data = try account()
        let eccPublic = PrivateKey.generate().publicKey.serialize()
        let kemPublic = KEMKeyPair.generate().publicKey.serialize()
        for empty in [true, false] {
            let eccRecord = empty ? Data() : publicOnlyRecord(eccPublic)
            let kemRecord = empty ? Data() : publicOnlyRecord(kemPublic)
            let invalidFiles: [String: Data] = [
                "signal_prekeys.json": try JSONEncoder().encode([SerializablePreKey(id: 0, record: eccRecord)]),
                "signal_signed_prekeys.json": try JSONEncoder().encode([
                    SerializableSignedPreKey(id: 0, record: eccRecord, timestamp: 1)
                ]),
                "signal_kyber_prekeys.json": try JSONEncoder().encode([
                    SerializableKyberPreKey(id: 0, record: kemRecord, timestamp: 1)
                ])
            ]
            for (file, bytes) in invalidFiles {
                var files = data.files
                files[file] = bytes
                let saved = try #require(try SignalStoreManager.readAccount(
                    loadKey: { data.keys[$0] }, loadFile: { files[$0] }
                ))
                #expect(throws: (any Error).self) {
                    try SignalProtocolManager.restoreProtocolStore(from: saved)
                }
            }
        }
    }

    @Test func reloadDoesNotRetryInitializationWhenKeychainIsUnavailable() {
        var reads = 0
        var writes = 0
        let keychain = KeychainHelper(
            copyMatching: { _, _ in reads += 1; return errSecInteractionNotAllowed },
            updateItem: { _, _ in writes += 1; return errSecInteractionNotAllowed },
            addItem: { _, _ in writes += 1; return errSecInteractionNotAllowed },
            deleteItem: { _ in writes += 1; return errSecInteractionNotAllowed }
        )
        let storage = AppGroupStorage(containerURL: nil, keychain: keychain)
        let manager = SignalProtocolManager(store: SignalStoreManager(keychain: keychain, storage: storage))
        manager.reloadAccount()
        #expect(!manager.isInitialized)
        #expect(manager.accountName == nil)
        #expect(reads == 1)
        #expect(writes == 0)
        manager.initialize()
        #expect(!manager.isInitialized)
        #expect(writes == 0)
    }

    @Test func failedReloadDisablesPreviousAccountWithoutWritingOrReinitializing() throws {
        // Legacy encrypt could save key 1, fail, and leave active=0 / next=1 on disk.
        let data = try account(staleSignedCounter: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode/AccountReload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record(error) }
        }
        for (file, bytes) in data.files {
            try bytes.write(to: directory.appendingPathComponent(file))
        }
        var reads = 0
        var writes = 0
        let keychain = KeychainHelper(
            copyMatching: { query, result in
                reads += 1
                let key = (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
                guard let bytes = data.keys[key] else { return errSecItemNotFound }
                result?.pointee = bytes as NSData
                return errSecSuccess
            },
            updateItem: { _, _ in writes += 1; return errSecInteractionNotAllowed },
            addItem: { _, _ in writes += 1; return errSecInteractionNotAllowed },
            deleteItem: { _ in writes += 1; return errSecInteractionNotAllowed }
        )
        let storage = AppGroupStorage(containerURL: directory, keychain: keychain)
        let manager = SignalProtocolManager(store: SignalStoreManager(keychain: keychain, storage: storage))
        manager.reloadAccount()
        #expect(manager.isInitialized)
        #expect(reads == 4)
        #expect(writes == 0)
        #expect(manager.metadata.activeSignedPreKeyId == 0)
        #expect(manager.metadata.nextSignedPreKeyId == 2)
        #expect(manager.accountName == String(data: data.keys["signal.accountName"]!, encoding: .utf8))
        let badSession = try JSONEncoder().encode([
            "alice.example.1": Data("corrupt session".utf8)
        ])
        let sessionURL = directory.appendingPathComponent("signal_sessions.json")
        try badSession.write(to: sessionURL)
        manager.reloadAccount()
        #expect(!manager.isInitialized)
        #expect(reads == 8) // No second load through initialize() after the restoration error.
        #expect(writes == 0)
        #expect(try Data(contentsOf: sessionURL) == badSession)
        for (file, bytes) in data.files {
            #expect(try Data(contentsOf: directory.appendingPathComponent(file)) == bytes)
        }
    }
}
