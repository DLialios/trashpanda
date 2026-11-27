// Exercises the download engine (src/download*.asm) against local servers
// standing in for Steam's, with packages built here. The tests are those of
// the Rust program's tests.rs for this module, and a few more.
//
//   download_test          run the tests
//   download_test leaks    also count allocations over many runs
//   download_test scale    also time a package of sixty thousand files
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <zlib.h>
#include <zstd.h>

// Every allocation is counted, to find what is never freed; and with
// TP_TRACE set, remembered with who made it, to say what was not. Built with
// -DPLAIN_MALLOC they are left alone, for a run under a heap checker
// (LD_PRELOAD=libc_malloc_debug.so MALLOC_CHECK_=3).
static long live;
static int tracing;
static struct { void *p; void *who; long when; } *traced;
static long trace_clock;
static pthread_mutex_t trace_lock = PTHREAD_MUTEX_INITIALIZER;
#define TRACED (1 << 22)
extern void *__libc_malloc(size_t), *__libc_calloc(size_t, size_t), *__libc_realloc(void *, size_t);
extern void __libc_free(void *);
static void trace_add(void *p, void *who) {
    if (!tracing || !p) return;
    pthread_mutex_lock(&trace_lock);
    for (size_t i = ((uintptr_t)p >> 4) % TRACED;; i = (i + 1) % TRACED)
        if (!traced[i].p || traced[i].p == (void *)1) { traced[i].p = p; traced[i].who = who; traced[i].when = trace_clock; break; }
    pthread_mutex_unlock(&trace_lock);
}
static void trace_remove(void *p) {
    if (!tracing || !p) return;
    pthread_mutex_lock(&trace_lock);
    for (size_t i = ((uintptr_t)p >> 4) % TRACED; traced[i].p; i = (i + 1) % TRACED)
        if (traced[i].p == p) { traced[i].p = (void *)1; break; }
    pthread_mutex_unlock(&trace_lock);
}
#ifndef PLAIN_MALLOC
void *malloc(size_t n) {
    void *p = __libc_malloc(n);
    if (p) __sync_fetch_and_add(&live, 1);
    trace_add(p, __builtin_return_address(0));
    return p;
}
void *calloc(size_t a, size_t b) {
    void *p = __libc_calloc(a, b);
    if (p) __sync_fetch_and_add(&live, 1);
    trace_add(p, __builtin_return_address(0));
    return p;
}
void *realloc(void *old, size_t n) {
    trace_remove(old);
    void *p = __libc_realloc(old, n);
    if (p && !old) __sync_fetch_and_add(&live, 1);
    trace_add(p, __builtin_return_address(0));
    return p;
}
void free(void *p) {
    if (p) __sync_fetch_and_sub(&live, 1);
    trace_remove(p);
    __libc_free(p);
}
#endif
static void trace_report(long since) {
    if (!tracing) return;
    tracing = 0;
    for (size_t i = 0; i < TRACED; i++) {
        if (traced[i].p <= (void *)1 || traced[i].when < since) continue;
        long count = 0;
        for (size_t j = i; j < TRACED; j++)
            if (traced[j].p > (void *)1 && traced[j].when >= since && traced[j].who == traced[i].who) { count++; if (j != i) traced[j].p = (void *)1; }
        printf("  %ld left, allocated from %p\n", count, traced[i].who);
    }
}

// As the .inc files have them.
typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { void *head, *cur, *end; } Arena;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
typedef struct { uint8_t sha[20]; uint32_t sum; uint64_t offset; uint32_t size, pad; } Chunk;
typedef struct { char *name; uint64_t size; Chunk *chunks; uint32_t nchunks, flags; uint64_t namelen; } Entry;
typedef struct {
    uint32_t id, has_created; uint64_t manifest, created; char *name; uint8_t key[32];
    Entry *entries; uint64_t nentries, files, size;
} Depot;
typedef struct Package {
    uint64_t refs; struct Package *parent; Arena arena; uint32_t has_app, app; char *app_name, *build;
    Depot **depots; uint64_t ndepots; void *records; uint64_t nrecords; char **warnings; uint64_t nwarnings;
} Package;
typedef struct {
    uint64_t refs, total, done, fetched, received, elsewhere; uint32_t local, update, stop, pad;
    char mutex[40]; Buf lines;
} Progress;
typedef struct OnDisk OnDisk;
typedef struct { uint64_t files, bytes, fetched, reused, paused; OnDisk *on_disk; } Summary;
typedef struct { uint32_t has_speed, has_left; double speed, left; } Rates;
typedef struct { Buf samples; } Meter;
typedef struct JVal JVal;

void crypto_init(void);
void http_init(void);
uint32_t adler0(const void *, size_t);
void log_start(const char *, int, char **);
void log_text(Buf *);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);
void arena_free(Arena *);
Err *read_package(const char *, Package **);
void package_release(Package *);
Package *package_select(Package *, const uint32_t *, size_t, int);
Progress *progress_new(void);
void progress_release(Progress *);
char *progress_line(Progress *, size_t);
void describe(Package *, Buf *);
Err *download(Package *, const char *, size_t, char **, size_t, OnDisk *, Progress *, Summary *);
Err *download_check(Package *, const char *, OnDisk *, Progress *, OnDisk **);
void ondisk_release(OnDisk *);
Err *parse_servers(const char *, size_t, Buf *);
void meter_update(Meter *, Progress *, uint64_t, Rates *);
void rates_speed_text(Rates *, char *);
void rates_left_text(Rates *, char *);
JVal *json_parse(const char *, size_t, Arena *);
JVal *json_get(JVal *, const char *);
const char *json_str(JVal *);
size_t json_len(JVal *);
JVal *json_at(JVal *, size_t);
const char *json_key(JVal *, size_t);
extern uint64_t download_retry_delay_ms, download_stall_ms, moved_segment;

