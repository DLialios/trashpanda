// Exercises src/update.asm: versions, latest.json, minisign signatures, and
// installing a build over a stand-in for the program, from a stand-in for
// GitHub Releases that runs in this process. Needs the minisign tool for the
// signatures it makes itself. With the argument "live" it also asks the
// project's real releases.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
typedef struct { uint64_t major, minor, patch; } Version;
typedef struct { Version version; char *page; char *asset; } Release;
typedef int Swap(const char *staged, const char *exe, void *argument);

void http_init(void);
void buf_fmt(Buf *, const char *, ...);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);
Err *file_read_all(const char *, Buf *);
void log_text(Buf *);

int version_parse(const char *, size_t, Version *);
int version_cmp(const Version *, const Version *);
void *updater_new(void);
Err *updater_with(const char *, const char *, const Version *, const char *, void **);
void updater_free(void *);
Err *updater_check(void *, Release *, uint64_t *);
Err *updater_parse_latest(void *, const char *, size_t, Release *, uint64_t *);
Err *updater_install(void *, Release *, Buf *);
Err *updater_install_at(void *, Release *, const char *);
void release_free(Release *);
Err *update_restart(const char *);
// Not in defs.inc: what the Rust tests reach as `download` and as
// `install_at` with a closure, and the check under both.
Err *updater_install_with(void *, Release *, const char *, Swap *, void *);
Err *updater_download(void *, Release *, Buf *);
Err *update_verify_(void *, const void *, size_t, const char *, size_t, Release *);

#define ERR_UNWRITABLE 6

// A throwaway key pair made for the Rust tests with `minisign -G -W`; its
// secret half is gone. The signatures were made with minisign 0.12.
static const char TEST_KEY[] = "untrusted comment: minisign public key DF451113307EDA6E\n"
    "RWRu2n4wExFF30L2IgjCZhJtN6HAAyXjwQ2C6sp//k5sagAycmQAOVzz\n";
static const char NEW_BUILD[] = "new build\n";
// NEW_BUILD, signed as trashpanda 0.3.0 for linux-x86_64.
static const char NEW_SIGNATURE[] = "untrusted comment: signature from minisign secret key\n"
    "RURu2n4wExFF3581XhIiZtnSuYZ6DVM8tfXptNWvgEy7VOYBCHGCJvu7fbvtKeCo74Q3iS6x8OWOvC4l61Ajh1+BMIaFBAUuVQA=\n"
    "trusted comment: trashpanda 0.3.0 linux-x86_64\n"
    "8LFnWuWr+TciEqxVU4rb2++mEBCsEvQt9iFHLVLX7XaWYbB50mtzMjzGaj25L9+eZn/q0a4bA5LQu6DGtf+nDw==\n";
static const char OLD_BUILD[] = "old build\n";
// OLD_BUILD, signed as trashpanda 0.1.0 for linux-x86_64.
static const char OLD_SIGNATURE[] = "untrusted comment: signature from minisign secret key\n"
    "RURu2n4wExFF3x3UBWBAfA2sNZ2VJ1O09ruVwcE2MrM4OyepbxJeYMud2Ki/HWz4wdBEzBzQT9IlShaRjg7y5MUBqVsyjMSZzQA=\n"
    "trusted comment: trashpanda 0.1.0 linux-x86_64\n"
    "Azo82RRrRwWSJTLG94b/WDqMM4jZefMr3zED3JufSvwCPY1KsllRPWT+zINgJm1nI+lhXsxTtZYJEE+yVz7pCQ==\n";
// NEW_BUILD, signed as trashpanda 0.3.0 for linux-x86_64 with another key.
static const char FOREIGN_SIGNATURE[] = "untrusted comment: signature from minisign secret key\n"
    "RURc1oXKTT6tUZMiWTKWH3KK3KGrSN851gVeGfVTqTIwWgzTM2RoOmW0bNpeZ8N9ChvGI1H2p5Io8u8c1j6VlH5xtOM5EEXukgc=\n"
    "trusted comment: trashpanda 0.3.0 linux-x86_64\n"
    "N5esGj9W7dtNHLB7Y4i/JRlOozDAKKgfJSPqiq3CUYh5bo4o4mW6DIBt4xdxyNHKuhCmyUxg8J2mote8W4xBCg==\n";
#define LINUX "trashpanda-linux-x86_64"
#define WINDOWS "trashpanda-windows-x86_64.exe"

static char scratch[] = "/tmp/tp-update-XXXXXX";

// ---------------------------------------------------------------------------
// A stand-in for GitHub Releases: latest/download/ redirects to the release
// `tag`, which holds the files.

typedef struct { char path[200]; const char *data; size_t len; } Served;
typedef struct {
    int listener;
    char url[64];
    char prefix[100];
    Served files[8];
    int nfiles;
    pthread_t thread;
    pthread_mutex_t mutex;
    char requests[32][200];
    int nrequests;
} Server;

