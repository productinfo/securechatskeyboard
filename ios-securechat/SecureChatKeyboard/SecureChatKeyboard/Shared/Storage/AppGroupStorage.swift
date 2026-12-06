import Foundation
import CryptoKit

/// Shared storage accessible from both the main app and the keyboard extension.
/// Uses App Group UserDefaults for metadata and the shared file container for larger data.
///
/// ALL file data is encrypted at-rest using AES-256-GCM with a master key stored in the iOS Keychain
/// (hardware-backed via Secure Enclave on supported devices). This is the iOS equivalent of Android's
/// EncryptedSharedPreferences + EncryptedFile.
///
/// Encryption flow:
///   1. On the first encrypted write to empty storage, a 256-bit AES master key is generated
///   2. The master key is stored in the iOS Keychain (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
///   3. Every file write: JSON data -> AES-256-GCM encrypt with master key -> write ciphertext to disk
///   4. Every file read: read ciphertext -> AES-256-GCM decrypt with master key -> return JSON data
///   5. Legacy plaintext JSON remains readable without being rewritten during a load
final class AppGroupStorage {

    static let shared = AppGroupStorage()

    private let defaults: UserDefaults?
    private let containerURL: URL?
    private let keychain: KeychainHelper

    /// Keychain key for the storage master encryption key
    private static let masterKeyKeychainKey = "storage.masterEncryptionKey"

