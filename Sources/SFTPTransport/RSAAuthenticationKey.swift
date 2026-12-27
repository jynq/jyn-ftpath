import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOSSH
import _CryptoExtras

struct RSAAuthenticationKey: NIOSSHPrivateKeyProtocol, Sendable {
    static let keyPrefix = "rsa-sha2-256"

    private let signingKey: _RSA.Signing.PrivateKey
    private let modulus: Data
    private let publicExponent: Data

    init(reader: inout SSHWireReader) throws {
        modulus = try reader.unsignedInteger()
        publicExponent = try reader.unsignedInteger()
        let privateExponent = try reader.unsignedInteger()
        _ = try reader.unsignedInteger()
        let firstPrime = try reader.unsignedInteger()
        let secondPrime = try reader.unsignedInteger()
        signingKey = try _RSA.Signing.PrivateKey(
            n: modulus, e: publicExponent, d: privateExponent, p: firstPrime, q: secondPrime
        )
    }

    var openSSHPublicKey: String {
        var blob = Data()
        blob.appendSSHString(Data("ssh-rsa".utf8))
        blob.appendSSHUnsignedInteger(publicExponent)
        blob.appendSSHUnsignedInteger(modulus)
        return "ssh-rsa " + blob.base64EncodedString()
    }

    var publicKey: NIOSSHPublicKeyProtocol {
        RSAAuthenticationPublicKey(modulus: modulus, publicExponent: publicExponent)
    }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        let digest = SHA256.hash(data: data)
        let signature = try signingKey.signature(for: digest, padding: .insecurePKCS1v1_5)
        return RSAAuthenticationSignature(rawRepresentation: signature.rawRepresentation)
    }
}

struct RSAAuthenticationPublicKey: NIOSSHPublicKeyProtocol, Sendable {
    static let publicKeyPrefix = "rsa-sha2-256"

    let modulus: Data
    let publicExponent: Data

    var rawRepresentation: Data {
        var blob = Data()
        blob.appendSSHUnsignedInteger(publicExponent)
        blob.appendSSHUnsignedInteger(modulus)
        return blob
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let key = try? _RSA.Signing.PublicKey(n: modulus, e: publicExponent) else { return false }
        return key.isValidSignature(
            .init(rawRepresentation: signature.rawRepresentation),
            for: SHA256.hash(data: data),
            padding: .insecurePKCS1v1_5
        )
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeData(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSAAuthenticationPublicKey {
        throw SSHPrivateKeyError.unsupportedKeyType(publicKeyPrefix)
    }
}

struct RSAAuthenticationSignature: NIOSSHSignatureProtocol, Sendable {
    static let signaturePrefix = "rsa-sha2-256"

    let rawRepresentation: Data

    func write(to buffer: inout ByteBuffer) -> Int {
        var blob = Data()
        blob.appendSSHString(rawRepresentation)
        return buffer.writeData(blob)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSAAuthenticationSignature {
        throw SSHPrivateKeyError.unsupportedKeyType(signaturePrefix)
    }
}