static void reply(int fd, const char *status, const char *extra, const char *data, size_t len) {
    char head[512];
    int n = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Length: %zu\r\nConnection: close\r\n%s\r\n", status, len, extra);
    (void)!write(fd, head, n);
    if (len) (void)!write(fd, data, len);
}

static void *serve(void *arg) {
    Server *server = arg;
    for (;;) {
        int fd = accept(server->listener, NULL, NULL);
        if (fd < 0) return NULL;
        char request[2048];
        size_t got = 0;
        while (got < sizeof request - 1) {
            ssize_t n = read(fd, request + got, sizeof request - 1 - got);
            if (n <= 0) break;
            got += n;
            request[got] = 0;
            if (strstr(request, "\r\n\r\n")) break;
        }
        request[got] = 0;
        char path[200] = "";
        sscanf(request, "GET %199s", path);
        pthread_mutex_lock(&server->mutex);
        if (server->nrequests < 32) strcpy(server->requests[server->nrequests++], path);
        pthread_mutex_unlock(&server->mutex);
        const char *latest = "/releases/latest/download/";
        if (!strncmp(path, latest, strlen(latest))) {
            char location[512];
            snprintf(location, sizeof location, "Location: %s%s\r\n", server->prefix, path + strlen(latest));
            reply(fd, "302 Found", location, "", 0);
        } else {
            const Served *found = NULL;
            for (int i = 0; i < server->nfiles; i++)
                if (!strcmp(server->files[i].path, path)) found = &server->files[i];
            if (found) reply(fd, "200 OK", "", found->data, found->len);
            else reply(fd, "404 Not Found", "", "", 0);
        }
        close(fd);
    }
}

static Server *releases(const char *tag) {
    Server *server = calloc(1, sizeof *server);
    pthread_mutex_init(&server->mutex, NULL);
    snprintf(server->prefix, sizeof server->prefix, "/releases/download/%s/", tag);
    server->listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t size = sizeof address;
    assert(bind(server->listener, (struct sockaddr *)&address, size) == 0);
    assert(listen(server->listener, 16) == 0);
    assert(getsockname(server->listener, (struct sockaddr *)&address, &size) == 0);
    snprintf(server->url, sizeof server->url, "http://127.0.0.1:%d", ntohs(address.sin_port));
    assert(pthread_create(&server->thread, NULL, serve, server) == 0);
    return server;
}

static void add(Server *server, const char *name, const char *data, size_t len) {
    Served *file = &server->files[server->nfiles++];
    snprintf(file->path, sizeof file->path, "%s%s", server->prefix, name);
    file->data = data;
    file->len = len;
}

static void stop(Server *server) {
    shutdown(server->listener, SHUT_RDWR);
    close(server->listener);
    pthread_join(server->thread, NULL);
    free(server);
}

static int requested(Server *server, const char *part) {
    int found = 0;
    pthread_mutex_lock(&server->mutex);
    for (int i = 0; i < server->nrequests; i++) found |= strstr(server->requests[i], part) != NULL;
    pthread_mutex_unlock(&server->mutex);
    return found;
}

static const char *latest(const char *version) {
    static char text[8][300];
    static int next;
    char *out = text[next++ % 8];
    snprintf(out, 300, "{\"version\": \"%s\", \"assets\": {\"linux-x86_64\": \"" LINUX "\", \"windows-x86_64\": \"" WINDOWS "\"}}", version);
    return out;
}

// Release `version` with `build` and `signature` as the build for `asset`.
static Server *release_with(const char *version, const char *asset, const char *build, size_t build_len, const char *signature) {
    char tag[32], name[100];
    snprintf(tag, sizeof tag, "v%s", version);
    Server *server = releases(tag);
    const char *json = latest(version);
    add(server, "latest.json", json, strlen(json));
    add(server, asset, build, build_len);
    snprintf(name, sizeof name, "%s.minisig", asset);
    add(server, name, signature, strlen(signature));
    return server;
}

static Version version(const char *text) {
    Version v;
    assert(version_parse(text, strlen(text), &v));
    return v;
}

static void *updater_for(Server *server, const char *platform, const char *current, const char *key) {
    char url[100];
    snprintf(url, sizeof url, "%s/releases", server->url);
    Version v = version(current);
    void *updater = NULL;
    Err *error = updater_with(url, platform, &v, key, &updater);
    assert(!error && updater);
    return updater;
}

static void *updater_of(Server *server, const char *platform, const char *current) {
    return updater_for(server, platform, current, TEST_KEY);
}

// ---------------------------------------------------------------------------
// Files

static char *temp_dir(const char *name) {
    char *path = malloc(300);
    snprintf(path, 300, "%s/%s", scratch, name);
    assert(mkdir(path, 0755) == 0);
    return path;
}

static void write_file(const char *path, const char *data, size_t len) {
    FILE *file = fopen(path, "wb");
    assert(file && fwrite(data, 1, len, file) == len);
    fclose(file);
}

static int holds(const char *path, const char *data, size_t len) {
    Buf b = {0};
    Err *error = file_read_all(path, &b);
    int same = !error && b.len == len && !memcmp(b.ptr, data, len);
    err_free(error);
    buf_free(&b);
    return same;
}