#define WINDOW (1u << 20)
#define CHECK(what) do { if (!(what)) { printf("FAILED %s:%d: %s\n", __FILE__, __LINE__, #what); exit(1); } } while (0)
#define CHECK_EQ(got, want) do { long long g_ = (long long)(got), w_ = (long long)(want); \
    if (g_ != w_) { printf("FAILED %s:%d: %s is %lld, not %lld\n", __FILE__, __LINE__, #got, g_, w_); exit(1); } } while (0)

// ---------------------------------------------------------------------------
// Bytes, and Steam's formats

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
static Bytes text(const char *s) { return copy(s, strlen(s)); }
static Bytes repeat(const char *s, int count) {
    Bytes out = {0};
    for (int i = 0; i < count; i++) put(&out, s, strlen(s));
    return out;
}
static Bytes join(Bytes a, Bytes b) { Bytes out = copy(a.p, a.n); put(&out, b.p, b.n); return out; }

// `size` bytes that look random, different for each `seed`.
static Bytes noise(uint64_t seed, size_t size) {
    uint64_t state = seed * 0x9E3779B97F4A7C15ull | 1;
    Bytes out = {malloc(size + 1), size, size + 1};
    for (size_t i = 0; i < size; i++) {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17;
        out.p[i] = (uint8_t)(state >> 32);
    }
    return out;
}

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

// A zip of `count` files, stored.
static Bytes zipped(const char **names, const Bytes *files, int count) {
    Bytes out = {0}, list = {0};
    for (int i = 0; i < count; i++) {
        uint32_t crc = crc32(0, files[i].p, files[i].n), at = out.n;
        size_t name = strlen(names[i]);
        put32(&out, 0x04034b50); put16(&out, 20); put16(&out, 0); put16(&out, 0); put32(&out, 0);
        put32(&out, crc); put32(&out, files[i].n); put32(&out, files[i].n); put16(&out, name); put16(&out, 0);
        put(&out, names[i], name);
        put(&out, files[i].p, files[i].n);
        put32(&list, 0x02014b50); put16(&list, 20); put16(&list, 20); put16(&list, 0); put16(&list, 0); put32(&list, 0);
        put32(&list, crc); put32(&list, files[i].n); put32(&list, files[i].n); put16(&list, name); put16(&list, 0);
        put16(&list, 0); put16(&list, 0); put16(&list, 0); put32(&list, 0); put32(&list, at);
        put(&list, names[i], name);
    }
    uint32_t at = out.n, size = list.n;
    put_all(&out, list);
    put32(&out, 0x06054b50); put16(&out, 0); put16(&out, 0); put16(&out, count); put16(&out, count);
    put32(&out, size); put32(&out, at); put16(&out, 0);
    return out;
}

// A chunk as a content server sends it: packed with zstd, then encrypted.
static Bytes served(const void *data, size_t n) {
    Bytes out = {0};
    uint32_t crc = crc32(0, data, n);
    size_t room = ZSTD_compressBound(n);
    uint8_t *frame = malloc(room);
    size_t len = ZSTD_compress(frame, room, data, n, 1);
    put(&out, "VSZa", 4); put32(&out, crc); put(&out, frame, len); put32(&out, crc); put32(&out, n); put32(&out, 0);
    put(&out, "zsv", 3);
    free(frame);
    Bytes sealed = encrypt(out.p, out.n);
    free(out.p);
    return sealed;
}

static char *hex(const uint8_t *data, size_t n) {
    static char words[8][130];
    static int turn;
    char *out = words[turn++ & 7];
    for (size_t i = 0; i < n; i++) sprintf(out + 2 * i, "%02x", data[i]);
    return out;
}

// ---------------------------------------------------------------------------
// Servers

// What a server answers with, by chunk SHA-1.
typedef struct { char sha[41]; Bytes body; } Answer;
typedef struct { Answer *items; int n; } Answers;

static void answer_add(Answers *answers, const uint8_t *sha, Bytes body) {
    char *name = hex(sha, 20);
    for (int i = 0; i < answers->n; i++)
        if (!strcmp(answers->items[i].sha, name)) { free(body.p); return; }
    answers->items = realloc(answers->items, (answers->n + 1) * sizeof(Answer));
    strcpy(answers->items[answers->n].sha, name);
    answers->items[answers->n++].body = body;
}
static Answer *answer_get(Answers *answers, const char *sha) {
    for (int i = 0; answers && i < answers->n; i++)
        if (!strcmp(answers->items[i].sha, sha)) return &answers->items[i];
    return NULL;
}
static void answer_remove(Answers *answers, const uint8_t *sha) {
    Answer *found = answer_get(answers, hex(sha, 20));
    if (found) { free(found->body.p); *found = answers->items[--answers->n]; }
}
static Answers answers_only(Answers *from, const uint8_t (*shas)[20], int count) {
    Answers out = {0};
    for (int i = 0; i < count; i++) {
        Answer *found = answer_get(from, hex(shas[i], 20));
        CHECK(found);
        answer_add(&out, shas[i], copy(found->body.p, found->body.n));
    }
    return out;
}
static void answers_free(Answers *answers) {
    for (int i = 0; i < answers->n; i++) free(answers->items[i].body.p);
    free(answers->items);
    *answers = (Answers){0};
}

typedef struct {
    int fd;
    char url[64];
    Answers *answers;       // null: 503 for everything
    int silent;             // take every connection and never answer
    int delay_ms;           // wait this long before each answer
    int requests;
    pthread_t thread;
    int held[64], nheld;
} Server;

typedef struct { Server *server; int fd; } Connection;

static void *serve_one(void *arg) {
    Connection *c = arg;
    char request[4096];
    size_t got = 0;
    while (got < sizeof request - 1) {
        ssize_t n = read(c->fd, request + got, sizeof request - 1 - got);
        if (n <= 0) break;
        got += n;
        request[got] = 0;
        if (strstr(request, "\r\n\r\n")) break;
    }
    request[got] = 0;
    char *path = strchr(request, ' ');
    if (path) {
        path++;
        char *end = strchr(path, ' ');
        if (end) *end = 0;
        char *name = strrchr(path, '/');
        name = name ? name + 1 : path;
        Answer *found = answer_get(c->server->answers, name);
        __sync_fetch_and_add(&c->server->requests, 1);
        if (c->server->delay_ms) usleep(c->server->delay_ms * 1000);
        char head[256];
        int n = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n",
                         found ? "200 OK" : "503 Unavailable", found ? found->body.n : 0);
        if (write(c->fd, head, n) == n && found) {
            size_t sent = 0;
            while (sent < found->body.n) {
                ssize_t w = write(c->fd, found->body.p + sent, found->body.n - sent);
                if (w <= 0) break;
                sent += w;
            }
        }
    }
    close(c->fd);
    free(c);
    return NULL;
}

static void *serve_all(void *arg) {
    Server *server = arg;
    for (;;) {
        int fd = accept(server->fd, NULL, NULL);
        if (fd < 0) return NULL;
        if (server->silent) {
            __sync_fetch_and_add(&server->requests, 1);
            if (server->nheld < 64) server->held[server->nheld++] = fd;    // Held open, never answered.
            continue;
        }
        Connection *c = malloc(sizeof *c);
        *c = (Connection){server, fd};
        pthread_t thread;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        CHECK(pthread_create(&thread, &attr, serve_one, c) == 0);
        pthread_attr_destroy(&attr);
    }
}

static Server *serve(Answers *answers) {
    Server *server = calloc(1, sizeof *server);
    server->answers = answers;
    server->fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t len = sizeof addr;
    CHECK(bind(server->fd, (struct sockaddr *)&addr, sizeof addr) == 0 && listen(server->fd, 128) == 0);
    getsockname(server->fd, (struct sockaddr *)&addr, &len);
    snprintf(server->url, sizeof server->url, "http://127.0.0.1:%d", ntohs(addr.sin_port));
    CHECK(pthread_create(&server->thread, NULL, serve_all, server) == 0);
    return server;
}
static Server *serve_silent(void) {
    Server *server = serve(NULL);
    server->silent = 1;
    return server;
}
static void serve_stop(Server *server) {
    shutdown(server->fd, SHUT_RDWR);
    close(server->fd);
    pthread_join(server->thread, NULL);
    for (int i = 0; i < server->nheld; i++) close(server->held[i]);
    usleep(20000);          // Let the threads answering requests end.
    free(server);
}

// ---------------------------------------------------------------------------
// Packages

static char root[256];      // The scratch folder of this run.
static char *path_in(const char *dir, const char *name) {
    static char paths[8][512];
    static int turn;
    char *out = paths[turn++ & 7];
    snprintf(out, 512, "%s/%s", dir, name);
    return out;
}
static char *temp_dir(const char *name) {
    static char dirs[4][400];
    static int turn;
    char *dir = dirs[turn++ & 3], command[600];
    snprintf(dir, 400, "%s/%s", root, name);
    snprintf(command, sizeof command, "rm -rf '%s' && mkdir -p '%s'", dir, dir);
    CHECK(system(command) == 0);
    return dir;
}
static void write_file(const char *path, const void *data, size_t n) {
    FILE *f = fopen(path, "wb");
    CHECK(f);
    CHECK(fwrite(data, 1, n, f) == n);
    fclose(f);
}
static Bytes read_file(const char *path) {
    Bytes out = {0};
    FILE *f = fopen(path, "rb");
    if (!f) return out;
    char block[65536];
    size_t n;
    while ((n = fread(block, 1, sizeof block, f)) > 0) put(&out, block, n);
    fclose(f);
    if (!out.p) out.p = calloc(1, 1);
    return out;
}
static int file_is(const char *path, Bytes want) {
    Bytes got = read_file(path);
    int same = got.p && got.n == want.n && !memcmp(got.p, want.p, want.n);
    free(got.p);
    return same;
}
static int exists(const char *path) { struct stat st; return lstat(path, &st) == 0; }
static int is_dir(const char *path) { struct stat st; return stat(path, &st) == 0 && S_ISDIR(st.st_mode); }
static int mode_of(const char *path) { struct stat st; CHECK(stat(path, &st) == 0); return st.st_mode & 0777; }

// A file of a depot: its name and the parts it is made of, one chunk each.
typedef struct { const char *name; Bytes *parts[8]; uint32_t flags; int folder; } File;

// The manifest's record of a file, adding what a server answers for its
// chunks to `answers`.
static Bytes mapping(Answers *answers, const File *file) {
    Bytes m = {0}, chunks = {0};
    uint64_t offset = 0;
    // Steam sorts chunks by SHA-1, not offset: here they are last first.
    int count = 0;
    while (count < 8 && file->parts[count]) count++;
    Bytes each[8] = {{0}};
    for (int i = 0; i < count; i++) {
        Bytes *part = file->parts[i];
        uint8_t sha[20];
        SHA1(part->p, part->n, sha);
        pb_bytes(&each[i], 1, sha, 20); pb_fixed32(&each[i], 2, adler0(part->p, part->n));
        pb_int(&each[i], 3, offset); pb_int(&each[i], 4, part->n);
        if (answers) answer_add(answers, sha, served(part->p, part->n));
        offset += part->n;
    }
    for (int i = count - 1; i >= 0; i--) { pb_bytes(&chunks, 6, each[i].p, each[i].n); free(each[i].p); }
    pb_bytes(&m, 1, file->name, strlen(file->name)); pb_int(&m, 2, offset); pb_int(&m, 3, file->folder ? 64 : file->flags);
    put_all(&m, chunks);
    return m;
}

static Bytes manifest_of(uint32_t depot, uint64_t id, const Bytes *mappings, int count) {
    Bytes payload = {0}, metadata = {0}, out = {0};
    for (int i = 0; i < count; i++) pb_bytes(&payload, 1, mappings[i].p, mappings[i].n);
    pb_int(&metadata, 1, depot); pb_int(&metadata, 2, id); pb_int(&metadata, 3, 1794069781); pb_int(&metadata, 4, 0);
    put32(&out, 0x71F617D0); put32(&out, payload.n); put_all(&out, payload);
    put32(&out, 0x1F4812BE); put32(&out, metadata.n); put_all(&out, metadata);
    put32(&out, 0x1B81B817); put32(&out, 0);
    put32(&out, 0x32C415AB);
    return out;
}

#define MANIFEST 9876543210123456789ull

// A depot to put in a package.
typedef struct { uint32_t id; uint64_t manifest; const File *files; int nfiles; int no_key; Bytes raw_extra; } DepotSpec;
#define DEPOT(id_, ...) ((DepotSpec){id_, MANIFEST, (const File[]){__VA_ARGS__}, sizeof((const File[]){__VA_ARGS__}) / sizeof(File), 0, {0}})

// A package of those depots, read from a zip made here.
static Package *package_of(Answers *answers, const DepotSpec *depots, int count) {
    Bytes lua = text("-- comment addappid(1, 1, \"not a key\")\naddappid(2862860) -- the app\n");
    const char *names[16];
    char name_text[16][64];
    Bytes files[16];
    CHECK(count < 15);
    for (int d = 0; d < count; d++) {
        Bytes maps[16];
        CHECK(depots[d].nfiles <= 15);
        int n = 0;
        for (int f = 0; f < depots[d].nfiles; f++) maps[n++] = mapping(answers, &depots[d].files[f]);
        if (depots[d].raw_extra.p) maps[n++] = copy(depots[d].raw_extra.p, depots[d].raw_extra.n);
        files[d + 1] = manifest_of(depots[d].id, depots[d].manifest, maps, n);
        for (int f = 0; f < n; f++) free(maps[f].p);
        snprintf(name_text[d + 1], 64, "%u_1.manifest", depots[d].id);
        names[d + 1] = name_text[d + 1];
        if (!depots[d].no_key) {
            char line[256];
            snprintf(line, sizeof line, "addappid(%u, 1, \"%s\") -- Depot %u\nsetManifestid(%u, \"1\", 0)\n",
                     depots[d].id, hex(KEY, 32), depots[d].id, depots[d].id);
            put(&lua, line, strlen(line));
        }
    }
    names[0] = "123.lua";
    files[0] = lua;
    Bytes zip = zipped(names, files, count + 1);
    char *path = path_in(root, "package.zip");
    write_file(path, zip.p, zip.n);
    for (int i = 0; i <= count; i++) free(files[i].p);
    free(zip.p);
    Package *package = NULL;
    Err *err = read_package(path, &package);
    if (err) { printf("package: %s\n", err->msg); exit(1); }
    return package;
}
#define PACKAGE(answers, ...) package_of(answers, (const DepotSpec[]){__VA_ARGS__}, sizeof((const DepotSpec[]){__VA_ARGS__}) / sizeof(DepotSpec))

static Package *only(Package *package, uint32_t id) { return package_select(package, &id, 1, 1); }

// ---------------------------------------------------------------------------
// Running downloads

typedef struct { Summary summary; Progress *progress; Err *err; } Run;

// The words of an error and its causes, freed.
static const char *words(Err *err) {
    static char out[2048];
    out[0] = 0;
    for (Err *e = err; e; e = e->cause) {
        strncat(out, e->msg, sizeof out - strlen(out) - 3);
        if (e->cause) strcat(out, ": ");
    }
    err_free(err);
    return out;
}

static Run run_with(Package *package, const char *out, size_t jobs, Server **servers, int nservers, OnDisk *previous,
                    Progress *progress) {
    Run run = {.progress = progress ? progress : progress_new()};
    char *urls[8];
    for (int i = 0; i < nservers; i++) urls[i] = servers[i]->url;
    run.err = download(package, out, jobs, urls, nservers, previous, run.progress, &run.summary);
    return run;
}
// A download that has to work; its OnDisk is dropped.
static Run run_ok(Package *package, const char *out, size_t jobs, Server **servers, int nservers) {
    Run run = run_with(package, out, jobs, servers, nservers, NULL, NULL);
    if (run.err) { printf("download failed: %s\n", words(run.err)); exit(1); }
    ondisk_release(run.summary.on_disk);
    run.summary.on_disk = NULL;
    return run;
}
static void run_done(Run *run) { progress_release(run->progress); run->progress = NULL; }

static char *last_line(Progress *progress) {
    static char line[1024];
    size_t count = progress->lines.len / 8;
    CHECK(count > 0);
    char *copy = progress_line(progress, count - 1);
    snprintf(line, sizeof line, "%s", copy);
    free(copy);
    return line;
}
static int said(Progress *progress, const char *what) {
    int found = 0;
    for (size_t i = 0; i < progress->lines.len / 8; i++) {
        char *line = progress_line(progress, i);
        found |= strstr(line, what) != NULL;
        free(line);
    }
    return found;
}
// How many files a download said it removed.
static int removed(Progress *progress) {
    int count = 0;
    for (size_t i = 0; i < progress->lines.len / 8; i++) {
        char *line = progress_line(progress, i);
        if (!strncmp(line, "Removed ", 8)) count = atoi(line + 8);
        free(line);
    }
    return count;
}

// The list of installed files in `out` as "id: a, b; id: c".
static const char *listed(const char *out) {
    static char words[2048];
    Arena arena = {0};
    Bytes file = read_file(path_in(out, ".trashpanda-installed.json"));
    CHECK(file.p);
    JVal *depots = json_get(json_parse((char *)file.p, file.n, &arena), "depots");
    // In ID order, as the Rust test has them.
    uint32_t ids[16];
    size_t count = json_len(depots);
    CHECK(count <= 16);
    for (size_t i = 0; i < count; i++) ids[i] = strtoul(json_key(depots, i), NULL, 10);
    for (size_t i = 0; i < count; i++)
        for (size_t j = i + 1; j < count; j++)
            if (ids[j] < ids[i]) { uint32_t t = ids[i]; ids[i] = ids[j]; ids[j] = t; }
    words[0] = 0;
    for (size_t i = 0; i < count; i++) {
        char key[16];
        snprintf(key, sizeof key, "%u", ids[i]);
        JVal *names = json_get(depots, key);
        sprintf(words + strlen(words), "%s%u:", i ? "; " : "", ids[i]);
        for (size_t j = 0; j < json_len(names); j++)
            sprintf(words + strlen(words), "%s %s", j ? "," : "", json_str(json_at(names, j)));
    }
    arena_free(&arena);
    free(file.p);
    return words;
}
#define CHECK_STR(got, want) do { const char *g_ = (got), *w_ = (want); \
    if (strcmp(g_, w_)) { printf("FAILED %s:%d:\n  got  %s\n  want %s\n", __FILE__, __LINE__, g_, w_); exit(1); } } while (0)

