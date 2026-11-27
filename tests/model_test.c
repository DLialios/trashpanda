// Exercises src/glimpse.asm, src/select.asm and src/appinfo.asm: the tests of
// those modules in the Rust program's tests.rs, driven from C.
// With an argument it also asks the real mirror.
#include <arpa/inet.h>
#include <assert.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

// rt.inc and defs.inc
typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
typedef struct { char *name; uint64_t size; void *chunks; uint32_t nchunks, flags; uint64_t namelen; } Entry;
typedef struct {
    uint32_t id, has_created; uint64_t manifest, created; char *name; uint8_t key[32];
    Entry *entries; uint64_t nentries, files, size;
} Depot;
typedef struct { uint64_t app; char *json; } PackRecord;
typedef struct {
    uint64_t refs; void *parent; void *arena[3]; uint32_t has_app, app; char *app_name, *build;
    Depot **depots; uint64_t ndepots; PackRecord *records; uint64_t nrecords; char **warnings; uint64_t nwarnings;
} Package;

// model.inc
enum { WINDOWS, MAC, LINUX, NO_PLATFORM = -1 };
enum { SEL_SYSTEM, SEL_ARCH, SEL_LANGUAGE, SEL_LOW_VIOLENCE, SEL_OTHER, SEL_DLC };
typedef struct { const char *kind, *value; } Pair;
typedef struct {
    uint32_t systems, nsys; uint8_t sys[4]; uint32_t low_violence; const char *arch, *language;
    uint32_t has_dlc, dlc; Pair *other; size_t nother;
} Tags;
typedef struct { uint64_t id; Tags tags; } Tagged;
typedef struct { Tagged *items; size_t count; } TagMap;
typedef struct { uint64_t id; char *name; } Named;
typedef struct { Named *items; size_t count; } Names;
typedef struct { uint64_t id, size; } Sized;
typedef struct { uint64_t kind; const char *name; } Selector;
typedef struct { const char *kind; const char **values; size_t nvalues; } OfferKind;
typedef struct {
    uint32_t systems, low_violence; const char **archs; size_t narchs; const char **languages; size_t nlanguages;
    OfferKind *other; size_t nother; uint32_t *dlc; size_t ndlc;
} Offer;
typedef struct {
    uint32_t has_system, system; const char *arch, *language; uint64_t low_violence;
    Pair *other; size_t nother; uint32_t *without; size_t nwithout;
} Choices;
typedef struct { const char *name; uint32_t none, chosen; Choices choices; } Value;
typedef struct { char *name; TagMap depots; } Record;
typedef struct { uint64_t kind; Record *record; uint64_t dlc; char *name; } Found;
_Static_assert(sizeof(Tags) == 56 && sizeof(Tagged) == 64 && sizeof(Offer) == 72 && sizeof(Choices) == 64 && sizeof(Value) == 80, "layouts");

void crypto_init(void);
void http_init(void);
void log_start(const char *, int, char **);
void log_text(Buf *);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);
void buf_fmt(Buf *, const char *, ...);

const char *platform_name(int);
int platform_from_steam(const char *, size_t);
int platform_here(void);
int glimpse_mark(const char *);
uint32_t glimpse_systems(Depot *);

const char *intern(const char *);
void tags_add_system(Tags *, int);
void tags_set_other(Tags *, const char *, const char *);
void tags_clone(const Tags *, Tags *);
int tags_equal(const Tags *, const Tags *);
void tags_free(Tags *);
void tags_words(const Tags *, const Names *, Buf *);
void words_free(Buf *);
void select_tags(Depot **, size_t, Record *, TagMap *);
void tagmap_put(TagMap *, uint32_t, Tags *);
Tags *tagmap_get(const TagMap *, uint32_t);
void tagmap_clone(const TagMap *, TagMap *);
void tagmap_free(TagMap *);
void names_put(Names *, uint32_t, const char *);
const char *names_get(const Names *, uint32_t);
void names_free(Names *);
void dlc_name(const Names *, uint32_t, Buf *);
const char *selector_label(const Selector *);
int selector_equal(const Selector *, const Selector *);
void offer_of(const TagMap *, Offer *);
void offer_free(Offer *);
void offer_selectors(const Offer *, Buf *);
size_t offer_count(const Offer *, const Selector *);
void offer_values(const Offer *, const Selector *, const Choices *, Buf *);
void values_free(Buf *);
void offer_start(const Offer *, int, Choices *);
void choices_clone(const Choices *, Choices *);
int choices_equal(const Choices *, const Choices *);
void choices_free(Choices *);
void choices_set_other(Choices *, const char *, const char *);
void choices_remove_other(Choices *, const char *);
const char *choices_get_other(const Choices *, const char *);
void choices_without_insert(Choices *, uint32_t);
void choices_without_remove(Choices *, uint32_t);
int choices_without_has(const Choices *, uint32_t);
int select_fits(const Tags *, const Choices *);
int select_chosen(const Tags *, const Choices *);
void select_skip(const TagMap *, const Choices *, Buf *);
uint64_t select_dlc_size(const TagMap *, const Sized *, size_t, const Choices *, uint32_t);
uint64_t select_value_size(const TagMap *, const Sized *, size_t, const Choices *, const Selector *);
const char *arch_name(const char *);
const char *language_name(const char *);

Err *appinfo_parse(const char *, size_t, uint32_t, Record **);
void record_free(Record *);
Record *record_clone(const Record *);
void record_dlc(const Record *, const uint32_t *, size_t, Buf *);
int appinfo_bundled(Package *, Record **, Names *);
void *mirror_new(const char *);
Err *mirror_record(void *, uint32_t, Record **);
void mirror_free(void *);
void *lookup_start(const char *, uint32_t, const uint32_t *, size_t);
int lookup_found(void *, Found *);
int lookup_is_done(void *);
void lookup_drop(void *);

#define W (1u << WINDOWS)
#define M (1u << MAC)
#define L (1u << LINUX)

// ---------------------------------------------------------------------------
// Helpers

static Record *parse(const char *json, uint32_t app) {
    Record *record = NULL;
    Err *err = appinfo_parse(json, strlen(json), app, &record);
    if (err) { err_free(err); return NULL; }
    assert(record);
    return record;
}

static Tags for_systems(uint32_t mask) {
    Tags tags = {0};
    for (int system = 0; system < 3; system++)
        if (mask >> system & 1) tags_add_system(&tags, system);
    return tags;
}

static void put(TagMap *map, uint32_t id, Tags tags) { tagmap_put(map, id, &tags); }

// A depot with files of these names.
static Depot *depot_of(uint32_t id, const char **files, size_t count) {
    Depot *depot = calloc(1, sizeof *depot);
    depot->id = id;
    depot->entries = calloc(count + 1, sizeof(Entry));
    depot->nentries = depot->files = count;
    for (size_t i = 0; i < count; i++) {
        depot->entries[i].name = (char *)files[i];
        depot->entries[i].namelen = strlen(files[i]);
        depot->entries[i].size = 7;
    }
    return depot;
}

