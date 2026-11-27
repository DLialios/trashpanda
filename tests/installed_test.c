// Exercises src/installed.asm: the list of the files each depot put in the
// output folder. The packages are built here, in the layouts of defs.inc,
// and the "downloads" are files this test writes itself.
#define _GNU_SOURCE
#include <assert.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;

typedef struct {
    const char *name;
    uint64_t size;
    void *chunks;
    uint32_t nchunks, flags;
    uint64_t namelen;
} Entry;

typedef struct {
    uint32_t id, has_created;
    uint64_t manifest, created;
    const char *name;
    uint8_t key[32];
    Entry *entries;
    uint64_t nentries, files, size;
} Depot;

typedef struct {
    uint64_t refs;
    void *parent;
    void *arena[3];
    uint32_t has_app, app;
    const char *app_name, *build;
    Depot **depots;
    uint64_t ndepots;
    void *records;
    uint64_t nrecords;
    char **warnings;
    uint64_t nwarnings;
} Package;

int installed_updating(const char *, Package *);
void installed_leftovers(const char *, Package *, Buf *);
Err *installed_begin(const char *, Package *, void *, Buf *, uint64_t *);
Err *installed_finish(const char *, Package *, uint64_t, void *);
Err *installed_complete(const char *, Package *);
void *progress_new(void);
char *progress_line(void *, size_t);
void progress_release(void *);
void buf_fmt(Buf *, const char *, ...);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);

void log_text(Buf *);

// Every block of memory in use is counted, to see that none is left behind;
// unless PLAIN_MALLOC is defined, for a build that checks the heap instead
// (-fsanitize=address, or libc_malloc_debug.so with MALLOC_CHECK_=3).
static long live;
#ifndef PLAIN_MALLOC
extern void *__libc_malloc(size_t), *__libc_calloc(size_t, size_t), *__libc_realloc(void *, size_t);
extern void __libc_free(void *);
void *malloc(size_t n) { void *p = __libc_malloc(n); if (p) __sync_fetch_and_add(&live, 1); return p; }
void *calloc(size_t n, size_t m) { void *p = __libc_calloc(n, m); if (p) __sync_fetch_and_add(&live, 1); return p; }
void *realloc(void *old, size_t n) { void *p = __libc_realloc(old, n); if (p && !old) __sync_fetch_and_add(&live, 1); return p; }
void free(void *p) { if (p) __sync_fetch_and_sub(&live, 1); __libc_free(p); }
#define COUNTED 1
#else
#define COUNTED 0
#endif

#define FILE_NAME ".trashpanda-installed.json"
#define ABOUT "The files Trash Panda put in this folder, by depot. When a new version of a depot is downloaded here, " \
              "the files listed for it that the new version does not have are removed. Nothing else is ever removed."

static char root[64];       // The temp folder everything happens in.
static int checks;

#define CHECK(what) do { checks++; if (!(what)) { printf("FAILED line %d: %s\n", __LINE__, #what); exit(1); } } while (0)

// A path in the temp folder. Never freed: the test is short.
static char *path(const char *format, ...) {
    char *out = malloc(512), rest[400];
    va_list args;
    va_start(args, format);
    vsnprintf(rest, sizeof rest, format, args);
    va_end(args);
    snprintf(out, 512, "%s/%s", root, rest);
    return out;
}

static void run(const char *format, ...) {
    char command[1024];
    va_list args;
    va_start(args, format);
    vsnprintf(command, sizeof command, format, args);
    va_end(args);
    if (system(command) != 0) { printf("command failed: %s\n", command); exit(1); }
}

static int exists(const char *p) { struct stat st; return lstat(p, &st) == 0; }

static void write_file(const char *p, const char *content) {
    char *copy = strdup(p), *slash = strrchr(copy, '/');
    *slash = 0;
    run("mkdir -p '%s'", copy);
    free(copy);
    FILE *f = fopen(p, "w");
    assert(f);
    fputs(content, f);
    fclose(f);
}

static char *read_file(const char *p) {
    static char text[1 << 16];
    FILE *f = fopen(p, "r");
    if (!f) return NULL;
    size_t n = fread(text, 1, sizeof text - 1, f);
    text[n] = 0;
    fclose(f);
    return text;
}

// A depot with these entries; a name ending in '/' is a folder.
static Depot *depot(uint32_t id, uint64_t manifest, const char **names) {
    Depot *d = calloc(1, sizeof *d);
    size_t n = 0;
    while (names[n]) n++;
    d->id = id;
    d->manifest = manifest;
    d->entries = calloc(n ? n : 1, sizeof *d->entries);
    d->nentries = n;
    for (size_t i = 0; i < n; i++) {
        char *name = strdup(names[i]);
        size_t len = strlen(name);
        if (len && name[len - 1] == '/') { name[--len] = 0; d->entries[i].flags = 64; } else d->files++;
        d->entries[i].name = name;
        d->entries[i].namelen = len;
    }
    return d;
}
#define DEPOT(id, manifest, ...) depot(id, manifest, (const char *[]){__VA_ARGS__, NULL})

