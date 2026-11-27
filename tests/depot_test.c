// Exercises src/zip.asm and src/depot.asm: the package zip, the .lua file,
// manifests and chunks. Packages, manifests and chunks are built here the
// way the Rust program's tests build them, and read back by the assembly.
//
//   depot_test PACKAGE.zip [net]
//
// PACKAGE.zip is the real package the repository has for testing. With
// `net`, one chunk of the VC redistributable's depot is also fetched from
// Steam's CDN and decoded.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <lzma.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <zlib.h>
#include <zstd.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { void *head, *cur, *end; } Arena;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
typedef struct { uint8_t sha[20]; uint32_t sum; uint64_t offset; uint32_t size, pad; } Chunk;
typedef struct { char *name; uint64_t size; Chunk *chunks; uint32_t nchunks, flags; uint64_t namelen; } Entry;
typedef struct {
    uint32_t id, has_created; uint64_t manifest, created; char *name; uint8_t key[32];
    Entry *entries; uint64_t nentries, files, size;
} Depot;
typedef struct { uint64_t app; char *json; } PackRecord;
typedef struct Package {
    uint64_t refs; struct Package *parent; Arena arena; uint32_t has_app, app; char *app_name, *build;
    Depot **depots; uint64_t ndepots; PackRecord *records; uint64_t nrecords; char **warnings; uint64_t nwarnings;
} Package;
// As src/depot.asm has them.
typedef struct { Buf added, keys, names; char *build; } Lua;
typedef struct { uint64_t id; char *name; } LuaAdded;
typedef struct { uint64_t id; uint8_t key[32]; } LuaKey;
typedef struct { uint64_t id; char *name; } LuaName;
// As src/zip.asm has them.
typedef struct { const uint8_t *data; size_t len, base, cdir, cdend, count, pos, left; } Zip;
typedef struct { const char *name; size_t namelen, method, crc, csize, usize; const uint8_t *data; } ZipEntry;
typedef struct JVal JVal;

void crypto_init(void);
uint32_t adler0(const void *, size_t);
void log_start(const char *, int, char **);
void log_text(Buf *);
void buf_fmt(Buf *, const char *, ...);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);
void arena_free(Arena *);
Err *zip_open(const void *, size_t, Zip *);
Err *zip_read(Zip *, ZipEntry *, size_t, Buf *);
Err *read_package(const char *, Package **);
Package *package_ref(Package *);
void package_release(Package *);
Package *package_select(Package *, const uint32_t *, size_t, int);
int package_build_id(Package *, uint64_t *);
Err *steam_decrypt(const void *, size_t, const uint8_t *, Buf *);
Err *decompress(const void *, size_t, uint32_t, Buf *);
Err *decode_chunk(const void *, size_t, const uint8_t *, const Chunk *, Buf *);
int parse_key(const char *, size_t, uint8_t *);
void parse_lua(const char *, size_t, Lua *, Arena *);
void lua_free(Lua *);
int lua_app(Lua *, Depot **, size_t, uint64_t *, char **);
uint8_t *lua_key_(Lua *, uint64_t);
char *lua_name_(Lua *, uint64_t);
Err *parse_manifest(const void *, size_t, Lua *, Buf *, Arena *, Depot **);
void http_init(void);
void *http_new(long, long, long);
void http_free(void *);
Err *http_get(void *, const char *, size_t, Buf *);
JVal *json_parse(const char *, size_t, Arena *);
JVal *json_get(JVal *, const char *);
const char *json_str(JVal *);
size_t json_len(JVal *);
JVal *json_at(JVal *, size_t);

// zip_next returns the Err in rax and whether there was an entry in rdx.
typedef struct { Err *err; uint64_t more; } Next;
Next zip_next(Zip *, ZipEntry *);

static int failures;
#define CHECK(what) do { if (!(what)) { printf("FAIL line %d: %s\n", __LINE__, #what); failures++; } } while (0)

// ---------------------------------------------------------------------------
// Building test data

typedef struct { uint8_t *p; size_t n, cap; } Bytes;

static void put(Bytes *b, const void *data, size_t n) {
    if (b->n + n + 1 > b->cap) { b->cap = (b->n + n + 1) * 2; b->p = realloc(b->p, b->cap); }
    if (n) memcpy(b->p + b->n, data, n);
    b->n += n;
}
static void put8(Bytes *b, uint8_t v) { put(b, &v, 1); }
static void put16(Bytes *b, uint16_t v) { put(b, &v, 2); }
static void put32(Bytes *b, uint32_t v) { put(b, &v, 4); }
static void put_all(Bytes *b, Bytes from) { put(b, from.p, from.n); free(from.p); }
static Bytes copy(const void *data, size_t n) { Bytes b = {0}; put(&b, data, n); return b; }

static void varint(Bytes *b, uint64_t value) {
    while (value >= 0x80) { put8(b, (uint8_t)value | 0x80); value >>= 7; }
    put8(b, (uint8_t)value);
}
static void pb_int(Bytes *b, uint32_t number, uint64_t value) { varint(b, (uint64_t)number << 3); varint(b, value); }
static void pb_fixed32(Bytes *b, uint32_t number, uint32_t value) { varint(b, (uint64_t)number << 3 | 5); put32(b, value); }
static void pb_bytes(Bytes *b, uint32_t number, const void *data, size_t n) {
    varint(b, (uint64_t)number << 3 | 2); varint(b, n); put(b, data, n);
}

static const uint8_t KEY[32] = {7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7,7};
static const uint8_t IV[16] = {9,9,9,9,9,9,9,9,9,9,9,9,9,9,9,9};

// Steam's encryption: the IV encrypted on its own, then the padded content in CBC mode.
static Bytes encrypt(const void *data, size_t n) {
    Bytes out = {0};
    uint8_t iv[32];
    int len = 0, fin = 0;
    EVP_CIPHER_CTX *e = EVP_CIPHER_CTX_new();
    EVP_EncryptInit_ex(e, EVP_aes_256_ecb(), NULL, KEY, NULL);
    EVP_CIPHER_CTX_set_padding(e, 0);
    EVP_EncryptUpdate(e, iv, &len, IV, 16);
    put(&out, iv, 16);
    uint8_t *body = malloc(n + 32);
    EVP_EncryptInit_ex(e, EVP_aes_256_cbc(), NULL, KEY, IV);
    EVP_CIPHER_CTX_set_padding(e, 1);
    EVP_EncryptUpdate(e, body, &len, data, (int)n);
    EVP_EncryptFinal_ex(e, body + len, &fin);
    put(&out, body, len + fin);
    free(body);
    EVP_CIPHER_CTX_free(e);
    return out;
}

// A zip of `count` files, deflated (method 8) or stored (method 0).
static Bytes zipped(const char **names, const Bytes *files, int count, int method) {
    Bytes out = {0}, list = {0};
    for (int i = 0; i < count; i++) {
        Bytes packed = {0};
        if (method == 8) {
            z_stream s = {0};
            deflateInit2(&s, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY);
            size_t room = deflateBound(&s, files[i].n) + 16;
            packed.p = malloc(room);
            s.next_in = files[i].p; s.avail_in = files[i].n;
            s.next_out = packed.p; s.avail_out = room;
            assert(deflate(&s, Z_FINISH) == Z_STREAM_END);
            packed.n = room - s.avail_out;
            deflateEnd(&s);
        } else {
            packed = copy(files[i].p, files[i].n);
        }
        uint32_t crc = crc32(0, files[i].p, files[i].n), at = out.n;
        size_t name = strlen(names[i]);
        put32(&out, 0x04034b50); put16(&out, 20); put16(&out, 0); put16(&out, method); put32(&out, 0);
        put32(&out, crc); put32(&out, packed.n); put32(&out, files[i].n); put16(&out, name); put16(&out, 0);
        put(&out, names[i], name);
        put(&out, packed.p, packed.n);
        put32(&list, 0x02014b50); put16(&list, 20); put16(&list, 20); put16(&list, 0); put16(&list, method); put32(&list, 0);
        put32(&list, crc); put32(&list, packed.n); put32(&list, files[i].n); put16(&list, name); put16(&list, 0);
        put16(&list, 0); put16(&list, 0); put16(&list, 0); put32(&list, 0); put32(&list, at);
        put(&list, names[i], name);
        free(packed.p);
    }
    uint32_t at = out.n, size = list.n;
    put_all(&out, list);
    put32(&out, 0x06054b50); put16(&out, 0); put16(&out, 0); put16(&out, count); put16(&out, count);
    put32(&out, size); put32(&out, at); put16(&out, 0);
    return out;
}
static Bytes zipped1(const char *name, Bytes file, int method) { return zipped(&name, &file, 1, method); }