// Write the list of installed files as an earlier download would have.
static void save_installed(const char *out, const char *depots_json) {
    char content[2048];
    snprintf(content, sizeof content, "{\n  \"about\": \"x\",\n  \"depots\": %s,\n  \"manifests\": {}\n}\n", depots_json);
    write_file(path_in(out, ".trashpanda-installed.json"), content, strlen(content));
}

// A three-chunk file, as the Rust tests' fixture.
typedef struct { Bytes data, parts[3]; uint8_t shas[3][20]; File file; } Fixture;
static Fixture *fixture(const char *name) {
    Fixture *f = calloc(1, sizeof *f);
    f->parts[0] = repeat("new compression\n", 500);
    f->parts[1] = repeat("older compression\n", 300);
    f->parts[2] = repeat("zip compression\n", 400);
    for (int i = 0; i < 3; i++) {
        SHA1(f->parts[i].p, f->parts[i].n, f->shas[i]);
        put(&f->data, f->parts[i].p, f->parts[i].n);
    }
    f->file = (File){name, {&f->parts[0], &f->parts[1], &f->parts[2]}, 32, 0};
    return f;
}
static void fixture_free(Fixture *f) {
    for (int i = 0; i < 3; i++) free(f->parts[i].p);
    free(f->data.p);
    free(f);
}

// ---------------------------------------------------------------------------
// The tests

static void filters_content_servers(void) {
    const char *json = "{\"response\": {\"servers\": [\n"
        "{\"type\": \"SteamCache\", \"host\": \"restricted.test\", \"https_support\": \"mandatory\", \"allowed_app_ids\": [1]},\n"
        "{\"type\": \"CDN\", \"host\": \"proxy.test\", \"https_support\": \"optional\", \"use_as_proxy\": true},\n"
        "{\"type\": \"CDN\", \"host\": \"plain.test\", \"https_support\": \"unavailable\"},\n"
        "{\"type\": \"SteamCache\", \"host\": \"a.test\", \"vhost\": \"cache.test\", \"https_support\": \"mandatory\"},\n"
        "{\"type\": \"CDN\", \"host\": \"b.test\", \"https_support\": \"optional\", \"allowed_app_ids\": []}]}}";
    Buf urls = {0};
    CHECK(!parse_servers(json, strlen(json), &urls));
    CHECK_EQ(urls.len, 16);
    CHECK_STR(((char **)urls.ptr)[0], "https://cache.test");
    CHECK_STR(((char **)urls.ptr)[1], "https://b.test");
    for (size_t i = 0; i < urls.len / 8; i++) free(((char **)urls.ptr)[i]);
    urls.len = 0;
    // Each server once, eight at most, an empty vhost passed over, and other types left out.
    char many[4096] = "{\"response\":{\"servers\":[";
    for (int i = 0; i < 12; i++)
        sprintf(many + strlen(many), "%s{\"type\":\"CDN\",\"vhost\":\"\",\"host\":\"h%d.test\",\"https_support\":\"optional\"}"
                ",{\"type\":\"OpenCache\",\"host\":\"x%d.test\",\"https_support\":\"optional\"}"
                ",{\"type\":\"CDN\",\"host\":\"h0.test\",\"https_support\":\"mandatory\",\"use_as_proxy\":false}", i ? "," : "", i, i);
    strcat(many, "]}}");
    CHECK(!parse_servers(many, strlen(many), &urls));
    CHECK_EQ(urls.len, 64);
    CHECK_STR(((char **)urls.ptr)[0], "https://h0.test");
    CHECK_STR(((char **)urls.ptr)[7], "https://h7.test");
    for (size_t i = 0; i < urls.len / 8; i++) free(((char **)urls.ptr)[i]);
    urls.len = 0;
    Err *err = parse_servers("{\"response\": {}}", 16, &urls);
    CHECK(err && !strcmp(err->msg, "unexpected server list"));
    err_free(err);
    err = parse_servers("not json", 8, &urls);
    CHECK(err);
    err_free(err);
    CHECK_EQ(urls.len, 0);
    buf_free(&urls);
}

static void meter_reports_network_speed_and_time_left(void) {
    const uint64_t MIB = 1 << 20, SECOND = 1000000000ull, start = 5 * SECOND;
    Progress *progress = progress_new();
    progress->total = 100 * MIB;
    Meter meter = {0};
    Rates rates;
    char speed[40], left[40];
    meter_update(&meter, progress, start, &rates);
    CHECK(!rates.has_speed && !rates.has_left);
    rates_speed_text(&rates, speed); rates_left_text(&rates, left);
    CHECK_STR(speed, "--"); CHECK_STR(left, "--");

    // 40 MiB found on disk and 20 MiB downloaded (10 MiB over the wire) in 2s:
    // the 40 MiB still to go take 4s at the 10 MiB/s download rate.
    progress->done = 60 * MIB; progress->fetched = 20 * MIB; progress->received = 10 * MIB;
    meter_update(&meter, progress, start + 2 * SECOND, &rates);
    rates_speed_text(&rates, speed); rates_left_text(&rates, left);
    CHECK_STR(speed, "5.0 MiB/s"); CHECK_STR(left, "4s");

    // Ten seconds without data: the old samples age out and the estimate is unknown.
    meter_update(&meter, progress, start + 12 * SECOND, &rates);
    rates_speed_text(&rates, speed); rates_left_text(&rates, left);
    CHECK_STR(speed, "0 B/s"); CHECK_STR(left, "--");

    progress->done = 100 * MIB;
    meter_update(&meter, progress, start + 13 * SECOND, &rates);
    CHECK(rates.has_left && rates.left == 0.0);
    rates_left_text(&rates, left);
    CHECK_STR(left, "0s");
    // Times round to the nearest second.
    rates.left = 374.5; rates_left_text(&rates, left); CHECK_STR(left, "6m 15s");
    rates.left = 3725.4; rates_left_text(&rates, left); CHECK_STR(left, "1h 02m");
    buf_free(&meter.samples);
    progress_release(progress);
}

