// Exercises the runtime in src/rt.asm from C.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { void *ents; size_t cap, count, used; } Map;
typedef struct { void *head, *cur, *end; } Arena;
typedef struct { const char *key; size_t len; uint64_t hash, val; } Ent;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;

void buf_fmt(Buf *, const char *, ...);
void buf_free(Buf *);
void buf_clear(Buf *);
void buf_put(Buf *, const void *, size_t);
Ent *map_get(Map *, const void *, size_t);
Ent *map_entry(Map *, const void *, size_t);
int map_del(Map *, const void *, size_t);
Ent *map_iter(Map *, size_t *);
void map_free(Map *);
void *arena_alloc(Arena *, size_t);
char *arena_dup(Arena *, const void *, size_t);
void arena_free(Arena *);
Err *err_make(Err *, const char *, ...);
Err *err_io(int);
void err_free(Err *);
int parse_u64(const char *, size_t, uint64_t *);
int parse_u32(const char *, size_t, uint64_t *);
int mkdir_p(const char *);
void threads_run(size_t, void (*)(void *, size_t), void *);
void *task_spawn(void *(*)(void *), void *);
int task_finished(void *);
void *task_join(void *);
uint64_t now_ms(void);
void sleep_ms(uint64_t);
Err *file_read_all(const char *, Buf *);
Err *file_write_all(const char *, const void *, size_t);
void sort_u64(uint64_t *, size_t);
void sort_strs(char **, size_t);

static uint64_t bits(double d) { uint64_t u; memcpy(&u, &d, 8); return u; }

#define CHECK(buf, want) do { if (strcmp((buf).ptr, want)) { \
    printf("FAIL line %d:\n  got  %s\n  want %s\n", __LINE__, (buf).ptr, want); failures++; } buf_clear(&(buf)); } while (0)

static int failures;
static uint64_t counter;
static void add(void *arg, size_t index) { __sync_fetch_and_add(&counter, index + (uintptr_t)arg); }
static void *slow(void *arg) { sleep_ms(50); return (char *)arg + 1; }