// How many files are in `dir`, and how many of them an update left behind.
static int count(const char *dir, int staged_only) {
    DIR *d = opendir(dir);
    assert(d);
    int n = 0;
    for (struct dirent *e; (e = readdir(d));) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        if (!staged_only || !strncmp(e->d_name, ".trashpanda-update", 18)) n++;
    }
    closedir(d);
    return n;
}

static char *chain(Err *error) {
    static char text[4][1024];
    static int next;
    char *out = text[next++ % 4];
    Buf b = {0};
    buf_fmt(&b, "%e", error);
    snprintf(out, 1024, "%s", b.ptr);
    buf_free(&b);
    return out;
}

#define CONTAINS(text, part) do { if (!strstr(text, part)) { \
    printf("FAIL line %d: %s\n  lacks: %s\n", __LINE__, text, part); exit(1); } } while (0)

// Put the build in the program's place by copying it, as the Rust tests do.
static int copy_into_place(const char *staged, const char *exe, void *argument) {
    (void)argument;
    struct stat st;
    assert(stat(staged, &st) == 0 && (st.st_mode & 0777) == 0755);
    Buf b = {0};
    assert(!file_read_all(staged, &b));
    write_file(exe, b.ptr, b.len);
    buf_free(&b);
    return 0;
}

// Offer release 0.3.0 to a 0.2.0 build for `platform`, serving `build` and
// `signature` for it, and return why installing it failed. The program
// must be left as it was.
static char *refusal(const char *name, const char *platform, const char *key, const char *build, size_t build_len, const char *signature) {
    const char *asset = strncmp(platform, "windows", 7) ? LINUX : WINDOWS;
    Server *server = release_with("0.3.0", asset, build, build_len, signature);
    void *updater = updater_for(server, platform, "0.2.0", key);
    Release release = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    char *dir = temp_dir(name), exe[400];
    snprintf(exe, sizeof exe, "%s/trashpanda", dir);
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    Err *error = updater_install_with(updater, &release, exe, copy_into_place, NULL);
    assert(error);
    assert(holds(exe, OLD_BUILD, strlen(OLD_BUILD)));
    assert(count(dir, 1) == 0);
    char *why = chain(error);
    err_free(error);
    release_free(&release);
    updater_free(updater);
    stop(server);
    free(dir);
    return why;
}

// ---------------------------------------------------------------------------

static void compares_versions_by_number(void) {
    Version a = version("0.10.0"), b = version("0.9.9");
    assert(version_cmp(&a, &b) == 1 && version_cmp(&b, &a) == -1 && version_cmp(&a, &a) == 0);
    a = version("1.0.0"), b = version("0.99.99");
    assert(version_cmp(&a, &b) == 1);
    a = version("0.2.1"), b = version("0.2.0");
    assert(version_cmp(&a, &b) == 1);
    a = version("1.20.3");
    assert(a.major == 1 && a.minor == 20 && a.patch == 3);
    a = version("18446744073709551615.0.007");
    assert(a.major == UINT64_MAX && a.patch == 7);
    const char *bad[] = {"", "1.2", "1.2.3.4", "v1.2.3", "1.2.x", "1..2", "1.2.+3", "1.2.3-beta", "1.2.", ".1.2", "1.2.3.",
                         "18446744073709551616.0.0", " 1.2.3", "1.2.3 ", "-1.2.3"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++)
        if (version_parse(bad[i], strlen(bad[i]), &a)) { printf("should not be a version: %s\n", bad[i]); exit(1); }
    // The key in minisign.pub and this build's version are usable.
    void *updater = updater_new();
    assert(updater);
    updater_free(updater);
    updater_free(NULL);
    // A key that is none is refused.
    const char *keys[] = {"", "untrusted comment: nothing after it\n", "comment\nnot base64!\n", "comment\nAAAA\n",
                          "comment\nRWRu2n4wExFF30L2IgjCZhJtN6HAAyXjwQ2C6sp//k5sagAycmQAOVz\n",
                          "comment\nWFhu2n4wExFF30L2IgjCZhJtN6HAAyXjwQ2C6sp//k5sagAycmQAOVzz\n"};
    for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
        Version v = version("0.2.0");
        void *none = NULL;
        Err *error = updater_with("http://127.0.0.1:9/releases", "linux-x86_64", &v, keys[i], &none);
        assert(error && !none);
        CONTAINS(error->msg, "bad public key: ");
        err_free(error);
    }
}