static void downloads_resumes_and_repairs(void) {
    Fixture *f = fixture("folder\\game.bin");
    Answers answers = {0};
    Bytes none = {0}, one = text("x");
    uint8_t ones[20];
    memset(ones, 1, 20);
    // A second depot may list the same folder, but not the same file; and a
    // manifest without a key is skipped.
    Package *package = PACKAGE(&answers,
        DEPOT(123, f->file, {"empty-directory", {0}, 0, 1}, {"empty-file", {0}, 0, 0}),
        {99, MANIFEST, NULL, 0, 1, {0}},
        DEPOT(98, {"empty-directory", {0}, 0, 1}));
    CHECK_EQ(package->nwarnings, 1);
    CHECK_EQ(package->ndepots, 2);
    Buf log = {0};
    log_text(&log);
    CHECK(strstr(log.ptr, "lua| addappid(123, 1, \"<key>\") -- Depot 123"));
    CHECK(!strstr(log.ptr, hex(KEY, 32)));              // The log must not hold depot keys.
    buf_free(&log);
    Buf lines = {0};
    describe(package, &lines);
    CHECK_EQ(lines.len, 24);
    CHECK_STR(((char **)lines.ptr)[0], "App 2862860: the app");
    CHECK_STR(((char **)lines.ptr)[1], "Depot 123 (manifest 9876543210123456789, 2026-11-07): 2 files, 19.3 KiB");
    CHECK_STR(((char **)lines.ptr)[2], "Depot 98 (manifest 9876543210123456789, 2026-11-07): 0 files, 0 B");
    for (int i = 0; i < 3; i++) free(((char **)lines.ptr)[i]);
    buf_free(&lines);

    Server *broken = serve(NULL), *good = serve(&answers);
    Server *servers[] = {broken, good};
    char *out = temp_dir("download");
    char *target = path_in(out, "folder/game.bin");

    Run run = run_ok(package, out, 2, servers, 2);
    CHECK_EQ(run.summary.files, 2); CHECK_EQ(run.summary.fetched, 3); CHECK_EQ(run.summary.reused, 0);
    CHECK(file_is(target, f->data));
    CHECK(is_dir(path_in(out, "empty-directory")));
    CHECK(file_is(path_in(out, "empty-file"), none));
    CHECK(broken->requests > 0);
    CHECK_EQ(mode_of(target), 0755);
    run_done(&run);

    // A complete download is verified from disk without any requests.
    int before = good->requests;
    run = run_ok(package, out, 2, servers, 2);
    CHECK_EQ(run.summary.reused, 3);
    CHECK_EQ(good->requests, before);
    CHECK(strstr(last_line(run.progress), "Nothing to download; all 3 chunks were already on disk."));
    run_done(&run);

    // Damage inside one chunk: only that chunk is fetched again.
    Bytes damaged = copy(f->data.p, f->data.n);
    damaged.p[f->parts[0].n + 10] ^= 1;
    write_file(target, damaged.p, damaged.n);
    free(damaged.p);
    run = run_ok(package, out, 2, servers, 2);
    CHECK_EQ(run.summary.fetched, 1); CHECK_EQ(run.summary.reused, 2);
    CHECK(file_is(target, f->data));
    // Speed counts network bytes; time left counts content that had to be fetched.
    CHECK_EQ(run.progress->done, f->data.n);
    CHECK_EQ(run.progress->fetched, f->parts[1].n);
    CHECK_EQ(run.progress->received, answer_get(&answers, hex(f->shas[1], 20))->body.n);
    CHECK(strstr(last_line(run.progress), "on average; 2 of 3 chunks were already on disk"));
    run_done(&run);

    // An interrupted file keeps its complete chunks; extra bytes are cut off.
    write_file(target, f->data.p, f->parts[0].n + 100);
    run = run_ok(package, out, 2, servers, 2);
    CHECK_EQ(run.summary.fetched, 2);
    CHECK(file_is(target, f->data));
    run_done(&run);
    Bytes longer = join(f->data, text("junk"));
    write_file(target, longer.p, longer.n);
    free(longer.p);
    run = run_ok(package, out, 2, servers, 2);
    CHECK_EQ(run.summary.fetched, 0);
    CHECK(file_is(target, f->data));
    run_done(&run);

    // A file that is the same in both is allowed, but not one that differs.
    Package *same = PACKAGE(&answers,
        DEPOT(123, f->file, {"empty-directory", {0}, 0, 1}, {"empty-file", {0}, 0, 0}),
        DEPOT(98, {"empty-directory", {0}, 0, 1}, {"empty-file", {0}, 0, 0}));
    run = run_ok(same, out, 2, servers, 2);
    CHECK_EQ(run.summary.files, 2);
    run_done(&run);
    Package *clash = PACKAGE(&answers,
        DEPOT(123, f->file, {"empty-directory", {0}, 0, 1}, {"empty-file", {0}, 0, 0}),
        DEPOT(98, {"empty-directory", {0}, 0, 1}, {"empty-file", {&one}, 0, 0}));
    run = run_with(clash, out, 2, servers, 2, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "depots 123 and 98 both contain \"empty-file\""));
    err_free(run.err);
    run_done(&run);
    Package *twice = PACKAGE(&answers, DEPOT(123, {"empty-file", {0}, 0, 0}, {"empty-file", {0}, 0, 0}));
    run = run_with(twice, out, 2, servers, 2, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "depot 123 lists \"empty-file\" twice"));
    err_free(run.err);
    run_done(&run);
    // Leaving one of the two depots out avoids the clash.
    Package *alone = only(clash, 123);
    CHECK_EQ(alone->ndepots, 1);
    run = run_ok(alone, out, 2, servers, 2);
    run_done(&run);
    // No servers at all is an error of its own.
    run = run_with(alone, out, 2, servers, 0, NULL, NULL);
    CHECK(run.err && !strcmp(run.err->msg, "no content servers"));
    err_free(run.err);
    run_done(&run);

    package_release(alone); package_release(twice); package_release(clash); package_release(same);
    package_release(package);
    serve_stop(broken); serve_stop(good);
    answers_free(&answers);
    free(one.p);
    fixture_free(f);
}

static void failed_chunks_are_reported_and_retried_on_the_next_run(void) {
    Fixture *f = fixture("game.bin");
    Answers answers = {0};
    Package *package = PACKAGE(&answers, DEPOT(123, f->file));
    char *out = temp_dir("failures");
    uint8_t keep[2][20];
    memcpy(keep[0], f->shas[0], 20); memcpy(keep[1], f->shas[2], 20);
    Answers partial = answers_only(&answers, keep, 2);
    Server *incomplete = serve(&partial);
    Run run = run_with(package, out, 1, &incomplete, 1, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "1 chunks could not be downloaded"));
    err_free(run.err);
    CHECK_EQ(run.progress->done, 8000 + 6400);
    CHECK(said(run.progress, "Chunk of \"game.bin\" failed: http status: 503"));
    CHECK_EQ(incomplete->requests, 2 + 3);              // Three rounds for the one that is not there.
    run_done(&run);

    // Pausing before anything happens leaves the run unfinished but not failed.
    Server *good = serve(&answers);
    Progress *paused = progress_new();
    paused->stop = 1;
    run = run_with(package, out, 1, &good, 1, NULL, paused);
    CHECK(!run.err && run.summary.paused && run.summary.fetched == 0);
    CHECK(!strncmp(last_line(run.progress), "Paused", 6));
    ondisk_release(run.summary.on_disk);
    run_done(&run);

    run = run_ok(package, out, 1, &good, 1);
    CHECK_EQ(run.summary.fetched, 1); CHECK_EQ(run.summary.reused, 2); CHECK_EQ(run.summary.paused, 0);
    CHECK(file_is(path_in(out, "game.bin"), f->data));
    run_done(&run);

    // Twenty chunks failing ends the run at once.
    Bytes parts[24];
    File files[24];
    for (int i = 0; i < 24; i++) {
        char word[32];
        snprintf(word, sizeof word, "part %d\n", i);
        parts[i] = repeat(word, 100);
        files[i] = (File){strdup(word), {&parts[i]}, 0, 0};
        ((char *)files[i].name)[strlen(word) - 1] = 0;
    }
    DepotSpec spec = {123, MANIFEST, files, 15, 0, {0}};
    Answers unused = {0};
    Package *big = package_of(&unused, &spec, 1);
    Server *broken = serve(NULL);
    download_retry_delay_ms = 1;
    // Fifteen files: all fail, fewer than twenty.
    run = run_with(big, temp_dir("fifteen"), 4, &broken, 1, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "15 chunks could not be downloaded; try again to fetch them"));
    err_free(run.err);
    run_done(&run);
    package_release(big);
    // Twenty-four in two depots: it gives up at twenty.
    DepotSpec two[2] = {{123, MANIFEST, files, 12, 0, {0}}, {124, MANIFEST, files + 12, 12, 0, {0}}};
    big = package_of(&unused, two, 2);
    run = run_with(big, temp_dir("twenty"), 1, &broken, 1, NULL, NULL);
    CHECK(run.err && !strcmp(run.err->msg, "giving up after 20 chunks failed to download"));
    CHECK(run.err->cause && strstr(run.err->cause->msg, "http status: 503"));
    err_free(run.err);
    CHECK(run.progress->stop);
    run_done(&run);
    download_retry_delay_ms = 10;
    package_release(big);
    for (int i = 0; i < 24; i++) { free(parts[i].p); free((char *)files[i].name); }
    answers_free(&unused);

    package_release(package);
    serve_stop(incomplete); serve_stop(good); serve_stop(broken);
    answers_free(&partial); answers_free(&answers);
    fixture_free(f);
}

