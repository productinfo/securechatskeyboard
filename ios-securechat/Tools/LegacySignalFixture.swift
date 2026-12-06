import Foundation

/// Compile with the archived 0.87.1 Swift sources and simulator FFI library.
/// Generates disposable test identities, NEVER reads the app's persisted data.
@main
struct LegacySignalFixture {
    static func main() throws {
        let context = NullContext()
        let alice = try ProtocolAddress(name: "11111111-1111-4111-8111-111111111111", deviceId: 1)
        let bob = try ProtocolAddress(name: "22222222-2222-4222-8222-222222222222", deviceId: 1)
        let aliceIdentity = IdentityKeyPair.generate()
        let bobIdentity = IdentityKeyPair.generate()
        let aliceStore = InMemorySignalProtocolStore(identity: aliceIdentity, registrationId: 111)
        let bobStore = InMemorySignalProtocolStore(identity: bobIdentity, registrationId: 222)
        let prekey = try PreKeyRecord(id: 1, privateKey: .generate())
        let signedPrivate = PrivateKey.generate()
        let signed = try SignedPreKeyRecord(
            id: 2, timestamp: 1, privateKey: signedPrivate,
            signature: bobIdentity.privateKey.generateSignature(message: signedPrivate.publicKey.serialize())
        )
        let kem = KEMKeyPair.generate()
        let kyber = try KyberPreKeyRecord(
            id: 3, timestamp: 1, keyPair: kem,
            signature: bobIdentity.privateKey.generateSignature(message: kem.publicKey.serialize())
        )
        try bobStore.storePreKey(prekey, id: 1, context: context)
        try bobStore.storeSignedPreKey(signed, id: 2, context: context)
        try bobStore.storeKyberPreKey(kyber, id: 3, context: context)
        let bundle = try PreKeyBundle(
            registrationId: 222, deviceId: 1, prekeyId: 1, prekey: prekey.publicKey(),
            signedPrekeyId: 2, signedPrekey: signed.publicKey(),
            signedPrekeySignature: signed.signature, identity: bobIdentity.identityKey,
            kyberPrekeyId: 3, kyberPrekey: kyber.publicKey(), kyberPrekeySignature: kyber.signature
        )
        try processPreKeyBundle(bundle, for: bob, sessionStore: aliceStore, identityStore: aliceStore, context: context)
        let text = Data("Legacy PQXDH: mañana 👩🏽‍💻".utf8)
        let first = try signalEncrypt(message: text, for: bob, sessionStore: aliceStore,
                                      identityStore: aliceStore, context: context)
        let clear = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: first.serialize()), from: alice,
            sessionStore: bobStore, identityStore: bobStore, preKeyStore: bobStore,
            signedPreKeyStore: bobStore, kyberPreKeyStore: bobStore, context: context
        )
        precondition(clear == text)
        let reply = try signalEncrypt(message: text, for: alice, sessionStore: bobStore,
                                      identityStore: bobStore, context: context)
        guard let session = try aliceStore.loadSession(for: bob, context: context) else {
            fatalError("Fixture session was not created")
        }
        let fixture: [String: String] = [
            "version": "0.87.1",
            "aliceIdentity": aliceIdentity.serialize().base64EncodedString(),
            "bobIdentity": bobIdentity.identityKey.serialize().base64EncodedString(),
            "aliceSession": session.serialize().base64EncodedString(),
            "bobReply": reply.serialize().base64EncodedString(),
            "plaintext": text.base64EncodedString()
        ]
        let json = try JSONSerialization.data(withJSONObject: fixture, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(json)
    }
}