static Package *package(Depot **depots) {
    Package *p = calloc(1, sizeof *p);
    p->refs = 1;
    while (depots[p->ndepots]) p->ndepots++;
    p->depots = malloc((p->ndepots + 1) * sizeof *depots);
    memcpy(p->depots, depots, (p->ndepots + 1) * sizeof *depots);
    return p;
}
#define PACKAGE(...) package((Depot *[]){__VA_ARGS__, NULL})

// What the progress was told, the lines joined; a new progress each time.
static void *progress;
static char said[1 << 15];
static void listen(void) {
    said[0] = 0;
    if (!progress) return;
    char *line;
    for (size_t i = 0; (line = progress_line(progress, i)); i++) {
        strcat(said, line);
        strcat(said, "\n");
        free(line);
    }
    progress_release(progress);
    progress = NULL;
}

static Buf stale;
static void free_paths(Buf *paths) {
    for (size_t i = 0; i < paths->len / 8; i++) free(((char **)paths->ptr)[i]);
    buf_clear(paths);
}
static int has_path(Buf *paths, const char *want) {
    for (size_t i = 0; i < paths->len / 8; i++) if (!strcmp(((char **)paths->ptr)[i], want)) return 1;
    return 0;
}

// What a download does with the list: begin, then (unless `pause`) finish
// and complete. Returns how many files it removed; `stale` has the files
// that begin left for finish.
static uint64_t download(const char *out, Package *p, int pause) {
    uint64_t removed = 99;
    progress = progress_new();
    free_paths(&stale);
    Err *e = installed_begin(out, p, progress, &stale, &removed);
    CHECK(!e);
    if (!pause) {
        e = installed_finish(out, p, removed, progress);
        CHECK(!e);
        e = installed_complete(out, p);
        CHECK(!e);
    }
    listen();
    unsigned long count = 0;
    char *line = strstr(said, "Removed ");
    if (line) sscanf(line, "Removed %lu", &count);
    else if (pause) count = removed;
    return count;
}

// The whole chain of an error, as {:#} prints it; frees it.
static char *chain(Err *e) {
    static Buf text;
    buf_clear(&text);
    buf_fmt(&text, "%e", e);
    err_free(e);
    return text.ptr;
}

static void expect_list(const char *out, const char *want) {
    char *got = read_file(path("%s/" FILE_NAME, out));
    checks++;
    if (!got || strcmp(got, want)) { printf("FAILED: the list in %s is\n%s\nbut should be\n%s\n", out, got ? got : "(missing)", want); exit(1); }
}

// The list the Rust program wrote after a real download of depot 228989.
static const char *reference =
    "{\n"
    "  \"about\": \"" ABOUT "\",\n"
    "  \"depots\": {\n"
    "    \"228989\": [\n"
    "      \"_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x64.cmd\",\n"
    "      \"_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x86.cmd\",\n"
    "      \"_CommonRedist/vcredist/2022/VC_redist.x64.exe\",\n"
    "      \"_CommonRedist/vcredist/2022/VC_redist.x86.exe\",\n"
    "      \"_CommonRedist/vcredist/2022/installscript.vdf\"\n"
    "    ]\n"
    "  },\n"
    "  \"manifests\": {\n"
    "    \"228989\": \"5753583882400741046\"\n"
    "  }\n"
    "}\n";