typedef struct { Package *package; const char *out; Server **servers; int nservers; Progress *progress; Run run; size_t jobs; } Job;
static void *job_run(void *arg) {
    Job *job = arg;
    job->run = run_with(job->package, job->out, job->jobs ? job->jobs : 1, job->servers, job->nservers, NULL, job->progress);
    return NULL;
}
static double seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void a_server_that_never_answers_holds_nothing_up(void) {
    Fixture *f = fixture("game.bin");
    Answers answers = {0};
    Package *package = PACKAGE(&answers, DEPOT(123, f->file));
    char *out = temp_dir("silent");
    Server *silent = serve_silent(), *good = serve(&answers);
    Server *servers[] = {silent, good};

    // The download gives up on it and moves on to the next server.
    double started = seconds();
    Run run = run_ok(package, out, 1, servers, 2);
    CHECK_EQ(run.summary.fetched, 3);
    CHECK_EQ(silent->requests, 1);
    CHECK(seconds() - started < 5);
    run_done(&run);

    // Pausing while a request hangs does not wait minutes for it.
    unlink(path_in(out, "game.bin"));
    Job job = {package, out, &silent, 1, progress_new(), {{0}}, 1};
    pthread_t thread;
    started = seconds();
    pthread_create(&thread, NULL, job_run, &job);
    usleep(100000);
    job.progress->stop = 1;
    pthread_join(thread, NULL);
    CHECK(!job.run.err && job.run.summary.paused && job.run.summary.fetched == 0);
    CHECK(seconds() - started < 5);
    ondisk_release(job.run.summary.on_disk);
    run_done(&job.run);

    package_release(package);
    serve_stop(silent); serve_stop(good);
    answers_free(&answers);
    fixture_free(f);
}

static void pausing_stops_after_the_chunks_in_flight(void) {
    // Sixty chunks from a slow server, four at a time.
    Bytes parts[60];
    File files[10];
    memset(files, 0, sizeof files);
    char names[10][16];
    for (int i = 0; i < 60; i++) {
        char word[32];
        snprintf(word, sizeof word, "chunk %d\n", i);
        parts[i] = repeat(word, 2000);
    }
    for (int i = 0; i < 10; i++) {
        snprintf(names[i], 16, "dir/file%d", i);
        files[i].name = names[i];
        for (int j = 0; j < 6; j++) files[i].parts[j] = &parts[i * 6 + j];
    }
    Answers answers = {0};
    DepotSpec spec = {123, MANIFEST, files, 10, 0, {0}};
    Package *package = package_of(&answers, &spec, 1);
    char *out = temp_dir("pause");
    Server *slow = serve(&answers);
    slow->delay_ms = 30;
    Job job = {package, out, &slow, 1, progress_new(), {{0}}, 4};
    pthread_t thread;
    pthread_create(&thread, NULL, job_run, &job);
    usleep(150000);
    job.progress->stop = 1;
    pthread_join(thread, NULL);
    CHECK(!job.run.err && job.run.summary.paused);
    CHECK(job.run.summary.fetched > 0 && job.run.summary.fetched < 60);
    CHECK(job.run.summary.on_disk);
    CHECK(strstr(last_line(job.progress), "Paused. What is on disk is kept; resuming downloads the rest."));
    // Not complete, so no manifest is recorded yet.
    Bytes list = read_file(path_in(out, ".trashpanda-installed.json"));
    CHECK(list.p && strstr((char *)list.p, "\"manifests\": {}"));
    free(list.p);
    uint64_t first = job.run.summary.fetched;
    // Resuming, with what the paused run found: the rest, and nothing twice.
    slow->delay_ms = 0;
    int before = slow->requests;
    Run run = run_with(package, out, 4, &slow, 1, job.run.summary.on_disk, NULL);
    CHECK(!run.err && !run.summary.paused);
    CHECK_EQ(run.summary.fetched + run.summary.reused, 60);
    CHECK_EQ(run.summary.reused, first);
    CHECK_EQ(slow->requests - before, 60 - first);
    ondisk_release(job.run.summary.on_disk);
    ondisk_release(run.summary.on_disk);
    run_done(&run);
    run_done(&job.run);
    for (int i = 0; i < 10; i++) {
        Bytes whole = {0};
        for (int j = 0; j < 6; j++) put(&whole, parts[i * 6 + j].p, parts[i * 6 + j].n);
        CHECK(file_is(path_in(out, names[i]), whole));
        free(whole.p);
    }
    list = read_file(path_in(out, ".trashpanda-installed.json"));
    CHECK(strstr((char *)list.p, "\"123\": \"9876543210123456789\""));
    free(list.p);
    package_release(package);
    serve_stop(slow);
    answers_free(&answers);
    for (int i = 0; i < 60; i++) free(parts[i].p);
}

static void updates_in_place_and_removes_what_the_new_version_dropped(void) {
    char *out = temp_dir("game-update");
    Bytes a = repeat("aaaa\n", 900), b = repeat("bbbb\n", 700), b2 = repeat("BBBB\n", 700), c = repeat("cccc\n", 500),
          f = repeat("ffff\n", 400), g = repeat("gggg\n", 450);
    Bytes new = repeat("new\n", 200), readme = repeat("read me\n", 50), stale = repeat("old\n", 300), gone = repeat("gone\n", 100);
    Bytes fr = repeat("bonjour\n", 80), voice = repeat("voix\n", 600), subtitles = repeat("sous-titres\n", 90);
    Answers answers = {0};
    DepotSpec game1 = DEPOT(123, {"game.bin", {&a, &b, &c}}, {"shrunk.bin", {&f, &g}}, {"Readme.txt", {&readme}},
                            {"old/stale.bin", {&stale}}, {"gone/away.bin", {&gone}});
    DepotSpec french1 = DEPOT(124, {"lang/fr.txt", {&fr}}, {"lang/fr-voice.bin", {&voice}});
    // The next version changes one chunk, shortens a file, renames one by
    // case, drops two, adds one, and moves fr.txt from the French depot.
    DepotSpec game2 = DEPOT(123, {"game.bin", {&a, &b2, &c}}, {"shrunk.bin", {&f}}, {"readme.txt", {&readme}},
                            {"new.bin", {&new}}, {"lang/fr.txt", {&fr}});
    DepotSpec french2 = DEPOT(124, {"lang/fr-subtitles.txt", {&subtitles}});
    // And then fr.txt moves back.
    DepotSpec game3 = DEPOT(123, {"game.bin", {&a, &b2, &c}}, {"shrunk.bin", {&f}}, {"readme.txt", {&readme}},
                            {"new.bin", {&new}});
    DepotSpec french3 = DEPOT(124, {"lang/fr.txt", {&fr}}, {"lang/fr-subtitles.txt", {&subtitles}});
    Package *first = package_of(&answers, (DepotSpec[]){game1, french1}, 2);
    Package *second_game = package_of(&answers, &game2, 1);
    Package *second = package_of(&answers, (DepotSpec[]){game2, french2}, 2);
    Package *third_french = package_of(&answers, &french3, 1);
    Package *third_game = package_of(&answers, &game3, 1);
    Server *server = serve(&answers);

    // The player's own files, before and after the first download.
    CHECK(mkdir(path_in(out, "saves"), 0777) == 0);
    write_file(path_in(out, "saves/slot1.sav"), "mine", 4);
    Run run = run_ok(first, out, 2, &server, 1);
    CHECK_EQ(run.summary.fetched, 10); CHECK_EQ(run.summary.reused, 0); CHECK_EQ(removed(run.progress), 0);
    CHECK(!run.progress->update);
    run_done(&run);
    write_file(path_in(out, "old/notes.txt"), "mine too", 8);
    CHECK_STR(listed(out), "123: Readme.txt, game.bin, gone/away.bin, old/stale.bin, shrunk.bin; 124: lang/fr-voice.bin, lang/fr.txt");

    // The new game depot alone, the French one left unticked: only the
    // changed and new chunks are fetched, and what it dropped is removed.
    run = run_ok(second_game, out, 2, &server, 1);
    CHECK_EQ(run.summary.fetched, 3); CHECK_EQ(run.summary.reused, 4); CHECK_EQ(removed(run.progress), 3);
    run_done(&run);
    Bytes game = join(a, b2);
    put(&game, c.p, c.n);
    CHECK(file_is(path_in(out, "game.bin"), game) && file_is(path_in(out, "shrunk.bin"), f) && file_is(path_in(out, "new.bin"), new));
    CHECK(file_is(path_in(out, "readme.txt"), readme));
    CHECK(!exists(path_in(out, "Readme.txt")) && !exists(path_in(out, "old/stale.bin")) && !exists(path_in(out, "gone")));
    Bytes mine = text("mine"), mine_too = text("mine too");
    CHECK(file_is(path_in(out, "old/notes.txt"), mine_too) && file_is(path_in(out, "saves/slot1.sav"), mine));
    CHECK(file_is(path_in(out, "lang/fr-voice.bin"), voice));       // A depot not downloaded keeps its files.
    const char *game2_files = "123: game.bin, lang/fr.txt, new.bin, readme.txt, shrunk.bin; ";
    CHECK(!strncmp(listed(out), game2_files, strlen(game2_files)));

    // Both: the French depot's dropped file goes, but not the one it gave the game.
    run = run_ok(second, out, 2, &server, 1);
    CHECK_EQ(run.summary.fetched, 1); CHECK_EQ(removed(run.progress), 1);
    run_done(&run);
    CHECK(!exists(path_in(out, "lang/fr-voice.bin")));
    CHECK(file_is(path_in(out, "lang/fr.txt"), fr) && file_is(path_in(out, "lang/fr-subtitles.txt"), subtitles));
    CHECK_STR(listed(out), "123: game.bin, lang/fr.txt, new.bin, readme.txt, shrunk.bin; 124: lang/fr-subtitles.txt");

    // Each depot alone: the French one takes fr.txt back, so the game
    // dropping it must leave it, as the French depot is not downloaded then.
    run = run_ok(third_french, out, 2, &server, 1);
    CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 2); CHECK_EQ(removed(run.progress), 0);
    run_done(&run);
    run = run_ok(third_game, out, 2, &server, 1);
    CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 6); CHECK_EQ(removed(run.progress), 0);
    run_done(&run);
    CHECK(file_is(path_in(out, "lang/fr.txt"), fr));

    package_release(first); package_release(second_game); package_release(second);
    package_release(third_french); package_release(third_game);
    serve_stop(server);
    answers_free(&answers);
    Bytes *all[] = {&a, &b, &b2, &c, &f, &g, &new, &readme, &stale, &gone, &fr, &voice, &subtitles, &game, &mine, &mine_too};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) free(all[i]->p);
}