static void depot_free(Depot *depot) { free(depot->entries); free(depot); }

#define SYSTEMS(...) ({ const char *files[] = {__VA_ARGS__}; Depot *depot = depot_of(1, files, sizeof files / sizeof *files); \
    uint32_t systems = glimpse_systems(depot); depot_free(depot); systems; })

static int skips(const TagMap *tags, const Choices *choices, const uint32_t *want, size_t count, int line) {
    Buf ids = {0};
    select_skip(tags, choices, &ids);
    int same = ids.len == count * 4 && (count == 0 || !memcmp(ids.ptr, want, count * 4));
    if (!same) {
        printf("line %d: skip gave", line);
        for (size_t i = 0; i < ids.len / 4; i++) printf(" %u", ((uint32_t *)ids.ptr)[i]);
        printf("\n");
    }
    buf_free(&ids);
    return same;
}
#define SKIPS(tags, choices, ...) ({ uint32_t want[] = {0, ##__VA_ARGS__}; \
    skips(tags, choices, want + 1, sizeof want / sizeof *want - 1, __LINE__); })

static int selectors_are(const Offer *offer, const Selector *want, size_t count) {
    Buf found = {0};
    offer_selectors(offer, &found);
    int same = found.len == count * sizeof(Selector);
    for (size_t i = 0; same && i < count; i++) same = selector_equal((Selector *)found.ptr + i, want + i);
    buf_free(&found);
    return same;
}

// ---------------------------------------------------------------------------
// A local HTTP server, and the paths requested from it.

typedef const char *(*Reply)(const char *path, char **body);
static struct { int fd; char url[64]; Reply reply; pthread_mutex_t lock; char requests[256][32]; int count; } server;

static void *serve_one(void *arg) {
    int fd = (int)(intptr_t)arg;
    char request[4096];
    size_t have = 0;
    while (have < sizeof request - 1) {
        ssize_t got = read(fd, request + have, sizeof request - 1 - have);
        if (got <= 0) break;
        have += got;
        request[have] = 0;
        if (strstr(request, "\r\n\r\n")) break;
    }
    request[have] = 0;
    char path[64] = "";
    sscanf(request, "%*s %63s", path);
    char *body = NULL;
    const char *status = server.reply(path, &body);
    pthread_mutex_lock(&server.lock);
    snprintf(server.requests[server.count++], 32, "%.31s", path);
    pthread_mutex_unlock(&server.lock);
    char head[256];
    size_t length = body ? strlen(body) : 0;
    int n = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n", status, length);
    if (write(fd, head, n) == n && length) (void)!write(fd, body, length);
    free(body);
    close(fd);
    return NULL;
}

static void *serve_all(void *arg) {
    (void)arg;
    for (;;) {
        int fd = accept(server.fd, NULL, NULL);
        if (fd < 0) return NULL;
        pthread_t thread;
        pthread_create(&thread, NULL, serve_one, (void *)(intptr_t)fd);
        pthread_detach(thread);
    }
}

static void serve_with(Reply reply) {
    if (!server.fd) {
        pthread_mutex_init(&server.lock, NULL);
        server.fd = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t size = sizeof addr;
        assert(bind(server.fd, (struct sockaddr *)&addr, sizeof addr) == 0 && listen(server.fd, 64) == 0);
        assert(getsockname(server.fd, (struct sockaddr *)&addr, &size) == 0);
        snprintf(server.url, sizeof server.url, "http://127.0.0.1:%d", ntohs(addr.sin_port));
        pthread_t thread;
        pthread_create(&thread, NULL, serve_all, NULL);
        pthread_detach(thread);
    }
    pthread_mutex_lock(&server.lock);
    server.reply = reply;
    server.count = 0;
    pthread_mutex_unlock(&server.lock);
}

static void sleep_ms(int ms) { struct timespec ts = {ms / 1000, ms % 1000 * 1000000L}; nanosleep(&ts, NULL); }

// A record for app `app` named `name`, with `count` depots base + n of DLC dlc_base + n.
static char *record_json(uint32_t app, const char *name, uint32_t base, uint32_t dlc_base, int count) {
    Buf b = {0};
    buf_fmt(&b, "{\"status\": \"success\", \"data\": {\"%u\": {\"common\": {\"name\": \"%s\"}, \"depots\": {", (uint64_t)app, name);
    for (int n = 0; n < count; n++)
        buf_fmt(&b, "%s\"%u\": {\"dlcappid\": \"%u\"}", n ? ", " : "", (uint64_t)(base + n), (uint64_t)(dlc_base + n));
    buf_fmt(&b, "}}}}");
    return b.ptr;
}

// ---------------------------------------------------------------------------

static void guesses_what_a_depot_is_for_from_its_file_names(void) {
    assert(SYSTEMS("Game_Data/level0", "Game_Data/Managed/Code.DLL", "UnityPlayer.dll", "Game.exe") == W);
    // Unity's scripts are .dll files on every system.
    assert(SYSTEMS("Game_Data/Managed/Code.dll", "Game.x86_64", "lib/libogg.so.0.8", "notes.so.txt") == L);
    assert(SYSTEMS("Game.app/Contents/MacOS/Game", "Game.app/Contents/Frameworks/UnityPlayer.dylib",
                   "Game.app/Contents/Resources/Data/Managed/Code.dll") == M);
    // Proton: Windows programs and Linux libraries in one depot.
    assert(SYSTEMS("files/bin/wine64.exe", "files/lib/libwine.so") == (W | L));
    assert(SYSTEMS("bin/plugin.dll") == W);
    assert(SYSTEMS("pak0.pak", "readme.txt") == 0);

    assert(glimpse_mark("a/b/libfoo.so.1.2") == (LINUX | 256) && glimpse_mark("libfoo.so.") == (LINUX | 256));
    assert(glimpse_mark("libfoo.so.1a") == NO_PLATFORM && glimpse_mark("notes.so.txt") == NO_PLATFORM);
    assert(glimpse_mark("x.so.1/readme") == NO_PLATFORM);     // Only the file's own name counts.
    assert(glimpse_mark("Game.X86") == LINUX && glimpse_mark("Tool.AppImage") == LINUX && glimpse_mark("a.x86_64") == LINUX);
    assert(glimpse_mark("Game.APP/Contents/MacOS/Game.exe") == MAC && glimpse_mark("lib.DYLIB") == (MAC | 256));
    assert(glimpse_mark("setup.EXE") == WINDOWS && glimpse_mark("d3d.Dll") == (WINDOWS | 256) && glimpse_mark("exe") == NO_PLATFORM);
    // A folder with a program's name is no program.
    Entry folder = {.name = "Game.exe", .flags = 64};
    Depot depot = {.entries = &folder, .nentries = 1};
    assert(glimpse_systems(&depot) == 0);

    assert(!strcmp(platform_name(WINDOWS), "Windows") && !strcmp(platform_name(MAC), "macOS") && !strcmp(platform_name(LINUX), "Linux"));
    assert(platform_from_steam("windows", 7) == WINDOWS && platform_from_steam("macos", 5) == MAC);
    assert(platform_from_steam("linux", 5) == LINUX && platform_from_steam("linus", 5) == NO_PLATFORM);
    assert(platform_from_steam("", 0) == NO_PLATFORM && platform_from_steam("Windows", 7) == NO_PLATFORM);
    assert(platform_here() == LINUX);
}