static void writes_what_the_rust_program_writes(void) {
    // The entries in the manifest's own order, folders among them.
    Depot *redist = DEPOT(228989, 5753583882400741046ull, "_CommonRedist/", "_CommonRedist/vcredist/", "_CommonRedist/vcredist/2022/",
                          "_CommonRedist/vcredist/2022/installscript.vdf", "_CommonRedist/vcredist/2022/VC_redist.x86.exe",
                          "_CommonRedist/vcredist/2022/VC_redist.x64.exe", "_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x86.cmd",
                          "_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x64.cmd");
    Package *p = PACKAGE(redist);
    run("mkdir -p %s", path("ref"));
    CHECK(download(path("ref"), p, 1) == 0);
    // Until the download is complete, the depot has no manifest.
    CHECK(strstr(read_file(path("ref/" FILE_NAME)), "  \"manifests\": {}\n}\n"));
    CHECK(!exists(path("ref/" FILE_NAME ".new")));
    CHECK(download(path("ref"), p, 0) == 0);
    expect_list("ref", reference);
    // The genuine file, if the reference download was made on this machine.
    char *genuine = read_file("/tmp/tp-installed-ref/out/" FILE_NAME);
    if (genuine) { CHECK(!strcmp(genuine, reference)); printf("installed: the list matches the Rust program's own\n"); }

    // Keys go by their text, so depot 9 comes after depot 10 and 228989
    // before 2440761; a depot without files has an empty list; names are
    // escaped as JSON.
    Package *more = PACKAGE(DEPOT(2440761, 938643361201895030ull, "b\"quote\".bin", "a\\\\b", "caf\xc3\xa9.txt", "tab\there"),
                            DEPOT(9, 18446744073709551615ull, "folder/"), DEPOT(10, 1, "z", "Z", "a"));
    CHECK(download(path("ref"), more, 0) == 0);
    expect_list("ref",
        "{\n"
        "  \"about\": \"" ABOUT "\",\n"
        "  \"depots\": {\n"
        "    \"10\": [\n      \"Z\",\n      \"a\",\n      \"z\"\n    ],\n"
        "    \"228989\": [\n"
        "      \"_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x64.cmd\",\n"
        "      \"_CommonRedist/vcredist/2022/Microsoft Visual C++ 2022 x86.cmd\",\n"
        "      \"_CommonRedist/vcredist/2022/VC_redist.x64.exe\",\n"
        "      \"_CommonRedist/vcredist/2022/VC_redist.x86.exe\",\n"
        "      \"_CommonRedist/vcredist/2022/installscript.vdf\"\n"
        "    ],\n"
        "    \"2440761\": [\n      \"a\\\\\\\\b\",\n      \"b\\\"quote\\\".bin\",\n      \"caf\xc3\xa9.txt\",\n      \"tab\\there\"\n    ],\n"
        "    \"9\": []\n"
        "  },\n"
        "  \"manifests\": {\n"
        "    \"10\": \"1\",\n"
        "    \"228989\": \"5753583882400741046\",\n"
        "    \"2440761\": \"938643361201895030\",\n"
        "    \"9\": \"18446744073709551615\"\n"
        "  }\n"
        "}\n");

    // A folder with no list gets one with nothing in it.
    run("mkdir -p %s", path("empty"));
    Package none = {.refs = 1};
    CHECK(!installed_complete(path("empty"), &none));
    expect_list("empty", "{\n  \"about\": \"" ABOUT "\",\n  \"depots\": {},\n  \"manifests\": {}\n}\n");
    // An output folder written with a slash at its end is the same folder.
    CHECK(!installed_complete(path("empty/"), PACKAGE(DEPOT(5, 6, "x"))));
    expect_list("empty", "{\n  \"about\": \"" ABOUT "\",\n  \"depots\": {},\n  \"manifests\": {\n    \"5\": \"6\"\n  }\n}\n");
}