    private convenience init() {
        let groupID = KeychainHelper.appGroupID
        self.init(
            containerURL: FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: groupID
            ),
            keychain: .shared,
            defaults: UserDefaults(suiteName: groupID)
        )
    }

    init(containerURL: URL?, keychain: KeychainHelper, defaults: UserDefaults? = nil) {
        self.containerURL = containerURL
        self.keychain = keychain
        self.defaults = defaults
    }

    // MARK: - Master Key Management

    private func loadMasterKeyChecked() throws -> SymmetricKey? {
        guard let keyData = try keychain.loadChecked(forKey: Self.masterKeyKeychainKey) else {
            return nil
        }
        guard keyData.count == 32 else {
            throw StorageError.invalidMasterKeyLength(keyData.count)
        }
        return SymmetricKey(data: keyData)
    }

    /// Only a write to a container without existing payloads may create a master key.
    private func loadOrCreateMasterKey() throws -> SymmetricKey {
        if let key = try loadMasterKeyChecked() { return key }
        guard let containerURL else { throw StorageError.containerUnavailable }
        let entries = try FileManager.default.contentsOfDirectory(
            at: containerURL, includingPropertiesForKeys: [.isDirectoryKey]
        )
        let hasStoredFiles = try entries.contains { url in
            // These are container infrastructure, not files written by this helper.
            if url.lastPathComponent == ".com.apple.mobile_container_manager.metadata.plist" {
                return false
            }
            if ["Library", "SystemData"].contains(url.lastPathComponent),
               try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                return false
            }
            return true
        }
        guard !hasStoredFiles else { throw StorageError.encryptionKeyUnavailable }

        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        if try keychain.saveIfAbsent(keyData, forKey: Self.masterKeyKeychainKey) {
            return newKey
        }
        // The app or extension may have created the key concurrently. Never replace it.
        guard let key = try loadMasterKeyChecked() else {
            throw StorageError.encryptionKeyUnavailable
        }
        return key
    }

    // MARK: - AES-256-GCM Encryption / Decryption

    /// Encrypts data using AES-256-GCM with the master key.
    /// Returns: nonce (12 bytes) + ciphertext + tag (16 bytes)
    private func encrypt(_ plaintext: Data) throws -> Data {
        let key = try loadOrCreateMasterKey()
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw StorageError.encryptionFailed
        }
        return combined
    }

    /// Decrypts AES-256-GCM encrypted data using the master key.
    /// Input format: nonce (12 bytes) + ciphertext + tag (16 bytes)
    private func decrypt(_ ciphertext: Data) throws -> Data {
        guard let key = try loadMasterKeyChecked() else {
            throw StorageError.encryptionKeyUnavailable
        }
        let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(sealedBox, using: key)
    }

    // MARK: - UserDefaults (metadata, rotation timestamps, settings)

    func set<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults?.set(data, forKey: key)
    }

    func get<T: Decodable>(forKey key: String, as type: T.Type) -> T? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func setInt(_ value: Int, forKey key: String) {
        defaults?.set(value, forKey: key)
    }

    func getInt(forKey key: String) -> Int {
        return defaults?.integer(forKey: key) ?? 0
    }

    func setInt64(_ value: Int64, forKey key: String) {
        defaults?.set(value, forKey: key)
    }

    func getInt64(forKey key: String) -> Int64 {
        return Int64(defaults?.integer(forKey: key) ?? 0)
    }

    func setBool(_ value: Bool, forKey key: String) {
        defaults?.set(value, forKey: key)
    }

    func getBool(forKey key: String) -> Bool {
        return defaults?.bool(forKey: key) ?? false
    }

    func setString(_ value: String, forKey key: String) {
        defaults?.set(value, forKey: key)
    }

    func getString(forKey key: String) -> String? {
        return defaults?.string(forKey: key)
    }

    func remove(forKey key: String) {
        defaults?.removeObject(forKey: key)
    }

    // MARK: - Encrypted File Container (all data encrypted at-rest with AES-256-GCM)

    /// Saves data to the App Group container, encrypted with AES-256-GCM.
    func saveFile(_ data: Data, named filename: String) throws {
        guard let url = containerURL?.appendingPathComponent(filename) else {
            throw StorageError.containerUnavailable
        }
        let encrypted = try encrypt(data)
        try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func loadFile(named filename: String) -> Data? {
        try? loadFileChecked(named: filename)
    }

    /// Returns nil only for a missing file in an accessible container. Never writes during a load.
    func loadFileChecked(named filename: String) throws -> Data? {
        guard let containerURL else { throw StorageError.containerUnavailable }
        let url = containerURL.appendingPathComponent(filename)
        let rawData: Data
        do {
            rawData = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A missing/unavailable container must not look like a new installation.
            let entries = try FileManager.default.contentsOfDirectory(
                at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil
            )
            guard !entries.contains(where: { $0.lastPathComponent == url.lastPathComponent }) else {
                throw error
            }
            return nil
        }

        if let json = try? JSONSerialization.jsonObject(with: rawData),
           JSONSerialization.isValidJSONObject(json) {
            return rawData
        }
        return try decrypt(rawData)
    }

    func deleteFile(named filename: String) throws {
        guard let url = containerURL?.appendingPathComponent(filename) else {
            throw StorageError.containerUnavailable
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func saveEncodable<T: Encodable>(_ object: T, filename: String) throws {
        let data = try JSONEncoder().encode(object)
        try saveFile(data, named: filename)
    }

    func loadDecodable<T: Decodable>(filename: String, as type: T.Type) -> T? {
        try? loadDecodableChecked(filename: filename, as: type)
    }

    func loadDecodableChecked<T: Decodable>(filename: String, as type: T.Type) throws -> T? {
        guard let data = try loadFileChecked(named: filename) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }
}

enum StorageError: LocalizedError {
    case containerUnavailable
    case encryptionKeyUnavailable
    case invalidMasterKeyLength(Int)
    case encryptionFailed

    var errorDescription: String? {
        switch self {
        case .containerUnavailable:
            return "App Group container is not available"
        case .encryptionKeyUnavailable:
            return "Storage encryption master key is not available"
        case .invalidMasterKeyLength(let count):
            return "Storage encryption master key has invalid length: \(count)"
        case .encryptionFailed:
            return "Failed to encrypt data for storage"
        }
    }
}