/// over the hill's record, cut down: three systems, a redistributable
/// borrowed from another app, a DLC, and keys that are not depots.
static const char OVER_THE_HILL[] = "{\"status\": \"success\", \"data\": {\"2929250\": {\"appid\": \"2929250\","
    "\"common\": {\"name\": \"over the hill\", \"type\": \"Game\"},"
    "\"depots\": {"
    "\"228989\": {\"config\": {\"oslist\": \"windows\"}, \"depotfromapp\": \"228980\", \"sharedinstall\": \"1\"},"
    "\"2929251\": {\"config\": {\"oslist\": \"windows\"}, \"manifests\": {\"public\": {\"gid\": \"349154354192562690\", \"size\": \"4851685702\"}}},"
    "\"2929252\": {\"config\": {\"oslist\": \"linux\"}},"
    "\"2929253\": {\"config\": {\"oslist\": \"macos\"}},"
    "\"5208450\": {\"dlcappid\": \"5208450\"},"
    "\"branches\": {\"public\": {\"buildid\": \"26489201\", \"timebuildupdated\": \"1793981763\"},"
    "\"public-beta\": {\"buildid\": \"26489201\", \"description\": \"Preview of upcoming updates.\"}},"
    "\"privatebranches\": \"1\"}}}}";

/// A record with every kind of tag, as `parse` reads them.
static const char EVERY_TAG[] = "{\"status\": \"success\", \"data\": {\"100\": {"
    "\"depots\": {"
    "\"101\": {},"
    "\"102\": {\"config\": {\"oslist\": \"windows,linux\", \"osarch\": \"64\"}},"
    "\"103\": {\"config\": {\"oslist\": \"windows\", \"osarch\": \"32\"}},"
    "\"104\": {\"config\": {\"language\": \"german\"}},"
    "\"105\": {\"config\": {\"language\": \"english\"}},"
    "\"106\": {\"config\": {\"lowviolence\": \"1\"}},"
    "\"107\": {\"config\": {\"optionaldlc\": \"200\", \"oslist\": \"macos\"}},"
    "\"108\": {\"dlcappid\": \"300\"},"
    "\"109\": {\"dlcappid\": \"100\"},"
    "\"110\": {\"config\": {\"oslist\": \"\"}},"
    "\"baselanguages\": \"english,german\","
    "\"branches\": {\"public\": {\"buildid\": \"oops\"}}}}}}";

static void reads_an_apps_record(void) {
    Record *record = parse(OVER_THE_HILL, 2929250);
    assert(record && !strcmp(record->name, "over the hill"));
    uint32_t ids[] = {228989, 2929251, 2929252, 2929253, 5208450};
    assert(record->depots.count == 5);
    for (int i = 0; i < 5; i++) assert(record->depots.items[i].id == ids[i]);
    // A borrowed depot is tagged like any other; where it comes from is no tag.
    Tags windows = for_systems(W), mac = for_systems(M), dlc = {.has_dlc = 1, .dlc = 5208450}, none = {0};
    assert(tags_equal(tagmap_get(&record->depots, 228989), &windows));
    assert(tags_equal(tagmap_get(&record->depots, 2929253), &mac));
    assert(tags_equal(tagmap_get(&record->depots, 5208450), &dlc));
    assert(!tags_equal(tagmap_get(&record->depots, 5208450), &none) && !tagmap_get(&record->depots, 7));
    uint32_t depots[] = {2929251, 5208450, 99};
    Buf found = {0};
    record_dlc(record, depots, 3, &found);
    assert(found.len == 4 && *(uint32_t *)found.ptr == 5208450);
    buf_free(&found);
    // A copy says the same, and is its own.
    Record *copy = record_clone(record);
    record_free(record);
    assert(!strcmp(copy->name, "over the hill") && copy->depots.count == 5 && tags_equal(tagmap_get(&copy->depots, 2929253), &mac));
    record_free(copy);

    Record *every = parse(EVERY_TAG, 100);
    assert(every && !every->name && every->depots.count == 10);
    #define TAG(id) tagmap_get(&every->depots, id)
    assert(tags_equal(TAG(101), &none));
    Tags both = for_systems(W | L);
    both.arch = intern("64");
    assert(tags_equal(TAG(102), &both) && TAG(102)->nsys == 2 && TAG(102)->sys[0] == WINDOWS && TAG(102)->sys[1] == LINUX);
    assert(!strcmp(TAG(104)->language, "german"));
    assert(TAG(106)->low_violence);
    Tags mac_dlc = for_systems(M);
    mac_dlc.has_dlc = 1, mac_dlc.dlc = 200;
    assert(tags_equal(TAG(107), &mac_dlc));
    assert(TAG(108)->has_dlc && TAG(108)->dlc == 300);
    // Whoever has the app has its own ID, so that is no DLC.
    assert(tags_equal(TAG(109), &none));
    assert(tags_equal(TAG(110), &none));
    #undef TAG
    record_free(every);

    // A DLC's record may have no `common`, or nothing at all, as 512031's does.
    Record *bare = parse("{\"status\": \"success\", \"data\": {\"512031\": {\"appid\": \"512031\"}}}", 512031);
    assert(bare && !bare->name && bare->depots.count == 0);
    record_free(bare);
    assert(!parse("{\"data\": {\"512031\": {}}, \"status\": \"success\"}", 512031));
    assert(!parse("{\"status\": \"failed\", \"data\": {}}", 7));
    assert(!parse(OVER_THE_HILL, 7));
    assert(!parse("<html>", 7));

    Record *out = NULL;
    Err *err = appinfo_parse("<html>", 6, 7, &out);
    assert(err && !strcmp(err->msg, "the answer is not JSON") && err->cause && !out);
    err_free(err);
    err = appinfo_parse(OVER_THE_HILL, strlen(OVER_THE_HILL), 7, &out);
    assert(err && !strcmp(err->msg, "the mirror has no record of app 7") && !out);
    err_free(err);

    // Space round a value is no part of it; a value that is not text is none; the systems keep their order.
    Record *odd = parse("{\"status\": \"success\", \"data\": {\"5\": {\"common\": {\"name\": \"  Spaced out \\n\"}, \"depots\": {"
                        "\"1\": {\"config\": {\"oslist\": \" linux , windows,beos,linux\", \"osarch\": \" 64 \", \"language\": 7, \"lowviolence\": \"0\"}},"
                        "\"2\": {\"dlcappid\": \" 9 \", \"config\": {\"optionaldlc\": \"8\"}},"
                        "\"3\": {\"dlcappid\": \"x\", \"config\": {\"optionaldlc\": \"8\"}},"
                        "\"4\": {\"dlcappid\": \"4294967296\"}, \"+6\": {}, \"\": {}, \"99999999999\": {}, \"007\": {\"config\": []}}}}}", 5);
    assert(odd && !strcmp(odd->name, "Spaced out") && odd->depots.count == 5);
    Tags *one = tagmap_get(&odd->depots, 1);
    assert(one->systems == (W | L) && one->nsys == 2 && one->sys[0] == LINUX && one->sys[1] == WINDOWS);
    assert(!strcmp(one->arch, "64") && !one->language && !one->low_violence);
    assert(tagmap_get(&odd->depots, 2)->dlc == 9 && tagmap_get(&odd->depots, 3)->dlc == 8 && !tagmap_get(&odd->depots, 4)->has_dlc);
    assert(tagmap_get(&odd->depots, 7) && !tagmap_get(&odd->depots, 6));
    record_free(odd);
}