static void an_update_copies_what_only_moved_instead_of_downloading_it(void) {
    char *out = temp_dir("moved");
    Bytes a = noise(1, WINDOW), b = noise(2, WINDOW), c = noise(3, WINDOW), d = noise(4, WINDOW), e = noise(5, WINDOW),
          f = noise(6, WINDOW), g = noise(7, WINDOW), added = noise(8, WINDOW);
    Bytes start = noise(9, 1000), end = noise(10, 500), new_end = noise(11, 600);
    File old[] = {{"pushed.pak", {&a, &b, &c}}, {"swapped.pak", {&d, &e}}, {"old-name.pak", {&f, &g, &end}}, {"same.pak", {&a}}};
    // The new version puts 1000 bytes at the start of one file, which pushes
    // its content up; swaps the two chunks of another; renames a third, with
    // a new end; and has two chunks a second time, in a new file: one that
    // the old version has and one that it does not.
    File new[] = {{"pushed.pak", {&start, &a, &b, &c, &added}}, {"swapped.pak", {&e, &d}},
                  {"new-name.pak", {&f, &g, &new_end}}, {"same.pak", {&a}}, {"twice.pak", {&b, &added}}};
    Answers all = {0};
    DepotSpec spec = {123, MANIFEST, new, 5, 0, {0}};
    Package *package = package_of(&all, &spec, 1);
    // The server has only what the old version does not.
    uint8_t fresh[3][20];
    SHA1(start.p, start.n, fresh[0]); SHA1(added.p, added.n, fresh[1]); SHA1(new_end.p, new_end.n, fresh[2]);
    Answers answers = answers_only(&all, fresh, 3);
    Server *server = serve(&answers);
    Bytes swapped = join(d, e);

    // Once as the window does it, with a check before the download, and once without.
    OnDisk *last = NULL;
    for (int checked = 1; checked >= 0; checked--) {
        // The old version, as an earlier download left it, and a file of the player's.
        out = temp_dir("moved");
        for (int i = 0; i < 4; i++) {
            Bytes whole = {0};
            for (int j = 0; old[i].parts[j]; j++) put(&whole, old[i].parts[j]->p, old[i].parts[j]->n);
            write_file(path_in(out, old[i].name), whole.p, whole.n);
            free(whole.p);
        }
        save_installed(out, "{\"123\": [\"pushed.pak\", \"swapped.pak\", \"old-name.pak\", \"same.pak\"]}");
        write_file(path_in(out, "save.dat"), "mine", 4);

        // A check finds what is in place and what is elsewhere, and changes nothing.
        OnDisk *previous = NULL;
        if (checked) {
            Progress *progress = progress_new();
            Err *err = download_check(package, out, NULL, progress, &previous);
            CHECK(!err && previous);
            CHECK_EQ(progress->done, 1 << 20); CHECK_EQ(progress->elsewhere, 8 << 20);
            CHECK(progress->update);
            CHECK(file_is(path_in(out, "swapped.pak"), swapped));
            CHECK(exists(path_in(out, "old-name.pak")) && !exists(path_in(out, "new-name.pak")));
            progress_release(progress);
        }

        // The download copies those eight chunks and fetches the three new
        // ones, the one that goes to two places only once.
        Run run = run_with(package, out, 2, &server, 1, previous, NULL);
        CHECK(!run.err);
        CHECK_EQ(run.summary.fetched, 4); CHECK_EQ(run.summary.reused, 9); CHECK_EQ(removed(run.progress), 1);
        CHECK_EQ(run.progress->fetched, (2 << 20) + 1000 + 600);
        CHECK(said(run.progress, "Another 8.0 MiB is in the folder"));
        // Having been checked, the folder is not searched a second time.
        CHECK_EQ(said(run.progress, "Looking through"), !checked);
        for (int i = 0; i < 5; i++) {
            Bytes whole = {0};
            for (int j = 0; new[i].parts[j]; j++) put(&whole, new[i].parts[j]->p, new[i].parts[j]->n);
            CHECK(file_is(path_in(out, new[i].name), whole));
            free(whole.p);
        }
        CHECK(!exists(path_in(out, "old-name.pak")));
        Bytes mine = text("mine");
        CHECK(file_is(path_in(out, "save.dat"), mine));
        free(mine.p);
        CHECK_EQ(run.progress->done, run.summary.bytes); CHECK_EQ(run.progress->elsewhere, 0);
        ondisk_release(previous);
        ondisk_release(last);
        last = run.summary.on_disk;
        run_done(&run);
    }
    CHECK_EQ(server->requests, 6);

    // Run again, there is nothing to do.
    Run run = run_with(package, out, 2, &server, 1, last, NULL);
    CHECK(!run.err);
    CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 13);
    CHECK_EQ(server->requests, 6);
    ondisk_release(run.summary.on_disk);
    ondisk_release(last);
    run_done(&run);

    package_release(package);
    serve_stop(server);
    answers_free(&answers); answers_free(&all);
    Bytes *bytes[] = {&a, &b, &c, &d, &e, &f, &g, &added, &start, &end, &new_end, &swapped};
    for (size_t i = 0; i < sizeof bytes / sizeof *bytes; i++) free(bytes[i]->p);
}

static void refuses_to_write_through_symlinks(void) {
    Fixture *f = fixture("link/game.bin");
    char *temp = temp_dir("symlink");
    char outside[512], output[512], link[512];
    snprintf(outside, sizeof outside, "%s/outside", temp);
    snprintf(output, sizeof output, "%s/out", temp);
    snprintf(link, sizeof link, "%s/link", output);
    CHECK(mkdir(outside, 0777) == 0 && mkdir(output, 0777) == 0 && symlink(outside, link) == 0);
    Answers answers = {0};
    Package *package = PACKAGE(&answers, DEPOT(123, f->file));
    Server *server = serve(&answers);
    Run run = run_with(package, output, 1, &server, 1, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "symbolic link"));
    err_free(run.err);
    run_done(&run);
    CHECK(!exists(path_in(outside, "game.bin")));
    CHECK_EQ(server->requests, 0);
    // A check refuses it too.
    Progress *progress = progress_new();
    OnDisk *on_disk = NULL;
    Err *err = download_check(package, output, NULL, progress, &on_disk);
    CHECK(err && strstr(err->msg, "symbolic link") && !on_disk);
    err_free(err);
    progress_release(progress);
    package_release(package);
    serve_stop(server);
    answers_free(&answers);
    fixture_free(f);
}

static void checks_what_is_already_downloaded_and_reuses_the_result(void) {
    Fixture *f = fixture("game.bin");
    char *out = temp_dir("check");
    Answers answers = {0};
    Package *package = PACKAGE(&answers, DEPOT(123, f->file));
    Package *other = PACKAGE(NULL, DEPOT(99, f->file));
    char *target = path_in(out, "game.bin");
    uint64_t first = f->parts[0].n;
    Progress *progress;
    OnDisk *on_disk, *next;
#define CHECKED(package_, previous, result, want) do { \
        progress = progress_new(); \
        Err *err_ = download_check(package_, out, previous, progress, result); \
        CHECK(!err_ && *(result)); \
        CHECK_EQ(progress->total, f->data.n); CHECK_EQ(progress->done, want); \
        progress_release(progress); } while (0)

    // Nothing downloaded yet, and checking creates nothing.
    CHECKED(package, NULL, &on_disk, 0);
    ondisk_release(on_disk);
    CHECK(!exists(target) && !exists(path_in(out, ".trashpanda-installed.json")));

    // An interrupted download: the first chunk and part of the second.
    write_file(target, f->data.p, first + 100);
    CHECKED(package, NULL, &on_disk, first);

    // A file that looks unchanged (same length and time) is not read again,
    // so damage hidden that way goes unnoticed until a fresh check.
    struct stat st;
    CHECK(stat(target, &st) == 0);
    int fd = open(target, O_WRONLY);
    CHECK(pwrite(fd, "!", 1, 10) == 1);
    struct timespec times[2] = {st.st_atim, st.st_mtim};
    CHECK(futimens(fd, times) == 0);
    CHECKED(package, on_disk, &next, first);
    ondisk_release(next);
    CHECKED(package, NULL, &next, 0);
    ondisk_release(next);
    // A record is only trusted for the depot it was made for: another depot
    // may have a different file at the same path.
    CHECKED(other, on_disk, &next, 0);
    ondisk_release(next);
    // A changed file is read again.
    CHECK(pwrite(fd, f->data.p + 10, 1, 10) == 1);
    times[1].tv_sec += 1;
    CHECK(futimens(fd, times) == 0);
    close(fd);
    CHECKED(package, on_disk, &next, first);
    ondisk_release(on_disk);
    on_disk = next;

    // A check that is stopped has no result.
    progress = progress_new();
    progress->stop = 1;
    CHECK(!download_check(package, out, NULL, progress, &next) && !next);
    progress_release(progress);

    // The download takes over the check, and leaves a record of its own.
    Server *server = serve(&answers);
    Run run = run_with(package, out, 1, &server, 1, on_disk, NULL);
    CHECK(!run.err);
    CHECK_EQ(run.summary.fetched, 2); CHECK_EQ(run.summary.reused, 1);
    CHECK(file_is(target, f->data));
    CHECKED(package, run.summary.on_disk, &next, f->data.n);
    ondisk_release(next);
    ondisk_release(run.summary.on_disk);
    ondisk_release(on_disk);
    run_done(&run);
    // A file that cannot be read is an error, with its name.
    CHECK(chmod(target, 0) == 0);
    if (getuid() != 0) {
        progress = progress_new();
        Err *err = download_check(package, out, NULL, progress, &next);
        CHECK(err && strstr(err->msg, "could not read ") && strstr(err->msg, "game.bin") && err->cause && err->cause->code == EACCES);
        err_free(err);
        progress_release(progress);
    }
    chmod(target, 0644);
    package_release(package); package_release(other);
    serve_stop(server);
    answers_free(&answers);
    fixture_free(f);
}