// An LZMA stream as Steam has it: five bytes saying how it was packed, then
// the stream, with or without a marker at its end.
static Bytes lzma_packed(const void *data, size_t n, int marker, uint32_t dictionary) {
    lzma_options_lzma options;
    lzma_lzma_preset(&options, 6);
    options.dict_size = 1u << 20;
    if (!marker) { options.ext_flags = 0; options.ext_size_low = (uint32_t)n; options.ext_size_high = 0; }
    lzma_filter filters[2] = {{marker ? LZMA_FILTER_LZMA1 : LZMA_FILTER_LZMA1EXT, &options}, {LZMA_VLI_UNKNOWN, NULL}};
    Bytes out = {0};
    uint8_t props[5];
    assert(lzma_properties_encode(&filters[0], props) == LZMA_OK);
    memcpy(props + 1, &dictionary, 4);      // What it says it needs, which may be far more than it does.
    put(&out, props, 5);
    size_t room = n + n / 3 + 1024, pos = 0;
    uint8_t *packed = malloc(room);
    assert(lzma_raw_buffer_encode(filters, NULL, data, n, packed, &pos, room) == LZMA_OK);
    put(&out, packed, pos);
    free(packed);
    return out;
}

// A chunk's content in one of the three containers.
static Bytes compressed(const void *data, size_t n, const char *kind) {
    Bytes out = {0};
    uint32_t crc = crc32(0, data, n);
    if (!strcmp(kind, "zstd")) {
        size_t room = ZSTD_compressBound(n);
        uint8_t *frame = malloc(room);
        size_t len = ZSTD_compress(frame, room, data, n, 1);
        put(&out, "VSZa", 4); put32(&out, crc); put(&out, frame, len); put32(&out, crc); put32(&out, n); put32(&out, 0);
        put(&out, "zsv", 3);
        free(frame);
    } else if (!strncmp(kind, "lzma", 4)) {
        put(&out, "VZa", 3); put32(&out, crc);
        put_all(&out, lzma_packed(data, n, !strcmp(kind, "lzma"), !strcmp(kind, "lzma-big") ? 0xfff00000u : 1u << 20));
        put32(&out, crc); put32(&out, n); put(&out, "zv", 2);
    } else {
        Bytes file = copy(data, n);
        out = zipped1("data", file, !strcmp(kind, "zip-stored") ? 0 : 8);
        free(file.p);
    }
    return out;
}

static Bytes manifest_for(uint64_t depot, const Bytes *mappings, int count, int encrypted) {
    Bytes payload = {0}, metadata = {0}, out = {0};
    for (int i = 0; i < count; i++) pb_bytes(&payload, 1, mappings[i].p, mappings[i].n);
    pb_int(&metadata, 1, depot); pb_int(&metadata, 2, 9876543210123456789ull); pb_int(&metadata, 3, 1794069781);
    pb_int(&metadata, 4, encrypted);
    put32(&out, 0x71F617D0); put32(&out, payload.n); put_all(&out, payload);
    put32(&out, 0x1F4812BE); put32(&out, metadata.n); put_all(&out, metadata);
    put32(&out, 0x1B81B817); put32(&out, 0);
    put32(&out, 0x32C415AB);
    return out;
}
static Bytes manifest(const Bytes *mappings, int count, int encrypted) { return manifest_for(123, mappings, count, encrypted); }

// A three-chunk file, one chunk per compression format.
typedef struct { Bytes data, parts[3], chunks[3], responses[3]; uint8_t shas[3][20]; } Fixture;

static Bytes repeat(const char *text, int count) {
    Bytes out = {0};
    for (int i = 0; i < count; i++) put(&out, text, strlen(text));
    return out;
}

static Fixture fixture(void) {
    Fixture f = {0};
    const char *kinds[3] = {"zstd", "lzma", "zip"};
    f.parts[0] = repeat("new compression\n", 500);
    f.parts[1] = repeat("older compression\n", 300);
    f.parts[2] = repeat("zip compression\n", 400);
    uint64_t offset = 0;
    for (int i = 0; i < 3; i++) {
        SHA1(f.parts[i].p, f.parts[i].n, f.shas[i]);
        // Steam sorts chunks by SHA-1, not offset: here they are last first.
        Bytes *chunk = &f.chunks[2 - i];
        pb_bytes(chunk, 1, f.shas[i], 20); pb_fixed32(chunk, 2, adler0(f.parts[i].p, f.parts[i].n));
        pb_int(chunk, 3, offset); pb_int(chunk, 4, f.parts[i].n);
        Bytes packed = compressed(f.parts[i].p, f.parts[i].n, kinds[i]);
        f.responses[i] = encrypt(packed.p, packed.n);
        free(packed.p);
        put(&f.data, f.parts[i].p, f.parts[i].n);
        offset += f.parts[i].n;
    }
    return f;
}

static Bytes mapping(const Fixture *f, const void *name, size_t name_len) {
    Bytes m = {0};
    pb_bytes(&m, 1, name, name_len); pb_int(&m, 2, f->data.n); pb_int(&m, 3, 32);
    for (int i = 0; i < 3; i++) pb_bytes(&m, 6, f->chunks[i].p, f->chunks[i].n);
    return m;
}

static char *hex(const uint8_t *data, size_t n) {
    static char text[8][130];
    static int turn;
    char *out = text[turn++ & 7];
    for (size_t i = 0; i < n; i++) sprintf(out + 2 * i, "%02x", data[i]);
    return out;
}

// Base64 as Valve writes encrypted file names: 64 characters a line, and a
// line break after the last, which follows the `=` padding.
static Bytes base64_lines(const uint8_t *data, size_t n) {
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    Bytes plain = {0}, out = {0};
    for (size_t i = 0; i < n; i += 3) {
        size_t group = n - i < 3 ? n - i : 3;
        uint32_t v = 0;
        for (size_t j = 0; j < group; j++) v |= (uint32_t)data[i + j] << (16 - 8 * j);
        for (size_t j = 0; j <= group; j++) put8(&plain, table[v >> (18 - 6 * j) & 63]);
    }
    while (plain.n % 4) put8(&plain, '=');
    for (size_t i = 0; i < plain.n; i += 64) {
        put(&out, plain.p + i, plain.n - i < 64 ? plain.n - i : 64);
        put8(&out, '\n');
    }
    free(plain.p);
    return out;
}

// The text of an error and its causes; the error is freed.
static const char *words(Err *err) {
    static Buf text;
    buf_clear(&text);
    if (!err) return "";
    buf_fmt(&text, "%e", err);
    err_free(err);
    return text.ptr;
}

static Lua lua_with_key(Arena *arena, uint32_t depot) {
    Lua lua;
    char text[200];
    snprintf(text, sizeof text, "addappid(%u, 1, \"%s\")\n", depot, hex(KEY, 32));
    parse_lua(text, strlen(text), &lua, arena);
    return lua;
}

