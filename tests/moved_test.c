// Exercises src/moved.asm: finding chunks an update moved, and ordering
// the copies. With an argument it also times the search.
#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define WINDOW (1u << 20)

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { uint64_t file, start, end; } Region;
typedef struct { uint8_t sha[20]; uint32_t sum; } Wanted;
typedef struct { int64_t file; uint64_t offset; } Place;
typedef struct { uint64_t file, offset; } MoveTo;
typedef struct { uint64_t from_file, from_off, size; MoveTo *to; uint64_t nto; } Move;

extern uint64_t moved_segment;
void moved_search(const char **, const Region *, size_t, const Wanted *, size_t, size_t, const uint32_t *, Place *);
void moved_schedule(const Move *, size_t, uint64_t, Buf *);
uint32_t moved_roll(uint32_t, uint32_t, uint32_t);
void crypto_init(void);
void sha1(const void *, size_t, uint8_t *);
uint32_t adler0(const void *, size_t);
void log_text(Buf *);
void buf_free(Buf *);
void buf_clear(Buf *);

// `size` bytes that look random, different for each `seed`.
static uint8_t *noise(uint64_t seed, size_t size) {
    uint64_t state = seed * 0x9E3779B97F4A7C15ull | 1;
    uint8_t *out = malloc(size + 1);
    for (size_t i = 0; i < size; i++) {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out[i] = state >> 32;
    }
    return out;
}

static uint64_t rng_state = 0x1234567;
static uint64_t rng(void) {
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 7;
    rng_state ^= rng_state << 17;
    return rng_state >> 11;
}

static char dir[] = "/tmp/tp-moved-XXXXXX";

static char *write_file(const char *name, const uint8_t *data, size_t size) {
    char *path = malloc(strlen(dir) + strlen(name) + 2);
    sprintf(path, "%s/%s", dir, name);
    FILE *f = fopen(path, "wb");
    assert(f && fwrite(data, 1, size, f) == size);
    fclose(f);
    return path;
}

static Wanted want(const uint8_t *data) {
    Wanted w;
    sha1(data, WINDOW, w.sha);
    w.sum = adler0(data, WINDOW);
    return w;
}

// ---------------------------------------------------------------------------
// The checksum

static void checks_the_rolling_checksum(void) {
    // Adler-32 from 0: the sum of the bytes, and above it the sum of those sums.
    assert(adler0("abc", 3) == ((97 + 195 + 294) << 16 | 294));
    static uint8_t ones[70000];
    memset(ones, 255, sizeof ones);
    assert(adler0(ones, sizeof ones) == (6313u << 16 | 28288));

    // Moved a byte at a time, it stays the checksum of the window, through
    // noise, runs of the largest and the smallest bytes, and the steps between.
    size_t extra = 70000, size = WINDOW + extra;
    uint8_t *data = noise(77, size);
    memset(data + 2000, 255, 9000);
    memset(data + 20000, 0, 9000);
    memset(data + WINDOW - 3000, 255, 30000);
    memset(data + WINDOW + 30000, 0, 20000);
    uint32_t sum = adler0(data, WINDOW);
    for (size_t at = 0; at < extra; at++) {
        sum = moved_roll(sum, data[at], data[at + WINDOW]);
        if ((at < 12000 || at % 97 == 0 || at > extra - 3000) && sum != adler0(data + at + 1, WINDOW)) {
            printf("rolling checksum wrong at %zu\n", at + 1);
            exit(1);
        }
    }
    assert(sum == adler0(data + extra, WINDOW));
    // A window of the largest bytes only, and of the smallest.
    uint8_t *flat = malloc(WINDOW + 5000);
    for (int byte = 0; byte < 256; byte += 255) {
        memset(flat, byte, WINDOW + 5000);
        sum = adler0(flat, WINDOW);
        for (size_t at = 0; at < 5000; at++) {
            sum = moved_roll(sum, flat[at], flat[at + WINDOW]);
            assert(sum == adler0(flat, WINDOW));
        }
    }
    free(flat);
    free(data);
}