static void reads_latest_json(void) {
    Server *server = releases("v0.3.0");
    void *linux_updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    const char *json = latest("0.3.0");
    assert(!updater_parse_latest(linux_updater, json, strlen(json), &release, &newer) && newer == 1);
    assert(release.version.major == 0 && release.version.minor == 3 && release.version.patch == 0);
    char page[200];
    snprintf(page, sizeof page, "%s/releases/tag/v0.3.0", server->url);
    assert(!strcmp(release.page, page) && !strcmp(release.asset, LINUX));
    release_free(&release);
    // A release that is not newer is not offered, whatever else it holds.
    json = latest("0.2.0");
    newer = 7;
    assert(!updater_parse_latest(linux_updater, json, strlen(json), &release, &newer) && newer == 0);
    json = "{\"version\": \"0.1.0\"}";
    assert(!updater_parse_latest(linux_updater, json, strlen(json), &release, &newer) && newer == 0);
    void *mac = updater_of(server, "macos-aarch64", "0.2.0");
    json = latest("0.3.0");
    Err *error = updater_parse_latest(mac, json, strlen(json), &release, &newer);
    assert(error && newer == 0);
    CONTAINS(error->msg, "version 0.3.0 has no build for macos-aarch64");
    err_free(error);
    updater_free(mac);
    const char *bad[][2] = {
        {"", "latest.json is not JSON"},
        {"{}", "latest.json has no version"},
        {"{\"version\": \"0.3\"}", "\"0.3\" is not a version"},
        {"{\"version\": 3}", "latest.json has no version"},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": \"../trashpanda\"}}", "latest.json names an odd file, \"../trashpanda\""},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": \".hidden\"}}", "latest.json names an odd file, \".hidden\""},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": \"a?b\"}}", "latest.json names an odd file, \"a?b\""},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": \"a/b\"}}", "latest.json names an odd file, \"a/b\""},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": \"ab\\u0000cd\"}}", "latest.json names an odd file, \"ab\\0cd\""},
        {"{\"version\": \"0.3.0\", \"assets\": {\"linux-x86_64\": 5}}", "version 0.3.0 has no build for linux-x86_64"},
        {"{\"version\": \"0.3.0\"}", "version 0.3.0 has no build for linux-x86_64"},
    };
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++) {
        error = updater_parse_latest(linux_updater, bad[i][0], strlen(bad[i][0]), &release, &newer);
        if (!error) { printf("should not be read: %s\n", bad[i][0]); exit(1); }
        CONTAINS(error->msg, bad[i][1]);
        err_free(error);
    }
    updater_free(linux_updater);
    stop(server);
}

static void installs_a_signed_newer_build(void) {
    Server *server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    assert(release.version.minor == 3);
    char *dir = temp_dir("update"), exe[400];
    snprintf(exe, sizeof exe, "%s/trashpanda", dir);
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    assert(!updater_install_with(updater, &release, exe, copy_into_place, NULL));
    assert(holds(exe, NEW_BUILD, strlen(NEW_BUILD)));
    assert(count(dir, 1) == 0);
    // latest.json is found through the redirect, the build in the release it names.
    const char *expected[] = {"/releases/latest/download/latest.json", "/releases/download/v0.3.0/latest.json",
                              "/releases/download/v0.3.0/" LINUX, "/releases/download/v0.3.0/" LINUX ".minisig"};
    assert(server->nrequests == 4);
    for (int i = 0; i < 4; i++) assert(!strcmp(server->requests[i], expected[i]));

    // As the program does it: the build is renamed into the program's place,
    // and can be run.
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    assert(chmod(exe, 0644) == 0);
    assert(!updater_install_at(updater, &release, exe));
    assert(holds(exe, NEW_BUILD, strlen(NEW_BUILD)));
    struct stat st;
    assert(stat(exe, &st) == 0 && (st.st_mode & 0777) == 0755);
    assert(count(dir, 0) == 1);

    // Once on 0.3.0, there is nothing to offer.
    void *current = updater_of(server, "linux-x86_64", "0.3.0");
    Release none = {0};
    newer = 7;
    assert(!updater_check(current, &none, &newer) && newer == 0);
    updater_free(current);
    // An unreachable server is an error, not "up to date".
    Version v = version("0.4.0");
    void *gone = NULL;
    assert(!updater_with("http://127.0.0.1:9/releases/", "linux-x86_64", &v, TEST_KEY, &gone));
    Err *error = updater_check(gone, &none, &newer);
    assert(error && newer == 0 && !strcmp(error->msg, "could not check for updates") && error->cause);
    err_free(error);
    updater_free(gone);

    // The session log has the story, in the Rust program's words.
    Buf log = {0};
    log_text(&log);
    CONTAINS(log.ptr, "update: GET http://127.0.0.1:");
    CONTAINS(log.ptr, "/releases/latest/download/latest.json\n");
    CONTAINS(log.ptr, "update: latest.json: {\"version\": \"0.3.0\"");
    CONTAINS(log.ptr, "for linux-x86_64; newer release: Some(Release { version: Version(0, 3, 0), page: \"http://127.0.0.1:");
    CONTAINS(log.ptr, "/releases/tag/v0.3.0\", asset: \"" LINUX "\" })\n");
    CONTAINS(log.ptr, "update: this is 0.3.0 for linux-x86_64; newer release: None\n");
    CONTAINS(log.ptr, "update: writing the new build to \"/tmp/tp-update-");
    CONTAINS(log.ptr, "update: 10 bytes from http://127.0.0.1:");
    CONTAINS(log.ptr, "update: signature of version 0.3.0 holds\n");
    CONTAINS(log.ptr, "update: install done\n");
    buf_free(&log);

    release_free(&release);
    updater_free(updater);
    stop(server);
    free(dir);
}