static void chooses_depots_by_steams_rule(void) {
    Record *record = parse(EVERY_TAG, 100);
    TagMap tags;
    tagmap_clone(&record->depots, &tags);
    record_free(record);
    Offer offer;
    offer_of(&tags, &offer);
    assert(offer.systems == (W | M | L));
    assert(offer.narchs == 2 && !strcmp(offer.archs[0], "32") && !strcmp(offer.archs[1], "64"));
    assert(offer.nlanguages == 2 && !strcmp(offer.languages[0], "german") && !strcmp(offer.languages[1], "english"));
    assert(offer.ndlc == 2 && offer.dlc[0] == 200 && offer.dlc[1] == 300 && offer.low_violence == 1 && offer.nother == 0);
    Selector all[] = {{SEL_SYSTEM}, {SEL_ARCH}, {SEL_LANGUAGE}, {SEL_LOW_VIOLENCE}, {SEL_DLC}};
    assert(selectors_are(&offer, all, 5));
    assert(offer_count(&offer, &all[0]) == 3 && offer_count(&offer, &all[1]) == 2 && offer_count(&offer, &all[2]) == 3);
    assert(offer_count(&offer, &all[3]) == 2 && offer_count(&offer, &all[4]) == 2);

    Choices start;
    offer_start(&offer, LINUX, &start);
    assert(start.has_system && start.system == LINUX && !strcmp(start.arch, "64") && !strcmp(start.language, "english"));
    assert(!start.low_violence && start.nwithout == 0);
    // Untagged depots are always chosen; 102 runs on Linux too; 107 is for macOS.
    assert(SKIPS(&tags, &start, 103, 104, 106, 107));

    Choices choices;
    choices_clone(&start, &choices);
    assert(choices_equal(&start, &choices));
    choices.system = WINDOWS;
    choices.arch = intern("32");
    assert(!choices_equal(&start, &choices));
    assert(SKIPS(&tags, &choices, 102, 104, 106, 107));
    choices.system = MAC;
    assert(SKIPS(&tags, &choices, 102, 103, 104, 106));
    choices_without_insert(&choices, 300);
    choices_without_insert(&choices, 200);
    choices_without_insert(&choices, 300);
    assert(choices.nwithout == 2 && choices.without[0] == 200 && choices_without_has(&choices, 300) && !choices_without_has(&choices, 250));
    assert(SKIPS(&tags, &choices, 102, 103, 104, 106, 107, 108));
    Choices copy;
    choices_clone(&choices, &copy);
    assert(choices_equal(&choices, &copy));
    choices_without_remove(&choices, 200);
    choices_without_remove(&choices, 200);
    assert(!choices_equal(&choices, &copy) && choices.nwithout == 1 && copy.nwithout == 2);
    choices_without_remove(&choices, 300);
    assert(choices.nwithout == 0 && !choices.without);
    choices_free(&choices);
    choices_free(&copy);
    // No extra language leaves out every depot with one; low violence adds its depots to the rest.
    choices_clone(&start, &choices);
    choices.language = NULL;
    choices.low_violence = 1;
    assert(SKIPS(&tags, &choices, 103, 104, 105, 107));
    choices_free(&choices);
    Choices nothing = {0};
    uint32_t untagged[] = {101, 109, 110};
    for (int i = 0; i < 3; i++) assert(select_chosen(tagmap_get(&tags, untagged[i]), &nothing));
    assert(!select_chosen(tagmap_get(&tags, 102), &nothing) && !select_fits(tagmap_get(&tags, 106), &nothing));
    assert(select_fits(tagmap_get(&tags, 108), &nothing));

    // The values of each kind, and which is chosen.
    Buf values = {0};
    offer_values(&offer, &all[0], &start, &values);
    Value *value = (Value *)values.ptr;
    assert(values.len == 3 * sizeof(Value) && !strcmp(value[0].name, "Windows") && !strcmp(value[1].name, "macOS"));
    assert(!value[0].chosen && value[2].chosen && !value[0].none && value[0].choices.system == WINDOWS && !strcmp(value[0].choices.arch, "64"));
    values_free(&values);
    offer_values(&offer, &all[1], &start, &values);
    value = (Value *)values.ptr;
    assert(values.len == 2 * sizeof(Value) && !strcmp(value[0].name, "32-bit") && !strcmp(value[1].name, "64-bit") && value[1].chosen);
    values_free(&values);
    offer_values(&offer, &all[2], &start, &values);
    value = (Value *)values.ptr;
    assert(values.len == 3 * sizeof(Value) && !strcmp(value[0].name, "No extra") && value[0].none && !value[0].chosen);
    assert(!strcmp(value[1].name, "German") && !strcmp(value[2].name, "English") && value[2].chosen && !value[1].choices.low_violence);
    values_free(&values);
    offer_values(&offer, &all[3], &start, &values);
    value = (Value *)values.ptr;
    assert(values.len == 2 * sizeof(Value) && !strcmp(value[0].name, "Off") && value[0].chosen && !strcmp(value[1].name, "On"));
    assert(value[1].choices.low_violence == 1 && !value[1].chosen);
    values_free(&values);
    offer_values(&offer, &all[4], &start, &values);
    assert(values.len == 0);
    values_free(&values);

    choices_free(&start);
    offer_free(&offer);
    tagmap_free(&tags);
}

