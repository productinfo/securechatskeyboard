import CryptoKit
import Foundation
import Security
import XCTest
@testable import SecureChatKeyboard

/// All Security calls are replaced; files live in disposable directories, never an App Group.
final class StorageSafetyTests: XCTestCase {
    private final class MemoryKeychain {
        var data: Data?
        var readStatus: OSStatus?
        var updateStatus: OSStatus?
        var addStatus: OSStatus?
        var beforeAdd: (() -> Void)?
        var reads = 0
        var updates = 0
        var adds = 0
        var deletes = 0

        func helper() -> KeychainHelper {
            KeychainHelper(
                copyMatching: { [self] _, result in
                    reads += 1
                    if let readStatus { return readStatus }
                    guard let data else { return errSecItemNotFound }
                    result?.pointee = data as NSData
                    return errSecSuccess
                },
                updateItem: { [self] _, attributes in
                    updates += 1
                    if let updateStatus { return updateStatus }
                    guard data != nil else { return errSecItemNotFound }
                    data = (attributes as NSDictionary)[kSecValueData] as? Data
                    return errSecSuccess
                },
                addItem: { [self] attributes, _ in
                    adds += 1
                    beforeAdd?()
                    if let addStatus { return addStatus }
                    guard data == nil else { return errSecDuplicateItem }
                    data = (attributes as NSDictionary)[kSecValueData] as? Data
                    return errSecSuccess
                },
                deleteItem: { [self] _ in
                    deletes += 1
                    data = nil
                    return errSecSuccess
                }
            )
        }
    }