// A copy of the data that ends where memory that cannot be read begins, so
// that reading even one byte past it stops the test.
static uint8_t *guarded(const void *data, size_t n) {
    static uint8_t *base;
    const size_t room = 8 << 20, page = 4096;
    if (!base) {
        base = mmap(NULL, room + page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        assert(base != MAP_FAILED && mprotect(base + room, page, PROT_NONE) == 0);
    }
    assert(n <= room);
    uint8_t *copy = base + room - n;
    if (n) memcpy(copy, data, n);
    return copy;
}

// Change a few bytes of the data, mostly near its start and its end, where
// lengths and offsets tend to be.
static void damage(Bytes *b) {
    if (!b->n) return;
    int changes = 1 + rand() % 4;
    for (int c = 0; c < changes; c++) {
        size_t span = b->n < 200 ? b->n : 200, at;
        switch (rand() % 4) {
            case 0: at = rand() % span; break;
            case 1: at = b->n - 1 - rand() % span; break;
            default: at = (size_t)rand() % b->n;
        }
        b->p[at] = rand() % 3 ? (uint8_t)rand() : b->p[at] ^ (1 << rand() % 8);
    }
    if (rand() % 8 == 0) b->n -= rand() % (b->n < 40 ? b->n : 40);     // And sometimes its end is missing.
}

// ---------------------------------------------------------------------------
// Tests

static void reads_keys_and_names_from_lua(void) {
    Arena arena = {0};
    Lua lua;
    uint8_t ab[32], one[32];
    memset(ab, 0xab, 32); memset(one, 1, 32);
    char text[2000];
    snprintf(text, sizeof text,
             "-- comment addappid(1, 1, \"not a key\")\naddappid(2862860) -- the app\n"
             "addappid(2862861, 1, \"%s\") -- Depot 2862861\nsetManifestid(2862861, \"1\", 0)\n"
             "addappid(228989, 1, \"%s\") -- Depot 228989\r\nsetManifestid(228989, \"1\", 0)\n"
             "-- Build: 26508517 (public branch)\naddappid(9) -- DLC\n"
             "-- Build: 1 (later ones do not count)\n"
             "addappid(5, 1, '%s') -- VC 2022 Redist\n", hex(KEY, 32), hex(ab, 32), hex(one, 32));
    parse_lua(text, strlen(text), &lua, &arena);
    CHECK(lua.keys.len == 3 * sizeof(LuaKey));
    CHECK(lua_key_(&lua, 2862861) && !memcmp(lua_key_(&lua, 2862861), KEY, 32));
    CHECK(lua_key_(&lua, 228989) && !memcmp(lua_key_(&lua, 228989), ab, 32));
    CHECK(lua_key_(&lua, 5) && !memcmp(lua_key_(&lua, 5), one, 32));
    CHECK(!lua_key_(&lua, 2862860) && !lua_key_(&lua, 1));
    uint64_t app = 0; char *name = NULL;
    CHECK(lua_app(&lua, NULL, 0, &app, &name) && app == 2862860 && name && !strcmp(name, "the app"));
    CHECK(lua.build && !strcmp(lua.build, "26508517 (public branch)"));
    // "Depot <id>" says nothing the ID does not.
    CHECK(lua.names.len == sizeof(LuaName) && !strcmp(lua_name_(&lua, 5), "VC 2022 Redist") && !lua_name_(&lua, 228989));
    LuaAdded *added = (LuaAdded *)lua.added.ptr;
    CHECK(lua.added.len == 5 * sizeof(LuaAdded) && added[0].id == 2862860 && added[1].id == 2862861 && !added[1].name
          && added[2].id == 228989 && added[3].id == 9 && !strcmp(added[3].name, "DLC") && added[4].id == 5);
    lua_free(&lua);

    const char *bad = "addappid(5, 1, \"abc\")\naddappid(x)";
    parse_lua(bad, strlen(bad), &lua, &arena);
    added = (LuaAdded *)lua.added.ptr;
    CHECK(lua.keys.len == 0 && lua.added.len == sizeof(LuaAdded) && added[0].id == 5 && !added[0].name && !lua.build);
    lua_free(&lua);

    // Several calls on a line, spaces, a later key for the same depot, a
    // comment that is "Depot" of another ID, and nothing at all.
    snprintf(text, sizeof text,
             "addappid( 7 ,1,  '%s' ) addappid(8,0,\"%s\"); addappid(+9 -- Depot 7\n"
             "addappid(7, 1, \"%s\")\naddappid(4294967296)\naddappid(12, 1, %s, 5) --   \n\n--\n",
             hex(KEY, 32), hex(ab, 32), hex(one, 32), hex(ab, 32));
    parse_lua(text, strlen(text), &lua, &arena);
    added = (LuaAdded *)lua.added.ptr;
    CHECK(lua.added.len == 5 * sizeof(LuaAdded));
    CHECK(added[0].id == 7 && !added[0].name && added[1].id == 8 && !strcmp(added[1].name, "Depot 7")
          && added[2].id == 9 && added[3].id == 7 && !added[3].name && added[4].id == 12 && !added[4].name);
    CHECK(lua.keys.len == 3 * sizeof(LuaKey) && !memcmp(lua_key_(&lua, 7), one, 32) && !memcmp(lua_key_(&lua, 8), ab, 32)
          && !memcmp(lua_key_(&lua, 12), ab, 32));
    CHECK(!strcmp(lua_name_(&lua, 8), "Depot 7") && !lua_name_(&lua, 7));
    lua_free(&lua);
    parse_lua("", 0, &lua, &arena);
    CHECK(lua.added.len == 0 && !lua.build);
    lua_free(&lua);

    uint8_t key[32];
    CHECK(parse_key(hex(ab, 32), 64, key) && !memcmp(key, ab, 32));
    CHECK(parse_key("ABCDEFabcdef0123456789ABCDEFabcdef0123456789ABCDEFabcdef01234567", 64, key) && key[0] == 0xab && key[31] == 0x67);
    CHECK(!parse_key(hex(ab, 32), 63, key) && !parse_key("g000000000000000000000000000000000000000000000000000000000000000", 64, key));
    arena_free(&arena);
}

static Depot *depot_of(Arena *arena, uint32_t id) {
    Fixture f = fixture();
    Bytes m = mapping(&f, "file.bin", 8), data = manifest_for(id, &m, 1, 0);
    Lua lua = lua_with_key(arena, id);
    Buf warnings = {0};
    Depot *depot = NULL;
    Err *err = parse_manifest(data.p, data.n, &lua, &warnings, arena, &depot);
    CHECK(!err && depot && depot->id == id);
    lua_free(&lua);
    buf_free(&warnings);
    return depot;
}

static void finds_the_app_whether_or_not_its_line_has_a_key(void) {
    Arena arena = {0};
    Depot *depots[2] = {depot_of(&arena, 11), depot_of(&arena, 30)};
    Lua lua;
    char text[1000];
    uint64_t app; char *name;
    // The app's line has a key, and the only line without one is a DLC's.
    snprintf(text, sizeof text, "addappid(10, 1, \"%s\") -- Game\naddappid(11, 1, \"%s\") -- Depot 11\n"
             "addappid(30)\naddappid(30, 1, \"%s\") -- Game - DLC - Depot 30\n", hex(KEY, 32), hex(KEY, 32), hex(KEY, 32));
    parse_lua(text, strlen(text), &lua, &arena);
    CHECK(lua_app(&lua, depots, 2, &app, &name) && app == 10 && !strcmp(name, "Game"));
    lua_free(&lua);
    // Depots listed before the app are not taken for it.
    snprintf(text, sizeof text, "addappid(11, 1, \"%s\") -- Base\naddappid(10) -- Game\n", hex(KEY, 32));
    parse_lua(text, strlen(text), &lua, &arena);
    CHECK(lua_app(&lua, depots, 2, &app, &name) && app == 10 && !strcmp(name, "Game"));
    lua_free(&lua);
    // A file that adds only depots names no app.
    snprintf(text, sizeof text, "addappid(11, 1, \"%s\") -- Base\n", hex(KEY, 32));
    parse_lua(text, strlen(text), &lua, &arena);
    CHECK(!lua_app(&lua, depots, 2, &app, &name));
    lua_free(&lua);
    arena_free(&arena);
}

static void reads_raw_zipped_and_encrypted_manifests(void) {
    Fixture f = fixture();
    Arena arena = {0};
    Lua lua = lua_with_key(&arena, 123), none;
    Buf warnings = {0};
    // The long name takes more than one line of base64.
    const char *names[2] = {"folder/game.bin", "folder/a name long enough to take two lines of base64.bin"};
    for (int n = 0; n < 2; n++)
        for (int encrypted = 0; encrypted < 2; encrypted++)
            for (int wrap = 0; wrap < 3; wrap++) {
                char windows[100];
                strcpy(windows, names[n]);
                for (char *c = windows; *c; c++) if (*c == '/') *c = '\\';
                Bytes name;
                if (encrypted) {
                    Bytes secret = encrypt(windows, strlen(windows) + 1);     // With its 0, as Steam has it.
                    name = base64_lines(secret.p, secret.n);
                    free(secret.p);
                } else {
                    name = copy(windows, strlen(windows));
                }
                Bytes m = mapping(&f, name.p, name.n), data = manifest(&m, 1, encrypted);
                if (wrap) { Bytes raw = data; data = zipped1("z", raw, wrap == 1 ? 8 : 0); free(raw.p); }
                Depot *depot = NULL;
                Err *err = parse_manifest(data.p, data.n, &lua, &warnings, &arena, &depot);
                if (err || !depot) { printf("FAIL: manifest %d %d %d: %s\n", n, encrypted, wrap, words(err)); failures++; continue; }
                CHECK(depot->id == 123 && depot->manifest == 9876543210123456789ull && depot->has_created && depot->created == 1794069781);
                CHECK(!memcmp(depot->key, KEY, 32) && depot->nentries == 1 && depot->files == 1 && depot->size == f.data.n && !depot->name);
                Entry *entry = &depot->entries[0];
                CHECK(!strcmp(entry->name, names[n]) && entry->namelen == strlen(names[n]) && entry->size == f.data.n && entry->flags == 32);
                CHECK(entry->nchunks == 3 && entry->chunks[0].offset == 0 && entry->chunks[1].offset == 8000 && entry->chunks[2].offset == 8000 + 5400);
                for (int c = 0; c < 3; c++)
                    CHECK(!memcmp(entry->chunks[c].sha, f.shas[c], 20) && entry->chunks[c].size == f.parts[c].n
                          && entry->chunks[c].sum == adler0(f.parts[c].p, f.parts[c].n));
                free(name.p); free(m.p); free(data.p);
            }
    // Without a key for its depot, a manifest gives no depot and no error.
    Bytes empty = manifest(NULL, 0, 0);
    parse_lua("", 0, &none, &arena);
    Depot *depot = (Depot *)1;
    CHECK(!parse_manifest(empty.p, empty.n, &none, &warnings, &arena, &depot) && !depot);
    // With one, a manifest without files is a depot without files.
    CHECK(!parse_manifest(empty.p, empty.n, &lua, &warnings, &arena, &depot) && depot && depot->nentries == 0 && depot->size == 0);
    CHECK(warnings.len == 0);
    lua_free(&lua); lua_free(&none);
    buf_free(&warnings);
    arena_free(&arena);
}

static const char *manifest_error(Bytes blob, int unused) {
    Arena arena = {0};
    Lua lua = lua_with_key(&arena, 123);
    Buf warnings = {0};
    Depot *depot = NULL;
    (void)unused;
    Err *err = parse_manifest(blob.p, blob.n, &lua, &warnings, &arena, &depot);
    if (!err) { printf("FAIL: a broken manifest was taken\n"); failures++; }
    else CHECK(!depot);
    lua_free(&lua); buf_free(&warnings); arena_free(&arena);
    return words(err);
}

static void rejects_broken_manifests_and_skips_symlinks(void) {
    Fixture f = fixture();
    Bytes game = mapping(&f, "game.bin", 8), valid = manifest(&game, 1, 0);
    CHECK(strstr(manifest_error((Bytes){0}, 0), "truncated manifest"));
    CHECK(strstr(manifest_error((Bytes){valid.p, valid.n - 1, 0}, 0), "truncated manifest"));
    CHECK(strstr(manifest_error((Bytes){valid.p, 10, 0}, 0), "truncated manifest"));
    // The chunk listed last dropped, which is the file's first; then its last.
    Bytes missing = mapping(&f, "game.bin", 8);
    missing.n -= f.chunks[2].n + 2;
    CHECK(!strcmp(manifest_error(manifest(&missing, 1, 0), 0), "invalid chunk layout for \"game.bin\""));
    Bytes short_of = {0};
    pb_bytes(&short_of, 1, "game.bin", 8); pb_int(&short_of, 2, f.data.n);
    pb_bytes(&short_of, 6, f.chunks[1].p, f.chunks[1].n); pb_bytes(&short_of, 6, f.chunks[2].p, f.chunks[2].n);
    CHECK(!strcmp(manifest_error(manifest(&short_of, 1, 0), 0), "chunks do not cover \"game.bin\""));
    // Every chunk twice.
    Bytes doubled = mapping(&f, "game.bin", 8);
    for (int i = 0; i < 3; i++) pb_bytes(&doubled, 6, f.chunks[i].p, f.chunks[i].n);
    CHECK(!strcmp(manifest_error(manifest(&doubled, 1, 0), 0), "invalid chunk layout for \"game.bin\""));
    Bytes wrong_size = {0};
    pb_bytes(&wrong_size, 1, "game.bin", 8); pb_int(&wrong_size, 2, 1); pb_bytes(&wrong_size, 6, f.chunks[2].p, f.chunks[2].n);
    CHECK(!strcmp(manifest_error(manifest(&wrong_size, 1, 0), 0), "chunks do not cover \"game.bin\""));
    Bytes outside = mapping(&f, "../outside", 10);
    CHECK(!strcmp(manifest_error(manifest(&outside, 1, 0), 0), "unsafe path in manifest: \"../outside\""));
    Bytes climbing = mapping(&f, "a\\..\\b", 6);
    CHECK(!strcmp(manifest_error(manifest(&climbing, 1, 0), 0), "unsafe path in manifest: \"a/../b\""));
    // A name with a 0 in it would be taken for the part before the 0.
    Bytes hidden = mapping(&f, "ok\0/../x", 8);
    CHECK(!strcmp(manifest_error(manifest(&hidden, 1, 0), 0), "unsafe path in manifest: \"ok\\0/../x\""));
    Bytes nameless = {0};
    pb_int(&nameless, 2, 0);
    CHECK(!strcmp(manifest_error(manifest(&nameless, 1, 0), 0), "unsafe path in manifest: \"\""));
    Bytes latin = mapping(&f, "caf\xe9.bin", 8);
    CHECK(strstr(manifest_error(manifest(&latin, 1, 0), 0), "file name is not UTF-8"));
    Bytes half = mapping(&f, "a\xed\xa0\x80.bin", 8);        // Half of a UTF-16 pair.
    CHECK(strstr(manifest_error(manifest(&half, 1, 0), 0), "file name is not UTF-8"));
    Bytes accented = mapping(&f, "caf\xc3\xa9 \xe2\x82\xac \xf0\x9f\x98\x80.bin", 18);
    Bytes fine = manifest(&accented, 1, 0);
    {
        Arena arena = {0}; Lua lua = lua_with_key(&arena, 123); Buf warnings = {0}; Depot *depot = NULL;
        CHECK(!parse_manifest(fine.p, fine.n, &lua, &warnings, &arena, &depot) && depot && depot->nentries == 1);
        lua_free(&lua); arena_free(&arena);
    }
    // A chunk of no bytes, one too large, and one without a SHA-1.
    for (int kind = 0; kind < 3; kind++) {
        Bytes chunk = {0}, m = {0};
        uint64_t size = kind == 0 ? 0 : kind == 1 ? (32u << 20) + 1 : 100;
        if (kind != 2) pb_bytes(&chunk, 1, f.shas[0], 20); else pb_bytes(&chunk, 1, f.shas[0], 19);
        pb_int(&chunk, 3, 0); pb_int(&chunk, 4, size);
        pb_bytes(&m, 1, "x", 1); pb_int(&m, 2, size); pb_bytes(&m, 6, chunk.p, chunk.n);
        CHECK(!strcmp(manifest_error(manifest(&m, 1, 0), 0), "invalid chunk layout for \"x\""));
    }
    // Damage inside: a field that runs past the end, a number too long, a
    // kind of value there is no such thing as, and field number 0.
    Bytes cut = {0}; put(&cut, "\x0a\x7f" "abc", 5);
    CHECK(!strcmp(manifest_error(manifest(&cut, 1, 0), 0), "truncated manifest"));
    Bytes long_int = {0}; put(&long_int, "\x10\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01", 12);
    CHECK(!strcmp(manifest_error(manifest(&long_int, 1, 0), 0), "invalid protobuf integer"));
    Bytes group = {0}; put(&group, "\x0b", 1);
    CHECK(!strcmp(manifest_error(manifest(&group, 1, 0), 0), "unsupported protobuf wire type 3"));
    Bytes zero = {0}; put(&zero, "\x00\x00", 2);
    CHECK(!strcmp(manifest_error(manifest(&zero, 1, 0), 0), "invalid protobuf field"));
    // Without its payload, or without a depot.
    Bytes bare = {0}; put32(&bare, 0x1F4812BE); put32(&bare, 0); put32(&bare, 0x32C415AB);
    CHECK(!strcmp(manifest_error(bare, 0), "manifest is missing its payload or metadata"));
    CHECK(!strcmp(manifest_error(manifest_for(0, NULL, 0, 0), 0), "manifest has no valid depot ID"));
    CHECK(!strcmp(manifest_error(manifest_for(1ull << 32, NULL, 0, 0), 0), "manifest has no valid depot ID"));
    // Encrypted names that are not: not base64, not a whole number of
    // blocks, and encrypted with another key.
    Bytes not_b64 = mapping(&f, "game.bin!", 9);
    CHECK(!strcmp(manifest_error(manifest(&not_b64, 1, 1), 0), "invalid base64 in file name"));
    Bytes short_name = mapping(&f, "Z2FtZQ==\n", 9);
    CHECK(!strcmp(manifest_error(manifest(&short_name, 1, 1), 0), "invalid encrypted data length"));
    Bytes other = mapping(&f, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==", 88);
    CHECK(!strcmp(manifest_error(manifest(&other, 1, 1), 0), "decryption failed (wrong depot key?)"));
    // A ZIP wrapper with two files in it, and one with none.
    const char *two_names[2] = {"a", "b"};
    Bytes two_files[2] = {valid, valid};
    CHECK(!strcmp(manifest_error(zipped(two_names, two_files, 2, 8), 0), "expected exactly one file in ZIP container"));
    CHECK(!strcmp(manifest_error(zipped(NULL, NULL, 0, 8), 0), "expected exactly one file in ZIP container"));

    // A symbolic link is skipped with a warning, whether its flag or its target says so.
    Arena arena = {0};
    Lua lua = lua_with_key(&arena, 123);
    Buf warnings = {0};
    Bytes links[3] = {{0}, {0}, mapping(&f, "dir\\real.bin", 12)};
    pb_bytes(&links[0], 1, "link", 4); pb_int(&links[0], 3, 512); pb_bytes(&links[0], 7, "target", 6);
    pb_bytes(&links[1], 1, "a\\\"b\"", 5); pb_bytes(&links[1], 7, "target", 6);
    Bytes folder = {0};
    pb_bytes(&folder, 1, "dir", 3); pb_int(&folder, 3, 64);
    Bytes all[4] = {links[0], folder, links[1], links[2]};
    Bytes data = manifest(all, 4, 0);
    Depot *depot = NULL;
    Err *err = parse_manifest(data.p, data.n, &lua, &warnings, &arena, &depot);
    CHECK(!err && depot && depot->nentries == 2 && depot->files == 1 && depot->size == f.data.n);
    if (depot && depot->nentries == 2)
        CHECK(!strcmp(depot->entries[0].name, "dir") && depot->entries[0].flags == 64 && depot->entries[0].nchunks == 0
              && !strcmp(depot->entries[1].name, "dir/real.bin"));
    char **lines = (char **)warnings.ptr;
    CHECK(warnings.len == 16 && !strcmp(lines[0], "Skipping symbolic link \"link\"") && !strcmp(lines[1], "Skipping symbolic link \"a/\\\"b\\\"\""));
    lua_free(&lua); buf_free(&warnings); arena_free(&arena);
}

static const char *decompress_error(Bytes data, uint32_t size) {
    Buf out = {0};
    Err *err = decompress(data.p, data.n, size, &out);
    if (!err) { printf("FAIL: a bad container was unpacked\n"); failures++; }
    buf_free(&out);
    return words(err);
}

static void decodes_each_chunk_format_and_checks_it(void) {
    Fixture f = fixture();
    Bytes data = f.data;
    Buf out = {0};
    const char *kinds[] = {"zstd", "lzma", "lzma-bare", "lzma-big", "zip", "zip-stored"};
    for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++) {
        const char *kind = kinds[k];
        Bytes encoded = compressed(data.p, data.n, kind);
        Err *err = decompress(encoded.p, encoded.n, data.n, &out);
        if (err || out.len != data.n || memcmp(out.ptr, data.p, data.n)) { printf("FAIL: %s: %s\n", kind, words(err)); failures++; }
        // Declared one byte shorter than it is, and one longer.
        const char *why = decompress_error(encoded, data.n - 1);
        CHECK(strstr(why, strncmp(kind, "lzma", 4) ? "chunk size or checksum mismatch" : "chunk size mismatch"));
        decompress_error(encoded, data.n + 1);
        if (strncmp(kind, "zip", 3)) {
            Bytes bad = copy(encoded.p, encoded.n);
            bad.p[bad.n - (!strcmp(kind, "zstd") ? 15 : 10)] ^= 1;      // Corrupt the trailing CRC.
            why = decompress_error(bad, data.n);
            CHECK(strstr(why, !strcmp(kind, "zstd") ? "zstd container checksums disagree" : "chunk size or checksum mismatch"));
            if (!strcmp(kind, "zstd")) {
                bad.p[4] ^= 1;                                          // Both CRCs wrong the same way.
                CHECK(!strcmp(decompress_error(bad, data.n), "chunk size or checksum mismatch"));
            }
            free(bad.p);
            // Damage in the middle of the packed content, and its end cut off.
            bad = copy(encoded.p, encoded.n);
            for (size_t i = 20; i < 40 && i < bad.n - 20; i++) bad.p[i] ^= 0x55;
            decompress_error(bad, data.n);
            free(bad.p);
            size_t tail = !strcmp(kind, "zstd") ? 15 : 10;
            bad = copy(encoded.p, encoded.n - tail - 30);
            put(&bad, encoded.p + encoded.n - tail, tail);
            why = decompress_error(bad, data.n);
            CHECK(strstr(why, !strcmp(kind, "zstd") ? "zstd: " : "lzma: "));
            free(bad.p);
        }
        // Every way of cutting it short fails, and none crashes.
        for (size_t n = 0; n < encoded.n; n += (encoded.n > 400 ? 7 : 1)) {
            Err *cut = decompress(encoded.p, n, data.n, &out);
            if (!cut) { printf("FAIL: %s cut to %zu bytes was unpacked\n", kind, n); failures++; break; }
            err_free(cut);
        }
        free(encoded.p);
    }
    CHECK(!strcmp(decompress_error(copy("VSZb, which is nothing known", 28), 10), "unknown chunk compression format"));
    CHECK(!strcmp(decompress_error((Bytes){0}, 0), "unknown chunk compression format"));
    // Nothing at all, packed.
    for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++) {
        Bytes encoded = compressed("", 0, kinds[k]);
        Err *err = decompress(encoded.p, encoded.n, 0, &out);
        if (err || out.len != 0) { printf("FAIL: empty %s: %s\n", kinds[k], words(err)); failures++; }
        free(encoded.p);
    }
    // A megabyte that does not pack at all, as most chunks are.
    Bytes noise = {0};
    srand(3);
    for (int i = 0; i < 1 << 20; i++) put8(&noise, rand() >> 5);
    for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++) {
        Bytes encoded = compressed(noise.p, noise.n, kinds[k]);
        Err *err = decompress(encoded.p, encoded.n, noise.n, &out);
        if (err || out.len != noise.n || memcmp(out.ptr, noise.p, noise.n)) { printf("FAIL: noise as %s: %s\n", kinds[k], words(err)); failures++; }
        free(encoded.p);
    }

    Bytes packed = compressed(data.p, data.n, "zstd"), encrypted = encrypt(packed.p, packed.n);
    uint8_t zeros[32] = {0};
    Err *err = steam_decrypt(encrypted.p, encrypted.n, zeros, &out);
    CHECK(err && !strcmp(words(err), "decryption failed (wrong depot key?)"));
    err = steam_decrypt(encrypted.p, encrypted.n, KEY, &out);
    CHECK(!err && out.len == packed.n && !memcmp(out.ptr, packed.p, packed.n));
    CHECK(!strcmp(words(steam_decrypt(encrypted.p, encrypted.n - 1, KEY, &out)), "invalid encrypted data length"));
    CHECK(!strcmp(words(steam_decrypt(encrypted.p, 16, KEY, &out)), "invalid encrypted data length"));
    // Every length of content, to try every length of padding.
    for (size_t n = 0; n < 70; n++) {
        Bytes secret = encrypt(data.p, n);
        err = steam_decrypt(secret.p, secret.n, KEY, &out);
        if (err || out.len != n || memcmp(out.ptr, data.p, n) || out.ptr[n] != 0) { printf("FAIL: decrypting %zu bytes\n", n); failures++; err_free(err); }
        free(secret.p);
    }

    Chunk chunk = {.sum = 0, .offset = 0, .size = data.n};
    SHA1(data.p, data.n, chunk.sha);
    err = decode_chunk(encrypted.p, encrypted.n, KEY, &chunk, &out);
    CHECK(!err && out.len == data.n && !memcmp(out.ptr, data.p, data.n));
    Chunk wrong = chunk;
    memset(wrong.sha, 1, 20);
    CHECK(!strcmp(words(decode_chunk(encrypted.p, encrypted.n, KEY, &wrong, &out)), "chunk SHA-1 mismatch"));
    wrong = chunk; wrong.sha[19] ^= 1;
    CHECK(!strcmp(words(decode_chunk(encrypted.p, encrypted.n, KEY, &wrong, &out)), "chunk SHA-1 mismatch"));
    wrong = chunk; wrong.size++;
    CHECK(!strcmp(words(decode_chunk(encrypted.p, encrypted.n, KEY, &wrong, &out)), "chunk size or checksum mismatch"));
    CHECK(!strcmp(words(decode_chunk(encrypted.p, encrypted.n, zeros, &chunk, &out)), "decryption failed (wrong depot key?)"));
    // The three chunks of the fixture, as a server would send them.
    for (int i = 0; i < 3; i++) {
        Chunk part = {.size = f.parts[i].n};
        memcpy(part.sha, f.shas[i], 20);
        err = decode_chunk(f.responses[i].p, f.responses[i].n, KEY, &part, &out);
        CHECK(!err && out.len == f.parts[i].n && !memcmp(out.ptr, f.parts[i].p, out.len));
        err_free(err);
    }
    buf_free(&out);
}