typedef struct { Release *release; const char *exe; } Second;

// A second update starts after the first has checked its build, and fails
// to download its own.
static int second_update(const char *staged, const char *exe, void *argument) {
    Second *second = argument;
    Version v = version("0.2.0");
    void *gone = NULL;
    assert(!updater_with("http://127.0.0.1:9/releases", "linux-x86_64", &v, TEST_KEY, &gone));
    Err *error = updater_install_at(gone, second->release, second->exe);
    assert(error);
    CONTAINS(chain(error), "could not download version 0.3.0: ");
    err_free(error);
    updater_free(gone);
    return copy_into_place(staged, exe, NULL);
}

static void a_second_update_cannot_spoil_the_first_ones_build(void) {
    Server *server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    char *dir = temp_dir("two-updates"), exe[400];
    snprintf(exe, sizeof exe, "%s/trashpanda", dir);
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    Second second = {&release, exe};
    assert(!updater_install_with(updater, &release, exe, second_update, &second));
    assert(holds(exe, NEW_BUILD, strlen(NEW_BUILD)));
    assert(count(dir, 1) == 0);
    release_free(&release);
    updater_free(updater);
    stop(server);
    free(dir);
}

static void refuses_to_install_where_the_program_no_longer_is(void) {
    Server *server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    char *dir = temp_dir("replaced"), exe[400];
    // What Linux calls a program that was replaced while it ran.
    snprintf(exe, sizeof exe, "%s/trashpanda (deleted)", dir);
    Err *error = updater_install_at(updater, &release, exe);
    assert(error);
    CONTAINS(error->msg, "it was moved or updated while it ran");
    CONTAINS(error->msg, "the program is no longer at /tmp/tp-update-");
    err_free(error);
    assert(count(dir, 0) == 0);
    assert(!requested(server, LINUX));
    // A folder is no program either, and the root has no folder to write to.
    error = updater_install_at(updater, &release, dir);
    assert(error);
    CONTAINS(error->msg, "it was moved or updated while it ran");
    err_free(error);
    error = updater_install_at(updater, &release, "/");
    assert(error && !strcmp(error->msg, "the program has no folder"));
    err_free(error);
    error = updater_install_at(updater, &release, "");
    assert(error && !strcmp(error->msg, "the program has no folder"));
    err_free(error);
    release_free(&release);
    updater_free(updater);
    stop(server);
    free(dir);
}

static void refuses_builds_without_a_good_signature(void) {
    char tampered[sizeof NEW_BUILD];
    memcpy(tampered, NEW_BUILD, sizeof NEW_BUILD);
    tampered[0] ^= 1;
    // The trusted comment changed after it was signed, and a signature cut short.
    char comment[sizeof NEW_SIGNATURE], cut[sizeof NEW_SIGNATURE], crlf[2 * sizeof NEW_SIGNATURE] = "";
    memcpy(comment, NEW_SIGNATURE, sizeof NEW_SIGNATURE);
    memcpy(strstr(comment, "0.3.0"), "0.3.1", 5);
    memcpy(cut, NEW_SIGNATURE, sizeof NEW_SIGNATURE);
    *strstr(cut, "trusted comment") = 0;
    struct { const char *name, *build, *signature, *reason; } cases[] = {
        {"tampered", tampered, NEW_SIGNATURE, "it is not signed with the trashpanda release key (The signature verification failed)"},
        {"foreign", NEW_BUILD, FOREIGN_SIGNATURE,
         "it is not signed with the trashpanda release key (The signature was created with a different key than the one provided)"},
        {"comment", NEW_BUILD, comment, "it is not signed with the trashpanda release key (The signature verification failed)"},
        {"garbled", NEW_BUILD, "not a signature", "unreadable signature (Invalid encoding in minisign data)"},
        {"unsigned", NEW_BUILD, "", "unreadable signature (Invalid encoding in minisign data)"},
        {"cut", NEW_BUILD, cut, "unreadable signature (Invalid encoding in minisign data)"},
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        char *error = refusal(cases[i].name, "linux-x86_64", TEST_KEY, cases[i].build, strlen(NEW_BUILD), cases[i].signature);
        CONTAINS(error, cases[i].reason);
        CONTAINS(error, "refusing the download of version 0.3.0: ");
    }
    // A signature file with Windows line ends reads the same.
    for (const char *from = NEW_SIGNATURE; *from; from++) {
        if (*from == '\n') strcat(crlf, "\r");
        strncat(crlf, from, 1);
    }
    Server *server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), crlf);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    Buf build = {0};
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    assert(!updater_download(updater, &release, &build) && build.len == strlen(NEW_BUILD));
    buf_free(&build);
    release_free(&release);
    updater_free(updater);
    stop(server);
}