int main(void) {
    Buf b = {0};
    buf_fmt(&b, "plain");
    CHECK(b, "plain");
    buf_fmt(&b, "%s %u %d %x %c%%", "str", (uint64_t)18446744073709551615ull, (int64_t)-42, (uint64_t)0xdeadbeef, (uint64_t)'z');
    CHECK(b, "str 18446744073709551615 -42 deadbeef z%");
    buf_fmt(&b, "[%5u] [%05u] [%-5u] [%02x] [%8s] [%-8s]", 42ul, 42ul, 42ul, 7ul, "ab", "cd");
    CHECK(b, "[   42] [00042] [42   ] [07] [      ab] [cd      ]");
    buf_fmt(&b, "%S|%q|%Q", "hello world", (size_t)5, "a\"b\\c\nd\te\x01", "xyz", (size_t)2);
    CHECK(b, "hello|\"a\\\"b\\\\c\\nd\\te\\u{1}\"|\"xy\"");
    buf_fmt(&b, "%.1f %.3f %10.3f %5.1f %f", bits(37.45), bits(2.0005), bits(3.14159), bits(99.96), bits(1.5));
    CHECK(b, "37.5 2.001      3.142 100.0 1.500000");
    buf_fmt(&b, "%H %H %H %H %H %H", 0ul, 1023ul, 1024ul, 1536ul, 6635350381ul, (uint64_t)1 << 52);
    CHECK(b, "0 B 1023 B 1.0 KiB 1.5 KiB 6.2 GiB 4096.0 TiB");
    buf_fmt(&b, "%T %T %T %T %T", 0ul, 59ul, 375ul, 3600ul, 7500ul);
    CHECK(b, "0s 59s 6m 15s 1h 00m 2h 05m");
    buf_fmt(&b, "%D %D %D %D", 0ul, 1795049102ul, 951782400ul, 4102444799ul);
    CHECK(b, "1970-01-01 2026-11-19 2000-02-29 2099-12-31");
    buf_fmt(&b, "%b %b", 1ul, 0ul);
    CHECK(b, "true false");
    // More arguments than registers.
    buf_fmt(&b, "%u %u %u %u %u %u %u %s", 1ul, 2ul, 3ul, 4ul, 5ul, 6ul, 7ul, "eight");
    CHECK(b, "1 2 3 4 5 6 7 eight");

    Err *e = err_make(err_make(err_io(2), "could not read %s", "x.zip"), "the package is %s", "bad");
    buf_fmt(&b, "%e", e);
    CHECK(b, "the package is bad: could not read x.zip: No such file or directory (os error 2)");
    assert(e->cause->cause->kind == 1 && e->cause->cause->code == 2);
    err_free(e);

    // Map: insert, find, delete, grow, iterate.
    Map m = {0};
    static char keys[5000][12];
    for (int i = 0; i < 5000; i++) {
        snprintf(keys[i], sizeof keys[i], "key%d", i);
        Ent *ent = map_entry(&m, keys[i], strlen(keys[i]));
        ent->val = i;
    }
    assert(m.count == 5000);
    for (int i = 0; i < 5000; i++) {
        Ent *ent = map_get(&m, keys[i], strlen(keys[i]));
        assert(ent && ent->val == (uint64_t)i);
    }
    assert(!map_get(&m, "nokey", 5));
    for (int i = 0; i < 5000; i += 2) assert(map_del(&m, keys[i], strlen(keys[i])) == 1);
    assert(map_del(&m, keys[0], strlen(keys[0])) == 0);
    assert(m.count == 2500);
    for (int i = 0; i < 5000; i++) assert(!!map_get(&m, keys[i], strlen(keys[i])) == (i % 2));
    for (int round = 0; round < 20; round++)   // Deleted slots must not fill the map up.
        for (int i = 0; i < 5000; i += 2) {
            map_entry(&m, keys[i], strlen(keys[i]))->val = i;
            assert(map_del(&m, keys[i], strlen(keys[i])) == 1);
        }
    assert(m.cap <= 16384);
    size_t pos = 0, seen = 0; uint64_t sum = 0;
    for (Ent *ent; (ent = map_iter(&m, &pos)); seen++) sum += ent->val;
    assert(seen == 2500 && sum == 2500ull * 2500);
    map_free(&m);

    Arena a = {0};
    char *first = arena_dup(&a, "hello", 5);
    assert(!strcmp(first, "hello"));
    for (int i = 0; i < 100000; i++) { char *p = arena_alloc(&a, 1 + i % 100); memset(p, i, 1 + i % 100); assert(((uintptr_t)p & 7) == 0); }
    char *big = arena_alloc(&a, 1 << 20); memset(big, 1, 1 << 20);
    assert(!strcmp(first, "hello"));
    arena_free(&a);

    uint64_t v = 0;
    assert(parse_u64("18446744073709551615", 20, &v) && v == 18446744073709551615ull);
    assert(!parse_u64("18446744073709551616", 20, &v));
    assert(parse_u64("+7", 2, &v) && v == 7);
    assert(!parse_u64("", 0, &v) && !parse_u64("+", 1, &v) && !parse_u64("12a", 3, &v) && !parse_u64("-1", 2, &v));
    assert(parse_u32("4294967295", 10, &v) && v == 4294967295u && !parse_u32("4294967296", 10, &v));

    char dir[] = "/tmp/tp-rt-test-XXXXXX";
    assert(mkdtemp(dir));
    char path[256];
    snprintf(path, sizeof path, "%s/a/b/c", dir);
    assert(mkdir_p(path) == 0 && mkdir_p(path) == 0);
    struct stat st;
    assert(stat(path, &st) == 0 && S_ISDIR(st.st_mode));
    snprintf(path, sizeof path, "%s/a/file", dir);
    assert(!file_write_all(path, "content", 7));
    Buf f = {0};
    assert(!file_read_all(path, &f) && f.len == 7 && !strcmp(f.ptr, "content"));
    snprintf(path, sizeof path, "%s/a/file/sub", dir);
    assert(mkdir_p(path) == 20);     // ENOTDIR
    Err *missing = file_read_all("/nonexistent/file", &f);
    assert(missing && missing->kind == 1 && missing->code == 2);
    err_free(missing);
    buf_free(&f);

    threads_run(8, add, (void *)100);
    assert(counter == 800 + 28);
    void *task = task_spawn(slow, (void *)41);
    assert(!task_finished(task));
    uint64_t t0 = now_ms();
    while (!task_finished(task)) sleep_ms(1);
    assert(now_ms() - t0 >= 30 && now_ms() - t0 < 1000);
    assert(task_join(task) == (void *)42);

    uint64_t nums[] = {5, 1, 18446744073709551615ull, 0, 3};
    sort_u64(nums, 5);
    assert(nums[0] == 0 && nums[1] == 1 && nums[4] == 18446744073709551615ull);
    char *strs[] = {"pear", "Apple", "apple", "fig"};
    sort_strs(strs, 4);
    assert(!strcmp(strs[0], "Apple") && !strcmp(strs[3], "pear"));

    buf_free(&b);
    printf(failures ? "rt: %d FAILED\n" : "rt: ok\n", failures);
    return failures != 0;
}
