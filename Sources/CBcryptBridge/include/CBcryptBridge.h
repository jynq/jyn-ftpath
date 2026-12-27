#ifndef CBCRYPT_BRIDGE_H
#define CBCRYPT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef void (*bcrypt_bridge_sha512)(unsigned char *output, const unsigned char *input, unsigned long long input_length);

void bcrypt_bridge_set_sha512(bcrypt_bridge_sha512 function);

int bcrypt_bridge_derive_key(
    const unsigned char *passphrase, size_t passphrase_length,
    const uint8_t *salt, size_t salt_length,
    uint8_t *key, size_t key_length,
    unsigned int rounds);

#endif
