import Foundation

/// Manages all Signal Protocol store data persistence.
/// This is the central persistence layer that replaces Android's SignalProtocolStoreImpl + StorageHelper.
///
/// On iOS, we split storage:
///   - Keychain: identity key pair (hardware-backed encryption)
///   - App Group files: session records, pre-keys, signed pre-keys, kyber pre-keys, sender keys
///   - App Group UserDefaults: metadata (rotation timestamps, active IDs)
///
/// All store data is serialized via Codable and stored as JSON.
/// libsignal-swift store protocols will be implemented once the SPM dependency is integrated.
final class SignalStoreManager {

    static let shared = SignalStoreManager()

    private let keychain: KeychainHelper
    private let storage: AppGroupStorage

    // MARK: - Keychain Keys

    private enum Keys {
        static let identityKeyPair = "signal.identityKeyPair"
        static let localRegistrationId = "signal.localRegistrationId"
        static let accountName = "signal.accountName"
        static let accountDeviceId = "signal.accountDeviceId"
    }

    // MARK: - File Names

    private enum Files {
        static let preKeys = "signal_prekeys.json"
        static let signedPreKeys = "signal_signed_prekeys.json"
        static let sessions = "signal_sessions.json"
        static let senderKeys = "signal_sender_keys.json"
        static let kyberPreKeys = "signal_kyber_prekeys.json"
        static let identityStore = "signal_identities.json"
        static let contacts = "signal_contacts.json"
        static let messages = "signal_messages.json"
        static let metadata = "signal_metadata.json"
    }

    private convenience init() {
        self.init(keychain: .shared, storage: .shared)
    }

    init(keychain: KeychainHelper, storage: AppGroupStorage) {
        self.keychain = keychain
        self.storage = storage
    }

    struct AccountSnapshot {
        let name: String
        let deviceId: Int32
        let registrationId: Int32
        let identity: Data
        let preKeys: [SerializablePreKey]
        let signedPreKeys: [SerializableSignedPreKey]
        let kyberPreKeys: [SerializableKyberPreKey]
        let sessions: [String: Data]
        let identities: [String: Data]
        let contacts: [Contact]
        let messages: [StorageMessage]
        let metadata: PreKeyMetadata
    }

    /// Loads all account files before the caller publishes any in-memory state.
    /// This is not a cross-process transaction.
    func loadAccountSnapshot() throws -> AccountSnapshot? {
        try Self.readAccount(loadKey: keychain.loadChecked, loadFile: storage.loadFileChecked)
    }

