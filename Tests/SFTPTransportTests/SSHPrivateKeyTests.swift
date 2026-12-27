import Foundation
import SFTPTransport
import Testing

struct KeyVariant: Sendable, CustomTestStringConvertible {
    let type: String
    let bits: Int?

    var testDescription: String { type + (bits.map { " \($0)" } ?? "") }

    static let all = [
        KeyVariant(type: "ed25519", bits: nil),
        KeyVariant(type: "ecdsa", bits: 256),
        KeyVariant(type: "ecdsa", bits: 384),
        KeyVariant(type: "ecdsa", bits: 521),
        KeyVariant(type: "rsa", bits: 3072),
    ]
}

@Suite struct SSHPrivateKeyTests {
    @Test(arguments: KeyVariant.all, ["", "correct horse"])
    func readsKeyWrittenByOpenSSH(variant: KeyVariant, passphrase: String) async throws {
        let generated = try await GeneratedKey(type: variant.type, bits: variant.bits, passphrase: passphrase)
        let key = try SSHPrivateKey(openSSH: generated.privateKeyText, passphrase: passphrase)
        #expect(key.openSSHPublicKey == generated.publicKeyText)
    }

    @Test(arguments: ["aes128-ctr", "aes256-ctr", "aes256-cbc"])
    func readsKeyEncryptedWithCipher(cipher: String) async throws {
        let generated = try await GeneratedKey(type: "ed25519", passphrase: "secret", cipher: cipher)
        let key = try SSHPrivateKey(openSSH: generated.privateKeyText, passphrase: "secret")
        #expect(key.openSSHPublicKey == generated.publicKeyText)
    }

    @Test func acceptsWindowsLineEndings() async throws {
        let generated = try await GeneratedKey(type: "ed25519")
        let text = generated.privateKeyText.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(try SSHPrivateKey(openSSH: text).openSSHPublicKey == generated.publicKeyText)
    }

    @Test func asksForPassphraseWhenKeyIsEncrypted() async throws {
        let generated = try await GeneratedKey(type: "ed25519", passphrase: "secret")
        #expect(throws: SSHPrivateKeyError.passphraseRequired) {
            try SSHPrivateKey(openSSH: generated.privateKeyText)
        }
    }

    @Test func reportsWrongPassphrase() async throws {
        let generated = try await GeneratedKey(type: "ecdsa", bits: 256, passphrase: "secret")
        #expect(throws: SSHPrivateKeyError.wrongPassphrase) {
            try SSHPrivateKey(openSSH: generated.privateKeyText, passphrase: "other")
        }
    }

    @Test func reportsUnsupportedCipher() async throws {
        let generated = try await GeneratedKey(type: "ed25519", passphrase: "secret", cipher: "chacha20-poly1305@openssh.com")
        #expect(throws: SSHPrivateKeyError.unsupportedCipher("chacha20-poly1305@openssh.com")) {
            try SSHPrivateKey(openSSH: generated.privateKeyText, passphrase: "secret")
        }
    }

    @Test(arguments: ["", "not a key", "-----BEGIN OPENSSH PRIVATE KEY-----\nb3Blbg==\n-----END OPENSSH PRIVATE KEY-----"])
    func rejectsMalformedText(text: String) {
        #expect(throws: SSHPrivateKeyError.invalidFormat) {
            try SSHPrivateKey(openSSH: text)
        }
    }

    @Test func rejectsTruncatedKey() async throws {
        let generated = try await GeneratedKey(type: "ed25519")
        var lines = generated.privateKeyText.split(separator: "\n")
        lines.remove(at: lines.count - 2)
        #expect(throws: SSHPrivateKeyError.invalidFormat) {
            try SSHPrivateKey(openSSH: lines.joined(separator: "\n"))
        }
    }
}