// ---------------------------------------------------------------------------
// The search

static void finds_chunks_at_any_offset_by_their_checksum(void) {
    uint8_t *first = noise(1, WINDOW), *second = noise(2, WINDOW), *absent = noise(3, WINDOW);
    size_t size = 700 + WINDOW + 12345 + WINDOW + 99;
    uint8_t *content = malloc(size), *p = content;
    uint8_t *n4 = noise(4, 700), *n5 = noise(5, 12345), *n6 = noise(6, 99);
    memcpy(p, n4, 700); p += 700;
    memcpy(p, first, WINDOW); p += WINDOW;
    memcpy(p, n5, 12345); p += 12345;
    memcpy(p, second, WINDOW); p += WINDOW;
    memcpy(p, n6, 99);
    const char *files[] = {write_file("old.bin", content, size)};
    Wanted wanted[3] = {want(first), want(second), want(absent)};
    Place places[3];
    uint64_t second_at = 700 + WINDOW + 12345;
    uint32_t stop = 0;

    Region whole = {0, 0, size};
    moved_search(files, &whole, 1, wanted, 3, 2, &stop, places);
    assert(places[0].file == 0 && places[0].offset == 700);
    assert(places[1].file == 0 && places[1].offset == second_at);
    assert(places[2].file == -1);
    // A chunk that is only partly in the region is not found, nor one whose
    // checksum is not the manifest's, nor anything once stopped.
    Region later = {0, 701, size};
    moved_search(files, &later, 1, wanted, 3, 2, &stop, places);
    assert(places[0].file == -1 && places[1].file == 0 && places[1].offset == second_at && places[2].file == -1);
    Wanted wrong = wanted[0];
    wrong.sum ^= 1;
    moved_search(files, &whole, 1, &wrong, 1, 2, &stop, places);
    assert(places[0].file == -1);
    stop = 1;
    moved_search(files, &whole, 1, wanted, 3, 2, &stop, places);
    assert(places[0].file == -1 && places[1].file == -1 && places[2].file == -1);
    stop = 0;
    // Nothing wanted, and nowhere to look.
    moved_search(files, &whole, 1, wanted, 0, 2, &stop, places);
    moved_search(files, &whole, 0, wanted, 3, 2, &stop, places);
    assert(places[0].file == -1 && places[1].file == -1);
    // A region that ends before the chunk does.
    Region early = {0, 0, 700 + WINDOW - 1};
    moved_search(files, &early, 1, wanted, 3, 0, &stop, places);
    assert(places[0].file == -1);
    early.end++;
    moved_search(files, &early, 1, wanted, 3, 0, &stop, places);
    assert(places[0].file == 0 && places[0].offset == 700 && places[1].file == -1);
    free(first); free(second); free(absent); free(content); free(n4); free(n5); free(n6);
    free((char *)files[0]);
}

