import Crypto
import Foundation
@preconcurrency import NIOSSH
import _CryptoExtras

public enum SSHPrivateKeyError: Error, Hashable, Sendable {
    case invalidFormat
    case passphraseRequired
    case wrongPassphrase
    case unsupportedCipher(String)
    case unsupportedKeyType(String)
}

public struct SSHPrivateKey: Sendable {
    public let openSSHPublicKey: String
    let authenticationKey: NIOSSHPrivateKey

    public init(openSSH text: String, passphrase: String? = nil) throws {
        var container = SSHWireReader(try Self.decodeArmor(text))
        guard try container.bytes(count: Self.magic.count) == Self.magic else { throw SSHPrivateKeyError.invalidFormat }
        let cipherName = try container.string()
        let derivationName = try container.string()
        let derivationOptions = try container.data()
        guard try container.integer() == 1 else { throw SSHPrivateKeyError.invalidFormat }
        _ = try container.data()
        let encrypted = try container.data()

        let decrypted: Data
        if cipherName == "none" {
            decrypted = encrypted
        } else {
            let cipher = try PrivateKeyCipher(name: cipherName)
            guard derivationName == "bcrypt" else { throw SSHPrivateKeyError.invalidFormat }
            guard let passphrase, !passphrase.isEmpty else { throw SSHPrivateKeyError.passphraseRequired }
            decrypted = try cipher.decrypt(encrypted, passphrase: passphrase, derivationOptions: derivationOptions)
        }

        var reader = SSHWireReader(decrypted)
        guard try reader.integer() == reader.integer() else {
            throw cipherName == "none" ? SSHPrivateKeyError.invalidFormat : SSHPrivateKeyError.wrongPassphrase
        }
        do {
            (authenticationKey, openSSHPublicKey) = try Self.readKey(from: &reader)
        } catch let error as SSHPrivateKeyError {
            throw error
        } catch {
            throw SSHPrivateKeyError.invalidFormat
        }
    }

    private static let magic = Data("openssh-key-v1\0".utf8)

    private static func decodeArmor(_ text: String) throws -> Data {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard
            lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----",
            lines.last == "-----END OPENSSH PRIVATE KEY-----",
            let data = Data(base64Encoded: lines.dropFirst().dropLast().joined())
        else { throw SSHPrivateKeyError.invalidFormat }
        return data
    }

    private static func readKey(from reader: inout SSHWireReader) throws -> (NIOSSHPrivateKey, String) {
        let keyType = try reader.string()
        let key: NIOSSHPrivateKey
        switch keyType {
        case "ssh-ed25519":
            _ = try reader.data()
            key = NIOSSHPrivateKey(ed25519Key: try .init(rawRepresentation: reader.data().prefix(32)))
        case "ecdsa-sha2-nistp256":
            key = NIOSSHPrivateKey(p256Key: try .init(rawRepresentation: readScalar(from: &reader, length: 32)))
        case "ecdsa-sha2-nistp384":
            key = NIOSSHPrivateKey(p384Key: try .init(rawRepresentation: readScalar(from: &reader, length: 48)))
        case "ecdsa-sha2-nistp521":
            key = NIOSSHPrivateKey(p521Key: try .init(rawRepresentation: readScalar(from: &reader, length: 66)))
        case "ssh-rsa":
            let rsaKey = try RSAAuthenticationKey(reader: &reader)
            return (NIOSSHPrivateKey(custom: rsaKey), rsaKey.openSSHPublicKey)
        default:
            throw SSHPrivateKeyError.unsupportedKeyType(keyType)
        }
        return (key, String(openSSHPublicKey: key.publicKey))
    }

    private static func readScalar(from reader: inout SSHWireReader, length: Int) throws -> Data {
        _ = try reader.data()
        _ = try reader.data()
        return try reader.unsignedInteger().leftPadded(to: length)
    }
}

private struct PrivateKeyCipher {
    private enum Mode {
        case counter
        case blockChaining
    }

    private static let vectorLength = 16
    private let keyLength: Int
    private let mode: Mode

    init(name: String) throws {
        switch name {
        case "aes128-ctr": (keyLength, mode) = (16, .counter)
        case "aes192-ctr": (keyLength, mode) = (24, .counter)
        case "aes256-ctr": (keyLength, mode) = (32, .counter)
        case "aes128-cbc": (keyLength, mode) = (16, .blockChaining)
        case "aes192-cbc": (keyLength, mode) = (24, .blockChaining)
        case "aes256-cbc": (keyLength, mode) = (32, .blockChaining)
        default: throw SSHPrivateKeyError.unsupportedCipher(name)
        }
    }

    func decrypt(_ encrypted: Data, passphrase: String, derivationOptions: Data) throws -> Data {
        var options = SSHWireReader(derivationOptions)
        let salt = try options.data()
        let rounds = try options.integer()
        guard
            encrypted.count.isMultiple(of: Self.vectorLength),
            let derived = BcryptKeyDerivation.deriveKey(
                passphrase: passphrase, salt: salt, rounds: rounds, length: keyLength + Self.vectorLength
            )
        else { throw SSHPrivateKeyError.invalidFormat }
        let key = SymmetricKey(data: derived.prefix(keyLength))
        let vector = derived.suffix(Self.vectorLength)
        switch mode {
        case .counter:
            return try AES._CTR.decrypt(encrypted, using: key, nonce: .init(nonceBytes: vector))
        case .blockChaining:
            return try AES._CBC.decrypt(encrypted, using: key, iv: .init(ivBytes: vector), noPadding: true)
        }
    }
}