static void zips_that_are_damaged_give_errors(void) {
    Fixture f = fixture();
    const char *names[3] = {"first.txt", "folder/", "second.bin"};
    Bytes files[3] = {f.parts[0], {0}, f.parts[2]};
    for (int method = 0; method <= 8; method += 8) {
        Bytes zip = zipped(names, files, 3, method);
        Zip archive;
        ZipEntry entry;
        Buf out = {0};
        CHECK(!zip_open(zip.p, zip.n, &archive) && archive.count == 3);
        for (int i = 0; i < 3; i++) {
            Next next = zip_next(&archive, &entry);
            CHECK(!next.err && next.more && entry.namelen == strlen(names[i]) && !memcmp(entry.name, names[i], entry.namelen));
            buf_clear(&out);
            CHECK(!zip_read(&archive, &entry, -1, &out) && out.len == files[i].n && !memcmp(out.ptr, files[i].p, out.len));
            buf_clear(&out);
            Err *err = zip_read(&archive, &entry, 10, &out);        // Cut short, as asked.
            CHECK(!err && out.len == (files[i].n < 10 ? files[i].n : 10) && !memcmp(out.ptr, files[i].p, out.len));
        }
        Next end = zip_next(&archive, &entry);
        CHECK(!end.err && !end.more);
        // Data before the archive, as a self-extracting one has, and a comment after it.
        Bytes padded = {0};
        put(&padded, "MZ some program", 15); put(&padded, zip.p, zip.n);
        CHECK(!zip_open(padded.p, padded.n, &archive) && archive.base == 15);
        Next first = zip_next(&archive, &entry);
        buf_clear(&out);
        CHECK(!first.err && !zip_read(&archive, &entry, -1, &out) && out.len == files[0].n && !memcmp(out.ptr, files[0].p, out.len));
        free(padded.p);
        Bytes commented = copy(zip.p, zip.n);
        commented.p[commented.n - 2] = 7; put(&commented, "comment", 7);
        CHECK(!zip_open(commented.p, commented.n, &archive) && archive.count == 3);
        free(commented.p);

        // Cut short anywhere, it is no archive or its entries are damaged; never a crash.
        for (size_t n = 0; n < zip.n; n++) {
            Err *err = zip_open(zip.p, n, &archive);
            if (!err) { printf("FAIL: a zip cut to %zu of %zu bytes opened\n", n, zip.n); failures++; break; }
            err_free(err);
        }
        // With any one byte changed, whatever is read is read from inside it.
        srand(method + 1);
        for (int round = 0; round < 20000; round++) {
            Bytes bad = copy(zip.p, zip.n);
            int changes = 1 + rand() % 3;
            for (int c = 0; c < changes; c++) {
                // Mostly in the headers and the list, where the offsets and lengths are.
                size_t at = rand() % 4 ? bad.n - 1 - rand() % 250 : (size_t)rand() % bad.n;
                bad.p[at] = rand() % 3 ? rand() : bad.p[at] ^ (1 << rand() % 8);
            }
            uint8_t *exact = guarded(bad.p, bad.n);
            if (!words(zip_open(exact, bad.n, &archive))[0]) {
                for (;;) {
                    Next next = zip_next(&archive, &entry);
                    if (!next.more) break;
                    if (next.err) { err_free(next.err); continue; }
                    buf_clear(&out);
                    err_free(zip_read(&archive, &entry, -1, &out));
                }
            }
            free(bad.p);
        }
        // An entry that says it is far larger than it is.
        Bytes liar = copy(zip.p, zip.n);
        size_t first_entry = 0;
        for (size_t i = 0; i + 4 < zip.n; i++) if (!memcmp(liar.p + i, "PK\x01\x02", 4)) { first_entry = i; break; }
        uint32_t huge = 0xfffffff0;
        memcpy(liar.p + first_entry + 24, &huge, 4);
        CHECK(!zip_open(liar.p, liar.n, &archive));
        Next next = zip_next(&archive, &entry);
        buf_clear(&out);
        CHECK(!next.err && next.more && zip_read(&archive, &entry, -1, &out) != NULL);
        free(liar.p);
        // An encrypted entry, a way of packing not known, and zip64.
        Bytes odd = copy(zip.p, zip.n);
        odd.p[first_entry + 8] |= 1;
        CHECK(!zip_open(odd.p, odd.n, &archive));
        next = zip_next(&archive, &entry);
        CHECK(next.more && strstr(words(next.err), "encrypted"));
        next = zip_next(&archive, &entry);
        CHECK(next.more && !next.err && entry.namelen == 7);        // The one after it is still there.
        odd.p[first_entry + 8] &= ~1; odd.p[first_entry + 10] = 12;
        CHECK(!zip_open(odd.p, odd.n, &archive));
        next = zip_next(&archive, &entry);
        CHECK(next.more && strstr(words(next.err), "method 12"));
        memset(odd.p + odd.n - 22 + 16, 0xff, 4);
        CHECK(strstr(words(zip_open(odd.p, odd.n, &archive)), "zip64"));
        free(odd.p);
        buf_free(&out);
        free(zip.p);
    }
    Zip archive;
    CHECK(strstr(words(zip_open("not a zip at all, just some text to look through", 48, &archive)), "invalid Zip archive"));
    CHECK(strstr(words(zip_open(NULL, 0, &archive)), "invalid Zip archive"));
}