static void updates_in_place_and_removes_what_the_new_version_dropped(void) {
    const char *out = path("game");
    Depot *game1 = DEPOT(123, 1, "game.bin", "shrunk.bin", "Readme.txt", "old/stale.bin", "gone/away.bin");
    Depot *french1 = DEPOT(124, 1, "lang/fr.txt", "lang/fr-voice.bin");
    // The next version renames one file by case, drops two, adds one, and
    // moves fr.txt from the French depot.
    Depot *game2 = DEPOT(123, 2, "game.bin", "shrunk.bin", "readme.txt", "new.bin", "lang/fr.txt");
    Depot *french2 = DEPOT(124, 2, "lang/fr-subtitles.txt");
    // And then fr.txt moves back.
    Depot *game3 = DEPOT(123, 3, "game.bin", "shrunk.bin", "readme.txt", "new.bin");
    Depot *french3 = DEPOT(124, 3, "lang/fr.txt", "lang/fr-subtitles.txt");
    const char *files1[] = {"game.bin", "shrunk.bin", "Readme.txt", "old/stale.bin", "gone/away.bin", "lang/fr.txt", "lang/fr-voice.bin"};

    // The player's own files, before and after the first download.
    write_file(path("game/saves/slot1.sav"), "mine");
    CHECK(download(out, PACKAGE(game1, french1), 0) == 0);
    for (size_t i = 0; i < 7; i++) write_file(path("game/%s", files1[i]), files1[i]);
    write_file(path("game/old/notes.txt"), "mine too");
    char *list = read_file(path("game/" FILE_NAME));
    CHECK(strstr(list, "    \"123\": [\n      \"Readme.txt\",\n      \"game.bin\",\n      \"gone/away.bin\",\n      \"old/stale.bin\",\n      \"shrunk.bin\"\n    ],\n"));
    CHECK(strstr(list, "    \"124\": [\n      \"lang/fr-voice.bin\",\n      \"lang/fr.txt\"\n    ]\n"));
    CHECK(strstr(list, "    \"123\": \"1\",\n    \"124\": \"1\"\n"));

    // Before the download, nothing is changed: only said.
    Package *second = PACKAGE(game2);
    CHECK(installed_updating(out, second) && !installed_updating(out, PACKAGE(game1, french1)));
    char *before = strdup(read_file(path("game/" FILE_NAME)));
    Buf left = {0};
    installed_leftovers(out, second, &left);
    CHECK(left.len == 16 && has_path(&left, path("game/old/stale.bin")) && has_path(&left, path("game/gone/away.bin")));
    free_paths(&left);
    buf_free(&left);
    CHECK(exists(path("game/Readme.txt")) && !strcmp(read_file(path("game/" FILE_NAME)), before));

    // The new game depot alone, the French one left unticked. What is in
    // the way of the new version goes first: on a disk that ignores case,
    // the old Readme.txt is the new readme.txt. The rest stays until the
    // download has copied what it wants out of it, and stays listed.
    CHECK(download(out, second, 1) == 1);
    CHECK(!exists(path("game/Readme.txt")) && exists(path("game/old/stale.bin")) && exists(path("game/gone/away.bin")));
    CHECK(stale.len == 16 && has_path(&stale, path("game/old/stale.bin")) && has_path(&stale, path("game/gone/away.bin")));
    CHECK(strstr(read_file(path("game/" FILE_NAME)),
                 "    \"123\": [\n      \"game.bin\",\n      \"gone/away.bin\",\n      \"lang/fr.txt\",\n      \"new.bin\",\n"
                 "      \"old/stale.bin\",\n      \"readme.txt\",\n      \"shrunk.bin\"\n    ],\n"));
    CHECK(strstr(read_file(path("game/" FILE_NAME)), "  \"manifests\": {\n    \"123\": \"1\",\n    \"124\": \"1\"\n  }\n"));
    CHECK(installed_updating(out, second));
    // Then the whole of it: what it dropped is removed.
    CHECK(download(out, second, 0) == 2);
    CHECK(strstr(said, "Removed 2 files that an earlier version had and this one does not.\n"));
    CHECK(!exists(path("game/old/stale.bin")) && !exists(path("game/gone")));     // The folder emptied goes too.
    CHECK(!strcmp(read_file(path("game/old/notes.txt")), "mine too") && !strcmp(read_file(path("game/saves/slot1.sav")), "mine"));
    CHECK(exists(path("game/lang/fr-voice.bin")) && exists(path("game/lang/fr.txt")));   // A depot not downloaded keeps its files.
    CHECK(exists(path("game/game.bin")) && exists(path("game/shrunk.bin")));
    const char *game2_list = "    \"123\": [\n      \"game.bin\",\n      \"lang/fr.txt\",\n      \"new.bin\",\n      \"readme.txt\",\n      \"shrunk.bin\"\n    ],\n";
    CHECK(strstr(read_file(path("game/" FILE_NAME)), game2_list));
    CHECK(strstr(read_file(path("game/" FILE_NAME)), "    \"123\": \"2\",\n    \"124\": \"1\"\n"));
    CHECK(!installed_updating(out, second));
    // From begin to finish in one go, it says the three it removed.
    write_file(path("game2/Readme.txt"), "x");
    write_file(path("game2/old/stale.bin"), "x");
    write_file(path("game2/gone/away.bin"), "x");
    CHECK(download(path("game2"), PACKAGE(game1), 0) == 0);
    CHECK(download(path("game2"), second, 0) == 3);

    // Both: the French depot's dropped file goes, but not the one it gave the game.
    CHECK(download(out, PACKAGE(game2, french2), 0) == 1);
    CHECK(!exists(path("game/lang/fr-voice.bin")) && exists(path("game/lang/fr.txt")));
    CHECK(strstr(read_file(path("game/" FILE_NAME)), game2_list));
    CHECK(strstr(read_file(path("game/" FILE_NAME)), "    \"124\": [\n      \"lang/fr-subtitles.txt\"\n    ]\n"));

    // Each depot alone: the French one takes fr.txt back, so the game
    // dropping it must leave it, as the French depot is not downloaded then.
    CHECK(download(out, PACKAGE(french3), 0) == 0);
    CHECK(download(out, PACKAGE(game3), 0) == 0);
    CHECK(exists(path("game/lang/fr.txt")));
    CHECK(strstr(read_file(path("game/" FILE_NAME)), "      \"game.bin\",\n      \"new.bin\",\n      \"readme.txt\",\n      \"shrunk.bin\"\n    ],\n"));
}

static void keeps_the_files_of_other_depots_whatever_their_case(void) {
    const char *out = path("case");
    write_file(path("case/Data/X.bin"), "the other depot's");
    write_file(path("case/data/y.bin"), "dropped");
    write_file(path("case/" FILE_NAME), "{\"depots\": {\"123\": [\"data/x.bin\", \"data/y.bin\"], \"200\": [\"Data/X.bin\"]}}");
    // On a disk that ignores case data/x.bin is the other depot's file.
    write_file(path("case/data/x.bin"), "one and the same, where case is ignored");
    CHECK(download(out, PACKAGE(DEPOT(123, 2, "game.bin")), 0) == 1);
    CHECK(exists(path("case/data/x.bin")) && exists(path("case/Data/X.bin")) && !exists(path("case/data/y.bin")));
    CHECK(strstr(read_file(path("case/" FILE_NAME)), "    \"123\": [\n      \"game.bin\"\n    ],\n    \"200\": [\n      \"Data/X.bin\"\n    ]\n"));
}