static void searches_many_files_with_many_threads(void) {
    // Three files of chunks with gaps of every sort between them, so that
    // chunks start at odd offsets and lie across the segments' edges.
    enum { CHUNKS = 14 };
    size_t gaps[CHUNKS] = {1, 0, 12345, 777777, 3, WINDOW - 1, 0, 0, 65521, 5552, 2 * WINDOW + 17, 1, 300000, 9};
    int file_of[CHUNKS] = {0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 2, 2, 2};
    uint8_t *chunks[CHUNKS + 4];
    for (int i = 0; i < CHUNKS + 4; i++) chunks[i] = noise(100 + i, WINDOW);
    // Two chunks with one checksum: the second differs from the first in
    // three bytes whose changes cancel out in both sums.
    memcpy(chunks[3], chunks[2], WINDOW);
    chunks[2][5000] = 10; chunks[2][5001] = 10; chunks[2][5002] = 10;
    chunks[3][5000] = 11; chunks[3][5001] = 8; chunks[3][5002] = 11;
    assert(adler0(chunks[2], WINDOW) == adler0(chunks[3], WINDOW));

    uint8_t *content[3];
    size_t sizes[3] = {0, 0, 0};
    uint64_t at[CHUNKS];
    for (int f = 0; f < 3; f++) content[f] = malloc(CHUNKS * (size_t)WINDOW + 8 * WINDOW);
    for (int i = 0; i < CHUNKS; i++) {
        int f = file_of[i];
        uint8_t *gap = noise(500 + i, gaps[i]);
        memcpy(content[f] + sizes[f], gap, gaps[i]);
        free(gap);
        sizes[f] += gaps[i];
        at[i] = sizes[f];
        memcpy(content[f] + sizes[f], chunks[i], WINDOW);
        sizes[f] += WINDOW;
    }
    // The first file holds its first chunk a second time, at its end.
    memcpy(content[0] + sizes[0], chunks[0], WINDOW);
    uint64_t again = sizes[0];
    sizes[0] += WINDOW;
    const char *files[6];
    files[0] = write_file("a.bin", content[0], sizes[0]);
    files[1] = write_file("b.bin", content[1], sizes[1]);
    files[2] = write_file("c.bin", content[2], sizes[2]);
    files[3] = "/tmp/tp-moved-no-such-file";
    files[4] = write_file("short.bin", content[1], 1000);               // Shorter than a window.
    uint8_t *cut = noise(900, WINDOW + WINDOW / 2);
    files[5] = write_file("cut.bin", cut, WINDOW + WINDOW / 2);         // Shorter than its region says.
    free(cut);

    // Wanted: every chunk, some that are nowhere, and one with the checksum
    // of a chunk that is there but another SHA-1.
    enum { WANTED = CHUNKS + 5 };
    Wanted wanted[WANTED];
    for (int i = 0; i < CHUNKS + 4; i++) wanted[i] = want(chunks[i]);
    wanted[CHUNKS + 4] = wanted[5];
    wanted[CHUNKS + 4].sha[0] ^= 0x80;
    Region regions[] = {
        {3, 0, 5 * WINDOW}, {4, 0, 1000}, {5, 0, 3 * WINDOW},
        {0, 0, sizes[0]}, {1, 0, sizes[1]}, {2, 0, sizes[2]},
    };
    Place places[WANTED];
    uint32_t stop = 0;
    uint64_t segments[] = {1 << 20, 16 << 20, 3 << 20, 1 << 16};
    for (size_t s = 0; s < sizeof segments / sizeof *segments; s++) {
        for (size_t threads = 1; threads <= 16; threads = threads * 3 + 1) {
            moved_segment = segments[s];
            memset(places, 0x55, sizeof places);
            moved_search(files, regions, 6, wanted, WANTED, threads, &stop, places);
            for (int i = 0; i < CHUNKS; i++) {
                // The chunk that is there twice may be found at either place.
                int ok = places[i].file == file_of[i] && (places[i].offset == at[i] || (i == 0 && places[i].offset == again));
                if (!ok) {
                    printf("chunk %d: found in %ld at %lu, is in %d at %lu (segment %lu, %zu threads)\n", i,
                           (long)places[i].file, (unsigned long)places[i].offset, file_of[i], (unsigned long)at[i],
                           (unsigned long)segments[s], threads);
                    exit(1);
                }
            }
            for (int i = CHUNKS; i < WANTED; i++) assert(places[i].file == -1 && places[i].offset == 0);
        }
    }
    // What could not be read is in the log, and held nothing up.
    Buf log = {0};
    log_text(&log);
    assert(strstr(log.ptr, "search: could not read \"/tmp/tp-moved-no-such-file\" at 0: No such file or directory (os error 2)"));
    assert(strstr(log.ptr, "cut.bin\" at 0: failed to fill whole buffer"));
    assert(!strstr(log.ptr, "short.bin"));
    buf_free(&log);

    // Many chunks wanted that are nowhere, among them the few that are.
    enum { MANY = 5000 };
    Wanted *many = malloc(MANY * sizeof *many);
    Place *found = malloc(MANY * sizeof *found);
    for (int i = 0; i < MANY; i++) {
        for (int b = 0; b < 20; b++) many[i].sha[b] = rng();
        many[i].sum = (rng() % 65521) << 16 | rng() % 65521;
    }
    for (int i = 0; i < CHUNKS; i++) many[i * 300 + 7] = wanted[i];
    moved_segment = 16 << 20;
    moved_search(files, regions + 3, 3, many, MANY, 8, &stop, found);
    for (int i = 0; i < MANY; i++) {
        if (i % 300 == 7 && i / 300 < CHUNKS) {
            int c = i / 300;
            assert(found[i].file == file_of[c] && (found[i].offset == at[c] || (c == 0 && found[i].offset == again)));
        } else {
            assert(found[i].file == -1);
        }
    }
    free(many); free(found);
    for (int i = 0; i < CHUNKS + 4; i++) free(chunks[i]);
    for (int f = 0; f < 3; f++) free(content[f]);
    moved_segment = 16 << 20;
}

