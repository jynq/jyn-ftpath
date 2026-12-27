#include "CBcryptBridge.h"

extern void citadel_set_crypto_hash_sha512(bcrypt_bridge_sha512 function);
extern int citadel_bcrypt_pbkdf(
    const unsigned char *passphrase, size_t passphrase_length,
    const uint8_t *salt, size_t salt_length,
    uint8_t *key, size_t key_length,
    unsigned int rounds);

void bcrypt_bridge_set_sha512(bcrypt_bridge_sha512 function) {
    citadel_set_crypto_hash_sha512(function);
}

int bcrypt_bridge_derive_key(
    const unsigned char *passphrase, size_t passphrase_length,
    const uint8_t *salt, size_t salt_length,
    uint8_t *key, size_t key_length,
    unsigned int rounds) {
    return citadel_bcrypt_pbkdf(passphrase, passphrase_length, salt, salt_length, key, key_length, rounds);
}