static void refuses_downgrades(void) {
    // An older release is not offered.
    Server *server = release_with("0.1.0", LINUX, OLD_BUILD, strlen(OLD_BUILD), OLD_SIGNATURE);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 7;
    assert(!updater_check(updater, &release, &newer) && newer == 0);
    updater_free(updater);
    stop(server);
    // An old build, properly signed, served as the new version.
    char *error = refusal("downgrade", "linux-x86_64", TEST_KEY, OLD_BUILD, strlen(OLD_BUILD), OLD_SIGNATURE);
    CONTAINS(error, "refusing the download of version 0.3.0: it is signed as version 0.1.0");
    // A signed build that is not newer than the running one.
    server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    updater = updater_of(server, "linux-x86_64", "0.2.0");
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    void *same = updater_of(server, "linux-x86_64", "0.3.0");
    Buf build = {0};
    Err *refused = updater_download(same, &release, &build);
    assert(refused);
    CONTAINS(refused->msg, "it is not newer than this version, 0.3.0");
    err_free(refused);
    buf_free(&build);
    updater_free(same);
    release_free(&release);
    updater_free(updater);
    stop(server);
}

static void refuses_builds_for_another_platform(void) {
    // The Linux build, uploaded as the Windows one.
    char *error = refusal("platform", "windows-x86_64", TEST_KEY, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    CONTAINS(error, "refusing the download of version 0.3.0: it is signed as a build for linux-x86_64, not windows-x86_64");
}

static void sends_users_to_the_release_page_when_the_folder_is_read_only(void) {
    Server *server = release_with("0.3.0", LINUX, NEW_BUILD, strlen(NEW_BUILD), NEW_SIGNATURE);
    void *updater = updater_of(server, "linux-x86_64", "0.2.0");
    Release release = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &release, &newer) && newer == 1);
    char *dir = temp_dir("read-only"), exe[400], probe[400];
    snprintf(exe, sizeof exe, "%s/trashpanda", dir);
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    assert(chmod(dir, 0555) == 0);
    snprintf(probe, sizeof probe, "%s/probe", dir);
    FILE *ignored = fopen(probe, "w");      // Root ignores permissions.
    if (ignored) {
        fclose(ignored);
        printf("update: (running as root: the read-only folder is not tried)\n");
    } else {
        Err *error = updater_install_with(updater, &release, exe, copy_into_place, NULL);
        assert(chmod(dir, 0755) == 0);
        assert(error && error->kind == ERR_UNWRITABLE && !error->cause);
        char expected[900];
        snprintf(expected, sizeof expected, "cannot write to %s (Permission denied (os error 13)); "
                 "download the new version by hand from %s/releases/tag/v0.3.0", dir, server->url);
        if (strcmp(error->msg, expected)) { printf("FAIL: %s\n  want: %s\n", error->msg, expected); exit(1); }
        err_free(error);
        assert(holds(exe, OLD_BUILD, strlen(OLD_BUILD)));
        // It gives up before downloading the build.
        assert(!requested(server, LINUX));
    }
    assert(chmod(dir, 0755) == 0);
    release_free(&release);
    updater_free(updater);
    stop(server);
    free(dir);
}

static char *slurp(const char *path) {
    Buf b = {0};
    Err *error = file_read_all(path, &b);
    if (error) { printf("could not read %s: %s\n", path, error->msg); exit(1); }
    return b.ptr;
}

static void run(const char *format, ...) {
    char command[2000];
    va_list args;
    va_start(args, format);
    vsnprintf(command, sizeof command, format, args);
    va_end(args);
    if (system(command) != 0) { printf("failed: %s\n", command); exit(1); }
}