static double seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void times_the_search(void) {
    size_t size = 256u << 20;
    uint8_t *data = noise(4242, size);
    const char *files[] = {write_file("big.bin", data, size)};
    Region region = {0, 0, size};
    uint32_t stop = 0;
    size_t counts[] = {1, 1000, 70000};
    for (size_t c = 0; c < 3; c++) {
        size_t n = counts[c];
        Wanted *wanted = malloc(n * sizeof *wanted);
        Place *places = malloc(n * sizeof *places);
        for (size_t i = 0; i < n; i++) {
            for (int b = 0; b < 20; b++) wanted[i].sha[b] = rng();
            wanted[i].sum = (rng() % 65521) << 16 | rng() % 65521;
        }
        for (size_t threads = 1; threads <= 16; threads *= 16) {
            double start = seconds();
            moved_search(files, &region, 1, wanted, n, threads, &stop, places);
            double took = seconds() - start;
            printf("search: 256 MiB for %zu chunks on %zu thread%s: %.2f s, %.0f MiB/s\n", n, threads,
                   threads == 1 ? "" : "s", took, 256 / took);
        }
        free(wanted); free(places);
    }
    // The last chunk of the file, which is there: found at the very end.
    Wanted last = want(data + size - WINDOW);
    Place place;
    moved_search(files, &region, 1, &last, 1, 1, &stop, &place);
    assert(place.file == 0 && place.offset == size - WINDOW);
    free(data);
}

// ---------------------------------------------------------------------------
// The order of the copies: a straight copy of the Rust, to compare with.

static int by_source(const void *a, const void *b) {
    const uint64_t *x = a, *y = b;
    for (int i = 0; i < 3; i++) if (x[i] != y[i]) return x[i] < y[i] ? -1 : 1;
    return 0;
}

static int by_number(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return x < y ? -1 : x > y;
}

