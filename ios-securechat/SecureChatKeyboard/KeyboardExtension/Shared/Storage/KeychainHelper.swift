import Foundation
import Security

/// Secure Keychain wrapper for storing cryptographic keys and sensitive data.
/// Replaces Android's EncryptedSharedPreferences with hardware-backed iOS Keychain.
/// Data is encrypted by iOS using the device passcode-derived key (Secure Enclave on supported devices).
final class KeychainHelper {

    static let shared = KeychainHelper()

    /// The App Group identifier shared between the main app and the keyboard extension.
    /// IMPORTANT: Replace with your actual App Group ID from Apple Developer Portal.
    static let appGroupID = "group.com.bwt.securechats"
    static let serviceID = "com.bwt.securechats.keychain"

    private let copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let updateItem: (CFDictionary, CFDictionary) -> OSStatus
    private let addItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let deleteItem: (CFDictionary) -> OSStatus

    private convenience init() {
        self.init(
            copyMatching: SecItemCopyMatching, updateItem: SecItemUpdate,
            addItem: SecItemAdd, deleteItem: SecItemDelete
        )
    }

    init(
        copyMatching: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        updateItem: @escaping (CFDictionary, CFDictionary) -> OSStatus,
        addItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus,
        deleteItem: @escaping (CFDictionary) -> OSStatus
    ) {
        self.copyMatching = copyMatching
        self.updateItem = updateItem
        self.addItem = addItem
        self.deleteItem = deleteItem
    }

    // MARK: - Save

    func save(_ data: Data, forKey key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceID,
            kSecAttrAccount as String: key,
            kSecAttrAccessGroup as String: Self.appGroupID
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        var status = updateItem(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            if try saveIfAbsent(data, forKey: key) { return }
            // Another process inserted the item after our update found it absent.
            status = updateItem(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status: status)
        }
    }

    /// Returns false if an item already exists, without modifying it.
    func saveIfAbsent(_ data: Data, forKey key: String) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceID,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrAccessGroup as String: Self.appGroupID
        ]
        let status = addItem(query as CFDictionary, nil)
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status: status)
        }
        return true
    }

    func save<T: Encodable>(_ object: T, forKey key: String) throws {
        let data = try JSONEncoder().encode(object)
        try save(data, forKey: key)
    }

    func saveString(_ string: String, forKey key: String) throws {
        guard let data = string.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }
        try save(data, forKey: key)
    }

    // MARK: - Load

    func load(forKey key: String) -> Data? {
        try? loadChecked(forKey: key)
    }

    /// Returns nil only when Keychain confirms that the item does not exist.
    func loadChecked(forKey key: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceID,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrAccessGroup as String: Self.appGroupID
        ]

        var result: AnyObject?
        let status = copyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainError.loadFailed(status: status)
        }
        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }
        return data
    }

    func load<T: Decodable>(forKey key: String, as type: T.Type) -> T? {
        try? loadChecked(forKey: key, as: type)
    }

    func loadChecked<T: Decodable>(forKey key: String, as type: T.Type) throws -> T? {
        guard let data = try loadChecked(forKey: key) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    func loadString(forKey key: String) -> String? {
        try? loadStringChecked(forKey: key)
    }

    func loadStringChecked(forKey key: String) throws -> String? {
        guard let data = try loadChecked(forKey: key) else { return nil }
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidData
        }
        return string
    }

    // MARK: - Delete

    func delete(forKey key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceID,
            kSecAttrAccount as String: key,
            kSecAttrAccessGroup as String: Self.appGroupID
        ]

        let status = deleteItem(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailed(status: status)
        }
    }

    /// Delete all items for this service. Use with caution.
    func deleteAll() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceID,
            kSecAttrAccessGroup as String: Self.appGroupID
        ]

        let status = deleteItem(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailed(status: status)
        }
    }

    // MARK: - Existence Check

    func exists(forKey key: String) -> Bool {
        return load(forKey: key) != nil
    }
}

// MARK: - Errors

enum KeychainError: LocalizedError {
    case saveFailed(status: OSStatus)
    case loadFailed(status: OSStatus)
    case invalidData
    case deleteFailed(status: OSStatus)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed(let status):
            return "Keychain save failed with status: \(status)"
        case .loadFailed(let status):
            return "Keychain load failed with status: \(status)"
        case .invalidData:
            return "Keychain item contains invalid data"
        case .deleteFailed(let status):
            return "Keychain delete failed with status: \(status)"
        case .encodingFailed:
            return "Failed to encode data for Keychain storage"
        }
    }
}