// Whatever is done to a manifest, a chunk or a .lua file, reading it gives
// a result or an error, and reads nothing outside it.
static void damaged_input_is_read_within_its_bounds(void) {
    Fixture f = fixture();
    Arena arena = {0};
    Lua lua = lua_with_key(&arena, 123);
    Buf warnings = {0}, out = {0};
    Bytes plain_name = mapping(&f, "folder\\game.bin", 15);
    Bytes secret = encrypt("folder\\game.bin", 16), coded = base64_lines(secret.p, secret.n);
    Bytes secret_name = mapping(&f, coded.p, coded.n);
    Bytes raw = manifest(&plain_name, 1, 0), encrypted = manifest(&secret_name, 1, 1);
    Bytes sources[4] = {raw, encrypted, zipped1("z", raw, 8), zipped1("z", encrypted, 0)};
    srand(11);
    int parsed = 0;
    for (int round = 0; round < 40000; round++) {
        Bytes bad = copy(sources[round % 4].p, sources[round % 4].n);
        damage(&bad);
        Depot *depot = NULL;
        Err *err = parse_manifest(guarded(bad.p, bad.n), bad.n, &lua, &warnings, &arena, &depot);
        parsed += !err;
        err_free(err);
        free(bad.p);
        if (round % 1000 == 999) { arena_free(&arena); lua_free(&lua); lua = lua_with_key(&arena, 123); warnings.len = 0; }
    }
    CHECK(parsed > 0 && parsed < 40000);

    const char *kinds[] = {"zstd", "lzma", "lzma-bare", "zip", "zip-stored"};
    Bytes packed[5], sealed[5];
    for (int k = 0; k < 5; k++) {
        packed[k] = compressed(f.data.p, f.data.n, kinds[k]);
        sealed[k] = encrypt(packed[k].p, packed[k].n);
    }
    Chunk chunk = {.size = f.data.n};
    SHA1(f.data.p, f.data.n, chunk.sha);
    int unpacked = 0;
    for (int round = 0; round < 40000; round++) {
        Bytes bad = copy(packed[round % 5].p, packed[round % 5].n);
        damage(&bad);
        Err *err = decompress(guarded(bad.p, bad.n), bad.n, f.data.n, &out);
        if (!err) { unpacked++; CHECK(out.len == f.data.n && !memcmp(out.ptr, f.data.p, out.len)); }
        err_free(err);
        free(bad.p);
        bad = copy(sealed[round % 5].p, sealed[round % 5].n);
        damage(&bad);
        err = decode_chunk(guarded(bad.p, bad.n), bad.n, KEY, &chunk, &out);
        if (!err) CHECK(out.len == f.data.n && !memcmp(out.ptr, f.data.p, out.len));
        err_free(err);
        free(bad.p);
    }
    CHECK(unpacked < 40000);
    // Every length of encrypted data, and of base64.
    for (size_t n = 0; n < 100; n++) {
        err_free(steam_decrypt(guarded(sealed[0].p, n), n, KEY, &out));
        Bytes name = mapping(&f, coded.p, n < coded.n ? n : coded.n), m = manifest(&name, 1, 1);
        Depot *depot = NULL;
        err_free(parse_manifest(guarded(m.p, m.n), m.n, &lua, &warnings, &arena, &depot));
        free(name.p); free(m.p);
    }

    char text[600];
    snprintf(text, sizeof text, "-- Build: 12 (x)\r\naddappid(10) -- Game\naddappid(11, 1, \"%s\") -- Depot 11\n"
             "addappid(12,1,'%s')--  Extras  \naddappid(13) addappid(14, 2, 3, 4)\n", hex(KEY, 32), hex(KEY, 32));
    for (int round = 0; round < 40000; round++) {
        Bytes bad = copy(text, strlen(text));
        damage(&bad);
        Lua damaged;
        parse_lua((char *)guarded(bad.p, bad.n), bad.n, &damaged, &arena);
        lua_free(&damaged);
        free(bad.p);
        if (round % 1000 == 999) { arena_free(&arena); lua_free(&lua); lua = lua_with_key(&arena, 123); }
    }
    // Every way of cutting it short, too.
    for (size_t n = 0; n <= strlen(text); n++) {
        Lua cut;
        parse_lua((char *)guarded(text, n), n, &cut, &arena);
        lua_free(&cut);
    }
    lua_free(&lua); buf_free(&warnings); buf_free(&out); arena_free(&arena);
}

