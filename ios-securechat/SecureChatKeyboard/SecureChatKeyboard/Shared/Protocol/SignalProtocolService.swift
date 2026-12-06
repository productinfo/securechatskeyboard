import Foundation
import LibSignalClient

struct SignalContactID: Hashable {
    let addressName: String
    let deviceId: Int32
}

struct SignalSnapshot {
    let isInitialized: Bool
    let accountName: String?
    let deviceId: Int32?
    let contacts: [Contact]
    let messageCount: Int
}

enum SignalResetKind { case allData, factory }

enum SignalRequest {
    case snapshot
    case reload
    case encrypt(text: String, to: SignalContactID, encoding: EncodingMode)
    case invite(encoding: EncodingMode)
    case receive(text: String)
    case acceptInvite(envelope: MessageEnvelope, firstName: String, lastName: String)
    case removeContact(SignalContactID)
    case verifyContact(SignalContactID)
    case messages(SignalContactID)
    case fingerprint(SignalContactID)
    case deleteMessages(SignalContactID)
    case resetConfirmed(SignalResetKind)
}

enum SignalResponse {
    case done
    case encoded(String)
    case ownMessage
    case inviteToAccept(MessageEnvelope)
    case sessionUpdated(Contact)
    case decrypted(contact: Contact, plaintext: String, messages: [StorageMessage])
    case contactAccepted(contact: Contact, plaintext: String?, messages: [StorageMessage])
    case messages(contact: Contact, items: [StorageMessage])
    case fingerprint(contact: Contact, groups: [String])
}

enum SignalServiceError: LocalizedError, Equatable {
    case notInitialized, reloadFailed
    case invalidContact, duplicateContact, unknownContact
    case invalidInput(String), invalidEnvelope(String)
    case missingPostQuantumKey, inviteFailed, bundleFailed
    case invalidBundleKey, invalidBundleSignature
    case encryptionFailed, decryptionFailed(String)
    case codecFailed(String), fingerprintUnavailable
    case resetFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInitialized: return "Account unavailable. Check storage access before retrying."
        case .reloadFailed: return "The account could not be loaded. Existing data was not reset."
        case .invalidContact: return "Invalid contact details."
        case .duplicateContact: return "This contact already exists."
        case .unknownContact: return "Contact unavailable. Select a current contact."
        case .invalidInput: return "Invalid or empty input."
        case .invalidEnvelope: return "Invalid message envelope."
        case .missingPostQuantumKey: return "Required post-quantum key data is missing."
        case .invalidBundleKey: return "Invalid pre-key data."
        case .invalidBundleSignature: return "Invalid pre-key signature."
        case .inviteFailed: return "Could not create an invitation."
        case .bundleFailed: return "Could not establish the post-quantum session."
        case .encryptionFailed: return "Encryption failed."
        case .decryptionFailed: return "Decryption failed."
        case .codecFailed: return "Message encoding or decoding failed."
        case .fingerprintUnavailable: return "Verification code unavailable."
        case .resetFailed: return "Reset failed. Data may have been partially removed; account access is blocked."
        }
    }
}

/// Success describes the current in-memory result, not a durable transaction.
struct SignalReply {
    let result: Result<SignalResponse, SignalServiceError>
    let snapshot: SignalSnapshot
}

typealias SignalCompletion = @MainActor (SignalReply) -> Void

protocol SignalProtocolBackend: AnyObject {
    func handle(_ request: SignalRequest) -> SignalReply
}

/// Serial owner of protocol state. UI callers exchange value requests, replies and snapshots.
final class SignalProtocolService {
    static let shared = SignalProtocolService { queue in
        StoredSignalBackend(queue: queue, store: .shared, eraseFactoryKeys: {
            try KeychainHelper.shared.delete(forKey: "storage.masterEncryptionKey")
            try KeychainHelper.shared.deleteAll()
        })
    }

    private let queue = DispatchQueue(label: "com.bwt.securechats.signal", qos: .userInitiated)
    private let makeBackend: (DispatchQueue) -> SignalProtocolBackend
    private var backend: SignalProtocolBackend?

    private init(makeBackend: @escaping (DispatchQueue) -> SignalProtocolBackend) {
        self.makeBackend = makeBackend
    }

    func submit(_ request: SignalRequest, completion: @escaping SignalCompletion) {
        queue.async {
            dispatchPrecondition(condition: .onQueue(self.queue))
            dispatchPrecondition(condition: .notOnQueue(.main))
            let owned: SignalProtocolBackend
            if let backend = self.backend {
                owned = backend
            } else {
                owned = self.makeBackend(self.queue)
                self.backend = owned
            }
            let reply = owned.handle(request)
            DispatchQueue.main.async {
                dispatchPrecondition(condition: .onQueue(.main))
                completion(reply)
            }
        }
    }

    #if DEBUG
    static func testing(
        makeBackend: @escaping (DispatchQueue) -> SignalProtocolBackend
    ) -> SignalProtocolService {
        SignalProtocolService(makeBackend: makeBackend)
    }