    static func readAccount(
        loadKey: (String) throws -> Data?,
        loadFile: (String) throws -> Data?
    ) throws -> AccountSnapshot? {
        var keys: [String: Data] = [:]
        for key in [Keys.accountName, Keys.accountDeviceId, Keys.localRegistrationId, Keys.identityKeyPair] {
            keys[key] = try loadKey(key)
        }
        var files: [String: Data] = [:]
        for file in [Files.preKeys, Files.signedPreKeys, Files.kyberPreKeys, Files.sessions,
                     Files.senderKeys, Files.identityStore, Files.contacts, Files.messages, Files.metadata] {
            files[file] = try loadFile(file)
        }
        guard !keys.isEmpty || !files.isEmpty else { return nil }

        func requiredKey(_ key: String) throws -> Data {
            guard let data = keys[key] else { throw AccountReadError.missingField(key) }
            return data
        }
        func integer(_ key: String) throws -> Int32 {
            let data = try requiredKey(key)
            guard data.count == MemoryLayout<Int32>.size else { throw AccountReadError.invalidField(key) }
            return data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        }
        func decode<T: Decodable>(_ file: String, as type: T.Type) throws -> T {
            guard let data = files[file] else { throw AccountReadError.missingField(file) }
            return try JSONDecoder().decode(type, from: data)
        }
        guard let name = String(data: try requiredKey(Keys.accountName), encoding: .utf8),
              UUID(uuidString: name) != nil else {
            throw AccountReadError.invalidField(Keys.accountName)
        }
        let deviceId = try integer(Keys.accountDeviceId)
        let registrationId = try integer(Keys.localRegistrationId)
        guard (1...127).contains(deviceId) else { throw AccountReadError.invalidField(Keys.accountDeviceId) }
        guard (1...16383).contains(registrationId) else {
            throw AccountReadError.invalidField(Keys.localRegistrationId)
        }
        let preKeys = try decode(Files.preKeys, as: [SerializablePreKey].self)
        let signedPreKeys = try decode(Files.signedPreKeys, as: [SerializableSignedPreKey].self)
        let kyberPreKeys = try decode(Files.kyberPreKeys, as: [SerializableKyberPreKey].self)
        guard preKeys.allSatisfy({ (0..<Int32.max).contains($0.id) }),
              !signedPreKeys.isEmpty, signedPreKeys.allSatisfy({ (0..<Int32.max).contains($0.id) }),
              !kyberPreKeys.isEmpty, kyberPreKeys.allSatisfy({ (0..<Int32.max).contains($0.id) }) else {
            throw AccountReadError.invalidField("prekeys")
        }
        var metadata = try decode(Files.metadata, as: PreKeyMetadata.self)
        guard (0..<Int32.max).contains(metadata.nextSignedPreKeyId),
              (0..<Int32.max).contains(metadata.nextOneTimePreKeyId),
              metadata.signedPreKeyFailureCount >= 0 else {
            throw AccountReadError.invalidField("prekey counters")
        }
        func nextUnusedId(_ counter: Int32, existing: [Int32]) throws -> Int32 {
            guard let highest = existing.max(), highest >= counter else { return counter }
            let (next, overflow) = highest.addingReportingOverflow(1)
            guard !overflow, next < Int32.max else {
                throw AccountReadError.invalidField("prekey ID exhausted")
            }
            return next
        }
        // Older writers could save a key before saving its next-ID counter.
        // Advance only the in-memory counters; never replace keys or promote the active key.
        metadata.nextSignedPreKeyId = try nextUnusedId(metadata.nextSignedPreKeyId, existing: signedPreKeys.map(\.id))
        metadata.nextOneTimePreKeyId = try nextUnusedId(metadata.nextOneTimePreKeyId, existing: preKeys.map(\.id))
        let contacts = try decode(Files.contacts, as: [Contact].self)
        guard contacts.allSatisfy({ (1...127).contains($0.deviceId) && !$0.signalProtocolAddressName.isEmpty }) else {
            throw AccountReadError.invalidField("contacts")
        }
        return AccountSnapshot(
            name: name, deviceId: deviceId, registrationId: registrationId,
            identity: try requiredKey(Keys.identityKeyPair),
            preKeys: preKeys, signedPreKeys: signedPreKeys, kyberPreKeys: kyberPreKeys,
            sessions: try files[Files.sessions].map { try JSONDecoder().decode([String: Data].self, from: $0) } ?? [:],
            identities: try files[Files.identityStore].map { try JSONDecoder().decode([String: Data].self, from: $0) } ?? [:],
            contacts: contacts,
            messages: try decode(Files.messages, as: [StorageMessage].self),
            metadata: metadata
        )
    }

    // MARK: - Identity Key Pair (Keychain — hardware-backed)

    func saveIdentityKeyPair(_ data: Data) throws {
        try keychain.save(data, forKey: Keys.identityKeyPair)
    }

    func loadIdentityKeyPair() -> Data? {
        return keychain.load(forKey: Keys.identityKeyPair)
    }

    // MARK: - Registration ID

    func saveLocalRegistrationId(_ id: Int32) throws {
        let data = withUnsafeBytes(of: id) { Data($0) }
        try keychain.save(data, forKey: Keys.localRegistrationId)
    }

    func loadLocalRegistrationId() -> Int32? {
        guard let data = keychain.load(forKey: Keys.localRegistrationId),
              data.count == MemoryLayout<Int32>.size else { return nil }
        return data.withUnsafeBytes { $0.load(as: Int32.self) }
    }

    // MARK: - Account Info

    func saveAccountName(_ name: String) throws {
        try keychain.saveString(name, forKey: Keys.accountName)
    }

    func loadAccountName() -> String? {
        return keychain.loadString(forKey: Keys.accountName)
    }

    func saveAccountDeviceId(_ id: Int32) throws {
        let data = withUnsafeBytes(of: id) { Data($0) }
        try keychain.save(data, forKey: Keys.accountDeviceId)
    }

    func loadAccountDeviceId() -> Int32? {
        guard let data = keychain.load(forKey: Keys.accountDeviceId),
              data.count == MemoryLayout<Int32>.size else { return nil }
        return data.withUnsafeBytes { $0.load(as: Int32.self) }
    }

    // MARK: - Pre-Keys (App Group files)

    func savePreKeys(_ preKeys: [SerializablePreKey]) throws {
        try storage.saveEncodable(preKeys, filename: Files.preKeys)
    }