static void every_file_is_made_executable_as_steam_makes_it(void) {
    char *out = temp_dir("modes");
    Bytes program = text("a program"), data = text("its data");
    Answers answers = {0};
    // Neither file is marked executable in the manifest, as is usual.
    File files[] = {{"game.x86_64", {&program}}, {"data/game.pak", {&data}}};
    DepotSpec spec = {123, MANIFEST, files, 2, 0, {0}};
    Package *package = package_of(&answers, &spec, 1);
    Server *server = serve(&answers);
    Run run = run_ok(package, out, 1, &server, 1);
    run_done(&run);
    CHECK_EQ(mode_of(path_in(out, "game.x86_64")), 0755); CHECK_EQ(mode_of(path_in(out, "data/game.pak")), 0755);
    // Running again, as a resume or an update does, takes no execute bit away.
    CHECK(chmod(path_in(out, "game.x86_64"), 0644) == 0);
    run = run_ok(package, out, 1, &server, 1);
    run_done(&run);
    CHECK_EQ(mode_of(path_in(out, "game.x86_64")), 0755);
    spec.manifest++;
    Package *newer = package_of(&answers, &spec, 1);
    run = run_ok(newer, out, 1, &server, 1);
    CHECK(run.progress->update);
    run_done(&run);
    CHECK_EQ(mode_of(path_in(out, "game.x86_64")), 0755); CHECK_EQ(mode_of(path_in(out, "data/game.pak")), 0755);
    package_release(package); package_release(newer);
    serve_stop(server);
    answers_free(&answers);
    free(program.p); free(data.p);
}

static void ticking_a_depot_again_still_copies_what_it_has_elsewhere(void) {
    Bytes base = noise(21, WINDOW), dlc = noise(22, WINDOW), moved_in = noise(23, WINDOW);
    // The DLC's new file takes a chunk from its own old file and one from
    // the base game's.
    Answers unused = {0}, nothing = {0};
    Package *both = PACKAGE(&unused, DEPOT(123, {"new-base.pak", {&base}}), DEPOT(124, {"new-dlc.pak", {&dlc, &moved_in}}));
    Package *base_only = only(both, 123), *dlc_only = only(both, 124);
    Server *server = serve(&nothing);       // Everything is on disk.
    Package *sequences[4][4] = {{both, base_only, both}, {base_only, both}, {dlc_only, base_only, both}, {both, dlc_only, both}};
    Bytes old_base = join(base, moved_in), new_dlc = join(dlc, moved_in);
    for (int s = 0; s < 4; s++) {
        char *out = temp_dir("ticked-again");
        write_file(path_in(out, "old-base.pak"), old_base.p, old_base.n);
        write_file(path_in(out, "old-dlc.pak"), dlc.p, dlc.n);
        save_installed(out, "{\"123\": [\"old-base.pak\"], \"124\": [\"old-dlc.pak\"]}");
        // Each check starts from the one before, as the window's do.
        OnDisk *previous = NULL;
        uint64_t elsewhere = 0;
        for (int i = 0; sequences[s][i]; i++) {
            Progress *progress = progress_new();
            OnDisk *next = NULL;
            CHECK(!download_check(sequences[s][i], out, previous, progress, &next) && next);
            ondisk_release(previous);
            previous = next;
            elsewhere = progress->elsewhere;
            progress_release(progress);
        }
        Progress *fresh = progress_new();
        OnDisk *fresh_disk = NULL;
        CHECK(!download_check(both, out, NULL, fresh, &fresh_disk));
        ondisk_release(fresh_disk);
        CHECK_EQ(fresh->elsewhere, 3 * WINDOW);
        CHECK_EQ(elsewhere, fresh->elsewhere);
        progress_release(fresh);
        Run run = run_with(both, out, 1, &server, 1, previous, NULL);
        CHECK(!run.err);
        CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 3);
        CHECK(file_is(path_in(out, "new-dlc.pak"), new_dlc));
        CHECK(file_is(path_in(out, "new-base.pak"), base));
        ondisk_release(run.summary.on_disk);
        ondisk_release(previous);
        run_done(&run);
    }
    CHECK_EQ(server->requests, 0);
    package_release(base_only); package_release(dlc_only); package_release(both);
    serve_stop(server);
    answers_free(&unused);
    free(base.p); free(dlc.p); free(moved_in.p); free(old_base.p); free(new_dlc.p);
}

static void depots_may_share_a_file_that_is_the_same_in_each(void) {
    char *out = temp_dir("shared-file");
    Bytes cfg = text("dxsupport"), other = text("another dxsupport"), content_data = text("content"), program = text("program");
    Answers answers = {0};
    // As Team Fortress 2's content depot and its Linux programs' depot do.
    DepotSpec content = DEPOT(440, {"bin/dxsupport.cfg", {&cfg}}, {"tf/game.vpk", {&content_data}});
    DepotSpec linux_ = DEPOT(232253, {"bin/dxsupport.cfg", {&cfg}}, {"hl2_linux", {&program}});
    DepotSpec clash = DEPOT(441, {"bin/dxsupport.cfg", {&other}});
    DepotSpec content2 = DEPOT(440, {"tf/game.vpk", {&content_data}});
    DepotSpec linux2 = DEPOT(232253, {"hl2_linux", {&program}});
    content2.manifest++; linux2.manifest++;
    Server *server = serve(&answers);

    Package *package = package_of(&answers, (DepotSpec[]){content, linux_}, 2);
    Run run = run_ok(package, out, 1, &server, 1);
    CHECK_EQ(run.summary.files, 3); CHECK_EQ(run.summary.fetched, 3);  // The shared file is one file, fetched once.
    run_done(&run);
    package_release(package);
    CHECK(file_is(path_in(out, "bin/dxsupport.cfg"), cfg));
    CHECK_STR(listed(out), "440: bin/dxsupport.cfg, tf/game.vpk; 232253: bin/dxsupport.cfg, hl2_linux");
    package = package_of(&answers, (DepotSpec[]){content, clash}, 2);
    run = run_with(package, out, 1, &server, 1, NULL, NULL);
    CHECK(run.err && strstr(run.err->msg, "depots 440 and 441 both contain \"bin/dxsupport.cfg\""));
    err_free(run.err);
    run_done(&run);
    package_release(package);

    // The file stays while a depot that has it is in the folder, whether or
    // not that depot is downloaded too, and goes once none has it.
    package = package_of(&answers, &content2, 1);
    run = run_ok(package, out, 1, &server, 1);
    run_done(&run);
    package_release(package);
    CHECK(file_is(path_in(out, "bin/dxsupport.cfg"), cfg));
    package = package_of(&answers, (DepotSpec[]){content2, linux_}, 2);
    run = run_ok(package, out, 1, &server, 1);
    run_done(&run);
    package_release(package);
    CHECK(file_is(path_in(out, "bin/dxsupport.cfg"), cfg));
    package = package_of(&answers, &linux2, 1);
    run = run_ok(package, out, 1, &server, 1);
    run_done(&run);
    package_release(package);
    CHECK(!exists(path_in(out, "bin")));
    CHECK_STR(listed(out), "440: tf/game.vpk; 232253: hl2_linux");
    serve_stop(server);
    answers_free(&answers);
    free(cfg.p); free(other.p); free(content_data.p); free(program.p);
}

// A chunk the package has in several places is fetched once and written to
// each, and files cut short or grown are put right.
static void one_fetch_fills_every_place_a_chunk_goes(void) {
    char *out = temp_dir("twins");
    Bytes x = repeat("xxxx\n", 3000), y = repeat("yyyy\n", 2000), z = repeat("zz\n", 100);
    Answers answers = {0};
    File files[] = {{"a/one.bin", {&x, &y, &x}}, {"a/two.bin", {&y, &z}}, {"b/three.bin", {&x}}, {"b/c/four.bin", {&z, &z, &z}}};
    DepotSpec spec = {123, MANIFEST, files, 4, 0, {0}};
    Package *package = package_of(&answers, &spec, 1);
    Server *server = serve(&answers);
    Run run = run_ok(package, out, 3, &server, 1);
    CHECK_EQ(run.summary.fetched, 9); CHECK_EQ(run.summary.reused, 0);
    CHECK_EQ(server->requests, 3);
    CHECK_EQ(run.progress->fetched, run.summary.bytes); CHECK_EQ(run.progress->done, run.summary.bytes);
    run_done(&run);
    Bytes one = join(x, y);
    put(&one, x.p, x.n);
    CHECK(file_is(path_in(out, "a/one.bin"), one) && file_is(path_in(out, "b/three.bin"), x));
    // Lose one place of each: the chunk is copied from another place, not fetched.
    unlink(path_in(out, "b/three.bin"));
    CHECK(truncate(path_in(out, "b/c/four.bin"), z.n) == 0);
    run = run_ok(package, out, 3, &server, 1);
    CHECK_EQ(server->requests, 3);
    CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 9);
    CHECK(said(run.progress, "is in the folder, but not where this version has it"));
    run_done(&run);
    Bytes four = join(z, z);
    put(&four, z.p, z.n);
    CHECK(file_is(path_in(out, "b/c/four.bin"), four));
    free(four.p);
    CHECK(file_is(path_in(out, "b/three.bin"), x));
    package_release(package);
    serve_stop(server);
    answers_free(&answers);
    free(x.p); free(y.p); free(z.p); free(one.p);
}

