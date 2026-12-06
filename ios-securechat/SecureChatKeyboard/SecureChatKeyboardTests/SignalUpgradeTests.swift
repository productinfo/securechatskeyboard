import Foundation
import LibSignalClient
import Testing

/// Uses disposable in-memory keys only. Never accesses the app's Keychain or App Group.
struct SignalUpgradeTests {
    private let context = NullContext()

    private final class ResourceBundle: NSObject {}

    private struct LegacyFixture: Decodable {
        let version: String
        let aliceIdentity: Data
        let bobIdentity: Data
        let aliceSession: Data
        let bobReply: Data
        let plaintext: Data
    }

    private func peer(_ name: String) throws -> (ProtocolAddress, InMemorySignalProtocolStore, PreKeyBundle) {
        let identity = IdentityKeyPair.generate()
        let store = InMemorySignalProtocolStore(identity: identity, registrationId: 1234)
        let prekey = try PreKeyRecord(id: 1, privateKey: .generate())
        let signedPrivate = PrivateKey.generate()
        let signed = try SignedPreKeyRecord(
            id: 2, timestamp: 1, privateKey: signedPrivate,
            signature: identity.privateKey.generateSignature(message: signedPrivate.publicKey.serialize())
        )
        let kem = KEMKeyPair.generate()
        let kyber = try KyberPreKeyRecord(
            id: 3, timestamp: 1, keyPair: kem,
            signature: identity.privateKey.generateSignature(message: kem.publicKey.serialize())
        )
        try store.storePreKey(prekey, id: 1, context: context)
        try store.storeSignedPreKey(signed, id: 2, context: context)
        try store.storeKyberPreKey(kyber, id: 3, context: context)
        let bundle = try PreKeyBundle(
            registrationId: 1234, deviceId: 1,
            prekeyId: 1, prekey: prekey.publicKey(),
            signedPrekeyId: 2, signedPrekey: signed.publicKey(),
            signedPrekeySignature: signed.signature, identity: identity.identityKey,
            kyberPrekeyId: 3, kyberPrekey: kyber.publicKey(),
            kyberPrekeySignature: kyber.signature
        )
        return (try ProtocolAddress(name: name, deviceId: 1), store, bundle)
    }

