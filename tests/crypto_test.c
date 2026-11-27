// Checks src/crypto.asm against OpenSSL and zlib.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <zlib.h>

void crypto_init(void);
int aes_available(void);
void crypto_use_sha_instructions(int);
void sha1(const void *, size_t, uint8_t *);
void aes256_decrypt_init(void *, const uint8_t *);
void aes256_decrypt_block(void *, uint8_t *);
void aes256_cbc_decrypt(void *, const uint8_t *, const uint8_t *, uint8_t *, size_t);
uint32_t crc32_asm(const void *, size_t) __asm__("crc32_ieee");
uint32_t adler0(const void *, size_t);

static uint32_t adler_ref(const uint8_t *p, size_t n) {
    uint32_t a = 0, b = 0;
    for (size_t i = 0; i < n; i++) { a = (a + p[i]) % 65521; b = (b + a) % 65521; }
    return b << 16 | a;
}

int main(void) {
    crypto_init();
    assert(aes_available());
    size_t max = 3 << 20;
    uint8_t *data = malloc(max), *enc = malloc(max + 32), *dec = malloc(max + 32);
    srand(7);
    for (size_t i = 0; i < max; i++) data[i] = rand() >> 7;

    size_t sizes[] = {0, 1, 3, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129, 1000, 4096, 65537, 1 << 20, (1 << 20) + 7, max};
    for (int pass = 0; pass < 2; pass++) {
        crypto_use_sha_instructions(pass == 0);
        for (size_t i = 0; i < sizeof sizes / sizeof *sizes; i++) {
            uint8_t want[20], got[20];
            SHA1(data, sizes[i], want);
            sha1(data, sizes[i], got);
            if (memcmp(want, got, 20)) { printf("sha1 FAILED at %zu (pass %d)\n", sizes[i], pass); return 1; }
        }
    }
    crypto_use_sha_instructions(1);
    uint8_t abc[20];
    sha1("abc", 3, abc);
    assert(!memcmp(abc, "\xa9\x99\x3e\x36\x47\x06\x81\x6a\xba\x3e\x25\x71\x78\x50\xc2\x6c\x9c\xd0\xd8\x9d", 20));

    for (size_t i = 0; i < sizeof sizes / sizeof *sizes; i++) {
        size_t n = sizes[i];
        if (crc32_asm(data, n) != crc32(0, data, n)) { printf("crc32 FAILED at %zu\n", n); return 1; }
        if (crc32_asm(data + 1, n ? n - 1 : 0) != crc32(0, data + 1, n ? n - 1 : 0)) { printf("crc32 FAILED at %zu+1\n", n); return 1; }
        if (adler0(data, n) != adler_ref(data, n)) { printf("adler FAILED at %zu\n", n); return 1; }
    }
    static uint8_t ones[1 << 20];
    memset(ones, 0xff, sizeof ones);
    assert(adler0(ones, sizeof ones) == adler_ref(ones, sizeof ones));

    uint8_t key[32], iv[16];
    for (int i = 0; i < 32; i++) key[i] = i * 7 + 3;
    for (int i = 0; i < 16; i++) iv[i] = 200 - i;
    uint8_t ctx[240 + 16];
    aes256_decrypt_init(ctx + 1, key);          // Unaligned on purpose.
    size_t lens[] = {16, 32, 48, 64, 80, 96, 112, 128, 144, 1024, 1 << 20, (1 << 20) + 16};
    for (size_t i = 0; i < sizeof lens / sizeof *lens; i++) {
        size_t n = lens[i];
        EVP_CIPHER_CTX *e = EVP_CIPHER_CTX_new();
        int out = 0, fin = 0;
        EVP_EncryptInit_ex(e, EVP_aes_256_cbc(), NULL, key, iv);
        EVP_CIPHER_CTX_set_padding(e, 0);
        EVP_EncryptUpdate(e, enc, &out, data, n);
        EVP_EncryptFinal_ex(e, enc + out, &fin);
        EVP_CIPHER_CTX_free(e);
        assert((size_t)(out + fin) == n);
        aes256_cbc_decrypt(ctx + 1, iv, enc, dec, n);
        if (memcmp(dec, data, n)) { printf("cbc FAILED at %zu\n", n); return 1; }
        aes256_cbc_decrypt(ctx + 1, iv, enc, enc, n);   // In place.
        if (memcmp(enc, data, n)) { printf("cbc in place FAILED at %zu\n", n); return 1; }
    }
    // One block, as the IV of a chunk is encrypted.
    EVP_CIPHER_CTX *e = EVP_CIPHER_CTX_new();
    int out = 0;
    uint8_t block[32];
    EVP_EncryptInit_ex(e, EVP_aes_256_ecb(), NULL, key, NULL);
    EVP_CIPHER_CTX_set_padding(e, 0);
    EVP_EncryptUpdate(e, block, &out, iv, 16);
    EVP_CIPHER_CTX_free(e);
    aes256_decrypt_block(ctx + 1, block);
    assert(!memcmp(block, iv, 16));
    printf("crypto: ok\n");
    return 0;
}