static void removes_first_what_is_in_the_way(void) {
    const char *out = path("way");
    // Where the old version had a file, the new one has a folder; and the
    // other way round; and a folder it names itself.
    write_file(path("way/data"), "was a file");
    write_file(path("way/pack/inner/a.bin"), "under what is now a file");
    write_file(path("way/Mods"), "was a file too");
    write_file(path("way/plain.bin"), "just dropped");
    write_file(path("way/only/deep/file.bin"), "dropped, and its folders with it");
    write_file(path("way/" FILE_NAME), "{\"depots\": {\"123\": [\"data\", \"pack/inner/a.bin\", \"Mods\", \"plain.bin\", \"only/deep/file.bin\"]},"
                                       " \"manifests\": {\"123\": \"1\"}}");
    Package *p = PACKAGE(DEPOT(123, 2, "Data/x.bin", "PACK", "mods/"));
    Buf left = {0};
    installed_leftovers(out, p, &left);
    CHECK(left.len == 16 && has_path(&left, path("way/plain.bin")) && has_path(&left, path("way/only/deep/file.bin")));
    free_paths(&left);
    CHECK(download(out, p, 1) == 3);
    CHECK(!exists(path("way/data")) && !exists(path("way/pack")) && !exists(path("way/Mods")));
    CHECK(exists(path("way/plain.bin")) && exists(path("way/only/deep/file.bin")) && stale.len == 16);
    // With a slash after the folder's name it is still the folder that stays.
    CHECK(download(path("way/"), p, 0) == 2);
    CHECK(!exists(path("way/plain.bin")) && !exists(path("way/only")) && exists(out));
    CHECK(strstr(read_file(path("way/" FILE_NAME)), "    \"123\": [\n      \"Data/x.bin\",\n      \"PACK\"\n    ]\n"));
    // Removing the last file leaves the output folder itself.
    write_file(path("last/sub/one.bin"), "x");
    write_file(path("last/sub/" FILE_NAME), "{\"depots\": {\"7\": [\"one.bin\"]}}");
    CHECK(download(path("last/sub"), PACKAGE(DEPOT(7, 1, "two.bin")), 0) == 1);
    CHECK(!exists(path("last/sub/one.bin")) && exists(path("last/sub")));
}

static void an_edited_or_damaged_list_removes_nothing_it_should_not(void) {
    const char *out = path("list/out");
    run("mkdir -p %s %s %s", path("list/out/folder"), path("list/outside"), path("list/out/locked"));
    write_file(path("list/outside.txt"), "keep");
    write_file(path("list/outside/a.txt"), "keep");
    write_file(path("list/out/game.bin"), "the game");
    write_file(path("list/out/a"), "not what the list names");
    run("ln -s %s %s", path("list/outside"), path("list/out/link"));
    // A file that cannot be removed now stays listed, to be tried again.
    write_file(path("list/out/locked/x.bin"), "old");
    chmod(path("list/out/locked"), 0555);
    Buf list = {0};
    buf_fmt(&list, "{\"depots\": {\"123\": [\"../outside.txt\", \"%s\", \"folder\\\\..\\\\..\\\\outside.txt\", \"folder\", "
                   "\"link/a.txt\", \"locked/x.bin\", \"gone.bin\", \"a\\u0000b\", \"\", \"game.bin/under\"]}}", path("list/outside.txt"));
    write_file(path("list/out/" FILE_NAME), list.ptr);
    Package *p = PACKAGE(DEPOT(123, 1, "game.bin"));

    uint64_t removed = download(out, p, 0);
    chmod(path("list/out/locked"), 0755);
    CHECK(strstr(said, "Not removing \"../outside.txt\": unsafe path in manifest: \"../outside.txt\"\n"));
    Buf line = {0};
    buf_fmt(&line, "Not removing \"%s\": unsafe path in manifest: \"%s\"\n", path("list/outside.txt"), path("list/outside.txt"));
    CHECK(strstr(said, line.ptr));
    CHECK(strstr(said, "Not removing \"folder\\\\..\\\\..\\\\outside.txt\": unsafe path in manifest: "));
    CHECK(strstr(said, "Not removing \"folder\": it is no longer a file\n"));
    buf_clear(&line);
    buf_fmt(&line, "Not removing \"link/a.txt\": output path contains a symbolic link: %s\n", path("list/out/link"));
    CHECK(strstr(said, line.ptr));
    CHECK(strstr(said, "Not removing \"a\\\\b\": unsafe path in manifest: "));     // The name with a 0 in it.
    CHECK(strstr(said, "Not removing \"\": unsafe path in manifest: \"\"\n"));
    CHECK(!strcmp(read_file(path("list/outside.txt")), "keep") && !strcmp(read_file(path("list/outside/a.txt")), "keep"));
    CHECK(exists(path("list/out/folder")) && exists(path("list/out/a")) && exists(path("list/out/game.bin")));
    int stuck = exists(path("list/out/locked/x.bin"));  // Removable all the same when tests run as root.
    CHECK(stuck == (geteuid() != 0) && removed == (uint64_t)!stuck);
    if (stuck) {
        CHECK(strstr(said, "Could not remove \"locked/x.bin\", which this version no longer has: Permission denied (os error 13). "
                           "The next download tries again.\n"));
        // A file under what is a file cannot be looked at, which is an
        // error like any other: it stays listed too.
        CHECK(strstr(said, "Could not remove \"game.bin/under\", which this version no longer has: Not a directory (os error 20). "));
        CHECK(strstr(read_file(path("list/out/" FILE_NAME)), "    \"123\": [\n      \"game.bin\",\n      \"game.bin/under\",\n      \"locked/x.bin\"\n    ]\n"));
        // And it goes at the next download, now that it can.
        CHECK(download(out, p, 0) == 1 && !exists(path("list/out/locked")));
    }
    buf_free(&list);
    buf_free(&line);

    // A damaged list is replaced, removing nothing.
    write_file(path("list/out/" FILE_NAME), "{ not json");
    write_file(path("list/out/extra.bin"), "stays");
    CHECK(download(out, p, 0) == 0);
    Buf damaged = {0};
    buf_fmt(&damaged, "%s is damaged: ", path("list/out/" FILE_NAME));
    CHECK(strstr(said, damaged.ptr) && strstr(said, ". Starting a new list, so files an older version left behind stay.\n"));
    buf_free(&damaged);
    CHECK(exists(path("list/out/extra.bin")));
    expect_list("list/out", "{\n  \"about\": \"" ABOUT "\",\n  \"depots\": {\n    \"123\": [\n      \"game.bin\"\n    ]\n  },\n"
                            "  \"manifests\": {\n    \"123\": \"1\"\n  }\n}\n");
}