static size_t reference(const Move *moves, size_t n, uint64_t budget, uint64_t *steps) {
    enum { UNREAD, HELD, FINISHED, GIVEN_UP };
    uint64_t (*list)[3] = malloc((n + 1) * sizeof *list);
    uint64_t **waits = calloc(n + 1, sizeof *waits), **blocks = calloc(n + 1, sizeof *blocks);
    size_t *nwaits = calloc(n + 1, sizeof *nwaits), *nblocks = calloc(n + 1, sizeof *nblocks);
    uint64_t longest = 0;
    for (size_t i = 0; i < n; i++) {
        if (moves[i].size > longest) longest = moves[i].size;
        waits[i] = malloc((n * 4 + 1) * sizeof **waits);
        blocks[i] = malloc((n + 1) * sizeof **blocks);
    }
    for (size_t index = 0; index < n; index++) {
        const Move *each = &moves[index];
        for (size_t t = 0; t < each->nto; t++) {
            uint64_t file = each->to[t].file, offset = each->to[t].offset, end = offset + each->size;
            size_t count = 0;
            for (size_t i = 0; i < n; i++)
                if (moves[i].from_file == file) {
                    list[count][0] = moves[i].from_off;
                    list[count][1] = moves[i].from_off + moves[i].size;
                    list[count][2] = i;
                    count++;
                }
            if (!count) continue;
            qsort(list, count, sizeof *list, by_source);
            size_t first = 0;
            while (first < count && list[first][0] + longest <= offset) first++;
            for (size_t i = first; i < count && list[i][0] < end; i++)
                if (list[i][1] > offset && list[i][2] != index) waits[index][nwaits[index]++] = list[i][2];
        }
        qsort(waits[index], nwaits[index], sizeof **waits, by_number);
        size_t kept = 0;
        for (size_t i = 0; i < nwaits[index]; i++)
            if (!kept || waits[index][kept - 1] != waits[index][i]) waits[index][kept++] = waits[index][i];
        nwaits[index] = kept;
        for (size_t i = 0; i < kept; i++) blocks[waits[index][i]][nblocks[waits[index][i]]++] = index;
    }
    uint8_t *state = calloc(n + 1, 1);
    size_t *waiting = malloc((n + 1) * sizeof *waiting), *ready = malloc((n + 1) * sizeof *ready);
    uint64_t *visited = calloc(n + 1, sizeof *visited);
    size_t head = 0, tail = 0, count = 0, left = n, cursor = 0;
    uint64_t held = 0, round = 0;
    for (size_t i = 0; i < n; i++) {
        waiting[i] = nwaits[i];
        if (!waiting[i]) ready[tail++] = i;
    }
    for (;;) {
        size_t read = SIZE_MAX;
        if (head < tail) {
            size_t index = ready[head++];
            steps[count++] = index * 2;
            left--;
            if (state[index] == HELD) held -= moves[index].size; else read = index;
            state[index] = FINISHED;
        } else if (left == 0) {
            break;
        } else {
            while (state[cursor] != UNREAD) cursor++;
            round++;
            size_t index = cursor;
            while (visited[index] != round) {
                visited[index] = round;
                size_t i = 0;
                while (state[waits[index][i]] != UNREAD) i++, assert(i < nwaits[index]);
                index = waits[index][i];
            }
            if (held + moves[index].size <= budget) {
                steps[count++] = index * 2 + 1;
                state[index] = HELD;
                held += moves[index].size;
            } else {
                state[index] = GIVEN_UP;
                left--;
            }
            read = index;
        }
        if (read != SIZE_MAX)
            for (size_t i = 0; i < nblocks[read]; i++) {
                size_t other = blocks[read][i];
                if (--waiting[other] == 0 && state[other] != GIVEN_UP) ready[tail++] = other;
            }
    }
    for (size_t i = 0; i < n; i++) free(waits[i]), free(blocks[i]);
    free(list); free(waits); free(blocks); free(nwaits); free(nblocks); free(state); free(waiting); free(ready); free(visited);
    return count;
}

// A file of one-byte chunks, each a letter. Copies what `new` has that
// `old` has elsewhere, and returns the file after and how many chunks were
// held in memory.
static const char *run(const char *old, const char *new, uint64_t budget, int *holds) {
    static char disk[64];
    size_t old_len = strlen(old), new_len = strlen(new), len = old_len > new_len ? old_len : new_len;
    memset(disk, '.', len);
    memcpy(disk, old, old_len);
    disk[len] = 0;
    Move moves[32] = {0};
    MoveTo tos[32][32];
    size_t n = 0;
    for (size_t to = 0; to < new_len; to++) {
        const char *from = strchr(old, new[to]);
        if (!from || disk[to] == new[to]) continue;
        size_t at = from - old, m = 0;
        while (m < n && moves[m].from_off != at) m++;
        if (m == n) moves[n++] = (Move){0, at, 1, tos[m], 0};
        tos[m][moves[m].nto++] = (MoveTo){0, to};
    }
    Buf steps = {0};
    moved_schedule(moves, n, budget, &steps);
    char held[32];
    int is_held[32] = {0};
    *holds = 0;
    for (size_t s = 0; s < steps.len / 8; s++) {
        uint64_t step = ((uint64_t *)steps.ptr)[s], index = step >> 1;
        assert(index < n);
        if (step & 1) {
            held[index] = disk[moves[index].from_off];
            is_held[index] = 1;
            ++*holds;
        } else {
            char byte = is_held[index] ? held[index] : disk[moves[index].from_off];
            is_held[index] = 0;
            for (size_t t = 0; t < moves[index].nto; t++) disk[moves[index].to[t].offset] = byte;
        }
    }
    buf_free(&steps);
    return disk;
}