// How many lines the session log holds: each is an allocation that stays.
static long log_lines(void) {
    Buf log = {0};
    log_text(&log);
    long count = 0;
    for (size_t i = 0; i < log.len; i++) count += log.ptr[i] == '\n';
    buf_free(&log);
    return count;
}

// Many runs of everything a download does must leave nothing allocated,
// but the lines they add to the session log.
static void nothing_is_left_allocated(void) {
    Bytes a = noise(31, WINDOW), b = noise(32, WINDOW), c = noise(33, 5000), d = noise(34, 700);
    File v1[] = {{"one.pak", {&a, &b}}, {"dir/two.bin", {&c}}, {"gone.bin", {&d}}};
    File v2[] = {{"one.pak", {&c, &b, &a}}, {"dir/two.bin", {&c}}, {"new.bin", {&d, &a}}};
    Answers answers = {0};
    DepotSpec spec1 = {123, MANIFEST, v1, 3, 0, {0}}, spec2 = {123, MANIFEST + 1, v2, 3, 0, {0}};
    Package *first = package_of(&answers, &spec1, 1), *second = package_of(&answers, &spec2, 1);
    Server *server = serve(&answers), *broken = serve(NULL);
    Server *servers[] = {broken, server};
    Bytes one = join(c, b), new_bin = join(d, a);
    put(&one, a.p, a.n);
    long before = 0;
    for (int round = 0; round < 24; round++) {
        if (round == 4) { before = live - log_lines(); trace_clock = 1; }
        char *out = temp_dir("leaks");
        Run run = run_ok(first, out, 3, servers, 2);
        run_done(&run);
        Progress *progress = progress_new();
        OnDisk *on_disk = NULL, *again = NULL;
        CHECK(!download_check(second, out, NULL, progress, &on_disk) && on_disk);
        progress_release(progress);
        progress = progress_new();
        CHECK(!download_check(second, out, on_disk, progress, &again) && again);
        progress_release(progress);
        ondisk_release(on_disk);
        run = run_with(second, out, 3, servers, 2, again, NULL);
        CHECK(!run.err);
        CHECK_EQ(run.summary.fetched, 1);       // All but the small chunk of the file it dropped is on disk.
        CHECK(file_is(path_in(out, "one.pak"), one) && file_is(path_in(out, "new.bin"), new_bin));
        CHECK(!exists(path_in(out, "gone.bin")));
        ondisk_release(again);
        ondisk_release(run.summary.on_disk);
        run_done(&run);
        // And the ways it can fail.
        run = run_with(first, out, 2, &broken, 1, NULL, NULL);
        CHECK(run.err);
        err_free(run.err);
        run_done(&run);
        progress = progress_new();
        progress->stop = 1;
        run = run_with(first, out, 2, servers, 2, NULL, progress);
        CHECK(!run.err && run.summary.paused);
        ondisk_release(run.summary.on_disk);
        run_done(&run);
    }
    usleep(50000);
    long after = live - log_lines();
    trace_report(1);
    if (after - before > 8) { printf("FAILED: %ld allocations are left from 20 rounds\n", after - before); exit(1); }
    printf("leaks: %ld allocations more after 20 rounds\n", after - before);
    package_release(first); package_release(second);
    serve_stop(server); serve_stop(broken);
    answers_free(&answers);
    free(a.p); free(b.p); free(c.p); free(d.p); free(one.p); free(new_bin.p);
}

// Sixty thousand files of four chunks each, most of them the same few
// chunks over and over: nothing a download does may take time that grows
// with the square of the files or the chunks.
static void scales_to_many_files(void) {
    enum { FILES = 60000, KINDS = 5 };
    Bytes kinds[KINDS], payload = {0}, lua = text("addappid(7)\n"), metadata = {0}, manifest = {0};
    Answers answers = {0};
    Bytes each[KINDS];
    uint8_t shas[KINDS][20];
    for (int k = 0; k < KINDS; k++) {
        char word[32];
        snprintf(word, sizeof word, "kind %d\n", k);
        kinds[k] = repeat(word, 40 + k);
        SHA1(kinds[k].p, kinds[k].n, shas[k]);
        answer_add(&answers, shas[k], served(kinds[k].p, kinds[k].n));
    }
    for (int i = 0; i < FILES; i++) {
        Bytes m = {0};
        char name[64];
        snprintf(name, sizeof name, "d%03d/e%02d/file%05d.bin", i % 300, i % 7, i);
        uint64_t offset = 0;
        Bytes chunks = {0};
        for (int j = 0; j < 4; j++) {
            int k = (i + j) % KINDS;
            Bytes c = {0};
            pb_bytes(&c, 1, shas[k], 20); pb_fixed32(&c, 2, adler0(kinds[k].p, kinds[k].n));
            pb_int(&c, 3, offset); pb_int(&c, 4, kinds[k].n);
            pb_bytes(&chunks, 6, c.p, c.n);
            free(c.p);
            offset += kinds[k].n;
        }
        pb_bytes(&m, 1, name, strlen(name)); pb_int(&m, 2, offset); pb_int(&m, 3, 0);
        put_all(&m, chunks);
        pb_bytes(&payload, 1, m.p, m.n);
        free(m.p);
    }
    (void)each;
    pb_int(&metadata, 1, 123); pb_int(&metadata, 2, 5); pb_int(&metadata, 4, 0);
    put32(&manifest, 0x71F617D0); put32(&manifest, payload.n); put_all(&manifest, payload);
    put32(&manifest, 0x1F4812BE); put32(&manifest, metadata.n); put_all(&manifest, metadata);
    put32(&manifest, 0x32C415AB);
    char line[256];
    snprintf(line, sizeof line, "addappid(123, 1, \"%s\")\n", hex(KEY, 32));
    put(&lua, line, strlen(line));
    const char *names[] = {"7.lua", "123_5.manifest"};
    Bytes files[] = {lua, manifest};
    Bytes zip = zipped(names, files, 2);
    write_file(path_in(root, "package.zip"), zip.p, zip.n);
    Package *package = NULL;
    double t0 = seconds();
    CHECK(!read_package(path_in(root, "package.zip"), &package));
    double read = seconds() - t0;
    char *out = temp_dir("scale");
    Server *server = serve(&answers);
    t0 = seconds();
    Run run = run_ok(package, out, 16, &server, 1);
    double first = seconds() - t0;
    CHECK_EQ(run.summary.files, FILES); CHECK_EQ(run.summary.fetched, 4 * FILES); CHECK_EQ(server->requests, KINDS);
    run_done(&run);
    t0 = seconds();
    run = run_ok(package, out, 16, &server, 1);
    double second = seconds() - t0;
    CHECK_EQ(run.summary.reused, 4 * FILES); CHECK_EQ(server->requests, KINDS);
    run_done(&run);
    // Lose a third of the files: their chunks are still in the others.
    char command[600];
    snprintf(command, sizeof command, "rm -rf '%s'/d0*", out);
    CHECK(system(command) == 0);
    t0 = seconds();
    run = run_ok(package, out, 16, &server, 1);
    double third = seconds() - t0;
    CHECK_EQ(run.summary.fetched, 0); CHECK_EQ(run.summary.reused, 4 * FILES); CHECK_EQ(server->requests, KINDS);
    CHECK(said(run.progress, "is in the folder, but not where this version has it"));
    run_done(&run);
    Progress *progress = progress_new();
    OnDisk *on_disk = NULL;
    t0 = seconds();
    CHECK(!download_check(package, out, NULL, progress, &on_disk) && on_disk);
    double check = seconds() - t0;
    CHECK_EQ(progress->done, progress->total);
    ondisk_release(on_disk);
    progress_release(progress);
    printf("scale: %d files read in %.2fs; downloaded in %.2fs, checked again in %.2fs, a third copied back in %.2fs, check %.2fs\n",
           FILES, read, first, second, third, check);
    CHECK(read < 20 && first < 60 && second < 60 && third < 60 && check < 60);
    package_release(package);
    serve_stop(server);
    answers_free(&answers);
    for (int k = 0; k < KINDS; k++) free(kinds[k].p);
    free(lua.p); free(manifest.p); free(zip.p);
}

int main(int argc, char **argv) {
    if (getenv("TP_TRACE")) {
        traced = __libc_calloc(TRACED, sizeof *traced);
        tracing = 1;
    }
    crypto_init();
    http_init();
    log_start("test", argc, argv);
    download_retry_delay_ms = 10;
    download_stall_ms = 1000;
    moved_segment = 1 << 20;
    snprintf(root, sizeof root, "/tmp/tp-download-test-%d", getpid());
    char command[400];
    snprintf(command, sizeof command, "rm -rf '%s' && mkdir -p '%s'", root, root);
    CHECK(system(command) == 0);

    filters_content_servers();
    meter_reports_network_speed_and_time_left();
    downloads_resumes_and_repairs();
    failed_chunks_are_reported_and_retried_on_the_next_run();
    a_server_that_never_answers_holds_nothing_up();
    pausing_stops_after_the_chunks_in_flight();
    updates_in_place_and_removes_what_the_new_version_dropped();
    an_update_copies_what_only_moved_instead_of_downloading_it();
    refuses_to_write_through_symlinks();
    checks_what_is_already_downloaded_and_reuses_the_result();
    every_file_is_made_executable_as_steam_makes_it();
    ticking_a_depot_again_still_copies_what_it_has_elsewhere();
    depots_may_share_a_file_that_is_the_same_in_each();
    one_fetch_fills_every_place_a_chunk_goes();
#ifndef PLAIN_MALLOC
    if (argc > 1 && !strcmp(argv[1], "leaks")) nothing_is_left_allocated();
#endif
    if (argc > 1 && !strcmp(argv[1], "scale")) scales_to_many_files();

    snprintf(command, sizeof command, "rm -rf '%s'", root);
    CHECK(system(command) == 0);
    printf("download: ok\n");
    return 0;
}