static void write_file(const char *path, Bytes data) {
    FILE *file = fopen(path, "wb");
    assert(file);
    fwrite(data.p, 1, data.n, file);
    fclose(file);
}

static const char *package_error(const char *path) {
    Package *package = (Package *)1;
    Err *err = read_package(path, &package);
    if (!err) { printf("FAIL: %s was read as a package\n", path); failures++; package_release(package); return ""; }
    CHECK(!package);
    return words(err);
}

static void reads_packages_built_here(const char *dir) {
    Fixture f = fixture();
    char path[300], lua[2000];
    snprintf(path, sizeof path, "%s/package.zip", dir);
    Bytes game = mapping(&f, "bin\\game.exe", 12), link = {0}, readme = {0}, chunk = {0};
    pb_bytes(&link, 1, "bin\\link", 8); pb_int(&link, 3, 512);
    pb_bytes(&chunk, 1, f.shas[0], 20); pb_int(&chunk, 3, 0); pb_int(&chunk, 4, 100);
    pb_bytes(&readme, 1, "readme.txt", 10); pb_int(&readme, 2, 100); pb_bytes(&readme, 6, chunk.p, chunk.n);
    Bytes first[2] = {game, link};
    snprintf(lua, sizeof lua, "-- Build: 777 (beta)\r\naddappid(10) -- The Game\r\naddappid(11, 1, \"%s\") -- Depot 11\r\n"
             "addappid(12, 1, \"%s\") -- Extras\r\naddappid(13, 0, \"\")\r\n", hex(KEY, 32), hex(KEY, 32));
    const char *names[] = {"App/10.LUA", "11_1.manifest", "Sub/12_2.MANIFEST", "13_3.manifest", "appinfo/10.json", "APPINFO/777.Json",
                           "appinfo/x.json", "appinfo/10.json", "notes.txt", "folder/"};
    Bytes files[] = {copy(lua, strlen(lua)), manifest_for(11, first, 2, 0), manifest_for(12, &readme, 1, 0), manifest_for(13, NULL, 0, 0),
                     copy("{\"old\":1}", 9), copy("{}", 2), copy("{\"x\":1}", 7), copy("{\"new\":1}", 9), copy("hello", 5), {0}};
    write_file(path, zipped(names, files, 10, 8));
    Package *package = NULL;
    Err *err = read_package(path, &package);
    if (err || !package) { printf("FAIL: %s\n", words(err)); failures++; return; }
    CHECK(package->refs == 1 && !package->parent && package->has_app && package->app == 10 && !strcmp(package->app_name, "The Game"));
    CHECK(!strcmp(package->build, "777 (beta)"));
    uint64_t build = 0;
    CHECK(package_build_id(package, &build) && build == 777);
    CHECK(package->ndepots == 2 && package->depots[0]->id == 11 && !package->depots[0]->name && package->depots[1]->id == 12
          && !strcmp(package->depots[1]->name, "Extras"));
    CHECK(package->depots[0]->nentries == 1 && !strcmp(package->depots[0]->entries[0].name, "bin/game.exe")
          && package->depots[0]->files == 1 && package->depots[0]->size == f.data.n && package->depots[1]->size == 100);
    CHECK(package->nwarnings == 2 && !strcmp(package->warnings[0], "Skipping symbolic link \"bin/link\"")
          && !strcmp(package->warnings[1], "Skipping 13_3.manifest: no key for its depot"));
    // The later of two records of an app counts, and they are in the order of their apps.
    CHECK(package->nrecords == 2 && package->records[0].app == 10 && !strcmp(package->records[0].json, "{\"new\":1}")
          && package->records[1].app == 777 && !strcmp(package->records[1].json, "{}"));

    // A selection shares the depots and keeps the package it is of alive.
    uint32_t ids[2] = {12, 99};
    Package *kept = package_select(package, ids, 2, 1), *dropped = package_select(package, ids, 2, 0), *all = package_select(package, NULL, 0, 0);
    CHECK(package->refs == 4 && kept->parent == package && kept->refs == 1);
    CHECK(kept->ndepots == 1 && kept->depots[0] == package->depots[1] && dropped->ndepots == 1 && dropped->depots[0] == package->depots[0]);
    CHECK(all->ndepots == 2 && all->depots[0] == package->depots[0] && all->depots[1] == package->depots[1]);
    CHECK(kept->has_app && kept->app == 10 && kept->app_name == package->app_name && kept->build == package->build
          && kept->nrecords == 2 && kept->records == package->records && kept->nwarnings == 2 && kept->warnings == package->warnings);
    Package *none = package_select(kept, ids, 2, 0), *again = package_ref(kept);
    CHECK(none->ndepots == 0 && none->parent == kept && kept->refs == 3 && again == kept);
    package_release(again);
    package_release(package);           // The selections still hold it.
    CHECK(package->refs == 3 && !strcmp(kept->depots[0]->entries[0].name, "readme.txt"));
    package_release(kept);              // The selection of it still holds it.
    CHECK(kept->refs == 1 && package->refs == 3);
    package_release(none);              // Lets go of `kept`, which lets go of the package.
    CHECK(package->refs == 2);
    package_release(dropped);
    package_release(all);
    package_release(NULL);

    // Builds that are no number have no ID.
    const char *builds[] = {"-- Build: public", "-- Build:", "", "-- Build: 99999999999999999999999", "-- Build:   42x"};
    uint64_t ids_of[] = {0, 0, 0, 0, 42};
    for (int i = 0; i < 5; i++) {
        snprintf(lua, sizeof lua, "%s\naddappid(11, 1, \"%s\")\n", builds[i], hex(KEY, 32));
        const char *two[] = {"a.lua", "11.manifest"};
        Bytes content[] = {copy(lua, strlen(lua)), manifest_for(11, first, 2, 0)};
        write_file(path, zipped(two, content, 2, i % 2 ? 0 : 8));
        err = read_package(path, &package);
        if (err) { printf("FAIL: %s\n", words(err)); failures++; continue; }
        build = 0;
        CHECK(package_build_id(package, &build) == (ids_of[i] != 0) && build == ids_of[i]);
        CHECK(!package->has_app && !package->app_name && (i == 2) == !package->build);
        package_release(package);
    }

    // What is wrong with a package, in the Rust program's words.
    snprintf(path, sizeof path, "%s/missing.zip", dir);
    CHECK(!strcmp(package_error(path), "could not read the package: No such file or directory (os error 2)"));
    snprintf(path, sizeof path, "%s/bad.zip", dir);
    write_file(path, copy("this is not a zip file", 22));
    CHECK(!strncmp(package_error(path), "the package is not a zip file: ", 31));
    write_file(path, (Bytes){0});
    CHECK(!strncmp(package_error(path), "the package is not a zip file: ", 31));
    snprintf(lua, sizeof lua, "addappid(11, 1, \"%s\")\n", hex(KEY, 32));
    {
        const char *n[] = {"a.lua", "other.manifest"};
        Bytes c[] = {copy(lua, strlen(lua)), manifest_for(12, NULL, 0, 0)};
        write_file(path, zipped(n, c, 2, 8));
        CHECK(!strcmp(package_error(path), "the package has no manifests with a matching depot key"));
        const char *only[] = {"a.lua"};
        write_file(path, zipped(only, c, 1, 8));
        CHECK(!strcmp(package_error(path), "the package has no manifests with a matching depot key"));
    }
    {
        const char *n[] = {"a.lua", "one.manifest", "two.manifest"};
        Bytes c[] = {copy(lua, strlen(lua)), manifest_for(11, NULL, 0, 0), manifest_for(11, NULL, 0, 0)};
        write_file(path, zipped(n, c, 3, 8));
        CHECK(!strcmp(package_error(path), "the package has more than one manifest for depot 11"));
    }
    {
        const char *n[] = {"a.lua", "Broken.Manifest"};
        Bytes whole = manifest_for(11, NULL, 0, 0);
        Bytes c[] = {copy(lua, strlen(lua)), {whole.p, whole.n - 2, 0}};
        write_file(path, zipped(n, c, 2, 8));
        CHECK(!strcmp(package_error(path), "broken.manifest in the package is not a valid manifest: truncated manifest"));
        Bytes escaping = mapping(&f, "..\\..\\etc\\passwd", 16);
        c[1] = manifest_for(11, &escaping, 1, 0);
        write_file(path, zipped(n, c, 2, 8));
        CHECK(!strcmp(package_error(path), "broken.manifest in the package is not a valid manifest: unsafe path in manifest: \"../../etc/passwd\""));
    }
    {
        // A .lua file that is not text, and an entry whose data is damaged.
        const char *n[] = {"a.lua", "11.manifest"};
        Bytes c[] = {copy("addappid(1) -- \xff\xfe", 17), manifest_for(11, NULL, 0, 0)};
        write_file(path, zipped(n, c, 2, 8));
        CHECK(!strcmp(package_error(path), "could not read a.lua in the package: stream did not contain valid UTF-8"));
        c[0] = copy(lua, strlen(lua));
        Bytes zip = zipped(n, c, 2, 0);
        zip.p[40] ^= 0x20;              // Inside the stored .lua file: its checksum no longer fits.
        write_file(path, zip);
        CHECK(!strncmp(package_error(path), "could not read a.lua in the package: ", 37));
        zip.p[40] ^= 0x20;
        size_t entry = 0;
        for (size_t i = 0; i + 4 < zip.n; i++) if (!memcmp(zip.p + i, "PK\x01\x02", 4)) { entry = i; break; }
        zip.p[entry + 10] = 99;         // Packed in a way that is not known.
        write_file(path, zip);
        CHECK(!strncmp(package_error(path), "the package zip is damaged: ", 28));
    }
}