static void a_kind_with_one_value_is_hidden_but_applies(void) {
    // Bodycam: a game depot with no tags and two Windows redistributables,
    // opened on Linux.
    TagMap tags = {0};
    put(&tags, 2406771, (Tags){0});
    put(&tags, 228990, for_systems(W));
    put(&tags, 228989, for_systems(W));
    assert(tags.count == 3 && tags.items[0].id == 228989 && tags.items[2].id == 2406771);
    Offer offer;
    offer_of(&tags, &offer);
    assert(selectors_are(&offer, NULL, 0));
    Choices start;
    offer_start(&offer, LINUX, &start);
    assert(start.has_system && start.system == WINDOWS);
    assert(SKIPS(&tags, &start));
    choices_free(&start), offer_free(&offer), tagmap_free(&tags);
    // Only 64-bit: nothing else to choose, and the 64-bit depot stays.
    put(&tags, 1, (Tags){.arch = intern("64")});
    offer_of(&tags, &offer);
    assert(selectors_are(&offer, NULL, 0));
    offer_start(&offer, NO_PLATFORM, &start);
    assert(!start.has_system && SKIPS(&tags, &start));
    choices_free(&start), offer_free(&offer), tagmap_free(&tags);
    // A language is shown however few there are, as "No extra" can be chosen instead.
    put(&tags, 1, (Tags){.language = intern("german")});
    put(&tags, 2, (Tags){0});
    offer_of(&tags, &offer);
    Selector language = {SEL_LANGUAGE};
    assert(selectors_are(&offer, &language, 1));
    // With no English, no extra language is chosen at first.
    offer_start(&offer, NO_PLATFORM, &start);
    assert(SKIPS(&tags, &start, 1));
    choices_free(&start), offer_free(&offer), tagmap_free(&tags);
    // A system that is not here starts on the first, in the order Windows, macOS, Linux.
    put(&tags, 1, for_systems(L));
    put(&tags, 2, for_systems(W));
    offer_of(&tags, &offer);
    offer_start(&offer, NO_PLATFORM, &start);
    assert(start.has_system && start.system == WINDOWS);
    offer_start(&offer, LINUX, &start);
    assert(start.system == LINUX);
    offer_start(&offer, MAC, &start);
    assert(start.system == WINDOWS);
    // An architecture other than 64-bit starts on the first.
    offer_free(&offer), tagmap_free(&tags);
    put(&tags, 1, (Tags){.arch = intern("arm")});
    put(&tags, 2, (Tags){.arch = intern("32")});
    offer_of(&tags, &offer);
    offer_start(&offer, NO_PLATFORM, &start);
    assert(!strcmp(start.arch, "32"));
    offer_free(&offer), tagmap_free(&tags);
}

static void sizes_what_each_dlc_adds(void) {
    TagMap tags = {0};
    put(&tags, 1, (Tags){0});
    put(&tags, 2, for_systems(W));
    put(&tags, 3, for_systems(L));
    Tags four = for_systems(L), five = for_systems(W);
    four.has_dlc = five.has_dlc = 1, four.dlc = five.dlc = 9;
    put(&tags, 4, four);
    put(&tags, 5, five);
    Sized sizes[] = {{1, 1}, {2, 10}, {3, 100}, {4, 1000}, {5, 10000}};
    Offer offer;
    offer_of(&tags, &offer);
    Choices choices;
    offer_start(&offer, LINUX, &choices);
    assert(select_dlc_size(&tags, sizes, 5, &choices, 9) == 1000);
    Choices windows;
    choices_clone(&choices, &windows);
    windows.system = WINDOWS;
    assert(select_dlc_size(&tags, sizes, 5, &windows, 9) == 10000);
    // What a DLC adds does not depend on whether it is ticked.
    choices_without_insert(&choices, 9);
    assert(select_dlc_size(&tags, sizes, 5, &choices, 9) == 1000);
    assert(select_dlc_size(&tags, sizes, 5, &choices, 8) == 0 && select_dlc_size(&tags, sizes, 3, &choices, 9) == 0);
    choices_free(&choices), choices_free(&windows), offer_free(&offer), tagmap_free(&tags);
}

static void works_out_systems_from_the_files_without_a_record(void) {
    const char *one[] = {"Game.exe"}, *two[] = {"Game.x86_64"}, *three[] = {"data.pak"}, *four[] = {"bin/wine.exe", "lib/libwine.so"};
    Depot *depots[] = {depot_of(4, four, 2), depot_of(1, one, 1), depot_of(2, two, 1), depot_of(3, three, 1)};
    TagMap tags;
    select_tags(depots, 4, NULL, &tags);
    Tags none = {0};
    assert(tags.count == 4 && tags.items[0].id == 1 && tags_equal(tagmap_get(&tags, 3), &none));
    assert(tagmap_get(&tags, 4)->systems == (W | L) && tagmap_get(&tags, 4)->nsys == 2);
    Offer offer;
    offer_of(&tags, &offer);
    assert(offer.systems == (W | L));
    Selector system = {SEL_SYSTEM};
    assert(selectors_are(&offer, &system, 1));
    Choices start;
    offer_start(&offer, LINUX, &start);
    assert(SKIPS(&tags, &start, 1));
    offer_start(&offer, WINDOWS, &start);
    assert(SKIPS(&tags, &start, 2));
    offer_free(&offer), tagmap_free(&tags);

    // With a record, a depot it does not list has no tags, and the files say nothing.
    Record *record = parse("{\"status\": \"success\", \"data\": {\"9\": {\"depots\": {\"1\": {\"config\": {\"oslist\": \"macos\", \"tier\": \"x\"}}}}}}", 9);
    select_tags(depots, 4, record, &tags);
    record_free(record);
    assert(tags.count == 4 && tagmap_get(&tags, 1)->systems == M && tagmap_get(&tags, 1)->nother == 1);
    assert(tags_equal(tagmap_get(&tags, 2), &none) && tags_equal(tagmap_get(&tags, 4), &none));
    tagmap_free(&tags);
    for (int i = 0; i < 4; i++) depot_free(depots[i]);
}