// Signatures made here and now, with a key pair of this run.
static void checks_signatures_made_with_minisign(void) {
    if (system("command -v minisign >/dev/null") != 0) {
        printf("update: (no minisign tool: its signatures are not tried)\n");
        return;
    }
    char *dir = temp_dir("signed");
    // A megabyte and a bit, so that the hash is of more than one block.
    size_t size = (1 << 20) + 12345;
    char *build = malloc(size), path[400];
    for (size_t i = 0; i < size; i++) build[i] = (char)(i * 2654435761u >> 13);
    snprintf(path, sizeof path, "%s/build", dir);
    write_file(path, build, size);
    run("cd %s && minisign -G -W -p pub -s sec >/dev/null && minisign -G -W -p pub2 -s sec2 >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x good.minisig -t 'trashpanda 9.9.9 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -l -s sec -m build -x legacy.minisig -t 'trashpanda 9.9.9 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec2 -m build -x other.minisig -t 'trashpanda 9.9.9 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x windows.minisig -t 'trashpanda 9.9.9 windows-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x old.minisig -t 'trashpanda 0.1.0 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x plain.minisig >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x four.minisig -t 'trashpanda 9.9.9 linux-x86_64 extra' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x two.minisig -t 'trashpanda 9.9.9' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x name.minisig -t 'raccoon 9.9.9 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x version.minisig -t 'trashpanda v9.9.9 linux-x86_64' >/dev/null", dir);
    run("cd %s && minisign -S -s sec -m build -x spaces.minisig -t 'trashpanda  9.9.9 linux-x86_64' >/dev/null", dir);
    snprintf(path, sizeof path, "%s/pub", dir);
    char *key = slurp(path);

    Version current = version("0.4.0");
    void *updater = NULL;
    assert(!updater_with("http://127.0.0.1:9/releases", "linux-x86_64", &current, key, &updater));
    Release release = {.version = version("9.9.9"), .page = NULL, .asset = NULL};
    struct { const char *file, *reason; } cases[] = {
        {"good", NULL},
        {"legacy", "it is not signed with the trashpanda release key (Unexpected signature algorithm)"},
        {"other", "it is not signed with the trashpanda release key (The signature was created with a different key than the one provided)"},
        {"windows", "it is signed as a build for windows-x86_64, not linux-x86_64"},
        {"old", "it is signed as version 0.1.0"},
        {"plain", "unexpected signed comment \"timestamp:"},
        {"four", "unexpected signed comment \"trashpanda 9.9.9 linux-x86_64 extra\""},
        {"two", "unexpected signed comment \"trashpanda 9.9.9\""},
        {"name", "unexpected signed comment \"raccoon 9.9.9 linux-x86_64\""},
        {"version", "unexpected signed comment \"trashpanda v9.9.9 linux-x86_64\""},
        {"spaces", "unexpected signed comment \"trashpanda  9.9.9 linux-x86_64\""},
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        snprintf(path, sizeof path, "%s/%s.minisig", dir, cases[i].file);
        char *signature = slurp(path);
        Err *error = update_verify_(updater, build, size, signature, strlen(signature), &release);
        if (!cases[i].reason) {
            if (error) { printf("FAIL: %s refused: %s\n", cases[i].file, error->msg); exit(1); }
            // The same signature for anything else is refused: one byte
            // changed, at either end or in the middle, or one more or fewer.
            size_t at[] = {0, size / 2, size - 1};
            for (int j = 0; j < 3; j++) {
                build[at[j]] ^= 0x40;
                error = update_verify_(updater, build, size, signature, strlen(signature), &release);
                assert(error);
                CONTAINS(error->msg, "refusing the download of version 9.9.9: it is not signed with the trashpanda release key (The signature verification failed)");
                err_free(error);
                build[at[j]] ^= 0x40;
            }
            error = update_verify_(updater, build, size - 1, signature, strlen(signature), &release);
            assert(error);
            err_free(error);
            error = update_verify_(updater, build, 0, signature, strlen(signature), &release);
            assert(error);
            err_free(error);
            // So is one whose signed comment was changed, or whose second
            // signature is another's.
            char *changed = strdup(signature);
            memcpy(strstr(changed, "9.9.9"), "9.9.8", 5);
            error = update_verify_(updater, build, size, changed, strlen(changed), &release);
            assert(error);
            CONTAINS(error->msg, "(The signature verification failed)");
            err_free(error);
            free(changed);
        } else {
            if (!error) { printf("FAIL: %s accepted\n", cases[i].file); exit(1); }
            CONTAINS(error->msg, "refusing the download of version 9.9.9: ");
            CONTAINS(error->msg, cases[i].reason);
            err_free(error);
        }
        free(signature);
    }
    // The release it is signed as has to be the one that was offered, and
    // newer than this build.
    snprintf(path, sizeof path, "%s/good.minisig", dir);
    char *signature = slurp(path);
    release.version = version("9.9.10");
    Err *error = update_verify_(updater, build, size, signature, strlen(signature), &release);
    assert(error);
    CONTAINS(error->msg, "refusing the download of version 9.9.10: it is signed as version 9.9.9");
    err_free(error);
    updater_free(updater);
    current = version("9.9.9");
    release.version = version("9.9.9");
    assert(!updater_with("http://127.0.0.1:9/releases", "linux-x86_64", &current, key, &updater));
    error = update_verify_(updater, build, size, signature, strlen(signature), &release);
    assert(error);
    CONTAINS(error->msg, "refusing the download of version 9.9.9: it is not newer than this version, 9.9.9");
    err_free(error);
    updater_free(updater);

    // The whole way, from a release: check, download, verify, rename into place.
    Server *server = release_with("9.9.9", LINUX, build, size, signature);
    updater = updater_for(server, "linux-x86_64", "0.4.0", key);
    Release offered = {0};
    uint64_t newer = 0;
    assert(!updater_check(updater, &offered, &newer) && newer == 1 && offered.version.major == 9);
    char exe[400];
    snprintf(exe, sizeof exe, "%s/trashpanda", dir);
    write_file(exe, OLD_BUILD, strlen(OLD_BUILD));
    assert(!updater_install_at(updater, &offered, exe));
    assert(holds(exe, build, size));
    assert(count(dir, 1) == 0);
    release_free(&offered);
    updater_free(updater);
    stop(server);
    free(signature);
    free(key);
    free(build);
    free(dir);
}