// An independent reading of a raw manifest's payload, to compare with.
typedef struct { const uint8_t *p, *end; } Reader;
static uint64_t read_varint(Reader *r) {
    uint64_t v = 0;
    for (int shift = 0; r->p < r->end; shift += 7) { uint8_t b = *r->p++; v |= (uint64_t)(b & 0x7f) << shift; if (b < 0x80) break; }
    return v;
}
static int by_offset(const void *a, const void *b) {
    uint64_t x = ((const Chunk *)a)->offset, y = ((const Chunk *)b)->offset;
    return x < y ? -1 : x > y;
}

static void compare_with_raw_manifest(const Depot *depot, const char *path) {
    FILE *file = fopen(path, "rb");
    if (!file) { printf("FAIL: cannot open %s\n", path); failures++; return; }
    static uint8_t raw[1 << 20];
    size_t n = fread(raw, 1, sizeof raw, file);
    fclose(file);
    uint32_t magic, size;
    memcpy(&magic, raw, 4); memcpy(&size, raw + 4, 4);
    CHECK(magic == 0x71F617D0 && size + 8 <= n);
    Reader payload = {raw + 8, raw + 8 + size};
    size_t index = 0, files = 0;
    uint64_t total = 0;
    while (payload.p < payload.end) {
        uint64_t tag = read_varint(&payload), len = read_varint(&payload);
        assert(tag == (1 << 3 | 2));
        Reader m = {payload.p, payload.p + len};
        payload.p += len;
        char name[1024] = "";
        uint64_t file_size = 0, flags = 0, nchunks = 0;
        static Chunk chunks[32768];
        while (m.p < m.end) {
            uint64_t t = read_varint(&m);
            if ((t & 7) == 2) {
                uint64_t l = read_varint(&m);
                if (t >> 3 == 1) { memcpy(name, m.p, l); name[l] = 0; }
                if (t >> 3 == 6) {
                    Reader c = {m.p, m.p + l};
                    Chunk *chunk = &chunks[nchunks++];
                    memset(chunk, 0, sizeof *chunk);
                    while (c.p < c.end) {
                        uint64_t ct = read_varint(&c);
                        if ((ct & 7) == 2) { uint64_t cl = read_varint(&c); if (ct >> 3 == 1 && cl == 20) memcpy(chunk->sha, c.p, 20); c.p += cl; }
                        else if ((ct & 7) == 5) { if (ct >> 3 == 2) memcpy(&chunk->sum, c.p, 4); c.p += 4; }
                        else { uint64_t v = read_varint(&c); if (ct >> 3 == 3) chunk->offset = v; if (ct >> 3 == 4) chunk->size = v; }
                    }
                }
                m.p += l;
            } else if ((t & 7) == 0) {
                uint64_t v = read_varint(&m);
                if (t >> 3 == 2) file_size = v;
                if (t >> 3 == 3) flags = v;
            } else if ((t & 7) == 5) m.p += 4; else m.p += 8;
        }
        for (char *c = name; *c; c++) if (*c == '\\') *c = '/';
        qsort(chunks, nchunks, sizeof *chunks, by_offset);
        if (index >= depot->nentries) { printf("FAIL: depot %u has too few entries\n", depot->id); failures++; return; }
        const Entry *entry = &depot->entries[index++];
        if (strcmp(entry->name, name) || entry->size != file_size || entry->flags != flags || entry->nchunks != nchunks
            || entry->namelen != strlen(name) || memcmp(entry->chunks, chunks, nchunks * sizeof *chunks)) {
            printf("FAIL: depot %u entry %zu (%s) differs\n", depot->id, index - 1, name); failures++;
        }
        if (!(flags & 64)) files++;
        total += file_size;
    }
    CHECK(index == depot->nentries && files == depot->files && total == depot->size);
}