static void expect(const char *old, const char *new, uint64_t budget, const char *disk, int holds) {
    int got_holds;
    const char *got = run(old, new, budget, &got_holds);
    if (strcmp(got, disk) || got_holds != holds) {
        printf("FAIL: %s -> %s with %lu: got %s with %d holds, want %s with %d\n", old, new, (unsigned long)budget,
               got, got_holds, disk, holds);
        exit(1);
    }
}

static void orders_copies_so_that_none_overwrites_what_another_still_reads(void) {
    // Content pushed up by something new before it, which is downloaded later: the last chunk goes first.
    expect("abcd", "Xabcd", 9, "aabcd", 0);
    // Pulled down: the first goes first.
    expect("Xabcd", "abcd", 9, "abcdd", 0);
    // One chunk wanted in several places, and one already in place.
    expect("abc", "cbcc", 9, "cbcc", 0);
    // Two swapped, and five in a ring: one is held in memory while the others move.
    expect("ab", "ba", 9, "ba", 1);
    expect("abcde", "eabcd", 9, "eabcd", 1);
    expect("abcdef", "badcfe", 9, "badcfe", 3);
    // The memory is for what is held at one time, and here that is one chunk.
    expect("abcdef", "badcfe", 1, "badcfe", 3);
    // Without the memory for it, one chunk of a ring is left to be downloaded.
    int holds, same = 0;
    const char *disk = run("abcde", "eabcd", 0, &holds);
    for (int i = 0; i < 5; i++) same += disk[i] == "eabcd"[i];
    assert(same == 4 && holds == 0);
    // No moves at all.
    Buf steps = {0};
    moved_schedule(NULL, 0, 9, &steps);
    assert(steps.len == 0);
    buf_free(&steps);
}