    func loadPreKeys() -> [SerializablePreKey] {
        return storage.loadDecodable(filename: Files.preKeys, as: [SerializablePreKey].self) ?? []
    }

    // MARK: - Signed Pre-Keys

    func saveSignedPreKeys(_ signedPreKeys: [SerializableSignedPreKey]) throws {
        try storage.saveEncodable(signedPreKeys, filename: Files.signedPreKeys)
    }

    func loadSignedPreKeys() -> [SerializableSignedPreKey] {
        return storage.loadDecodable(
            filename: Files.signedPreKeys, as: [SerializableSignedPreKey].self
        ) ?? []
    }

    // MARK: - Kyber Pre-Keys

    func saveKyberPreKeys(_ kyberPreKeys: [SerializableKyberPreKey]) throws {
        try storage.saveEncodable(kyberPreKeys, filename: Files.kyberPreKeys)
    }

    func loadKyberPreKeys() -> [SerializableKyberPreKey] {
        return storage.loadDecodable(
            filename: Files.kyberPreKeys, as: [SerializableKyberPreKey].self
        ) ?? []
    }

    // MARK: - Sessions

    func saveSessions(_ sessions: [String: Data]) throws {
        try storage.saveEncodable(sessions, filename: Files.sessions)
    }

    func loadSessions() -> [String: Data] {
        return storage.loadDecodable(filename: Files.sessions, as: [String: Data].self) ?? [:]
    }

    // MARK: - Sender Keys

    func saveSenderKeys(_ senderKeys: [String: Data]) throws {
        try storage.saveEncodable(senderKeys, filename: Files.senderKeys)
    }

    func loadSenderKeys() -> [String: Data] {
        return storage.loadDecodable(filename: Files.senderKeys, as: [String: Data].self) ?? [:]
    }

    // MARK: - Identity Store (trusted identities)

    func saveIdentities(_ identities: [String: Data]) throws {
        try storage.saveEncodable(identities, filename: Files.identityStore)
    }

    func loadIdentities() -> [String: Data] {
        return storage.loadDecodable(filename: Files.identityStore, as: [String: Data].self) ?? [:]
    }

    // MARK: - Contacts

    func saveContacts(_ contacts: [Contact]) throws {
        try storage.saveEncodable(contacts, filename: Files.contacts)
    }

    func loadContacts() -> [Contact] {
        return storage.loadDecodable(filename: Files.contacts, as: [Contact].self) ?? []
    }

    // MARK: - Messages

    func saveMessages(_ messages: [StorageMessage]) throws {
        try storage.saveEncodable(messages, filename: Files.messages)
    }

    func loadMessages() -> [StorageMessage] {
        return storage.loadDecodable(filename: Files.messages, as: [StorageMessage].self) ?? []
    }

    // MARK: - Pre-Key Metadata

    func saveMetadata(_ metadata: PreKeyMetadata) throws {
        try storage.saveEncodable(metadata, filename: Files.metadata)
    }

    func loadMetadata() -> PreKeyMetadata {
        return storage.loadDecodable(filename: Files.metadata, as: PreKeyMetadata.self)
            ?? PreKeyMetadata()
    }

    // MARK: - Wipe All Data

    func wipeAll() throws {
        try keychain.deleteAll()
        try storage.deleteFile(named: Files.preKeys)
        try storage.deleteFile(named: Files.signedPreKeys)
        try storage.deleteFile(named: Files.sessions)
        try storage.deleteFile(named: Files.senderKeys)
        try storage.deleteFile(named: Files.kyberPreKeys)
        try storage.deleteFile(named: Files.identityStore)
        try storage.deleteFile(named: Files.contacts)
        try storage.deleteFile(named: Files.messages)
        try storage.deleteFile(named: Files.metadata)
    }
}

enum AccountReadError: Error {
    case missingField(String)
    case invalidField(String)
}

// MARK: - Serializable Store Records

/// Serializable pre-key record for JSON storage
struct SerializablePreKey: Codable {
    let id: Int32
    let record: Data  // serialized PreKeyRecord bytes
}

/// Serializable signed pre-key record for JSON storage
struct SerializableSignedPreKey: Codable {
    let id: Int32
    let record: Data  // serialized SignedPreKeyRecord bytes
    let timestamp: Int64
}

/// Serializable Kyber pre-key record for JSON storage
struct SerializableKyberPreKey: Codable {
    let id: Int32
    let record: Data  // serialized KyberPreKeyRecord bytes
    let timestamp: Int64
    var used: Bool = false
}
