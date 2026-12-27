// RFC 5054 2048-bit SRP-6a (SHA-256) + GSA SPD decryption using bundled OpenSSL 3.5.
#include "CZsign.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <openssl/sha.h>

namespace {

// RFC 5054 2048-bit safe prime N.
static const char *kN_Hex =
    "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050"
    "A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50"
    "E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B8"
    "55F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773B"
    "CA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748"
    "544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6"
    "AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6"
    "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73";

struct SrpCtx {
    BIGNUM *N = nullptr;
    BIGNUM *g = nullptr;
    BIGNUM *a = nullptr;
    BIGNUM *A = nullptr;
    BN_CTX *bn = nullptr;

    ~SrpCtx() {
        BN_free(N);
        BN_free(g);
        BN_clear_free(a);
        BN_free(A);
        BN_CTX_free(bn);
    }
};

static void sha256(const unsigned char *in, size_t len, unsigned char out[32]) {
    SHA256(in, len, out);
}

static void bn_to_padded(const BIGNUM *x, unsigned char *out, int width) {
    BN_bn2binpad(x, out, width);
}

static unsigned char *dup_bytes(const unsigned char *src, size_t len) {
    auto *p = (unsigned char *)malloc(len);
    if (p) memcpy(p, src, len);
    return p;
}

}  // namespace

extern "C" int czsign_srp_start(void **out_ctx, unsigned char **out_A, size_t *out_A_len) {
    if (!out_ctx || !out_A || !out_A_len) return -1;
    *out_ctx = nullptr;
    *out_A = nullptr;
    *out_A_len = 0;

    auto *ctx = new SrpCtx();
    ctx->bn = BN_CTX_new();
    ctx->g = BN_new();
    ctx->a = BN_new();
    ctx->A = BN_new();
    if (!ctx->bn || !ctx->g || !ctx->a || !ctx->A || BN_hex2bn(&ctx->N, kN_Hex) == 0) {
        delete ctx;
        return -2;
    }
    BN_set_word(ctx->g, 2);

    unsigned char rand_a[32];
    if (RAND_bytes(rand_a, sizeof(rand_a)) != 1) {
        delete ctx;
        return -3;
    }
    BN_bin2bn(rand_a, sizeof(rand_a), ctx->a);
    if (BN_mod_exp(ctx->A, ctx->g, ctx->a, ctx->N, ctx->bn) != 1) {
        delete ctx;
        return -4;
    }

    int n_len = BN_num_bytes(ctx->N);
    auto *a_buf = (unsigned char *)malloc(n_len);
    if (!a_buf) {
        delete ctx;
        return -5;
    }
    bn_to_padded(ctx->A, a_buf, n_len);
    *out_ctx = ctx;
    *out_A = a_buf;
    *out_A_len = (size_t)n_len;
    return 0;
}

