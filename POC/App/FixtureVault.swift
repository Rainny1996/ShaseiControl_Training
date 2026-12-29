import CommonCrypto
import CryptoKit
import Foundation
import Security

struct Fixture: Codable {
    let marker: UUID
    let created: Date
    let roundSeconds: [Int]
    let eventIDs: [UUID]

    static func sample() -> Fixture {
        Fixture(marker: UUID(), created: Date(), roundSeconds: [180, 75],
                eventIDs: [UUID(), UUID()])
    }
}

enum FixtureVault {
    struct Envelope: Codable {
        let version: Int
        let salt: Data
        let ciphertext: Data
    }

    enum Failure: Error { case invalid, random, derivation }

    static func seal<T: Encodable>(_ value: T, password: String) throws -> Data {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.random }
        let key = try derive(password, salt: salt)
        let plaintext = try JSONEncoder().encode(value)
        guard let ciphertext = try AES.GCM.seal(plaintext, using: key).combined else {
            throw Failure.invalid
        }
        return try JSONEncoder().encode(Envelope(version: 1, salt: salt, ciphertext: ciphertext))
    }

    static func open<T: Decodable>(_ type: T.Type, data: Data, password: String) throws -> T {
        guard data.count <= 1_048_576 else { throw Failure.invalid }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1, envelope.salt.count == 16 else { throw Failure.invalid }
        let key = try derive(password, salt: envelope.salt)
        let box = try AES.GCM.SealedBox(combined: envelope.ciphertext)
        return try JSONDecoder().decode(type, from: AES.GCM.open(box, using: key))
    }

    private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        guard password.utf8.count >= 12 && password.utf8.count <= 128 else {
            throw Failure.invalid
        }
        var output = Data(count: 32)
        let status = output.withUnsafeMutableBytes { key in
            salt.withUnsafeBytes { bytes in
                password.withCString { characters in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), characters,
                        password.utf8.count, bytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        key.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.derivation }
        return SymmetricKey(data: output)
    }
}