static Package *reads_the_real_package(const char *path, const char *dir) {
    Package *package = NULL;
    Err *err = read_package(path, &package);
    if (err || !package) { printf("FAIL: %s\n", words(err)); failures++; return NULL; }
    Buf text = {0};
    // What the Rust program's --list says of it.
    CHECK(package->has_app && package->app == 2440760 && !strcmp(package->app_name, "GRAVHOUNDS"));
    CHECK(!strcmp(package->build, "26772776 (public branch)"));
    uint64_t build = 0;
    CHECK(package_build_id(package, &build) && build == 26772776);
    CHECK(package->ndepots == 3 && package->nwarnings == 0 && package->nrecords == 0);
    struct { uint32_t id; uint64_t manifest; const char *date; uint64_t files, size; const char *human, *name; } want[3] = {
        {2440761, 938643361201895030ull, "2026-11-19", 67, 6635350381ull, "6.2 GiB", NULL},
        {228990, 1829726630299308803ull, "2013-02-18", 158, 102931551, "98.2 MiB", "DirectX Jun 2010 Redist (Shared from App 228980)"},
        {228989, 5753583882400741046ull, "2026-06-30", 5, 25674515, "24.5 MiB", "VC 2022 Redist (Shared from App 228980)"},
    };
    for (int i = 0; i < 3 && package->ndepots == 3; i++) {
        Depot *depot = package->depots[i];
        buf_clear(&text);
        buf_fmt(&text, "%D %H", depot->created, depot->size);
        char expected[100], file[400];
        snprintf(expected, sizeof expected, "%s %s", want[i].date, want[i].human);
        CHECK(depot->id == want[i].id && depot->manifest == want[i].manifest && depot->has_created && !strcmp(text.ptr, expected));
        CHECK(depot->files == want[i].files && depot->size == want[i].size);
        CHECK(want[i].name ? depot->name && !strcmp(depot->name, want[i].name) : !depot->name);
        snprintf(file, sizeof file, "%s/%u_%llu.manifest", dir, depot->id, (unsigned long long)depot->manifest);
        compare_with_raw_manifest(depot, file);
    }
    // The log has the .lua file, but none of its keys.
    buf_clear(&text);
    log_text(&text);
    CHECK(strstr(text.ptr, "  lua| addappid(2440761, 1, \"<key>\") -- Depot 2440761\n"));
    CHECK(strstr(text.ptr, "  lua: build Some(\"26772776 (public branch)\"), keys for depots [228989, 228990, 2440761]\n"));
    CHECK(strstr(text.ptr, "  package: entry \"2440760.lua\", 961 bytes\n"));
    CHECK(strstr(text.ptr, "  manifest: depot 228989, manifest 5753583882400741046, created Some(1782"));
    CHECK(strstr(text.ptr, ", encrypted names false, zipped false\n"));
    CHECK(strstr(text.ptr, "  package: app 2440760, name Some(\"GRAVHOUNDS\")\n"));
    for (int i = 0; i < 3 && package->ndepots == 3; i++) CHECK(!strstr(text.ptr, hex(package->depots[i]->key, 32)));
    buf_free(&text);
    return package;
}

// Fetch one real chunk of the VC redistributable's depot and decode it.
static void decodes_a_chunk_from_the_cdn(Package *package) {
    Depot *depot = NULL;
    for (size_t i = 0; i < package->ndepots; i++) if (package->depots[i]->id == 228989) depot = package->depots[i];
    assert(depot);
    // The largest file, whose chunks are a megabyte each.
    const Entry *entry = NULL;
    for (size_t i = 0; i < depot->nentries; i++)
        if (depot->entries[i].nchunks && (!entry || depot->entries[i].size > entry->size)) entry = &depot->entries[i];
    assert(entry);
    http_init();
    void *http = http_new(10000, 10, 120);
    Buf body = {0}, plain = {0};
    Arena arena = {0};
    Err *err = http_get(http, "https://api.steampowered.com/IContentServerDirectoryService/GetServersForSteamPipe/v1/?cell_id=0&max_servers=20", 10 << 20, &body);
    if (err) { printf("FAIL: server list: %s\n", words(err)); failures++; return; }
    JVal *servers = json_get(json_get(json_parse(body.ptr, body.len, &arena), "response"), "servers");
    int decoded = 0;
    for (size_t i = 0; i < json_len(servers) && decoded < 2; i++) {
        JVal *server = json_at(servers, i);
        const char *host = json_str(json_get(server, "vhost")), *type = json_str(json_get(server, "type"));
        if (!host || !type || (strcmp(type, "CDN") && strcmp(type, "SteamCache"))) continue;
        for (uint32_t c = 0; c < entry->nchunks && c < 2; c++) {
            const Chunk *chunk = &entry->chunks[c];
            char url[400];
            snprintf(url, sizeof url, "https://%s/depot/%u/chunk/%s", host, depot->id, hex(chunk->sha, 20));
            buf_clear(&body);
            err = http_get(http, url, 64 << 20, &body);
            if (err) { printf("  (%s: %s)\n", url, words(err)); break; }
            err = decode_chunk(body.ptr, body.len, depot->key, chunk, &plain);
            if (err) { printf("FAIL: %s: %s\n", url, words(err)); failures++; break; }
            CHECK(plain.len == chunk->size && adler0(plain.ptr, plain.len) == chunk->sum);
            printf("  %s: %zu bytes from the CDN decode to %zu of %s at %llu\n", host, body.len, plain.len, entry->name, (unsigned long long)chunk->offset);
            Buf opened = {0};
            CHECK(!steam_decrypt(body.ptr, body.len, depot->key, &opened));
            printf("    (packed as %.4s)\n", opened.ptr);
            buf_free(&opened);
            // The same bytes with another key, and with one bit wrong, do not.
            uint8_t other[32];
            memcpy(other, depot->key, 32); other[5] ^= 1;
            err = decode_chunk(body.ptr, body.len, other, chunk, &plain);
            CHECK(err != NULL);
            err_free(err);
            body.ptr[body.len / 2] ^= 4;
            err = decode_chunk(body.ptr, body.len, depot->key, chunk, &plain);
            CHECK(err != NULL);
            err_free(err);
            decoded++;
        }
    }
    CHECK(decoded > 0);
    http_free(http);
    buf_free(&body); buf_free(&plain); arena_free(&arena);
}

int main(int argc, char **argv) {
    // depot_test [PACKAGE.zip [net]]: a real package holds depot keys, so the
    // repository carries none, and without one the checks on it are left out.
    crypto_init();
    log_start("test", argc, argv);
    char dir[] = "/tmp/tp-depot-test-XXXXXX", command[1000];
    assert(mkdtemp(dir));
    if (argc > 1) {
        snprintf(command, sizeof command, "unzip -q -o '%s' -d '%s/real'", argv[1], dir);
        assert(system(command) == 0);
        snprintf(command, sizeof command, "%s/real", dir);
    } else {
        printf("depot: no package given, skipping the checks on a real one\n");
    }

    reads_keys_and_names_from_lua();
    finds_the_app_whether_or_not_its_line_has_a_key();
    reads_raw_zipped_and_encrypted_manifests();
    rejects_broken_manifests_and_skips_symlinks();
    decodes_each_chunk_format_and_checks_it();
    zips_that_are_damaged_give_errors();
    damaged_input_is_read_within_its_bounds();
    reads_packages_built_here(dir);
    Package *package = argc > 1 ? reads_the_real_package(argv[1], command) : NULL;
    if (package && argc > 2) decodes_a_chunk_from_the_cdn(package);
    package_release(package);

    snprintf(command, sizeof command, "rm -rf '%s'", dir);
    assert(system(command) == 0);
    printf(failures ? "depot: %d FAILED\n" : "depot: ok\n", failures);
    return failures != 0;
}