extern "C" int czsign_srp_finish(void *raw_ctx,
                                 const char *username,
                                 const char *password,
                                 const unsigned char *B_bytes, size_t B_len,
                                 const unsigned char *salt, size_t salt_len,
                                 int iterations,
                                 int is_s2k_fo,
                                 unsigned char **out_M1, size_t *out_M1_len,
                                 unsigned char **out_K, size_t *out_K_len) {
    if (!raw_ctx || !username || !password || !B_bytes || B_len == 0 || !salt || salt_len == 0
        || !out_M1 || !out_M1_len || !out_K || !out_K_len) {
        return -1;
    }
    *out_M1 = nullptr;
    *out_M1_len = 0;
    *out_K = nullptr;
    *out_K_len = 0;

    auto *ctx = (SrpCtx *)raw_ctx;
    const int n_len = BN_num_bytes(ctx->N);

    BIGNUM *B = BN_bin2bn(B_bytes, (int)B_len, nullptr);
    BIGNUM *rem = BN_new();
    if (!B || !rem || BN_nnmod(rem, B, ctx->N, ctx->bn) != 1 || BN_is_zero(rem)) {
        BN_free(B);
        BN_free(rem);
        return -2;
    }
    BN_free(rem);

    // 1) Password hash + PBKDF2-HMAC-SHA256 (Apple s2k / s2k_fo).
    unsigned char pw_sha[32];
    sha256((const unsigned char *)password, strlen(password), pw_sha);

    unsigned char pw_key[32];
    if (is_s2k_fo) {
        char hex[65];
        for (int i = 0; i < 32; ++i) snprintf(hex + i * 2, 3, "%02x", pw_sha[i]);
        if (PKCS5_PBKDF2_HMAC(hex, 64, salt, (int)salt_len, iterations, EVP_sha256(), 32, pw_key) != 1) {
            BN_free(B);
            return -3;
        }
    } else {
        if (PKCS5_PBKDF2_HMAC((const char *)pw_sha, 32, salt, (int)salt_len, iterations, EVP_sha256(), 32, pw_key) != 1) {
            BN_free(B);
            return -3;
        }
    }

    // 2) x = H(salt | H(":" pw_key)) — Apple GSA omits the username in x (no_username_in_x).
    SHA256_CTX sc;
    unsigned char inner[32];
    SHA256_Init(&sc);
    SHA256_Update(&sc, ":", 1);
    SHA256_Update(&sc, pw_key, 32);
    SHA256_Final(inner, &sc);

    unsigned char x_bytes[32];
    SHA256_Init(&sc);
    SHA256_Update(&sc, salt, salt_len);
    SHA256_Update(&sc, inner, 32);
    SHA256_Final(x_bytes, &sc);
    BIGNUM *x = BN_bin2bn(x_bytes, 32, nullptr);

    // 3) k = H(PAD(N) | PAD(g)), u = H(PAD(A) | PAD(B))
    auto *pad_N = (unsigned char *)malloc(n_len);
    auto *pad_g = (unsigned char *)malloc(n_len);
    auto *pad_A = (unsigned char *)malloc(n_len);
    auto *pad_B = (unsigned char *)malloc(n_len);
    bn_to_padded(ctx->N, pad_N, n_len);
    bn_to_padded(ctx->g, pad_g, n_len);
    bn_to_padded(ctx->A, pad_A, n_len);
    bn_to_padded(B, pad_B, n_len);

    unsigned char k_bytes[32], u_bytes[32];
    SHA256_Init(&sc);
    SHA256_Update(&sc, pad_N, n_len);
    SHA256_Update(&sc, pad_g, n_len);
    SHA256_Final(k_bytes, &sc);

    SHA256_Init(&sc);
    SHA256_Update(&sc, pad_A, n_len);
    SHA256_Update(&sc, pad_B, n_len);
    SHA256_Final(u_bytes, &sc);

    BIGNUM *k = BN_bin2bn(k_bytes, 32, nullptr);
    BIGNUM *u = BN_bin2bn(u_bytes, 32, nullptr);

    // 4) S = (B - k * g^x)^(a + u * x) mod N
    BIGNUM *gx = BN_new(), *kgx = BN_new(), *base = BN_new(), *ux = BN_new(), *exp = BN_new(), *S = BN_new();
    BN_mod_exp(gx, ctx->g, x, ctx->N, ctx->bn);
    BN_mod_mul(kgx, k, gx, ctx->N, ctx->bn);
    BN_mod_sub(base, B, kgx, ctx->N, ctx->bn);
    BN_mul(ux, u, x, ctx->bn);
    BN_add(exp, ctx->a, ux);
    BN_mod_exp(S, base, exp, ctx->N, ctx->bn);

    auto *pad_S = (unsigned char *)malloc(n_len);
    bn_to_padded(S, pad_S, n_len);
    unsigned char K_bytes[32];
    sha256(pad_S, n_len, K_bytes);

    // 5) M1 = H( (H(N) xor H(g)) | H(username) | salt | PAD(A) | PAD(B) | K )
    unsigned char hN[32], hg[32], hI[32], hNg[32];
    sha256(pad_N, n_len, hN);
    unsigned char g_one = 2;
    sha256(&g_one, 1, hg);
    for (int i = 0; i < 32; ++i) hNg[i] = hN[i] ^ hg[i];
    sha256((const unsigned char *)username, strlen(username), hI);

    unsigned char M1_bytes[32];
    SHA256_Init(&sc);
    SHA256_Update(&sc, hNg, 32);
    SHA256_Update(&sc, hI, 32);
    SHA256_Update(&sc, salt, salt_len);
    SHA256_Update(&sc, pad_A, n_len);
    SHA256_Update(&sc, pad_B, n_len);
    SHA256_Update(&sc, K_bytes, 32);
    SHA256_Final(M1_bytes, &sc);

    free(pad_N);
    free(pad_g);
    free(pad_A);
    free(pad_B);
    free(pad_S);
    BN_free(B);
    BN_clear_free(x);
    BN_free(k);
    BN_free(u);
    BN_free(gx);
    BN_free(kgx);
    BN_free(base);
    BN_clear_free(ux);
    BN_clear_free(exp);
    BN_clear_free(S);

    *out_M1 = dup_bytes(M1_bytes, 32);
    *out_M1_len = 32;
    *out_K = dup_bytes(K_bytes, 32);
    *out_K_len = 32;
    return (*out_M1 && *out_K) ? 0 : -4;
}

extern "C" int czsign_gsa_decrypt_spd(const unsigned char *session_key, size_t key_len,
                                      const unsigned char *spd, size_t spd_len,
                                      unsigned char **out_plain, size_t *out_plain_len) {
    if (!session_key || key_len == 0 || !spd || spd_len == 0 || !out_plain || !out_plain_len) return -1;
    *out_plain = nullptr;
    *out_plain_len = 0;

    unsigned char enc_key[32], iv_full[32];
    unsigned int klen = 0, ivlen = 0;
    const char *k_label = "extra data key:";
    const char *iv_label = "extra data iv:";
    if (!HMAC(EVP_sha256(), session_key, (int)key_len, (const unsigned char *)k_label, strlen(k_label), enc_key, &klen) ||
        !HMAC(EVP_sha256(), session_key, (int)key_len, (const unsigned char *)iv_label, strlen(iv_label), iv_full, &ivlen)) {
        return -2;
    }

    EVP_CIPHER_CTX *cctx = EVP_CIPHER_CTX_new();
    if (!cctx) return -3;

    auto *plain = (unsigned char *)malloc(spd_len + 32);
    if (!plain) {
        EVP_CIPHER_CTX_free(cctx);
        return -4;
    }
    int len1 = 0, len2 = 0;
    int ok = EVP_DecryptInit_ex(cctx, EVP_aes_256_cbc(), nullptr, enc_key, iv_full) == 1
        && EVP_DecryptUpdate(cctx, plain, &len1, spd, (int)spd_len) == 1
        && EVP_DecryptFinal_ex(cctx, plain + len1, &len2) == 1;
    EVP_CIPHER_CTX_free(cctx);
    if (!ok) {
        free(plain);
        return -5;
    }
    *out_plain = plain;
    *out_plain_len = (size_t)(len1 + len2);
    return 0;
}

extern "C" void czsign_srp_free(void *raw_ctx) {
    delete (SrpCtx *)raw_ctx;
}