// Random moves within a few small files: the order is the Rust's, and
// following it, every move reads what was there at the start.
static void orders_random_moves_as_the_rust_does(void) {
    enum { MOVES = 48, FILES = 3, SPACE = 96 };
    static Move moves[MOVES];
    static MoveTo tos[MOVES][4];
    static uint64_t want_steps[MOVES * 2 + 2];
    static uint8_t disk[FILES][SPACE + 16], start[FILES][SPACE + 16], held[MOVES][16];
    size_t rings = 0, given_up = 0, total = 0;
    for (int round = 0; round < 6000; round++) {
        size_t n = 1 + rng() % MOVES, files = 1 + rng() % FILES, space = 4 + rng() % SPACE, longest = 1 + rng() % 8;
        if (round % 5 == 0) longest = 1;     // Chunks of one size, as Steam's nearly all are.
        for (size_t i = 0; i < n; i++) {
            uint64_t size = round % 3 == 0 ? longest : 1 + rng() % longest;
            moves[i] = (Move){rng() % files, rng() % space, size, tos[i], 1 + rng() % 3};
            if (round % 7 == 0) moves[i].from_off -= moves[i].from_off % longest;   // Lined up, as in a file of chunks.
            for (size_t t = 0; t < moves[i].nto; t++) {
                tos[i][t] = (MoveTo){rng() % files, rng() % space};
                if (round % 7 == 0) tos[i][t].offset -= tos[i][t].offset % longest;
            }
        }
        uint64_t budget = rng() % 4 == 0 ? 0 : rng() % (longest * 6);
        size_t want_count = reference(moves, n, budget, want_steps);
        Buf steps = {0};
        moved_schedule(moves, n, budget, &steps);
        if (steps.len != want_count * 8 || memcmp(steps.ptr, want_steps, steps.len)) {
            printf("round %d: the order differs from the Rust's (%zu moves, budget %lu)\n", round, n, (unsigned long)budget);
            exit(1);
        }
        // Follow it.
        for (size_t f = 0; f < FILES; f++)
            for (size_t i = 0; i < SPACE + 16; i++) disk[f][i] = start[f][i] = rng();
        uint8_t state[MOVES] = {0};     // 1 held, 2 copied
        uint64_t memory = 0;
        size_t copied = 0;
        for (size_t s = 0; s < want_count; s++) {
            uint64_t index = want_steps[s] >> 1;
            const Move *each = &moves[index];
            const uint8_t *source = disk[each->from_file] + each->from_off, *was = start[each->from_file] + each->from_off;
            if (want_steps[s] & 1) {
                assert(state[index] == 0 && !memcmp(source, was, each->size));
                memcpy(held[index], source, each->size);
                state[index] = 1;
                memory += each->size;
                assert(memory <= budget);
                rings++;
            } else {
                uint8_t data[16];
                assert(state[index] != 2);
                if (state[index] == 1) {
                    memcpy(data, held[index], each->size);
                    memory -= each->size;
                } else {
                    if (memcmp(source, was, each->size)) {
                        printf("round %d: move %lu reads what another has overwritten\n", round, (unsigned long)index);
                        exit(1);
                    }
                    memcpy(data, source, each->size);
                }
                state[index] = 2;
                copied++;
                for (size_t t = 0; t < each->nto; t++) memcpy(disk[each->to[t].file] + each->to[t].offset, data, each->size);
            }
        }
        for (size_t i = 0; i < n; i++) assert(state[i] != 1);   // Whatever was held was written.
        assert(memory == 0);
        given_up += n - copied;
        total += n;
        buf_free(&steps);
    }
    printf("schedule: %zu moves in 6000 random sets, %zu held in memory, %zu given up\n", total, rings, given_up);
    assert(rings > 1000 && given_up > 1000);

    // A big one: a file whose every chunk moved one place up, and a ring of all of them.
    enum { BIG = 70000 };
    Move *big = malloc(BIG * sizeof *big);
    MoveTo *to = malloc(BIG * sizeof *to);
    uint64_t *expected = malloc((BIG * 2 + 2) * sizeof *expected);
    for (uint64_t i = 0; i < BIG; i++) {
        to[i] = (MoveTo){0, (i + 1) * WINDOW};
        big[i] = (Move){0, i * WINDOW, WINDOW, &to[i], 1};
    }
    Buf steps = {0};
    moved_schedule(big, BIG, 256 << 20, &steps);
    assert(steps.len == BIG * 8);
    for (uint64_t i = 0; i < BIG; i++) assert(((uint64_t *)steps.ptr)[i] == (BIG - 1 - i) * 2);
    buf_clear(&steps);
    to[BIG - 1].offset = 0;
    moved_schedule(big, BIG, 256 << 20, &steps);
    assert(steps.len == (BIG + 1) * 8 && ((uint64_t *)steps.ptr)[0] == 1);
    for (uint64_t i = 1; i < BIG; i++) assert(((uint64_t *)steps.ptr)[i] == (BIG - i) * 2);
    assert(((uint64_t *)steps.ptr)[BIG] == 0);
    buf_free(&steps);
    free(big); free(to); free(expected);
}

int main(int argc, char **argv) {
    (void)argv;
    crypto_init();
    assert(mkdtemp(dir));
    checks_the_rolling_checksum();
    finds_chunks_at_any_offset_by_their_checksum();
    searches_many_files_with_many_threads();
    orders_copies_so_that_none_overwrites_what_another_still_reads();
    orders_random_moves_as_the_rust_does();
    if (argc > 1) times_the_search();
    char command[64];
    snprintf(command, sizeof command, "rm -rf %s", dir);
    assert(system(command) == 0);
    printf("moved: ok\n");
    return 0;
}