static void offers_kinds_of_tag_it_does_not_know(void) {
    Record *record = parse("{\"status\": \"success\", \"data\": {\"100\": {\"depots\": {"
        "\"1\": {}, \"2\": {\"config\": {\"realm\": \"steamchina\"}}, \"3\": {\"config\": {\"oslist\": \"linux\", \"tier\": \"b\"}},"
        "\"4\": {\"config\": {\"tier\": \"a\"}}, \"5\": {\"config\": {\"tier\": \"\"}}}}}}", 100);
    TagMap *tags = &record->depots;
    Tags *three = tagmap_get(tags, 3);
    assert(three->nother == 1 && !strcmp(three->other[0].kind, "tier") && !strcmp(three->other[0].value, "b"));
    assert(tagmap_get(tags, 5)->nother == 0);       // An empty value is no tag.
    Buf words = {0};
    tags_words(three, NULL, &words);
    assert(words.len == 16 && !strcmp(((char **)words.ptr)[0], "Linux") && !strcmp(((char **)words.ptr)[1], "tier: b"));
    words_free(&words);

    // Each is a selector under Steam's own name for it, after the kinds known.
    Offer offer;
    offer_of(tags, &offer);
    // Depot 3 is the only one with a system, so there is no choice of system.
    Selector kinds[] = {{SEL_OTHER, "realm"}, {SEL_OTHER, "tier"}};
    assert(selectors_are(&offer, kinds, 2));
    assert(!strcmp(selector_label(&kinds[0]), "realm"));
    assert(offer_count(&offer, &kinds[0]) == 2 && offer_count(&offer, &kinds[1]) == 3);
    Selector unknown = {SEL_OTHER, "nothing"};
    assert(offer_count(&offer, &unknown) == 1 && !selector_equal(&unknown, &kinds[0]));
    // One value is a switch that starts off; several are a choice that starts on the first.
    Choices start;
    offer_start(&offer, NO_PLATFORM, &start);
    assert(start.nother == 1 && !strcmp(start.other[0].kind, "tier") && !strcmp(start.other[0].value, "a"));
    assert(SKIPS(tags, &start, 2, 3));
    Choices choices;
    choices_clone(&start, &choices);
    choices_set_other(&choices, "tier", "b");
    choices_set_other(&choices, "realm", "steamchina");
    assert(choices.nother == 2 && !strcmp(choices.other[0].kind, "realm") && !strcmp(choices_get_other(&choices, "tier"), "b"));
    assert(SKIPS(tags, &choices, 4));
    choices_remove_other(&choices, "tier");
    choices_remove_other(&choices, "realm");
    choices_remove_other(&choices, "realm");
    assert(choices.nother == 0 && !choices_get_other(&choices, "tier"));
    assert(SKIPS(tags, &choices, 2, 3, 4));
    choices_free(&choices);

    // "None" first, then the values as Steam wrote them.
    Buf values = {0};
    offer_values(&offer, &kinds[1], &start, &values);
    Value *value = (Value *)values.ptr;
    assert(values.len == 3 * sizeof(Value) && !strcmp(value[0].name, "None") && value[0].none && !value[0].chosen);
    assert(value[0].choices.nother == 0 && !strcmp(value[1].name, "a") && value[1].chosen && !strcmp(value[2].name, "b"));
    assert(!value[2].chosen && !strcmp(choices_get_other(&value[2].choices, "tier"), "b"));
    Sized sizes[] = {{1, 1}, {2, 10}, {3, 100}, {4, 1000}, {5, 10000}};
    assert(select_value_size(tags, sizes, 5, &value[1].choices, &kinds[1]) == 1000);
    assert(select_value_size(tags, sizes, 5, &value[2].choices, &kinds[1]) == 100);
    values_free(&values);
    offer_values(&offer, &kinds[0], &start, &values);
    value = (Value *)values.ptr;
    assert(values.len == 2 * sizeof(Value) && value[0].chosen && !strcmp(value[1].name, "steamchina") && value[1].choices.nother == 2);
    values_free(&values);
    choices_free(&start);
    offer_free(&offer);
    record_free(record);

    // "None" counts: 10 values and None are 11 to choose from. So does "No extra".
    const char *names[10];
    char text[10][4];
    for (int i = 0; i < 10; i++) snprintf(text[i], 4, "v%02d", i), names[i] = intern(text[i]);
    OfferKind tier = {intern("tier"), names, 10};
    Offer made = {.other = &tier, .nother = 1};
    assert(offer_count(&made, &kinds[1]) == 11);
    Offer spoken = {.languages = names, .nlanguages = 10};
    Selector language = {SEL_LANGUAGE};
    assert(offer_count(&spoken, &language) == 11);
    // Every tile kind in the order of `selectors`, DLC last.
    uint32_t dlc[] = {7, 8};
    OfferKind others[] = {{intern("a"), names, 10}, {intern("b"), names, 3}, {intern("c"), names, 0}};
    Offer full = {.systems = W | L, .low_violence = 1, .archs = names, .narchs = 2, .languages = names, .nlanguages = 10,
                  .other = others, .nother = 3, .dlc = dlc, .ndlc = 2};
    Selector order[] = {{SEL_SYSTEM}, {SEL_ARCH}, {SEL_LANGUAGE}, {SEL_LOW_VIOLENCE}, {SEL_OTHER, "a"}, {SEL_OTHER, "b"}, {SEL_DLC}};
    assert(selectors_are(&full, order, 7));
}

static void sizes_what_each_value_adds(void) {
    TagMap tags = {0};
    put(&tags, 1, (Tags){0});
    put(&tags, 2, (Tags){.language = intern("german")});
    put(&tags, 3, (Tags){.language = intern("english")});
    Tags four = for_systems(L), five = for_systems(W);
    four.language = five.language = intern("english");
    put(&tags, 4, four);
    put(&tags, 5, five);
    put(&tags, 6, (Tags){.language = intern("german"), .has_dlc = 1, .dlc = 9});
    Sized sizes[] = {{1, 1}, {2, 10}, {3, 100}, {4, 1000}, {5, 10000}, {6, 100000}};
    Offer offer;
    offer_of(&tags, &offer);
    Choices choices;
    offer_start(&offer, LINUX, &choices);
    Selector language = {SEL_LANGUAGE}, system = {SEL_SYSTEM}, dlc = {SEL_DLC};
    // Each under the other choices: English on Linux leaves out the Windows depot.
    Buf values = {0};
    offer_values(&offer, &language, &choices, &values);
    Value *value = (Value *)values.ptr;
    assert(values.len == 3 * sizeof(Value));
    assert(!strcmp(value[0].name, "No extra") && !value[0].chosen && select_value_size(&tags, sizes, 6, &value[0].choices, &language) == 0);
    assert(!strcmp(value[1].name, "German") && !value[1].chosen && select_value_size(&tags, sizes, 6, &value[1].choices, &language) == 100010);
    assert(!strcmp(value[2].name, "English") && value[2].chosen && select_value_size(&tags, sizes, 6, &value[2].choices, &language) == 1100);
    values_free(&values);
    // What all the DLC add under the choices.
    Choices german;
    choices_clone(&choices, &german);
    german.language = intern("german");
    assert(select_value_size(&tags, sizes, 6, &german, &dlc) == 100000 && select_value_size(&tags, sizes, 6, &choices, &dlc) == 0);
    choices_free(&german);
    // A DLC left out adds nothing to its language.
    choices_without_insert(&choices, 9);
    offer_values(&offer, &language, &choices, &values);
    value = (Value *)values.ptr;
    assert(!strcmp(value[1].name, "German") && select_value_size(&tags, sizes, 6, &value[1].choices, &language) == 10);
    values_free(&values);
    // A system adds the depots only for it.
    offer_values(&offer, &system, &choices, &values);
    value = (Value *)values.ptr;
    assert(values.len == 2 * sizeof(Value));
    assert(!strcmp(value[0].name, "Windows") && !value[0].chosen && select_value_size(&tags, sizes, 6, &value[0].choices, &system) == 10000);
    assert(!strcmp(value[1].name, "Linux") && value[1].chosen && select_value_size(&tags, sizes, 6, &value[1].choices, &system) == 1000);
    values_free(&values);
    choices_free(&choices), offer_free(&offer), tagmap_free(&tags);
}

