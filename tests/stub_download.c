// Stand-ins for src/download.asm, so that the window (src/gui*.asm) can be
// linked and tried apart from the download engine, with no network.
//
// A check really looks at the folder: a chunk counts as there if the file
// holds its bytes (its SHA-1, by src/crypto.asm). A download fetches
// nothing: it shows the numbers the test sets and runs until it is paused.
// The `stub` variables script the rest.
//
// A test includes this file, to have the layouts below and the script.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// The layouts of src/rt.inc and src/defs.inc, as C sees them.
#include <stddef.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
typedef struct { uint8_t sha[20]; uint32_t sum; uint64_t offset; uint32_t size, pad; } Chunk;
typedef struct { char *name; uint64_t size; Chunk *chunks; uint32_t nchunks, flags; uint64_t namelen; } Entry;
typedef struct {
    uint32_t id, has_created; uint64_t manifest, created; char *name; uint8_t key[32];
    Entry *entries; uint64_t nentries, files, size;
} Depot;
typedef struct { uint64_t app; char *json; } PackRecord;
typedef struct {
    uint64_t refs; void *parent; void *arena[3]; uint32_t has_app, app; char *app_name, *build;
    Depot **depots; uint64_t ndepots; PackRecord *records; uint64_t nrecords; char **warnings; uint64_t nwarnings;
} Package;
typedef struct {
    uint64_t refs, total, done, fetched, received, elsewhere;
    uint32_t local, update, stop, pad;
    char mutex[40];
    Buf lines;
} Progress;
typedef struct { uint64_t files, bytes, fetched, reused, paused; void *on_disk; } Summary;
typedef struct { uint32_t has_speed, has_left; double speed, left; } Rates;

struct Stub {
    int scripted;                   // show the numbers below rather than what the folder holds
    uint64_t total, done, fetched, received, elsewhere;
    uint32_t local, update;
    int hold;                       // a check does not end until it is stopped
    const char *fail;               // a check or a download fails, with these words as the cause
    Rates rates;                    // what the meter says
    // What happened.
    int checks, downloads;
    int last_previous;              // the last check or download was given an earlier check
    int live_on_disk;               // OnDisk records not yet released
};


Err *err_make(Err *, const char *, ...);
void sha1(const void *, size_t, uint8_t *);
void buf_fmt(Buf *, const char *, ...);

struct Stub stub;

struct OnDisk { long refs; };

static void nap(int ms) { struct timespec ts = {ms / 1000, ms % 1000 * 1000000L}; nanosleep(&ts, NULL); }

void *ondisk_ref(void *on_disk) {
    __sync_fetch_and_add(&((struct OnDisk *)on_disk)->refs, 1);
    return on_disk;
}

void ondisk_release(void *on_disk) {
    if (!on_disk) return;
    if (__sync_sub_and_fetch(&((struct OnDisk *)on_disk)->refs, 1) == 0) {
        __sync_fetch_and_sub(&stub.live_on_disk, 1);
        free(on_disk);
    }
}

static void *ondisk_new(void) {
    struct OnDisk *on_disk = calloc(1, sizeof *on_disk);
    on_disk->refs = 1;
    __sync_fetch_and_add(&stub.live_on_disk, 1);
    return on_disk;
}

// How much of the package is in the folder, chunk by chunk.
static void look(Package *package, const char *output, uint64_t *total, uint64_t *done) {
    *total = *done = 0;
    for (uint64_t d = 0; d < package->ndepots; d++) {
        Depot *depot = package->depots[d];
        for (uint64_t e = 0; e < depot->nentries; e++) {
            Entry *entry = &depot->entries[e];
            if (entry->flags & 64) continue;
            *total += entry->size;
            char path[4096];
            snprintf(path, sizeof path, "%s/%s", output, entry->name);
            FILE *file = fopen(path, "rb");
            if (!file) continue;
            for (uint32_t c = 0; c < entry->nchunks; c++) {
                Chunk *chunk = &entry->chunks[c];
                uint8_t *data = malloc(chunk->size + 1), digest[20];
                if (fseek(file, (long)chunk->offset, SEEK_SET) == 0 && fread(data, 1, chunk->size, file) == chunk->size) {
                    sha1(data, chunk->size, digest);
                    if (!memcmp(digest, chunk->sha, 20)) *done += chunk->size;
                }
                free(data);
            }
            fclose(file);
        }
    }
}

static void show(Progress *progress, Package *package, const char *output) {
    uint64_t total, done;
    look(package, output, &total, &done);
    progress->total = stub.scripted ? stub.total : total;
    progress->done = stub.scripted ? stub.done : done;
    if (stub.scripted) {
        progress->fetched = stub.fetched;
        progress->received = stub.received;
        progress->elsewhere = stub.elsewhere;
        progress->local = stub.local;
        progress->update = stub.update;
    }
}

Err *download_check(Package *package, const char *output, void *previous, Progress *progress, void **on_disk) {
    __sync_fetch_and_add(&stub.checks, 1);
    stub.last_previous = previous != NULL;
    *on_disk = NULL;
    show(progress, package, output);
    if (stub.fail) return err_make(err_make(NULL, "%s", stub.fail), "could not read %s", output);
    while (stub.hold && !progress->stop) nap(5);
    if (progress->stop) return NULL;
    *on_disk = ondisk_new();
    return NULL;
}

Err *download_run(Package *package, const char *output, size_t jobs, void *previous, Progress *progress, Summary *summary) {
    (void)jobs;
    __sync_fetch_and_add(&stub.downloads, 1);
    stub.last_previous = previous != NULL;
    memset(summary, 0, sizeof *summary);
    show(progress, package, output);
    if (stub.fail) return err_make(err_make(NULL, "%s", stub.fail), "giving up after 20 chunks failed to download");
    // Fetch nothing, until paused.
    while (!progress->stop) nap(5);
    summary->paused = 1;
    summary->on_disk = ondisk_new();
    return NULL;
}

// The meter: whatever the test says the rates are.
void meter_update(void *meter, Progress *progress, uint64_t now, Rates *rates) {
    (void)meter, (void)progress, (void)now;
    *rates = stub.rates;
}

static void human(char *text, uint64_t bytes) {
    Buf b = {0};
    buf_fmt(&b, "%H", bytes);
    snprintf(text, 32, "%s", b.ptr);
    free(b.ptr);
}

void rates_speed_text(Rates *rates, char *text) {
    if (!rates->has_speed) { strcpy(text, "--"); return; }
    human(text, (uint64_t)rates->speed);
    strcat(text, "/s");
}

void rates_left_text(Rates *rates, char *text) {
    if (!rates->has_left) { strcpy(text, "--"); return; }
    uint64_t seconds = (uint64_t)(rates->left + 0.5);
    if (seconds < 60) snprintf(text, 40, "%lus", (unsigned long)seconds);
    else if (seconds < 3600) snprintf(text, 40, "%lum %02lus", (unsigned long)(seconds / 60), (unsigned long)(seconds % 60));
    else snprintf(text, 40, "%luh %02lum", (unsigned long)(seconds / 3600), (unsigned long)(seconds % 3600 / 60));
}
