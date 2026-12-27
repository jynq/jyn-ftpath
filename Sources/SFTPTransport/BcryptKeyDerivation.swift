import CBcryptBridge
import Crypto
import Foundation

enum BcryptKeyDerivation {
    private static let installHashFunction: Void = {
        bcrypt_bridge_set_sha512 { output, input, inputLength in
            guard let output else { return }
            let bytes = UnsafeRawBufferPointer(start: input, count: Int(inputLength))
            for (index, byte) in SHA512.hash(data: bytes).enumerated() { output[index] = byte }
        }
    }()

    static func deriveKey(passphrase: String, salt: Data, rounds: UInt32, length: Int) -> Data? {
        installHashFunction
        let passphraseBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        var key = [UInt8](repeating: 0, count: length)
        let status = bcrypt_bridge_derive_key(
            passphraseBytes, passphraseBytes.count, saltBytes, saltBytes.count, &key, length, rounds
        )
        return status == 0 ? Data(key) : nil
    }
}