    static func testing(
        storeFactory: @escaping () -> SignalStoreManager,
        eraseFactoryKeys: @escaping () throws -> Void
    ) -> SignalProtocolService {
        SignalProtocolService { queue in
            StoredSignalBackend(queue: queue, store: storeFactory(), eraseFactoryKeys: eraseFactoryKeys)
        }
    }
    #endif
}

private final class StoredSignalBackend: SignalProtocolBackend {
    private let queue: DispatchQueue
    private let store: SignalStoreManager
    private let eraseFactoryKeys: () throws -> Void
    private var manager: SignalProtocolManager

    init(queue: DispatchQueue, store: SignalStoreManager, eraseFactoryKeys: @escaping () throws -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.queue = queue
        self.store = store
        self.eraseFactoryKeys = eraseFactoryKeys
        self.manager = SignalProtocolManager(store: store)
    }

    func handle(_ request: SignalRequest) -> SignalReply {
        dispatchPrecondition(condition: .onQueue(queue))
        let result: Result<SignalResponse, SignalServiceError>
        do {
            result = .success(try perform(request))
        } catch let error as SignalServiceError {
            result = .failure(error)
        } catch ProtocolError.duplicateContact {
            result = .failure(.duplicateContact)
        } catch {
            // addContact is the only unwrapped throwing primitive.
            result = .failure(.invalidContact)
        }
        return SignalReply(result: result, snapshot: snapshot())
    }

    private func snapshot() -> SignalSnapshot {
        guard manager.isInitialized else {
            return SignalSnapshot(isInitialized: false, accountName: nil, deviceId: nil,
                                  contacts: [], messageCount: 0)
        }
        return SignalSnapshot(isInitialized: true, accountName: manager.accountName,
                              deviceId: manager.deviceId, contacts: manager.contacts,
                              messageCount: manager.messages.count)
    }

    private func perform(_ request: SignalRequest) throws -> SignalResponse {
        switch request {
        case .snapshot: return .done
        case .reload:
            manager.reloadAccount()
            guard manager.isInitialized else { throw SignalServiceError.reloadFailed }
            return .done
        case .resetConfirmed(let kind):
            manager = SignalProtocolManager(store: store)
            do {
                try store.wipeAll()
                if case .factory = kind { try eraseFactoryKeys() }
            } catch {
                throw SignalServiceError.resetFailed(String(describing: error))
            }
            manager.initialize()
            guard manager.isInitialized else {
                throw SignalServiceError.resetFailed("Account initialization failed")
            }
            return .done
        default: break
        }
        guard manager.isInitialized else { throw SignalServiceError.notInitialized }
        switch request {
        case .encrypt(let text, let id, let encoding):
            guard !text.isEmpty else { throw SignalServiceError.invalidInput("Empty message") }
            let contact = try resolve(id)
            guard let envelope = manager.encrypt(message: text, for: contact) else {
                throw SignalServiceError.encryptionFailed
            }
            return try encoded(envelope, using: encoding)
        case .invite(let encoding):
            guard let envelope = manager.createPreKeyResponseEnvelope() else {
                throw SignalServiceError.inviteFailed
            }
            return try encoded(envelope, using: encoding)
        case .receive(let text):
            let envelope = try decodeClipboard(text)
            try validate(envelope)
            if envelope.signalProtocolAddressName == manager.accountName { return .ownMessage }
            guard let contact = findContact(senderID(envelope)) else {
                guard envelope.preKeyResponse != nil else { throw SignalServiceError.unknownContact }
                return .inviteToAccept(envelope)
            }
            if let plaintext = try process(envelope, from: contact) {
                return .decrypted(contact: contact, plaintext: plaintext,
                                  messages: manager.getMessages(for: contact))
            }
            return .sessionUpdated(contact)
        case .acceptInvite(let envelope, let firstName, let lastName):
            try validate(envelope)
            guard envelope.preKeyResponse != nil else {
                throw SignalServiceError.invalidEnvelope("Invite has no pre-key response")
            }
            let first = firstName.trimmingCharacters(in: .whitespaces)
            guard !first.isEmpty, envelope.signalProtocolAddressName != manager.accountName else {
                throw SignalServiceError.invalidContact
            }
            guard findContact(senderID(envelope)) == nil else { throw SignalServiceError.duplicateContact }
            let contact = try manager.addContact(
                firstName: first, lastName: lastName.trimmingCharacters(in: .whitespaces),
                addressName: envelope.signalProtocolAddressName, deviceId: envelope.deviceId
            )
            let plaintext = try process(envelope, from: contact)
            return .contactAccepted(contact: contact, plaintext: plaintext,
                                    messages: manager.getMessages(for: contact))
        case .removeContact(let id):
            manager.removeContact(try resolve(id))
            return .done
        case .verifyContact(let id):
            manager.verifyContact(try resolve(id))
            return .done
        case .messages(let id):
            let contact = try resolve(id)
            return .messages(contact: contact, items: manager.getMessages(for: contact))
        case .deleteMessages(let id):
            let contact = try resolve(id)
            manager.deleteMessages(for: contact)
            return .messages(contact: contact, items: manager.getMessages(for: contact))
        case .fingerprint(let id):
            let contact = try resolve(id)
            guard let groups = manager.generateFingerprint(for: contact) else {
                throw SignalServiceError.fingerprintUnavailable
            }
            return .fingerprint(contact: contact, groups: groups)
        case .snapshot, .reload, .resetConfirmed:
            preconditionFailure("Maintenance requests are handled before the initialization guard")
        }
    }