// What installed_complete says of a list with this text.
static const char *damage(const char *text) {
    static char words[1024];
    write_file(path("damage/" FILE_NAME), text);
    Err *e = installed_complete(path("damage"), PACKAGE(DEPOT(1, 1, "x")));
    if (!e) return "";
    char *whole = chain(e), prefix[512];
    snprintf(prefix, sizeof prefix, "%s is damaged: ", path("damage/" FILE_NAME));
    CHECK(!strncmp(whole, prefix, strlen(prefix)));
    CHECK(!strcmp(read_file(path("damage/" FILE_NAME)), text));     // And it is left as it was.
    snprintf(words, sizeof words, "%s", whole + strlen(prefix));
    return words;
}

static void says_what_is_wrong_with_a_damaged_list(void) {
    CHECK(!strncmp(damage("{ not json"), "invalid JSON at byte ", 21) && !strncmp(damage(""), "invalid JSON", 12));
    CHECK(!strcmp(damage("{\"x\": 1}"), "it lists no depots") && !strcmp(damage("[]"), "it lists no depots"));
    CHECK(!strcmp(damage("{\"depots\": []}"), "it lists no depots"));
    CHECK(!strcmp(damage("{\"depots\": {\"abc\": []}}"), "\"abc\" is not a depot ID: invalid digit found in string"));
    CHECK(!strcmp(damage("{\"depots\": {\"-1\": []}}"), "\"-1\" is not a depot ID: invalid digit found in string"));
    CHECK(!strcmp(damage("{\"depots\": {\"\": []}}"), "\"\" is not a depot ID: cannot parse integer from empty string"));
    CHECK(!strcmp(damage("{\"depots\": {\"4294967296\": []}}"), "\"4294967296\" is not a depot ID: number too large to fit in target type"));
    CHECK(!strcmp(damage("{\"depots\": {\"4294967295\": []}}"), ""));
    CHECK(!strcmp(damage("{\"depots\": {\"1\": 5}}"), "depot 1 has no list of files"));
    CHECK(!strcmp(damage("{\"depots\": {\"1\": {}}}"), "depot 1 has no list of files"));
    CHECK(!strcmp(damage("{\"depots\": {\"1\": [\"a\", 5]}}"), "a file name is not text"));
    // Keys are gone through in the order of their text, so "10" before "9".
    CHECK(!strcmp(damage("{\"depots\": {\"9\": 0, \"10\": 0}}"), "depot 10 has no list of files"));
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": {\"1\": 5}}"), "depot 1 has no valid manifest ID"));
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": {\"1\": \"x\"}}"), "depot 1 has no valid manifest ID"));
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": {\"1\": \"18446744073709551616\"}}"), "depot 1 has no valid manifest ID"));
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": {\"x\": \"5\"}}"), "\"x\" is not a depot ID: invalid digit found in string"));
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": {\"x\": 5}}"), "\"x\" is not a depot ID: invalid digit found in string"));
    // Manifests that are no object are passed over, as an older list has none.
    CHECK(!strcmp(damage("{\"depots\": {}, \"manifests\": []}"), ""));
    // Of two members with one key the last counts, and "+7" is depot 7 too.
    write_file(path("damage/" FILE_NAME), "{\"depots\": {\"7\": [\"a\"], \"+7\": [\"b\", \"b\"], \"8\": [5], \"8\": [\"c\"]}, "
                                         "\"manifests\": {\"7\": \"1\", \"7\": \"2\"}}");
    CHECK(!installed_complete(path("damage"), PACKAGE(DEPOT(1, 3, "x"))));
    expect_list("damage", "{\n  \"about\": \"" ABOUT "\",\n  \"depots\": {\n    \"7\": [\n      \"a\"\n    ],\n    \"8\": [\n      \"c\"\n    ]\n  },\n"
                          "  \"manifests\": {\n    \"1\": \"3\",\n    \"7\": \"2\"\n  }\n}\n");

    // A list that cannot be read is an error, and one that cannot be
    // written too; a list that is not there is not.
    run("rm %s && mkdir %s", path("damage/" FILE_NAME), path("damage/" FILE_NAME));
    Err *e = installed_complete(path("damage"), PACKAGE(DEPOT(1, 1, "x")));
    char want[512];
    snprintf(want, sizeof want, "could not read %s: Is a directory (os error 21)", path("damage/" FILE_NAME));
    CHECK(e && !strcmp(chain(e), want));
    progress = progress_new();
    uint64_t removed;
    e = installed_begin(path("damage"), PACKAGE(DEPOT(1, 1, "x")), progress, &stale, &removed);
    snprintf(want, sizeof want, "could not save the list of installed files, %s: Is a directory (os error 21)", path("damage/" FILE_NAME));
    CHECK(e && e->cause && e->cause->kind == 1 && !strcmp(chain(e), want));
    listen();
    snprintf(want, sizeof want, "could not read %s: Is a directory (os error 21). Starting a new list, so files an older version left behind stay.\n",
             path("damage/" FILE_NAME));
    CHECK(!strcmp(said, want));
    e = installed_complete(path("no/such/folder"), PACKAGE(DEPOT(1, 1, "x")));
    snprintf(want, sizeof want, "could not save the list of installed files, %s: No such file or directory (os error 2)", path("no/such/folder/" FILE_NAME));
    CHECK(e && !strcmp(chain(e), want));
    CHECK(!installed_updating(path("no/such/folder"), PACKAGE(DEPOT(1, 1, "x"))));
    // A link left where the new list is written is removed, not written through.
    write_file(path("linked/target.txt"), "keep");
    run("ln -s %s %s", path("linked/target.txt"), path("linked/" FILE_NAME ".new"));
    CHECK(!installed_complete(path("linked"), PACKAGE(DEPOT(1, 1, "x"))));
    CHECK(!strcmp(read_file(path("linked/target.txt")), "keep") && !exists(path("linked/" FILE_NAME ".new")));
}

