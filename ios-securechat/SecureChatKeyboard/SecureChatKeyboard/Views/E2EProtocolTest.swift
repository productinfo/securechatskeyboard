import Foundation
import LibSignalClient

/// Disposable in-memory PQ/encoding diagnostic; does not validate persisted app account or cross-platform interoperability.
final class E2EProtocolTest {
    private static let queue = DispatchQueue(label: "com.bwt.securechats.pq-diagnostic", qos: .userInitiated)

    struct TestResult {
        var passed: Bool
        var log: String
    }

    static func runAsync(completion: @escaping @MainActor (TestResult) -> Void) {
        queue.async {
            dispatchPrecondition(condition: .notOnQueue(.main))
            let result = run()
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func run() -> TestResult {
        var log = ["=== Disposable in-memory PQ/encoding diagnostic ===",
                   "Local iOS only; no persisted account or cross-platform interoperability validation."]
        var stage = "Create disposable PQ peers"
        func passed() { log.append("PASS: \(stage)") }
        let context = NullContext()
        do {
            let aliceName = "11111111-1111-4111-8111-111111111111"
            let bobName = "22222222-2222-4222-8222-222222222222"
            let (alice, aliceStore, _) = try peer(aliceName, context: context)
            let (bob, bobStore, bundle) = try peer(bobName, context: context)
            let invite = try inviteEnvelope(bundle, name: bobName)
            passed()

            stage = "Invalid Kyber signature rejected without session"
            let tampered = try PreKeyBundle(
                registrationId: bundle.registrationId, deviceId: bundle.deviceId,
                prekeyId: 1, prekey: bobStore.loadPreKey(id: 1, context: context).publicKey(),
                signedPrekeyId: bundle.signedPreKeyId, signedPrekey: bundle.signedPreKeyPublic,
                signedPrekeySignature: bundle.signedPreKeySignature, identity: bundle.identityKey,
                kyberPrekeyId: bundle.kyberPreKeyId, kyberPrekey: bundle.kyberPreKeyPublic,
                kyberPrekeySignature: Data(repeating: 0, count: 64)
            )
            var rejectedSignature = false
            do {
                try processPreKeyBundle(tampered, for: bob, ourAddress: alice,
                                        sessionStore: aliceStore, identityStore: aliceStore, context: context)
            } catch SignalError.invalidSignature { rejectedSignature = true }
            try require(rejectedSignature, "Expected invalidSignature")
            try require(try aliceStore.loadSession(for: bob, context: context) == nil, "Invalid bundle created a session")
            passed()

            stage = "Signed PQ bundle produces first PreKey ciphertext"
            try processPreKeyBundle(bundle, for: bob, ourAddress: alice,
                                    sessionStore: aliceStore, identityStore: aliceStore, context: context)
            let text = Data("Hola, mañana: ñ, á, e\u{301}, 👩🏽‍💻\n第二行".utf8)
            let first = try signalEncrypt(message: text, for: bob, localAddress: alice,
                                          sessionStore: aliceStore, identityStore: aliceStore, context: context)
            try require(first.messageType == .preKey, "Expected first PreKey ciphertext")
            passed()

            stage = "Missing Kyber private key rejected without session"
            let withoutKyber = InMemorySignalProtocolStore(
                identity: try bobStore.identityKeyPair(context: context),
                registrationId: try bobStore.localRegistrationId(context: context)
            )
            try withoutKyber.storePreKey(bobStore.loadPreKey(id: 1, context: context), id: 1, context: context)
            try withoutKyber.storeSignedPreKey(bobStore.loadSignedPreKey(id: 2, context: context), id: 2, context: context)
            var rejectedMissingKey = false
            do {
                _ = try signalDecryptPreKey(
                    message: PreKeySignalMessage(bytes: first.serialize()), from: alice, localAddress: bob,
                    sessionStore: withoutKyber, identityStore: withoutKyber, preKeyStore: withoutKyber,
                    signedPreKeyStore: withoutKyber, kyberPreKeyStore: withoutKyber, context: context
                )
            } catch SignalError.invalidKeyIdentifier { rejectedMissingKey = true }
            try require(rejectedMissingKey, "Expected invalidKeyIdentifier")
            try require(try withoutKyber.loadSession(for: alice, context: context) == nil, "Missing Kyber key created a session")
            passed()

            stage = "Unicode PreKey decrypt equality"
            let clear = try signalDecryptPreKey(
                message: PreKeySignalMessage(bytes: first.serialize()), from: alice, localAddress: bob,
                sessionStore: bobStore, identityStore: bobStore, preKeyStore: bobStore,
                signedPreKeyStore: bobStore, kyberPreKeyStore: bobStore, context: context
            )
            try require(clear == text, "Decrypted bytes differ from synthetic input")
            passed()

            stage = "Unicode Whisper reply equality"
            let replyText = Data("Respuesta: sí, 🧑🏽‍💻\n返信".utf8)
            let reply = try signalEncrypt(message: replyText, for: alice, localAddress: bob,
                                          sessionStore: bobStore, identityStore: bobStore, context: context)
            try require(reply.messageType == .whisper, "Expected Whisper reply")
            let replyClear = try signalDecrypt(message: SignalMessage(bytes: reply.serialize()), from: bob, to: alice,
                                               sessionStore: aliceStore, identityStore: aliceStore, context: context)
            try require(replyClear == replyText, "Reply bytes differ from synthetic input")
            passed()

            let envelopes: [(String, MessageEnvelope, MessageType)] = [
                ("invite", invite, .preKeyResponseMessage),
                ("PreKey", MessageEnvelope(ciphertextMessage: first.serialize(),
                    ciphertextType: Int32(first.messageType.rawValue), signalProtocolAddressName: aliceName, deviceId: 1), .signalMessage),
                ("Whisper", MessageEnvelope(ciphertextMessage: reply.serialize(),
                    ciphertextType: Int32(reply.messageType.rawValue), signalProtocolAddressName: bobName, deviceId: 1), .signalMessage),
            ]
            let encoders: [(String, any MessageEncoder)] = [
                ("RAW", RawEncoder()), ("Base64", Base64MessageEncoder()), ("Fairy", FairyTaleEncoder()),
            ]
            for (name, encoder) in encoders {
                for (kind, envelope, expectedType) in envelopes {
                    stage = "\(name) \(kind) encode"
                    let encoded = try encoder.encode(envelope)
                    stage = "\(name) \(kind) decode"
                    let decoded = try encoder.decode(encoded)
                    stage = "\(name) \(kind) equality and type"
                    try require(decoded == envelope, "Envelope fields changed during round-trip")
                    try require(MessageType.from(decoded) == expectedType, "Unexpected envelope message type")
                    passed()
                }
            }
        } catch {
            log.append("FAIL: \(stage): \(error)")
            return TestResult(passed: false, log: log.joined(separator: "\n"))
        }
        log.append("=== ALL CHECKS PASSED ===")
        return TestResult(passed: true, log: log.joined(separator: "\n"))
    }

    private static func peer(_ name: String, context: NullContext) throws -> (ProtocolAddress, InMemorySignalProtocolStore, PreKeyBundle) {
        let identity = IdentityKeyPair.generate()
        let store = InMemorySignalProtocolStore(identity: identity, registrationId: 1234)
        let prekey = try PreKeyRecord(id: 1, privateKey: .generate())
        let signedPrivate = PrivateKey.generate()
        let signed = try SignedPreKeyRecord(id: 2, timestamp: 1, privateKey: signedPrivate,
            signature: identity.privateKey.generateSignature(message: signedPrivate.publicKey.serialize()))
        let kem = KEMKeyPair.generate()
        let kyber = try KyberPreKeyRecord(id: 3, timestamp: 1, keyPair: kem,
            signature: identity.privateKey.generateSignature(message: kem.publicKey.serialize()))
        try store.storePreKey(prekey, id: 1, context: context)
        try store.storeSignedPreKey(signed, id: 2, context: context)
        try store.storeKyberPreKey(kyber, id: 3, context: context)
        let bundle = try PreKeyBundle(registrationId: 1234, deviceId: 1,
            prekeyId: 1, prekey: prekey.publicKey(),
            signedPrekeyId: 2, signedPrekey: signed.publicKey(),
            signedPrekeySignature: signed.signature, identity: identity.identityKey,
            kyberPrekeyId: 3, kyberPrekey: kyber.publicKey(), kyberPrekeySignature: kyber.signature)
        return (try ProtocolAddress(name: name, deviceId: 1), store, bundle)
    }

    private static func inviteEnvelope(_ bundle: PreKeyBundle, name: String) throws -> MessageEnvelope {
        guard let prekeyId = bundle.preKeyId, let prekey = bundle.preKeyPublic else {
            throw CheckFailure.failed("Disposable bundle has no one-time prekey")
        }
        let device = PreKeyResponseItemData(deviceId: Int32(bundle.deviceId), registrationId: Int32(bundle.registrationId),
            signedPreKey: SignedPreKeyData(keyId: Int32(bundle.signedPreKeyId),
                publicKey: bundle.signedPreKeyPublic.serialize(), signature: bundle.signedPreKeySignature),
            preKey: PreKeyData(keyId: Int32(prekeyId), publicKey: prekey.serialize()))
        var response = PreKeyResponseData(identityKey: bundle.identityKey.serialize(), devices: [device])
        response.kyberPubKey = bundle.kyberPreKeyPublic.serialize()
        response.kyberPreKeyId = Int32(bundle.kyberPreKeyId)
        response.kyberSignature = bundle.kyberPreKeySignature
        return MessageEnvelope(preKeyResponse: response, signalProtocolAddressName: name, deviceId: Int32(bundle.deviceId))
    }

    private enum CheckFailure: Error { case failed(String) }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure.failed(message) }
    }
}