    private func senderID(_ envelope: MessageEnvelope) -> SignalContactID {
        SignalContactID(addressName: envelope.signalProtocolAddressName, deviceId: envelope.deviceId)
    }

    private func findContact(_ id: SignalContactID) -> Contact? {
        manager.contacts.first { $0.signalProtocolAddressName == id.addressName && $0.deviceId == id.deviceId }
    }

    private func resolve(_ id: SignalContactID) throws -> Contact {
        guard !id.addressName.isEmpty, (1...127).contains(id.deviceId) else {
            throw SignalServiceError.invalidContact
        }
        guard let contact = findContact(id) else { throw SignalServiceError.unknownContact }
        return contact
    }

    private func process(_ envelope: MessageEnvelope, from contact: Contact) throws -> String? {
        if envelope.ciphertextMessage != nil {
            // decrypt owns the mixed-envelope bundle processing; never process it twice.
            do { return try manager.decrypt(envelope: envelope, from: contact) }
            catch { throw SignalServiceError.decryptionFailed(String(describing: error)) }
        }
        guard manager.processPreKeyResponse(envelope: envelope, contact: contact) else {
            throw SignalServiceError.bundleFailed
        }
        return nil
    }

    private func validate(_ envelope: MessageEnvelope) throws {
        guard !envelope.signalProtocolAddressName.isEmpty, (1...127).contains(envelope.deviceId),
              MessageType.from(envelope) != nil else {
            throw SignalServiceError.invalidEnvelope("Invalid sender or empty envelope")
        }
        if envelope.ciphertextMessage != nil {
            guard envelope.ciphertextType == 2 || envelope.ciphertextType == 3 else {
                throw SignalServiceError.invalidEnvelope("Invalid ciphertext type")
            }
        }
        guard let bundle = envelope.preKeyResponse else { return }
        guard let device = bundle.devices.first, device.deviceId == envelope.deviceId,
              (1...16383).contains(device.registrationId),
              device.signedPreKey.keyId >= 0, device.preKey.keyId >= 0 else {
            throw SignalServiceError.invalidEnvelope("Invalid pre-key device or identifiers")
        }
        guard let key = bundle.kyberPubKey,
              let signature = bundle.kyberSignature,
              let id = bundle.kyberPreKeyId else {
            throw SignalServiceError.missingPostQuantumKey
        }
        guard id >= 0 else { throw SignalServiceError.invalidEnvelope("Invalid Kyber identifier") }
        let identity: IdentityKey
        let signedPreKey: PublicKey
        let kyberPreKey: KEMPublicKey
        do {
            identity = try IdentityKey(bytes: bundle.identityKey)
            signedPreKey = try PublicKey(device.signedPreKey.publicKey)
            kyberPreKey = try KEMPublicKey(key)
        } catch {
            throw SignalServiceError.invalidBundleKey
        }
        let signaturesValid: Bool
        do {
            signaturesValid = try identity.publicKey.verifySignature(
                message: signedPreKey.serialize(), signature: device.signedPreKey.signature
            ) && identity.publicKey.verifySignature(
                message: kyberPreKey.serialize(), signature: signature
            )
        } catch {
            throw SignalServiceError.invalidBundleSignature
        }
        guard signaturesValid else { throw SignalServiceError.invalidBundleSignature }
    }

    private func encoded(_ envelope: MessageEnvelope, using mode: EncodingMode) throws -> SignalResponse {
        try validate(envelope)
        do { return .encoded(try mode.encoder.encode(envelope)) }
        catch { throw SignalServiceError.codecFailed(String(describing: error)) }
    }

    private func decodeClipboard(_ text: String) throws -> MessageEnvelope {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var candidate = cleaned
        if let first = cleaned.firstIndex(of: "{"), let last = cleaned.lastIndex(of: "}"), first <= last {
            let json = String(cleaned[first...last])
            if let data = json.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
                candidate = json
            }
        }
        if let envelope = try? RawEncoder().decode(candidate) { return envelope }
        let hasInvisible = candidate.unicodeScalars.contains {
            $0.value == 0x200B || $0.value == 0x200C || $0.value == 0x200D
                || $0.value == 0x2060 || $0.value == 0xFEFF || $0.value == 0x061C
                || (0x2061...0x2064).contains($0.value) || (0x206A...0x206F).contains($0.value)
        }
        if hasInvisible, let envelope = try? FairyTaleEncoder().decode(candidate) { return envelope }
        if let envelope = try? Base64MessageEncoder().decode(candidate) { return envelope }
        do { return try RawEncoder().decode(candidate) }
        catch { throw SignalServiceError.codecFailed(String(describing: error)) }
    }
}