static void tells_an_update_from_a_first_download(void) {
    const char *out = path("patch");
    Depot *v1 = DEPOT(123, 500, "game.bin"), *v2 = DEPOT(123, 501, "game.bin");
    run("mkdir -p %s", out);
    CHECK(!installed_updating(out, PACKAGE(v1)));       // Nothing is there yet.
    // A first download that stops early is resumed, not patched.
    download(out, PACKAGE(v1), 1);
    CHECK(!installed_updating(out, PACKAGE(v1)));
    download(out, PACKAGE(v1), 0);
    CHECK(!installed_updating(out, PACKAGE(v1)));       // The same version, in full.
    CHECK(installed_updating(out, PACKAGE(v2)));        // Another version of the depot is there.
    // It is still an update after a pause, and no longer one once it is done.
    download(out, PACKAGE(v2), 1);
    CHECK(installed_updating(out, PACKAGE(v2)));
    download(out, PACKAGE(v2), 0);
    CHECK(!installed_updating(out, PACKAGE(v2)));
    CHECK(strstr(read_file(path("patch/" FILE_NAME)), "  \"manifests\": {\n    \"123\": \"501\"\n  }\n"));
    // Any depot of the package that is another version makes it an update.
    CHECK(installed_updating(out, PACKAGE(DEPOT(7, 1, "x"), v1)) && !installed_updating(out, PACKAGE(DEPOT(7, 1, "x"), v2)));
    CHECK(!installed_updating(out, PACKAGE(DEPOT(7, 1, "x"))));

    // A list from before manifests were recorded shows another version only by its files.
    write_file(path("patch/" FILE_NAME), "{\"depots\": {\"123\": [\"gone.bin\", \"game.bin\"]}}");
    CHECK(installed_updating(out, PACKAGE(v2)));
    write_file(path("patch/" FILE_NAME), "{\"depots\": {\"123\": [\"game.bin\", \"game.bin\"]}}");
    CHECK(!installed_updating(out, PACKAGE(v2)));
    CHECK(installed_updating(out, PACKAGE(DEPOT(123, 501, "game.bin", "more.bin"))));
    CHECK(installed_updating(out, PACKAGE(DEPOT(123, 501, "Game.bin"))));
    CHECK(!installed_updating(out, PACKAGE(DEPOT(123, 501, "folder/", "game.bin"))));
    // A damaged list says nothing of what is there.
    write_file(path("patch/" FILE_NAME), "{");
    CHECK(!installed_updating(out, PACKAGE(v2)));
    Buf left = {0};
    installed_leftovers(out, PACKAGE(v2), &left);
    CHECK(left.len == 0);
    buf_free(&left);
}