static void names_and_words(void) {
    assert(!strcmp(language_name("koreana"), "Korean") && !strcmp(language_name("english"), "English"));
    assert(!strcmp(language_name("indonesian"), "Indonesian") && !strcmp(language_name("latam"), "Spanish (Latin America)"));
    assert(!strcmp(language_name("klingon"), "klingon") && !strcmp(language_name(""), "") && !strcmp(language_name("English"), "English"));
    assert(!strcmp(arch_name("64"), "64-bit") && arch_name("64") == arch_name("64"));
    char local[] = "german";
    assert(intern(local) == intern("german") && intern(local) != local && intern("") == intern(""));
    Selector kinds[] = {{SEL_SYSTEM}, {SEL_ARCH}, {SEL_LANGUAGE}, {SEL_LOW_VIOLENCE}, {SEL_OTHER, "tier"}, {SEL_DLC}};
    const char *labels[] = {"System", "Architecture", "Language", "Low violence", "tier", "DLC"};
    for (int i = 0; i < 6; i++) assert(!strcmp(selector_label(&kinds[i]), labels[i]) && selector_equal(&kinds[i], &kinds[i]));
    assert(!selector_equal(&kinds[0], &kinds[1]));

    Names names = {0};
    names_put(&names, 30, "Third");
    names_put(&names, 10, "First");
    names_put(&names, 20, "Second");
    names_put(&names, 10, "First again");
    assert(names.count == 3 && !strcmp(names_get(&names, 10), "First again") && !strcmp(names_get(&names, 30), "Third") && !names_get(&names, 15));
    Buf text = {0};
    dlc_name(&names, 20, &text);
    dlc_name(&names, 21, &text);
    dlc_name(NULL, 22, &text);
    assert(!strcmp(text.ptr, "SecondDLC 21DLC 22"));
    buf_free(&text);

    // Every kind of tag, in the words the selectors use.
    Tags tags = for_systems(L | W);
    tags.arch = intern("64"), tags.language = intern("schinese"), tags.low_violence = 1, tags.has_dlc = 1, tags.dlc = 20;
    tags_set_other(&tags, "tier", "b");
    tags_set_other(&tags, "realm", "steamchina");
    tags_set_other(&tags, "tier", "c");
    Buf words = {0};
    tags_words(&tags, &names, &words);
    const char *want[] = {"Windows", "Linux", "64-bit", "Chinese (Simplified)", "Low violence", "realm: steamchina", "tier: c", "Second"};
    assert(words.len == 8 * sizeof(char *));
    for (int i = 0; i < 8; i++) assert(!strcmp(((char **)words.ptr)[i], want[i]));
    words_free(&words);
    Tags copy;
    tags_clone(&tags, &copy);
    assert(tags_equal(&tags, &copy) && copy.other != tags.other);
    tags_set_other(&copy, "tier", "d");
    assert(!tags_equal(&tags, &copy));
    tags_free(&copy), tags_free(&tags);
    Tags none = {0};
    tags_words(&none, NULL, &words);
    assert(words.len == 0);
    words_free(&words);
    names_free(&names);
}

static void a_package_that_carries_the_record_needs_no_mirror(void) {
    const char *files[] = {"data.pak"};
    Depot *depots[] = {depot_of(123, files, 1), depot_of(124, files, 1)};
    PackRecord records[] = {
        {555, "{\"status\": \"success\", \"data\": {\"555\": {\"common\": {\"name\": \"Carried DLC\"}}}}"},
        {556, "{\"status\": \"success\", \"data\": {\"556\": {\"appid\": \"556\"}}}"},
        {2862860, "{\"status\": \"success\", \"data\": {\"2862860\": {\"common\": {\"name\": \"Carried\"}, \"depots\": {"
                  "\"123\": {\"dlcappid\": \"555\"}, \"124\": {\"dlcappid\": \"556\"}, \"125\": {\"dlcappid\": \"557\"}}}}}"},
    };
    Package package = {.refs = 1, .has_app = 1, .app = 2862860, .depots = depots, .ndepots = 2, .records = records, .nrecords = 3};
    Record *carried = NULL;
    Names names;
    assert(appinfo_bundled(&package, &carried, &names) == 1);
    assert(!strcmp(carried->name, "Carried") && carried->depots.count == 3);
    assert(names.count == 1 && !strcmp(names_get(&names, 555), "Carried DLC"));
    record_free(carried);
    names_free(&names);

    // A record that is no use is passed over, and so is a package without one, or without an app.
    carried = NULL;
    records[2].json = "<html>";
    assert(appinfo_bundled(&package, &carried, &names) == 0 && !carried);
    package.nrecords = 2;
    assert(appinfo_bundled(&package, &carried, &names) == 0);
    package.nrecords = 3, package.has_app = 0;
    assert(appinfo_bundled(&package, &carried, &names) == 0);
    depot_free(depots[0]), depot_free(depots[1]);
}

static char *game_record;
static const char *sixty_four_reply(const char *path, char **body) {
    if (!strcmp(path, "/10")) { *body = strdup(game_record); return "200 OK"; }
    if (!strcmp(path, "/2001")) { *body = strdup("{\"status\": \"success\", \"data\": {\"2001\": {\"appid\": \"2001\"}}}"); return "200 OK"; }
    if (!strcmp(path, "/2002")) return "503 Unavailable";
    char name[32];
    snprintf(name, sizeof name, "Pack %s", path + 1);
    *body = record_json(atoi(path + 1), name, 0, 0, 0);
    return "200 OK";
}

static void looks_up_the_app_then_the_names_of_at_most_64_of_its_dlc(void) {
    game_record = record_json(10, "Game", 1000, 2000, 70);
    serve_with(sixty_four_reply);
    // Only the DLC of depots in the package count.
    uint32_t depots[71];
    for (int n = 0; n < 70; n++) depots[n] = 1000 + n;
    depots[70] = 5;
    char base[80];
    snprintf(base, sizeof base, "%s//", server.url);      // Slashes at the end are no part of it.
    void *lookup = lookup_start(base, 10, depots, 71);
    Found found[80];
    int count = 0;
    time_t started = time(NULL);
    while (!lookup_is_done(lookup)) {
        assert(time(NULL) - started < 10);
        while (lookup_found(lookup, &found[count])) count++;
        sleep_ms(10);
    }
    assert(!lookup_found(lookup, &found[count]));
    assert(count == 63 && found[0].kind == 0 && found[0].record && !strcmp(found[0].record->name, "Game"));
    assert(found[0].record->depots.count == 70);
    // 2001 has no name and 2002 fails; both show as their ID.
    assert(found[1].kind == 1 && found[1].dlc == 2000 && !strcmp(found[1].name, "Pack 2000"));
    assert(found[2].dlc == 2003 && found[62].dlc == 2063 && !strcmp(found[62].name, "Pack 2063"));
    assert(server.count == 65);
    record_free(found[0].record);
    for (int i = 1; i < count; i++) free(found[i].name);
    lookup_drop(lookup);
    free(game_record);
}