    @Test func pqxdhRoundTripAndSerializedSessionReload() throws {
        let (alice, aliceStore, _) = try peer("11111111-1111-4111-8111-111111111111")
        let (bob, bobStore, bobBundle) = try peer("22222222-2222-4222-8222-222222222222")
        try processPreKeyBundle(bobBundle, for: bob, ourAddress: alice,
                                sessionStore: aliceStore, identityStore: aliceStore, context: context)
        let text = Data("Hola, mañana: ñ, á, 👩🏽‍💻\n第二行".utf8)
        let first = try signalEncrypt(message: text, for: bob, localAddress: alice,
                                      sessionStore: aliceStore, identityStore: aliceStore, context: context)
        #expect(first.messageType == .preKey)
        let clear = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: first.serialize()), from: alice, localAddress: bob,
            sessionStore: bobStore, identityStore: bobStore, preKeyStore: bobStore,
            signedPreKeyStore: bobStore, kyberPreKeyStore: bobStore, context: context
        )
        #expect(clear == text)

        let saved = try #require(try aliceStore.loadSession(for: bob, context: context))
        let restored = InMemorySignalProtocolStore(
            identity: try aliceStore.identityKeyPair(context: context),
            registrationId: try aliceStore.localRegistrationId(context: context)
        )
        try restored.storeSession(SessionRecord(bytes: saved.serialize()), for: bob, context: context)
        let trusted = try #require(try aliceStore.identity(for: bob, context: context))
        _ = try restored.saveIdentity(trusted, for: bob, context: context)
        let reply = try signalEncrypt(message: text, for: alice, localAddress: bob,
                                      sessionStore: bobStore, identityStore: bobStore, context: context)
        #expect(reply.messageType == .whisper)
        #expect(try signalDecrypt(message: SignalMessage(bytes: reply.serialize()), from: bob, to: alice,
                                  sessionStore: restored, identityStore: restored, context: context) == text)
    }

    @Test func invalidKyberSignatureCannotEstablishSession() throws {
        let (alice, store, _) = try peer("11111111-1111-4111-8111-111111111111")
        let (bob, _, bundle) = try peer("22222222-2222-4222-8222-222222222222")
        let tampered = try PreKeyBundle(
            registrationId: bundle.registrationId, deviceId: bundle.deviceId,
            signedPrekeyId: bundle.signedPreKeyId, signedPrekey: bundle.signedPreKeyPublic,
            signedPrekeySignature: bundle.signedPreKeySignature, identity: bundle.identityKey,
            kyberPrekeyId: bundle.kyberPreKeyId, kyberPrekey: bundle.kyberPreKeyPublic,
            kyberPrekeySignature: Data(repeating: 0, count: 64)
        )
        #expect(throws: (any Error).self) {
            try processPreKeyBundle(tampered, for: bob, ourAddress: alice,
                                    sessionStore: store, identityStore: store, context: context)
        }
        #expect(try store.loadSession(for: bob, context: context) == nil)
    }

    @Test func missingKyberPrivateKeyCannotDecryptFirstMessage() throws {
        let (alice, aliceStore, _) = try peer("11111111-1111-4111-8111-111111111111")
        let (bob, bobStore, bundle) = try peer("22222222-2222-4222-8222-222222222222")
        try processPreKeyBundle(bundle, for: bob, ourAddress: alice,
                                sessionStore: aliceStore, identityStore: aliceStore, context: context)
        let first = try signalEncrypt(message: Data("PQ required".utf8), for: bob, localAddress: alice,
                                      sessionStore: aliceStore, identityStore: aliceStore, context: context)
        let withoutKyber = InMemorySignalProtocolStore(
            identity: try bobStore.identityKeyPair(context: context),
            registrationId: try bobStore.localRegistrationId(context: context)
        )
        try withoutKyber.storePreKey(bobStore.loadPreKey(id: 1, context: context), id: 1, context: context)
        try withoutKyber.storeSignedPreKey(
            bobStore.loadSignedPreKey(id: 2, context: context), id: 2, context: context
        )
        var rejectedMissingKey = false
        do {
            _ = try signalDecryptPreKey(
                message: PreKeySignalMessage(bytes: first.serialize()), from: alice, localAddress: bob,
                sessionStore: withoutKyber, identityStore: withoutKyber, preKeyStore: withoutKyber,
                signedPreKeyStore: withoutKyber, kyberPreKeyStore: withoutKyber, context: context
            )
        } catch SignalError.invalidKeyIdentifier {
            rejectedMissingKey = true
        }
        #expect(rejectedMissingKey)
        #expect(try withoutKyber.loadSession(for: alice, context: context) == nil)
    }

    @Test func reloadsSessionAndDecryptsReplyGeneratedBy0871() throws {
        let url = try #require(
            Bundle(for: ResourceBundle.self).url(forResource: "legacy-0.87.1", withExtension: "json")
        )
        let fixture = try JSONDecoder().decode(LegacyFixture.self, from: Data(contentsOf: url))
        #expect(fixture.version == "0.87.1")
        let alice = try ProtocolAddress(name: "11111111-1111-4111-8111-111111111111", deviceId: 1)
        let bob = try ProtocolAddress(name: "22222222-2222-4222-8222-222222222222", deviceId: 1)
        let store = InMemorySignalProtocolStore(
            identity: try IdentityKeyPair(bytes: fixture.aliceIdentity), registrationId: 111
        )
        try store.storeSession(SessionRecord(bytes: fixture.aliceSession), for: bob, context: context)
        _ = try store.saveIdentity(IdentityKey(bytes: fixture.bobIdentity), for: bob, context: context)
        let clear = try signalDecrypt(
            message: SignalMessage(bytes: fixture.bobReply), from: bob, to: alice,
            sessionStore: store, identityStore: store, context: context
        )
        #expect(clear == fixture.plaintext)
        let saved = try #require(try store.loadSession(for: bob, context: context))
        #expect(try SessionRecord(bytes: saved.serialize()).serialize() == saved.serialize())
        #expect(try store.identityKeyPair(context: context).serialize() == fixture.aliceIdentity)
    }
}