// How many entries the session log has: each is one block of memory.
static long logged(void) {
    Buf text = {0};
    long entries = 0;
    log_text(&text);
    for (char *line = text.ptr; line && *line; line = strchr(line, '\n') + 1) entries += strncmp(line, "            ", 12) != 0;
    buf_free(&text);
    return entries;
}

// Everything the procedures allocate, they free: these run on every
// download, and on every check the window makes.
static void leaves_no_memory_behind(void) {
    Package *big = PACKAGE(DEPOT(1, 1, "a/b/c.bin", "a/d.bin", "e.bin", "f/", "z.bin"), DEPOT(2, 1, "g/h.bin"));
    Package *small = PACKAGE(DEPOT(1, 2, "e.bin", "A"), DEPOT(2, 2, "g/h.bin", "i.bin"));
    char *out = path("rounds"), *file = path("rounds/a/b/c.bin"), *folder = path("rounds/a"), *list = path("rounds/" FILE_NAME);
    char *later = path("rounds/z.bin");
    char *spoilt = path("spoilt"), *spoilt_list = path("spoilt/" FILE_NAME);
    run("mkdir -p %s %s", out, spoilt);
    Buf left = {0};
    long before = 0;
    for (int i = 0; i < 260; i++) {
        if (i == 60) before = live - logged();      // After the first rounds, when everything that grows once has.
        write_file(file, "x");
        write_file(later, "x");
        CHECK(download(out, big, 0) == 0);
        CHECK(installed_updating(out, small) && !installed_updating(out, big));
        installed_leftovers(out, small, &left);
        CHECK(left.len == 8);
        free_paths(&left);
        CHECK(download(out, small, 1) == 1 && !exists(folder));     // a/b/c.bin is under what is now the file A, without case.
        CHECK(download(out, small, 0) == 1 && !exists(later));
        // And the ways it can go wrong.
        write_file(spoilt_list, i % 2 ? "{ not json" : "{\"depots\": {\"1\": [\"../x\", \"gone\", \"e.bin/under\", 7]}}");
        CHECK(download(spoilt, small, 1) == 0 && strstr(said, "is damaged"));
        Err *e = installed_complete(path("spoilt/none"), small);
        CHECK(e);
        err_free(e);
        write_file(spoilt_list, "{\"depots\": {\"1\": [\"../x\", \"gone\", \"e.bin\", \"i.bin/under\"]}, \"manifests\": {\"x\": 1}}");
        e = installed_complete(spoilt, small);
        CHECK(e);
        err_free(e);
        write_file(spoilt_list, "{\"depots\": {\"1\": [\"../x\", \"gone\", \"e.bin\", \"i.bin/under\"]}}");
        write_file(path("spoilt/i.bin"), "x");
        CHECK(download(spoilt, small, 0) == 0 && strstr(said, "Not removing \"../x\"") && strstr(said, "Could not remove \"i.bin/under\""));
    }
    (void)list;
    long after = live - logged();
    buf_free(&left);
    // path() keeps what it hands out: one in each of the 200 rounds measured, twice.
    if (COUNTED && after - before != 400) { printf("FAILED: %ld blocks of memory were left behind\n", after - before - 400); exit(1); }
    checks++;
}

int main(void) {
    snprintf(root, sizeof root, "/tmp/tp-installed-test-XXXXXX");
    assert(mkdtemp(root));
    writes_what_the_rust_program_writes();
    updates_in_place_and_removes_what_the_new_version_dropped();
    keeps_the_files_of_other_depots_whatever_their_case();
    removes_first_what_is_in_the_way();
    an_edited_or_damaged_list_removes_nothing_it_should_not();
    says_what_is_wrong_with_a_damaged_list();
    tells_an_update_from_a_first_download();
    leaves_no_memory_behind();
    free_paths(&stale);
    buf_free(&stale);
    run("chmod -R u+w %s && rm -rf %s", root, root);
    printf("installed: ok (%d checks)\n", checks);
    return 0;
}