static const char *late_reply(const char *path, char **body) {
    if (!strcmp(path, "/10")) {
        sleep_ms(400);
        *body = record_json(10, "First", 11, 12, 1);
    } else if (!strcmp(path, "/20")) {
        *body = record_json(20, "Second", 0, 0, 0);
    } else {
        *body = record_json(12, "First's DLC", 0, 0, 0);
    }
    return "200 OK";
}

static void a_lookup_for_an_earlier_package_changes_nothing(void) {
    // The first app's record comes late, after the second's, and has a DLC to look up.
    serve_with(late_reply);
    uint32_t first_depot = 11, second_depot = 21;
    void *first = lookup_start(server.url, 10, &first_depot, 1);
    sleep_ms(50);
    lookup_drop(first);     // Another package is opened: this returns at once.
    void *second = lookup_start(server.url, 20, &second_depot, 1);
    Found found;
    Record *record = NULL;
    int taken = 0;
    time_t started = time(NULL);
    while (!lookup_is_done(second)) {
        assert(time(NULL) - started < 10);
        while (lookup_found(second, &found)) {
            assert(found.kind == 0 && !record);
            record = found.record;
            taken++;
        }
        sleep_ms(10);
    }
    assert(taken == 1 && record && !strcmp(record->name, "Second"));
    record_free(record);
    sleep_ms(800);      // The first app's record has come by now.
    assert(!lookup_found(second, &found));
    // The first lookup stopped once its record came, without looking up the DLC.
    assert(server.count == 2);
    int ten = !strcmp(server.requests[0], "/10") || !strcmp(server.requests[1], "/10");
    int twenty = !strcmp(server.requests[0], "/20") || !strcmp(server.requests[1], "/20");
    assert(ten && twenty);
    lookup_drop(second);

    // Let go before anything was taken: what was found is freed with it.
    void *unread = lookup_start(server.url, 20, &second_depot, 1);
    sleep_ms(300);
    lookup_drop(unread);
    lookup_drop(NULL);

    // A mirror that cannot be reached gives no record, and the lookup still ends.
    void *nowhere = lookup_start("http://127.0.0.1:1", 20, &second_depot, 1);
    started = time(NULL);
    taken = 0;
    while (!lookup_is_done(nowhere)) {
        assert(time(NULL) - started < 15);
        while (lookup_found(nowhere, &found)) { assert(found.kind == 0 && !found.record); taken++; }
        sleep_ms(10);
    }
    assert(taken == 1);
    lookup_drop(nowhere);

    void *mirror = mirror_new(server.url);
    Err *err = mirror_record(mirror, 12, &record);       // Its answer is for app 12.
    assert(!err && !strcmp(record->name, "First's DLC"));
    record_free(record);
    serve_with(sixty_four_reply);
    record = NULL;
    err = mirror_record(mirror, 2002, &record);
    assert(err && !strcmp(err->msg, "could not look up app 2002") && err->cause && err->cause->kind == 2 && !record);
    err_free(err);
    err = mirror_record(mirror, 2001, &record);
    assert(!err && !record->name);
    record_free(record);
    mirror_free(mirror);
}

static void asks_the_real_mirror(void) {
    void *mirror = mirror_new("https://api.steamcmd.net/v1/info");
    uint32_t apps[] = {2440760, 289070};
    for (int a = 0; a < 2; a++) {
        Record *record = NULL;
        Err *err = mirror_record(mirror, apps[a], &record);
        if (err) {
            Buf text = {0};
            buf_fmt(&text, "%e", err);
            printf("mirror: app %u: %s\n", apps[a], text.ptr);
            buf_free(&text);
            err_free(err);
            continue;
        }
        printf("mirror: app %u is %s, %zu depots\n", apps[a], record->name ? record->name : "(no name)", record->depots.count);
        for (size_t i = 0; i < record->depots.count && i < 12; i++) {
            Buf words = {0};
            tags_words(&record->depots.items[i].tags, NULL, &words);
            printf("  depot %lu:", record->depots.items[i].id);
            for (size_t w = 0; w < words.len / 8; w++) printf(" [%s]", ((char **)words.ptr)[w]);
            printf("\n");
            words_free(&words);
        }
        Offer offer;
        offer_of(&record->depots, &offer);
        Choices start;
        offer_start(&offer, platform_here(), &start);
        Buf selectors = {0}, skip = {0};
        offer_selectors(&offer, &selectors);
        for (size_t s = 0; s < selectors.len / sizeof(Selector); s++) {
            Selector *selector = (Selector *)selectors.ptr + s;
            printf("  %s (%zu):", selector_label(selector), offer_count(&offer, selector));
            Buf values = {0};
            offer_values(&offer, selector, &start, &values);
            for (size_t v = 0; v < values.len / sizeof(Value) && v < 8; v++) {
                Value *value = (Value *)values.ptr + v;
                printf(" %s%s", value->name, value->chosen ? "*" : "");
            }
            values_free(&values);
            printf("\n");
        }
        select_skip(&record->depots, &start, &skip);
        printf("  %zu DLC; %zu of %zu depots left out at first\n", offer.ndlc, skip.len / 4, record->depots.count);
        assert(record->name && record->depots.count > 0);
        buf_free(&selectors), buf_free(&skip);
        choices_free(&start), offer_free(&offer);
        record_free(record);
    }
    mirror_free(mirror);
}

int main(int argc, char **argv) {
    crypto_init();
    http_init();
    log_start("test", argc, argv);
    guesses_what_a_depot_is_for_from_its_file_names();
    reads_an_apps_record();
    chooses_depots_by_steams_rule();
    a_kind_with_one_value_is_hidden_but_applies();
    sizes_what_each_dlc_adds();
    works_out_systems_from_the_files_without_a_record();
    offers_kinds_of_tag_it_does_not_know();
    sizes_what_each_value_adds();
    names_and_words();
    a_package_that_carries_the_record_needs_no_mirror();
    looks_up_the_app_then_the_names_of_at_most_64_of_its_dlc();
    a_lookup_for_an_earlier_package_changes_nothing();
    if (argc > 1) asks_the_real_mirror();
    sleep_ms(200);      // Let the lookups' threads finish.

    Buf log = {0};
    log_text(&log);
    assert(strstr(log.ptr, "appinfo: looking up the names of only 64 of 70 DLC"));
    assert(strstr(log.ptr, "appinfo: the package's own record of app 2862860 is no use: the answer is not JSON: invalid JSON at byte 0"));
    assert(strstr(log.ptr, "appinfo: app 2862860 is Some(\"Carried\") by the package's own record: 3 depots, 1 DLC names"));
    assert(strstr(log.ptr, "appinfo: app 2001 is None: 0 depots, in "));
    assert(strstr(log.ptr, "appinfo: app 2002: http status: 503"));
    assert(strstr(log.ptr, "/20\n") && strstr(log.ptr, "appinfo: GET http://127.0.0.1:"));
    if (argc > 2) printf("%s", log.ptr);
    buf_free(&log);
    printf("model: ok\n");
    return 0;
}