    private func fixture() throws -> (URL, MemoryKeychain, AppGroupStorage) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencode/StorageSafety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let memory = MemoryKeychain()
        return (directory, memory, AppGroupStorage(containerURL: directory, keychain: memory.helper()))
    }

    func testOnlyItemNotFoundReturnsNil() throws {
        let memory = MemoryKeychain()
        let helper = memory.helper()
        XCTAssertNil(try helper.loadChecked(forKey: "test"))
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecNotAvailable, errSecDecode] {
            memory.readStatus = status
            XCTAssertThrowsError(try helper.loadChecked(forKey: "test")) { error in
                guard case KeychainError.loadFailed(let actual) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual(actual, status)
            }
        }
        memory.readStatus = nil
        memory.data = Data()
        XCTAssertEqual(try helper.loadChecked(forKey: "test"), Data())
    }

    func testSuccessfulStatusWithoutDataAndInvalidUTF8AreErrors() {
        let memory = MemoryKeychain()
        let helper = memory.helper()
        memory.readStatus = errSecSuccess
        XCTAssertThrowsError(try helper.loadChecked(forKey: "test")) { error in
            guard case KeychainError.invalidData = error else { return XCTFail("\(error)") }
        }
        memory.readStatus = nil
        memory.data = Data([0xff])
        XCTAssertThrowsError(try helper.loadStringChecked(forKey: "test")) { error in
            guard case KeychainError.invalidData = error else { return XCTFail("\(error)") }
        }
        memory.data = Data("[]".utf8)
        XCTAssertThrowsError(try helper.loadChecked(forKey: "test", as: [String: Int].self)) {
            XCTAssertTrue($0 is DecodingError)
        }
    }

    func testFailedUpdatePreservesPreviousItemWithoutDeleteOrAdd() {
        let memory = MemoryKeychain()
        let old = Data("previous key".utf8)
        memory.data = old
        memory.updateStatus = errSecInteractionNotAllowed
        XCTAssertThrowsError(try memory.helper().save(Data("new key".utf8), forKey: "test"))
        XCTAssertEqual(memory.data, old)
        XCTAssertEqual(memory.updates, 1)
        XCTAssertEqual(memory.adds, 0)
        XCTAssertEqual(memory.deletes, 0)
    }

    func testSaveAddsOnlyAfterNotFoundAndHandlesConcurrentInsert() throws {
        let memory = MemoryKeychain()
        let helper = memory.helper()
        let value = Data("new".utf8)
        memory.addStatus = errSecNotAvailable
        XCTAssertThrowsError(try helper.save(value, forKey: "test"))
        XCTAssertNil(memory.data)
        XCTAssertEqual(memory.updates, 1)
        XCTAssertEqual(memory.adds, 1)
        memory.addStatus = nil
        memory.beforeAdd = { memory.data = Data("concurrent".utf8) }
        try helper.save(value, forKey: "test")
        XCTAssertEqual(memory.data, value)
        XCTAssertEqual(memory.updates, 3)
        XCTAssertEqual(memory.adds, 2)
        XCTAssertEqual(memory.deletes, 0)
    }

    func testExclusiveInsertNeverReplacesExistingItem() throws {
        let memory = MemoryKeychain()
        let old = Data(repeating: 7, count: 32)
        memory.data = old
        XCTAssertFalse(try memory.helper().saveIfAbsent(Data(repeating: 8, count: 32), forKey: "test"))
        XCTAssertEqual(memory.data, old)
        XCTAssertEqual(memory.updates, 0)
        XCTAssertEqual(memory.deletes, 0)
    }

    func testMissingFileIsNilWithoutCreatingMasterKey() throws {
        let (_, memory, storage) = try fixture()
        XCTAssertNil(try storage.loadFileChecked(named: "missing.json"))
        XCTAssertNil(try storage.loadDecodableChecked(filename: "missing.json", as: [String].self))
        XCTAssertEqual(memory.reads, 0)
        XCTAssertEqual(memory.adds, 0)
    }

    func testUnavailableContainerAndFileReadErrorsDoNotMeanAbsence() throws {
        let (directory, memory, storage) = try fixture()
        let unavailable = AppGroupStorage(containerURL: nil, keychain: memory.helper())
        XCTAssertThrowsError(try unavailable.loadFileChecked(named: "state.json")) { error in
            guard case StorageError.containerUnavailable = error else { return XCTFail("\(error)") }
        }
        let nonexistent = AppGroupStorage(
            containerURL: directory.appendingPathComponent("not-created"),
            keychain: memory.helper()
        )
        XCTAssertThrowsError(try nonexistent.loadFileChecked(named: "state.json"))
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("directory.json"), withIntermediateDirectories: false
        )
        XCTAssertThrowsError(try storage.loadFileChecked(named: "directory.json"))
        XCTAssertEqual(memory.adds, 0)
    }

    func testLegacyJSONIsReadWithoutWritingOrCreatingAKey() throws {
        let (directory, memory, storage) = try fixture()
        let url = directory.appendingPathComponent("legacy.json")
        let legacy = Data("{\"message\":\"mañana 👩🏽‍💻\"}".utf8)
        try legacy.write(to: url)
        XCTAssertEqual(try storage.loadFileChecked(named: "legacy.json"), legacy)
        XCTAssertEqual(try storage.loadDecodableChecked(
            filename: "legacy.json", as: [String: String].self
        ), ["message": "mañana 👩🏽‍💻"])
        XCTAssertEqual(try Data(contentsOf: url), legacy)
        XCTAssertEqual(memory.reads, 0)
        XCTAssertEqual(memory.adds, 0)
        XCTAssertThrowsError(try storage.saveFile(legacy, named: "legacy.json"))
        XCTAssertEqual(try Data(contentsOf: url), legacy)
        XCTAssertEqual(memory.adds, 0)
    }

    func testDanglingFileLinkIsAnErrorRatherThanAbsence() throws {
        let (directory, memory, storage) = try fixture()
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("state.json"),
            withDestinationURL: directory.appendingPathComponent("missing-target")
        )
        XCTAssertThrowsError(try storage.loadFileChecked(named: "state.json"))
        XCTAssertEqual(memory.adds, 0)
    }

    func testInvalidMasterKeyCannotBeReplaced() throws {
        let (directory, memory, storage) = try fixture()
        let url = directory.appendingPathComponent("state.json")
        let original = Data(repeating: 1, count: 48)
        try original.write(to: url)
        for length in [0, 31, 33] {
            let invalid = Data(repeating: 5, count: length)
            memory.data = invalid
            XCTAssertThrowsError(try storage.loadFileChecked(named: "state.json")) { error in
                guard case StorageError.invalidMasterKeyLength(let actual) = error else {
                    return XCTFail("\(error)")
                }
                XCTAssertEqual(actual, length)
            }
            XCTAssertThrowsError(try storage.saveFile(Data("[]".utf8), named: "state.json"))
            XCTAssertEqual(memory.data, invalid)
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        XCTAssertEqual(memory.adds, 0)
        XCTAssertEqual(memory.updates, 0)
    }

    func testMissingMasterKeyWithExistingHiddenFileCannotGenerateReplacement() throws {
        let (directory, memory, storage) = try fixture()
        let url = directory.appendingPathComponent(".existing-state")
        let original = Data(repeating: 9, count: 48)
        try original.write(to: url)
        XCTAssertThrowsError(try storage.loadFileChecked(named: ".existing-state"))
        XCTAssertThrowsError(try storage.saveFile(Data("[]".utf8), named: "new.json")) { error in
            guard case StorageError.encryptionKeyUnavailable = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(memory.adds, 0)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testEmptyInstallationCreatesKeyAndReloadsEncryptedData() throws {
        let (directory, memory, storage) = try fixture()
        let payload = ["text": "mañana 👩🏽‍💻", "empty": ""]
        try storage.saveEncodable(payload, filename: "state.json")
        XCTAssertEqual(memory.data?.count, 32)
        XCTAssertEqual(memory.adds, 1)
        XCTAssertEqual(memory.updates, 0)
        let reloaded = AppGroupStorage(containerURL: directory, keychain: memory.helper())
        XCTAssertEqual(try reloaded.loadDecodableChecked(
            filename: "state.json", as: [String: String].self
        ), payload)
        XCTAssertEqual(memory.adds, 1)
    }

    func testConcurrentMasterKeyInsertionUsesWinningKeyWithoutUpdatingIt() throws {
        let (directory, memory, storage) = try fixture()
        let winner = Data(repeating: 42, count: 32)
        memory.beforeAdd = { memory.data = winner }
        let payload = Data("[]".utf8)
        try storage.saveFile(payload, named: "state.json")
        let ciphertext = try Data(contentsOf: directory.appendingPathComponent("state.json"))
        let clear = try AES.GCM.open(
            AES.GCM.SealedBox(combined: ciphertext), using: SymmetricKey(data: winner)
        )
        XCTAssertEqual(clear, payload)
        XCTAssertEqual(memory.data, winner)
        XCTAssertEqual(memory.updates, 0)
        XCTAssertEqual(memory.deletes, 0)
    }

    func testRemovedMasterKeyCannotBeReusedFromMemory() throws {
        let (directory, memory, storage) = try fixture()
        try storage.saveFile(Data("[]".utf8), named: "state.json")
        XCTAssertNotNil(try storage.loadFileChecked(named: "state.json"))
        let url = directory.appendingPathComponent("state.json")
        let original = try Data(contentsOf: url)
        memory.data = nil // Simulates wipeAll after the shared helper has already read the key.
        XCTAssertThrowsError(try storage.loadFileChecked(named: "state.json"))
        XCTAssertThrowsError(try storage.saveFile(Data("{}".utf8), named: "state.json"))
        XCTAssertNil(memory.data)
        XCTAssertEqual(memory.adds, 1)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testLockedKeychainDoesNotRewriteFilesAndCanRecoverOnNextRead() throws {
        let (directory, memory, storage) = try fixture()
        let payload = Data("[]".utf8)
        try storage.saveFile(payload, named: "state.json")
        let url = directory.appendingPathComponent("state.json")
        let original = try Data(contentsOf: url)
        let key = memory.data
        memory.readStatus = errSecInteractionNotAllowed
        XCTAssertThrowsError(try storage.loadFileChecked(named: "state.json"))
        XCTAssertThrowsError(try storage.saveFile(Data("{}".utf8), named: "state.json"))
        XCTAssertEqual(memory.data, key)
        XCTAssertEqual(try Data(contentsOf: url), original)
        memory.readStatus = nil
        XCTAssertEqual(try storage.loadFileChecked(named: "state.json"), payload)
        XCTAssertEqual(memory.adds, 1)
    }

    func testCorruptCiphertextAndDecodeFailureThrowWithoutRewritingFiles() throws {
        let (directory, _, storage) = try fixture()
        let url = directory.appendingPathComponent("state.json")
        try storage.saveFile(Data("[]".utf8), named: "state.json")
        let original = try Data(contentsOf: url)
        XCTAssertThrowsError(try storage.loadDecodableChecked(
            filename: "state.json", as: [String: Int].self
        )) { XCTAssertTrue($0 is DecodingError) }
        XCTAssertEqual(try Data(contentsOf: url), original)
        var corrupted = original
        corrupted[corrupted.count - 1] ^= 1
        try corrupted.write(to: url)
        XCTAssertThrowsError(try storage.loadFileChecked(named: "state.json"))
        XCTAssertEqual(try Data(contentsOf: url), corrupted)
    }
}