static void starts_the_program_again(void) {
    char *dir = temp_dir("restart"), script[400], marker[400];
    snprintf(script, sizeof script, "%s/program", dir);
    snprintf(marker, sizeof marker, "%s/started", dir);
    FILE *file = fopen(script, "w");
    fprintf(file, "#!/bin/sh\necho \"started with $# arguments\" > '%s'\n", marker);
    fclose(file);
    assert(chmod(script, 0755) == 0);
    assert(!update_restart(script));
    for (int tries = 0; tries < 200 && access(marker, F_OK) != 0; tries++) usleep(10000);
    usleep(20000);
    assert(holds(marker, "started with 0 arguments\n", 25));
    // What cannot be started is an error, in the system's words.
    Err *error = update_restart("/tmp/tp-update-no-such-program");
    assert(error && error->kind == 1 && error->code == ENOENT);
    assert(!strcmp(error->msg, "No such file or directory (os error 2)"));
    err_free(error);
    assert(chmod(script, 0644) == 0);
    error = update_restart(script);
    assert(error && error->code == EACCES);
    err_free(error);
    free(dir);
}

// Ask the project's real releases, and check the real 0.4.0 build against
// the key that is assembled in.
static void asks_the_real_releases(void) {
    void *updater = updater_new();
    Release release = {0};
    uint64_t newer = 7;
    Err *error = updater_check(updater, &release, &newer);
    if (error) { printf("update: LIVE CHECK FAILED: %s\n", chain(error)); exit(1); }
    if (newer) printf("update: live: the releases offer %lu.%lu.%lu, at %s, as %s\n", release.version.major,
                      release.version.minor, release.version.patch, release.page, release.asset);
    else printf("update: live: 0.4.0 is the newest version\n");
    if (newer) release_free(&release);

    // To this build, 0.4.0 is not newer; everything before that has to hold.
    Release real = {.version = version("0.4.0"), .page = strdup("page"), .asset = strdup(LINUX)};
    Buf build = {0};
    error = updater_download(updater, &real, &build);
    if (!error) { printf("update: LIVE: the 0.4.0 build was taken as newer\n"); exit(1); }
    printf("update: live: the 0.4.0 build, %zu bytes: %s\n", build.len, chain(error));
    if (strcmp(error->msg, "refusing the download of version 0.4.0: it is not newer than this version, 0.4.0")) exit(1);
    err_free(error);
    updater_free(updater);

    // To a 0.3.9 with the same key, it is an update.
    Buf key = {0}, signature = {0};
    assert(!file_read_all("minisign.pub", &key));
    Version before = version("0.3.9");
    assert(!updater_with("https://github.com/DLialios/trashpanda/releases", "linux-x86_64", &before, key.ptr, &updater));
    buf_clear(&build);
    error = updater_download(updater, &real, &build);
    if (error) { printf("update: LIVE: the 0.4.0 build was refused: %s\n", chain(error)); exit(1); }
    assert(build.len > 1 << 20 && !memcmp(build.ptr, "\x7f" "ELF", 4));
    // With one byte flipped, it is no longer what was signed.
    char path[400];
    snprintf(path, sizeof path, "%s/live.minisig", scratch);
    run("curl -sSL -o %s https://github.com/DLialios/trashpanda/releases/download/v0.4.0/" LINUX ".minisig", path);
    assert(!file_read_all(path, &signature));
    assert(!update_verify_(updater, build.ptr, build.len, signature.ptr, signature.len, &real));
    build.ptr[build.len / 3] ^= 1;
    error = update_verify_(updater, build.ptr, build.len, signature.ptr, signature.len, &real);
    assert(error);
    printf("update: live: with a byte flipped: %s\n", error->msg);
    CONTAINS(error->msg, "it is not signed with the trashpanda release key (The signature verification failed)");
    err_free(error);
    // For Windows, the Linux build is refused.
    build.ptr[build.len / 3] ^= 1;
    updater_free(updater);
    assert(!updater_with("https://github.com/DLialios/trashpanda/releases", "windows-x86_64", &before, key.ptr, &updater));
    error = update_verify_(updater, build.ptr, build.len, signature.ptr, signature.len, &real);
    assert(error);
    CONTAINS(error->msg, "it is signed as a build for linux-x86_64, not windows-x86_64");
    err_free(error);
    updater_free(updater);
    release_free(&real);
    buf_free(&build);
    buf_free(&key);
    buf_free(&signature);
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    assert(mkdtemp(scratch));
    http_init();
    compares_versions_by_number();
    reads_latest_json();
    installs_a_signed_newer_build();
    a_second_update_cannot_spoil_the_first_ones_build();
    refuses_to_install_where_the_program_no_longer_is();
    refuses_builds_without_a_good_signature();
    refuses_downgrades();
    refuses_builds_for_another_platform();
    sends_users_to_the_release_page_when_the_folder_is_read_only();
    checks_signatures_made_with_minisign();
    starts_the_program_again();
    if (argc > 1 && !strcmp(argv[1], "live")) asks_the_real_releases();
    char command[100];
    snprintf(command, sizeof command, "rm -rf %s", scratch);
    (void)!system(command);
    printf("update: ok\n");
    return 0;
}
