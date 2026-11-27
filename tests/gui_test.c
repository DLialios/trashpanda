// Exercises the window (src/gui*.asm) without a screen, through the
// toolkit's frames-without-a-window, with tests/stub_download.c standing in
// for the download engine: the window tests of the Rust program's tests.rs,
// and pictures of every state of the window to look at.
//
//   gui_test [DIR]             run the checks; pictures go to DIR (default /tmp/tp-gui-out)
//   gui_test --window S [ZIP]  open the real window, with the package if one is given, and
//                              close it after S seconds (under GDK_BACKEND=broadway this
//                              needs no screen). It asks the real mirror and the real
//                              releases, as the program does when it opens.
//
// Run it from the repository's root: it reads assets/, and 2440760.zip if it is there. To build it:
//
//   cc -o build/gui_test tests/gui_test.c build/{gui,gui_view,gui_package}.o
//      build/{ui,ui_draw,ui_widgets,ui_gtk,ui_snap}.o
//      build/{rt,crypto,json,log,http,common,zip,depot,glimpse,select,appinfo,update}.o
//      $(pkg-config --cflags --libs gtk+-3.0 pangocairo fontconfig)
//      -lcurl -lz -lzstd -llzma -lcrypto -lpthread -lm
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <assert.h>
#include <malloc.h>
#include <netinet/in.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include "stub_download.c"

// ui.inc
typedef struct { double x, y, w, h; } Rect;
typedef struct { char *text; double x, y, w, h; } TextItem;
typedef struct { int close, minimize, maximize, move, resize, cursor, repaint, repaint_ms; char *url; } Requests;
typedef struct {
    double w, h, mx, my, dx, dy, wheel_x, wheel_y, time, dt;
    int has_pointer, down, pressed, released, focused, maximized, fullscreen, nkeys;
    int keys[64];
    Buf text;
    char *dropped;
} UiInput;
extern UiInput ui_in;
enum { DIALOG_OPEN_ZIP = 1, DIALOG_FOLDER, DIALOG_SAVE };
enum { KEY_BACKSPACE = 1 };
enum { EDGE_N, EDGE_S, EDGE_W, EDGE_E, EDGE_NW, EDGE_NE, EDGE_SW, EDGE_SE };
int ui_snapshot_begin(int, int);
void ui_snapshot_end(void);
int ui_snapshot_resize(int, int);
void ui_snapshot_frame(void (*)(void));
void ui_snapshot_frames(void (*)(void), long);
void ui_snapshot_advance(long);
void ui_snapshot_pointer(double, double);
void ui_snapshot_pointer_leave(void);
void ui_snapshot_button(int);
void ui_snapshot_wheel(double, double);
void ui_snapshot_text(const char *);
void ui_snapshot_key(int, int);
void ui_snapshot_drop(const char *);
void ui_snapshot_window(int, int);
void ui_snapshot_dialog(const char *);
int ui_snapshot_dialog_kind(void);
Requests *ui_snapshot_requests(void);
int ui_snapshot_png(const char *);
long ui_text_count(void);
TextItem *ui_text_item(long);
int ui_text_find(const char *, Rect *);
void ui_close(void);
void ui_request_repaint_after(int);
Err *ui_run(void (*)(void));

// model.inc
enum { WINDOWS, MAC, LINUX, NO_PLATFORM = -1 };
enum { SEL_SYSTEM, SEL_ARCH, SEL_LANGUAGE, SEL_LOW_VIOLENCE, SEL_OTHER, SEL_DLC };
typedef struct { const char *kind, *value; } Pair;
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
typedef struct Record Record;
Err *appinfo_parse(const char *, size_t, uint32_t, Record **);
const char *intern(const char *);
size_t offer_count(const Offer *, const Selector *);
int selector_equal(const Selector *, const Selector *);
int choices_without_has(const Choices *, uint32_t);

// rt and the rest
void crypto_init(void);
void http_init(void);
void log_start(const char *, int, char **);
void log_fmt(const char *, ...);
void log_text(Buf *);
void buf_put(Buf *, const void *, size_t);
void buf_putc(Buf *, int);
void buf_puts(Buf *, const char *);
void buf_free(Buf *);
void buf_clear(Buf *);
void err_free(Err *);

// gui.inc
enum { UPDATE_IDLE, UPDATE_CHECKING, UPDATE_AVAILABLE, UPDATE_INSTALLING, UPDATE_RESTARTING, UPDATE_FAILED };
enum { NEXT_CHECKING, NEXT_DOWNLOAD, NEXT_PATCH, NEXT_RESUME, NEXT_DONE };
enum { LOOK_TILES, LOOK_LIST };
enum { PICK_NONE, PICK_PACKAGE, PICK_OUTPUT, PICK_LOG };
typedef struct { Selector sel; uint64_t look; } Kind;
typedef struct { uint64_t major, minor, patch; } Version;
void gui_frame(void);
uint32_t gui_blue_at(double);
int gui_edge_at(Rect *, double, double);
const char *gui_what_to_press(int, int, int);
int gui_next_of(int, int, uint64_t, uint64_t);
const char *gui_next_label(int);
void gui_arranged(const Offer *, Buf *);
void gui_test_reset(const char *);
int gui_test_open(const char *);
void gui_test_choose(const char *);
void gui_test_come_back(void);
void gui_test_set_output(const char *);
int gui_test_settle(void);
void gui_test_idle_download(void);
void gui_test_pause(void);
void gui_test_chosen_files(Buf *);
Progress *gui_test_progress(void);
int gui_test_has_previous(void);
int gui_test_collect_found(void);
const char *gui_test_record_name(void);
uint32_t *gui_test_skip(size_t *);
Choices *gui_test_choices(void);
void gui_test_show(Package *, Record *);
void gui_test_name(uint32_t, const char *);
void gui_test_package_frame(void);
void gui_test_update(int, Version *, const char *, const char *);
void gui_test_error(const char *);
void gui_test_update_job(int, Err *, int, Version *, const char *);
void gui_test_check_for_update(void);
long gui_test_update_state(void);
Err *err_io(int);
void gui_test_windows(int, int);
int gui_test_picking(void);

static const char *out_dir = "/tmp/tp-gui-out";
static char scratch[] = "/tmp/tp-gui-test-XXXXXX";
static int failures;
static void (*frame_proc)(void) = gui_frame;

#define CHECK(what) do { if (!(what)) { printf("FAILED line %d: %s\n", __LINE__, #what); failures++; } } while (0)

static void nap_ms(int ms) { struct timespec ts = {ms / 1000, ms % 1000 * 1000000L}; nanosleep(&ts, NULL); }

// ---------------------------------------------------------------------------
// The window, driven

static void frames(int n) { ui_snapshot_frames(frame_proc, n); }

static void shot(const char *name) {
    char path[512];
    snprintf(path, sizeof path, "%s/%s.png", out_dir, name);
    if (ui_snapshot_png(path)) { printf("could not write %s\n", path); failures++; }
}

static int has(const char *text) { return ui_text_find(text, NULL); }

static int any_contains(const char *part) {
    for (long i = 0; i < ui_text_count(); i++)
        if (strstr(ui_text_item(i)->text, part)) return 1;
    return 0;
}

static void dump_texts(void) {
    for (long i = 0; i < ui_text_count(); i++) printf("  \"%s\"\n", ui_text_item(i)->text);
}

#define HAS(text) do { if (!has(text)) { printf("FAILED line %d: no \"%s\" in\n", __LINE__, text); dump_texts(); failures++; } } while (0)
#define HAS_NOT(part) do { if (any_contains(part)) { printf("FAILED line %d: \"%s\" is shown\n", __LINE__, part); failures++; } } while (0)

static double right_edge(void) {
    double edge = 0;
    for (long i = 0; i < ui_text_count(); i++) {
        TextItem *item = ui_text_item(i);
        if (item->x + item->w > edge) edge = item->x + item->w;
    }
    return edge;
}

static Rect where(const char *text) {
    Rect r = {0};
    if (!ui_text_find(text, &r)) { printf("no text \"%s\" on the window\n", text); dump_texts(); failures++; }
    return r;
}

static void move_to(double x, double y) { ui_snapshot_pointer(x, y); frames(2); }
static void click_at(double x, double y) {
    move_to(x, y);
    ui_snapshot_button(1); frames(1);
    ui_snapshot_button(0); frames(3);
}
static void click(const char *text) { Rect r = where(text); click_at(r.x + r.w / 2, r.y + r.h / 2); }
static void hover(const char *text) {
    Rect r = where(text);
    move_to(r.x + r.w / 2, r.y + r.h / 2);
    ui_snapshot_advance(700);
    frames(2);
}

// ---------------------------------------------------------------------------
// Packages made here

static Depot *depot_of(uint32_t id, const char *file) {
    Depot *depot = calloc(1, sizeof *depot);
    depot->id = id;
    depot->manifest = 1000000000000000000ull + id;
    depot->entries = calloc(1, sizeof(Entry));
    depot->nentries = depot->files = 1;
    depot->entries[0].name = (char *)file;
    depot->entries[0].namelen = strlen(file);
    depot->entries[0].size = depot->size = 7;      // "content"
    return depot;
}

static Package *package_of(uint32_t app, const char *name, const char *build, Depot **depots, size_t count) {
    Package *package = calloc(1, sizeof *package);
    package->refs = 1;
    package->has_app = app != 0;
    package->app = app;
    package->app_name = (char *)name;
    package->build = (char *)build;
    package->depots = malloc(count * sizeof *depots);
    memcpy(package->depots, depots, count * sizeof *depots);
    package->ndepots = count;
    return package;
}

static Record *record_of(const char *json, uint32_t app) {
    Record *record = NULL;
    Err *err = appinfo_parse(json, strlen(json), app, &record);
    if (err) { printf("record: %s\n", err->msg); err_free(err); failures++; return NULL; }
    return record;
}

// A package with a depot for each ID a record lists.
static Package *package_for(const char *json, uint32_t app, const char *build, const uint32_t *ids, size_t count) {
    (void)json;
    Depot **depots = malloc(count * sizeof *depots);
    for (size_t i = 0; i < count; i++) depots[i] = depot_of(ids[i], "x");
    Package *package = package_of(app, NULL, build, depots, count);
    free(depots);
    return package;
}

// Show a package in memory as the Rust tests' `Drawn` does: only the package
// and its choices, in a window `width` wide, no folder chosen.
static void draw(Package *package, Record *record, double width) {
    gui_test_reset(NULL);
    gui_test_show(package, record);
    frame_proc = gui_test_package_frame;
    ui_snapshot_resize((int)width, 700);
    ui_snapshot_pointer_leave();
    for (int i = 0; i < 3; i++) { ui_snapshot_advance(200); frames(1); }
}

// ---------------------------------------------------------------------------
// Package files made here

static void varint(Buf *b, uint64_t value) {
    while (value >= 0x80) { buf_putc(b, (int)(value & 0x7f) | 0x80); value >>= 7; }
    buf_putc(b, (int)value);
}
static void pb_int(Buf *b, int field, uint64_t value) { varint(b, (uint64_t)field << 3); varint(b, value); }
static void pb_bytes(Buf *b, int field, const void *data, size_t size) {
    varint(b, (uint64_t)field << 3 | 2);
    varint(b, size);
    buf_put(b, data, size);
}
static void section(Buf *b, uint32_t magic, const Buf *data) {
    uint32_t size = (uint32_t)data->len;
    buf_put(b, &magic, 4);
    buf_put(b, &size, 4);
    buf_put(b, data->ptr, data->len);
}

typedef struct { const char *name; const char *data; } File;

// A manifest for a depot whose files are one chunk each.
static Buf manifest(uint32_t depot, uint64_t id, const File *files, size_t count) {
    Buf payload = {0}, metadata = {0}, out = {0};
    for (size_t i = 0; i < count; i++) {
        Buf chunk = {0}, mapping = {0};
        uint8_t sha[20];
        size_t size = strlen(files[i].data);
        sha1(files[i].data, size, sha);
        pb_bytes(&chunk, 1, sha, 20);
        pb_int(&chunk, 3, 0);
        pb_int(&chunk, 4, size);
        pb_bytes(&mapping, 1, files[i].name, strlen(files[i].name));
        pb_int(&mapping, 2, size);
        pb_int(&mapping, 3, 0);
        pb_bytes(&mapping, 6, chunk.ptr, chunk.len);
        pb_bytes(&payload, 1, mapping.ptr, mapping.len);
        buf_free(&chunk);
        buf_free(&mapping);
    }
    pb_int(&metadata, 1, depot);
    pb_int(&metadata, 2, id);
    pb_int(&metadata, 3, 1794069781);
    pb_int(&metadata, 4, 0);
    section(&out, 0x71F617D0, &payload);
    section(&out, 0x1F4812BE, &metadata);
    uint32_t end = 0x32C415AB;
    buf_put(&out, &end, 4);
    buf_free(&payload);
    buf_free(&metadata);
    return out;
}

// A zip of files, stored as they are.
typedef struct { Buf out, directory; int count; } Zip;
static void zip_add(Zip *zip, const char *name, const void *data, size_t size) {
    uint32_t crc = (uint32_t)crc32(0, data, (uInt)size), at = (uint32_t)zip->out.len, n = (uint32_t)size;
    uint16_t name_len = (uint16_t)strlen(name);
    uint8_t local[30] = {'P', 'K', 3, 4, 20, 0}, central[46] = {'P', 'K', 1, 2, 20, 0, 20, 0};
    memcpy(local + 14, &crc, 4); memcpy(local + 18, &n, 4); memcpy(local + 22, &n, 4); memcpy(local + 26, &name_len, 2);
    buf_put(&zip->out, local, 30);
    buf_put(&zip->out, name, name_len);
    buf_put(&zip->out, data, size);
    memcpy(central + 16, &crc, 4); memcpy(central + 20, &n, 4); memcpy(central + 24, &n, 4);
    memcpy(central + 28, &name_len, 2); memcpy(central + 42, &at, 4);
    buf_put(&zip->directory, central, 46);
    buf_put(&zip->directory, name, name_len);
    zip->count++;
}
static void zip_write(Zip *zip, const char *path) {
    uint32_t at = (uint32_t)zip->out.len, size = (uint32_t)zip->directory.len;
    uint16_t count = (uint16_t)zip->count;
    uint8_t end[22] = {'P', 'K', 5, 6};
    memcpy(end + 8, &count, 2); memcpy(end + 10, &count, 2); memcpy(end + 12, &size, 4); memcpy(end + 16, &at, 4);
    buf_put(&zip->out, zip->directory.ptr, zip->directory.len);
    buf_put(&zip->out, end, 22);
    // Written beside it and moved into place, as a newer package replaces an old one.
    char temp[600];
    snprintf(temp, sizeof temp, "%s.new", path);
    FILE *file = fopen(temp, "wb");
    assert(file && fwrite(zip->out.ptr, 1, zip->out.len, file) == zip->out.len);
    fclose(file);
    assert(rename(temp, path) == 0);
    buf_free(&zip->out);
    buf_free(&zip->directory);
}

static const char KEY_HEX[] = "0707070707070707070707070707070707070707070707070707070707070707";

static char *record_json(uint32_t app, const char *name, uint32_t depot, uint32_t dlc) {
    Buf b = {0};
    buf_fmt(&b, "{\"status\": \"success\", \"data\": {\"%u\": {\"common\": {\"name\": \"%s\"}, \"depots\": {", (uint64_t)app, name);
    if (depot) buf_fmt(&b, "\"%u\": {\"dlcappid\": \"%u\"}", (uint64_t)depot, (uint64_t)dlc);
    buf_fmt(&b, "}}}}");
    return b.ptr;
}

typedef struct { uint32_t id; File files[2]; int nfiles; } DepotFiles;

// Write at `path` a package with a manifest for each of the depots, each
// file one chunk, and the app's record, so that no lookup runs. `build`
// tells versions apart: it is added to every manifest ID.
static void package_zip(const char *path, const DepotFiles *depots, int count, uint64_t build) {
    Zip zip = {0};
    Buf lua = {0};
    buf_puts(&lua, "-- comment addappid(1, 1, \"not a key\")\naddappid(2862860) -- the app\n");
    for (int i = 0; i < count; i++)
        buf_fmt(&lua, "addappid(%u, 1, \"%s\") -- Depot %u\nsetManifestid(%u, \"1\", 0)\n", (uint64_t)depots[i].id, KEY_HEX,
                (uint64_t)depots[i].id, (uint64_t)depots[i].id);
    zip_add(&zip, "game.lua", lua.ptr, lua.len);
    char *record = record_json(2862860, "Game", 0, 0);
    zip_add(&zip, "appinfo/2862860.json", record, strlen(record));
    for (int i = 0; i < count; i++) {
        char name[64];
        snprintf(name, sizeof name, "%u.manifest", depots[i].id);
        Buf data = manifest(depots[i].id, 9876543210123456789ull + build, depots[i].files, (size_t)depots[i].nfiles);
        zip_add(&zip, name, data.ptr, data.len);
        buf_free(&data);
    }
    zip_write(&zip, path);
    free(record);
    buf_free(&lua);
}

// A package of one app and one depot with no files, and no record.
static void plain_zip(const char *path, uint32_t app, uint32_t depot) {
    Zip zip = {0};
    Buf lua = {0};
    buf_fmt(&lua, "addappid(%u) -- Lua name %u\naddappid(%u, 1, \"%s\")\n", (uint64_t)app, (uint64_t)app, (uint64_t)depot, KEY_HEX);
    zip_add(&zip, "a.lua", lua.ptr, lua.len);
    char name[64];
    snprintf(name, sizeof name, "%u_1.manifest", depot);
    Buf data = manifest(depot, 9876543210123456789ull, NULL, 0);
    zip_add(&zip, name, data.ptr, data.len);
    zip_write(&zip, path);
    buf_free(&data);
    buf_free(&lua);
}

static void write_file(const char *path, const char *data) {
    FILE *file = fopen(path, "wb");
    assert(file);
    fwrite(data, 1, strlen(data), file);
    fclose(file);
}

// ---------------------------------------------------------------------------
// A local stand-in for the mirror

typedef const char *(*Reply)(const char *path, char **body);
static struct { int fd; char url[64]; Reply reply; pthread_mutex_t lock; char requests[256][32]; int count; } server;

static void *serve_one(void *arg) {
    int fd = (int)(intptr_t)arg;
    char request[4096];
    size_t have = 0;
    while (have < sizeof request - 1) {
        ssize_t got = read(fd, request + have, sizeof request - 1 - have);
        if (got <= 0) break;
        have += (size_t)got;
        request[have] = 0;
        if (strstr(request, "\r\n\r\n")) break;
    }
    request[have] = 0;
    char path[64] = "";
    sscanf(request, "%*s %63s", path);
    char *body = NULL;
    pthread_mutex_lock(&server.lock);
    snprintf(server.requests[server.count++ % 256], 32, "%.31s", path);
    pthread_mutex_unlock(&server.lock);
    const char *status = server.reply(path, &body);
    char head[256];
    size_t length = body ? strlen(body) : 0;
    int n = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n", status, length);
    if (write(fd, head, (size_t)n) == n && length) (void)!write(fd, body, length);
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

static int requested(const char *path) {
    int count = 0;
    pthread_mutex_lock(&server.lock);
    for (int i = 0; i < server.count; i++) count += !strcmp(server.requests[i], path);
    pthread_mutex_unlock(&server.lock);
    return count;
}

// Wait for the lookup to end, taking what it finds.
static void lookup_ends(void) {
    for (int i = 0; gui_test_collect_found(); i++) {
        if (i > 1000) { printf("the lookup never ended\n"); failures++; return; }
        nap_ms(10);
    }
}

// ---------------------------------------------------------------------------
// The tests of tests.rs

static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }

static void png_size(const char *path, uint32_t *w, uint32_t *h) {
    uint8_t head[24] = {0};
    FILE *file = fopen(path, "rb");
    *w = *h = 0;
    if (!file) return;
    if (fread(head, 1, 24, file) == 24 && !memcmp(head, "\x89PNG\r\n\x1a\n", 8)) { *w = be32(head + 16); *h = be32(head + 20); }
    fclose(file);
}

static void window_icon_is_a_square_png(void) {
    uint32_t w, h;
    png_size("assets/icon.png", &w, &h);
    CHECK(w == 256 && h == 256);
}

static void banner_mark_is_three_times_the_size_it_is_drawn_at(void) {
    uint32_t w, h;
    png_size("assets/mark.png", &w, &h);
    CHECK(w == 108 && h == 90);                 // 36 by 30 points on the banner.
}

static void the_banner_runs_from_navy_to_a_bright_blue(void) {
    CHECK(gui_blue_at(0.0) == 0x0b1830ff);
    CHECK(gui_blue_at(0.68) == 0x144b7eff);
    CHECK(gui_blue_at(1.0) == 0x1387b8ff);
    // Between two of its colours it is between them, and past its ends it stays.
    CHECK(gui_blue_at(0.84) == 0x14699bff);
    CHECK(gui_blue_at(-1.0) == gui_blue_at(0.0) && gui_blue_at(2.0) == gui_blue_at(1.0));
}

static void a_press_resizes_the_window_only_near_its_edges(void) {
    Rect room = {0, 0, 1000, 700};
    // The middle of each edge resizes one way.
    CHECK(gui_edge_at(&room, 500, 2) == EDGE_N);
    CHECK(gui_edge_at(&room, 500, 698) == EDGE_S);
    CHECK(gui_edge_at(&room, 2, 350) == EDGE_W);
    CHECK(gui_edge_at(&room, 998, 350) == EDGE_E);
    // A corner resizes both ways, from further along the edge than the edge is deep.
    CHECK(gui_edge_at(&room, 2, 2) == EDGE_NW);
    CHECK(gui_edge_at(&room, 990, 2) == EDGE_NE);
    CHECK(gui_edge_at(&room, 2, 690) == EDGE_SW);
    CHECK(gui_edge_at(&room, 998, 690) == EDGE_SE);
    // The rest of the window does not, the banner and its buttons included.
    CHECK(gui_edge_at(&room, 500, 26) == -1);
    CHECK(gui_edge_at(&room, 975, 26) == -1);
    CHECK(gui_edge_at(&room, 990, 690) == -1);
}

// over the hill's record, cut down: three systems, a redistributable
// borrowed from another app, a DLC, and keys that are not depots.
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

// A record with every kind of tag.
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

static void the_window_shows_the_game_its_build_and_its_choices(void) {
    Depot *redist = depot_of(228989, "vc_redist.exe");
    redist->name = "VC 2022 Redist (Shared from App 228980)";
    Depot *depots[] = {redist, depot_of(2929251, "Game.exe"), depot_of(2929252, "Game.x86_64"), depot_of(5208450, "Supporter/art.png")};
    Package *package = package_of(2929250, "over the hill (from the .lua)", "26326013 (public branch)", depots, 4);
    draw(package, record_of(OVER_THE_HILL, 2929250), 1000);
    gui_test_name(5208450, "over the hill - Supporter Edition");
    frames(2);
    const char *wanted[] = {"over the hill", "Build 26326013", "SYSTEM", "Windows", "Linux", "DLC", "1 of 1 chosen", "7 B",
                            "over the hill - Supporter Edition"};
    for (size_t i = 0; i < sizeof wanted / sizeof *wanted; i++) HAS(wanted[i]);
    // Only the package's depots count, so there is no macOS; and no depot names.
    const char *unwanted[] = {"macOS", "VC 2022 Redist (Shared from App 228980)", "over the hill (from the .lua)", "this computer", "Newer build"};
    for (size_t i = 0; i < sizeof unwanted / sizeof *unwanted; i++) HAS_NOT(unwanted[i]);
    shot("drawn-over-the-hill");

    // Without the record: the .lua file's name, and systems from the files.
    draw(package, NULL, 1000);
    const char *plain[] = {"over the hill (from the .lua)", "Build 26326013", "Windows", "Linux"};
    for (size_t i = 0; i < sizeof plain / sizeof *plain; i++) HAS(plain[i]);
    HAS_NOT("press Download");
    HAS_NOT("Newer build");
    CHECK(!has("DLC"));

    // One depot for one system: nothing to choose, so only what to do next, and nothing said of the system.
    Package *only = package_of(2929250, "over the hill (from the .lua)", "26326013 (public branch)", depots + 1, 1);
    draw(only, record_of(OVER_THE_HILL, 2929250), 1000);
    HAS("Choose a folder, then press Download.");
    CHECK(!has("SYSTEM") && !has("Windows") && !has("Linux") && !has("DLC"));
    shot("drawn-nothing-to-choose");
    // A depot with no tags at all: the same.
    Depot *plain_depot = depot_of(77, "data.pak");
    Package *untagged = package_of(2929250, "over the hill (from the .lua)", "26326013 (public branch)", &plain_depot, 1);
    draw(untagged, record_of(OVER_THE_HILL, 2929250), 1000);
    HAS("Choose a folder, then press Download.");
    CHECK(!has("SYSTEM"));

    // Every kind of tag: tiles under a heading for each, and the DLC list.
    uint32_t ids[] = {101, 102, 103, 104, 105, 106, 107, 108, 109, 110};
    Package *every = package_for(EVERY_TAG, 100, NULL, ids, 10);
    draw(every, record_of(EVERY_TAG, 100), 1000);
    const char *all[] = {"App 100", "SYSTEM", "ARCHITECTURE", "32-bit", "64-bit", "LANGUAGE", "No extra", "German", "English",
                         "LOW VIOLENCE", "Off", "On", "DLC", "2 of 2 chosen", "DLC 200", "DLC 300"};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) HAS(all[i]);
    shot("drawn-every-tag");
    gui_test_reset(NULL);
}

static void tells_an_update_from_a_first_download(void) {
    // The window's part: what the main button says for what a check found.
    CHECK(gui_next_of(0, 0, 0, 0) == NEXT_DOWNLOAD && !strcmp(gui_next_label(NEXT_DOWNLOAD), "Download"));
    CHECK(gui_next_of(0, 0, 0, 10) == NEXT_DOWNLOAD);
    CHECK(gui_next_of(0, 0, 4, 10) == NEXT_RESUME && !strcmp(gui_next_label(NEXT_RESUME), "Resume"));
    CHECK(gui_next_of(0, 1, 4, 10) == NEXT_PATCH && !strcmp(gui_next_label(NEXT_PATCH), "Patch"));
    CHECK(gui_next_of(0, 1, 0, 10) == NEXT_PATCH);
    CHECK(gui_next_of(0, 1, 10, 10) == NEXT_DONE && !strcmp(gui_next_label(NEXT_DONE), "Download"));
    CHECK(gui_next_of(0, 0, 10, 10) == NEXT_DONE);
    CHECK(gui_next_of(1, 1, 4, 10) == NEXT_CHECKING && !strcmp(gui_next_label(NEXT_CHECKING), "Checking…"));
}

static void a_narrow_window_wraps_the_title_and_the_buttons(void) {
    const char *languages[] = {"polish", "german", "french", "russian", "japanese", "brazilian", "koreana", "schinese", "latam"};
    Buf json = {0};
    buf_puts(&json, "{\"status\":\"success\",\"data\":{\"100\":{\"common\":{\"name\":\"A Game With Rather a Long Name: Remastered\"},\"depots\":{");
    uint32_t ids[10];
    for (int i = 0; i < 9; i++) {
        buf_fmt(&json, "\"%u\":{\"config\":{\"language\":\"%s\"}},", (uint64_t)(i + 1), languages[i]);
        ids[i] = (uint32_t)i + 1;
    }
    ids[9] = 20;
    buf_puts(&json, "\"20\":{\"dlcappid\":\"200\"},\"branches\":{\"public\":{\"buildid\":\"9\",\"timebuildupdated\":\"1793981763\"}}}}}}");
    Package *package = package_for(json.ptr, 100, "1", ids, 10);
    // Nothing may reach past the window: what is lined up on the right would be pushed out of it.
    int widths[] = {640, 1000};
    for (int i = 0; i < 2; i++) {
        draw(package, record_of(json.ptr, 100), widths[i]);
        double edge = right_edge();
        if (edge > widths[i]) { printf("FAILED: text reaches %.1f in a window %d wide\n", edge, widths[i]); failures++; }
        HAS("Build 1");
        shot(i ? "drawn-long-name-1000" : "drawn-long-name-640");
    }
    // Narrower than the name itself: it is broken over lines.
    draw(package, record_of(json.ptr, 100), 400);
    CHECK(right_edge() <= 400);
    shot("drawn-long-name-400");
    buf_free(&json);
    gui_test_reset(NULL);
}

static const Kind *look_of(const Buf *kinds, const Selector *selector) {
    for (size_t i = 0; i < kinds->len / sizeof(Kind); i++)
        if (selector_equal(&((Kind *)kinds->ptr)[i].sel, selector)) return &((Kind *)kinds->ptr)[i];
    return NULL;
}

static const char **values(int count) {
    const char **list = calloc((size_t)count + 1, sizeof *list);
    for (int n = 0; n < count; n++) {
        char text[16];
        snprintf(text, sizeof text, "v%02d", n);
        list[n] = intern(text);
    }
    return list;
}

static void draws_a_short_choice_as_tiles_and_a_long_one_as_a_list(void) {
    Selector tier = {SEL_OTHER, intern("tier")}, language = {SEL_LANGUAGE, NULL};
    // "None" counts: 10 values and None are 11 tiles, 11 values and None a list of 12.
    int counts[] = {10, 11}, wanted[] = {LOOK_TILES, LOOK_LIST};
    for (int i = 0; i < 2; i++) {
        OfferKind kind = {intern("tier"), values(counts[i]), (size_t)counts[i]};
        Offer offer = {.other = &kind, .nother = 1};
        Buf kinds = {0};
        CHECK(offer_count(&offer, &tier) == (size_t)counts[i] + 1);
        gui_arranged(&offer, &kinds);
        const Kind *found = look_of(&kinds, &tier);
        CHECK(found && (int)found->look == wanted[i]);
        buf_free(&kinds);
        // So does "No extra".
        Offer spoken = {.languages = values(counts[i]), .nlanguages = (size_t)counts[i]};
        gui_arranged(&spoken, &kinds);
        found = look_of(&kinds, &language);
        CHECK(found && (int)found->look == wanted[i]);
        buf_free(&kinds);
    }
    // DLC is a list however few there are.
    uint32_t one[] = {7}, two[] = {7, 8};
    Offer few = {.systems = 1u << WINDOWS | 1u << LINUX, .dlc = one, .ndlc = 1};
    Buf kinds = {0};
    gui_arranged(&few, &kinds);
    Kind *list = (Kind *)kinds.ptr;
    CHECK(kinds.len == 2 * sizeof(Kind) && list[0].sel.kind == SEL_SYSTEM && list[0].look == LOOK_TILES &&
          list[1].sel.kind == SEL_DLC && list[1].look == LOOK_LIST);
    buf_free(&kinds);

    // Every tile kind first, then the lists, DLC last.
    OfferKind others[] = {{intern("a"), values(40), 40}, {intern("b"), values(3), 3}};
    Offer offer = {.systems = 1u << WINDOWS | 1u << LINUX, .low_violence = 1, .archs = values(2), .narchs = 2,
                   .languages = values(15), .nlanguages = 15, .other = others, .nother = 2, .dlc = two, .ndlc = 2};
    gui_arranged(&offer, &kinds);
    list = (Kind *)kinds.ptr;
    uint64_t order[] = {SEL_SYSTEM, SEL_ARCH, SEL_LOW_VIOLENCE, SEL_OTHER, SEL_LANGUAGE, SEL_OTHER, SEL_DLC};
    CHECK(kinds.len == 7 * sizeof(Kind));
    for (size_t i = 0; i < 7 && i < kinds.len / sizeof(Kind); i++) CHECK(list[i].sel.kind == order[i]);
    CHECK(kinds.len == 7 * sizeof(Kind) && !strcmp(list[3].sel.name, "b") && !strcmp(list[5].sel.name, "a"));
    buf_free(&kinds);
}

static void says_what_to_press_when_there_is_nothing_to_choose(void) {
#define PRESS(next, folder, downloading, want) do { const char *said = gui_what_to_press(next, folder, downloading); \
        CHECK((want) == NULL ? said == NULL : said && !strcmp(said, (want) ? (want) : "")); } while (0)
    PRESS(gui_next_of(0, 0, 0, 0), 0, 0, "Choose a folder, then press Download.");
    PRESS(gui_next_of(0, 0, 0, 10), 1, 0, "Press Download to begin.");
    PRESS(gui_next_of(0, 0, 10, 10), 1, 0, (const char *)NULL);        // It is all there already.
    PRESS(gui_next_of(0, 1, 4, 10), 1, 0, "Press Patch to begin.");
    PRESS(gui_next_of(0, 0, 4, 10), 1, 0, "Press Resume to continue.");
    // Nothing while a check or a download runs.
    CHECK(gui_next_of(1, 1, 4, 10) == NEXT_CHECKING);
    PRESS(NEXT_CHECKING, 1, 0, (const char *)NULL);
    PRESS(NEXT_RESUME, 1, 1, (const char *)NULL);
#undef PRESS
}

static int skipped(uint32_t id) {
    size_t count;
    uint32_t *skip = gui_test_skip(&count);
    for (size_t i = 0; i < count; i++)
        if (skip[i] == id) return 1;
    return 0;
}

static void a_tile_a_round_row_and_a_tick_each_change_the_choice(void) {
    const char *languages[] = {"german", "french", "italian", "spanish", "russian", "polish", "dutch", "danish", "czech", "greek", "thai"};
    Buf json = {0};
    uint32_t ids[14];
    buf_puts(&json, "{\"status\":\"success\",\"data\":{\"100\":{\"common\":{\"name\":\"Clicks\"},\"depots\":{");
    for (int i = 0; i < 11; i++) {
        buf_fmt(&json, "\"%u\":{\"config\":{\"language\":\"%s\"}},", (uint64_t)(i + 1), languages[i]);
        ids[i] = (uint32_t)i + 1;
    }
    buf_puts(&json, "\"20\":{\"config\":{\"oslist\":\"windows\"}},\"21\":{\"config\":{\"oslist\":\"linux\"}},\"22\":{\"dlcappid\":\"200\"}}}}}");
    ids[11] = 20; ids[12] = 21; ids[13] = 22;
    Package *package = package_for(json.ptr, 100, NULL, ids, 14);
    draw(package, record_of(json.ptr, 100), 1000);
    gui_test_name(200, "Clicks - Extras");
    frames(2);
    const char *wanted[] = {"SYSTEM", "LANGUAGE", "11 to choose from", "No extra", "German", "7 B", "DLC", "1 of 1 chosen", "Clicks - Extras"};
    for (size_t i = 0; i < sizeof wanted / sizeof *wanted; i++) HAS(wanted[i]);
    shot("drawn-clicks");

    // A tile.
    Choices *choices = gui_test_choices();
    CHECK(choices->has_system && choices->system == LINUX);     // The system this runs on.
    click("Windows");
    CHECK(choices->has_system && choices->system == WINDOWS);
    CHECK(skipped(21) && !skipped(20));
    // A round row: the list starts on No extra, as there is no English.
    CHECK(choices->language == NULL);
    click("German");
    CHECK(choices->language && !strcmp(choices->language, "german"));
    CHECK(!skipped(1) && skipped(2));
    // A box to tick, by its name.
    click("Clicks - Extras");
    CHECK(choices_without_has(choices, 200) && skipped(22));
    HAS("0 of 1 chosen");
    click("Clicks - Extras");
    CHECK(choices->nwithout == 0 && !skipped(22));
    shot("drawn-clicks-after");
    buf_free(&json);
    gui_test_reset(NULL);
}

static void long_lists_keep_their_rows_and_their_scroll_bars_clear_of_the_windows(void) {
    // Two lists too long to both fit: each keeps its ten rows, so the kinds scroll as a whole.
    Buf json = {0};
    uint32_t ids[45];
    buf_puts(&json, "{\"status\": \"success\", \"data\": {\"7\": {\"depots\": {");
    for (int n = 1; n <= 15; n++) {
        buf_fmt(&json, "\"%u\": {\"config\": {\"language\": \"lang%02u\"}}, ", (uint64_t)n, (uint64_t)n);
        ids[n - 1] = (uint32_t)n;
    }
    for (int n = 1; n <= 30; n++) {
        buf_fmt(&json, "%s\"%u\": {\"dlcappid\": \"%u\"}", n > 1 ? ", " : "", (uint64_t)(100 + n), (uint64_t)(500 + n));
        ids[14 + n] = 100 + (uint32_t)n;
    }
    buf_puts(&json, "}}}}");
    Package *package = package_for(json.ptr, 7, NULL, ids, 45);
    draw(package, record_of(json.ptr, 7), 1000);
    HAS("No extra");
    HAS("lang09");
    // The second list is below the first, which keeps its ten rows: scroll to it.
    Rect first = where("LANGUAGE");
    ui_snapshot_pointer(500, first.y + 4);
    frames(2);
    shot("drawn-two-lists");
    ui_snapshot_wheel(0, 500);
    frames(3);
    HAS("DLC 501");
    shot("drawn-two-lists-scrolled");
    ui_snapshot_wheel(0, -500);
    frames(3);
    double both = right_edge();
    // The bar that scrolls them as a whole has room of its own at the right,
    // so the lists, and the bars inside them, end short of it.
    // The DLC alone fit, and their All and None buttons reach the edge.
    Package *alone = package_for(json.ptr, 7, NULL, ids + 15, 30);
    draw(alone, record_of(json.ptr, 7), 1000);
    HAS("DLC 501");
    double one = right_edge();
    if (one - both < 8) { printf("FAILED: text reaches %.1f with the bar and %.1f without\n", both, one); failures++; }
    shot("drawn-one-list");
    buf_free(&json);
    gui_test_reset(NULL);
}

static void chosen_files(Buf *files) {
    buf_clear(files);
    gui_test_chosen_files(files);
    if (!files->ptr) buf_puts(files, "");
}

static void a_package_replaced_under_the_same_name_is_read_again(void) {
    char path[300], out[300], file[400];
    snprintf(path, sizeof path, "%s/2862860.zip", scratch);
    snprintf(out, sizeof out, "%s/replaced-out", scratch);
    snprintf(file, sizeof file, "%s/game.bin", out);
    mkdir(out, 0755);
    const char *old = "the old build", *new = "the new build, which is longer";
    DepotFiles first[] = {{123, {{"game.bin", old}}, 1}};
    DepotFiles second[] = {{123, {{"game.bin", new}}, 1}, {124, {{"extra.bin", "more"}}, 1}};
    package_zip(path, first, 1, 0);
    write_file(file, old);
    Buf files = {0};
    gui_test_reset("http://127.0.0.1:9");
    gui_test_set_output(out);
    gui_test_open(path);
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n"));
    Progress *progress = gui_test_progress();
    CHECK(progress->done == strlen(old) && progress->total == strlen(old));
    CHECK(gui_test_has_previous());
    CHECK(!gui_test_collect_found());           // The package carries the record: no lookup.
    CHECK(gui_test_record_name() && !strcmp(gui_test_record_name(), "Game"));

    // A newer package takes the old one's name while the window is behind
    // others: coming back to the front, the window reads it again and checks
    // the folder again, with nothing from the check of the old one.
    nap_ms(20);
    package_zip(path, second, 2, 1);
    gui_test_come_back();
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n124 extra.bin\n"));
    progress = gui_test_progress();
    CHECK(progress->done == 0 && progress->total == strlen(new) + 4);
    CHECK(!stub.last_previous);

    // Choosing it again, or dropping it on the window, reads it again
    // without the window going behind others.
    package_zip(path, first, 1, 2);
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n124 extra.bin\n"));     // The file is not looked at every frame.
    gui_test_choose(path);
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n"));
    progress = gui_test_progress();
    CHECK(progress->done == strlen(old) && progress->total == strlen(old));

    // A check of the same package and folder starts from the one before:
    // unticking and ticking the depot again asks with it.
    int checks = stub.checks;
    gui_test_set_output(scratch);
    CHECK(gui_test_settle() && stub.checks == checks + 1 && !stub.last_previous);
    gui_test_set_output(scratch);
    CHECK(gui_test_settle() && stub.checks == checks + 1);       // Nothing changed: no check.
    gui_test_set_output(out);
    CHECK(gui_test_settle() && stub.checks == checks + 2);
    CHECK(gui_test_has_previous());

    // A running download keeps its package until it ends.
    package_zip(path, second, 2, 3);
    gui_test_idle_download();
    gui_test_come_back();
    CHECK(gui_test_settle());
    gui_test_choose(path);
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n"));
    gui_test_pause();
    CHECK(gui_test_settle());
    chosen_files(&files);
    CHECK(!strcmp(files.ptr, "123 game.bin\n124 extra.bin\n"));
    buf_free(&files);
    gui_test_reset(NULL);
}

static const char *late_first(const char *path, char **body) {
    // The first app's record comes late, after the second's, and has a DLC to look up.
    if (!strcmp(path, "/10")) { nap_ms(400); *body = record_json(10, "First", 11, 12); }
    else if (!strcmp(path, "/20")) *body = record_json(20, "Second", 0, 0);
    else *body = record_json(12, "First's DLC", 0, 0);
    return "200 OK";
}

static void a_lookup_for_an_earlier_package_changes_nothing(void) {
    char first[300], second[300];
    snprintf(first, sizeof first, "%s/10.zip", scratch);
    snprintf(second, sizeof second, "%s/20.zip", scratch);
    plain_zip(first, 10, 11);
    plain_zip(second, 20, 21);
    serve_with(late_first);
    gui_test_reset(server.url);
    gui_test_open(first);
    gui_test_open(second);
    lookup_ends();
    CHECK(gui_test_record_name() && !strcmp(gui_test_record_name(), "Second"));
    nap_ms(800);                                // The first app's record has come by now.
    gui_test_collect_found();
    CHECK(gui_test_record_name() && !strcmp(gui_test_record_name(), "Second"));
    size_t count;
    gui_test_skip(&count);
    CHECK(count == 0);
    // The first lookup stopped once its record came, without looking up the DLC.
    CHECK(server.count == 2 && requested("/10") == 1 && requested("/20") == 1);
    gui_test_reset(NULL);
}

static const char *from_the_mirror(const char *path, char **body) {
    (void)path;
    *body = record_json(2862860, "From the mirror", 0, 0);
    return "200 OK";
}

static void a_package_that_carries_the_record_needs_no_mirror(void) {
    // The window's part of the Rust test: with the record in the package no lookup runs.
    char good[300], bad[300];
    snprintf(good, sizeof good, "%s/good.zip", scratch);
    snprintf(bad, sizeof bad, "%s/bad.zip", scratch);
    const char *record = "{\"status\": \"success\", \"data\": {\"2862860\": {\"common\": {\"name\": \"Carried\"}, \"depots\": {\"123\": {\"dlcappid\": \"555\"}}}}}";
    const char *dlc = "{\"status\": \"success\", \"data\": {\"555\": {\"common\": {\"name\": \"Carried DLC\"}}}}";
    const char *records[] = {record, "<html>"}, *paths[] = {good, bad};
    for (int i = 0; i < 2; i++) {
        Zip zip = {0};
        Buf lua = {0};
        buf_fmt(&lua, "addappid(2862860) -- the app\naddappid(123, 1, \"%s\") -- Depot 123\n", KEY_HEX);
        Buf data = manifest(123, 9876543210123456789ull, NULL, 0);
        zip_add(&zip, "123.lua", lua.ptr, lua.len);
        zip_add(&zip, "123_1.manifest", data.ptr, data.len);
        zip_add(&zip, "appinfo/2862860.json", records[i], strlen(records[i]));
        zip_add(&zip, "AppInfo/555.json", dlc, strlen(dlc));
        zip_add(&zip, "appinfo/notes.json", "{}", 2);
        zip_write(&zip, paths[i]);
        buf_free(&lua);
        buf_free(&data);
    }
    serve_with(from_the_mirror);
    gui_test_reset(server.url);
    gui_test_open(good);
    CHECK(!gui_test_collect_found());           // No lookup runs.
    CHECK(gui_test_record_name() && !strcmp(gui_test_record_name(), "Carried"));
    CHECK(server.count == 0);                   // The mirror is not asked.
    // Its DLC's name is the package's own.
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    frames(3);
    HAS("Carried");
    HAS("Carried DLC");
    // A record that is no use is passed over, and the mirror asked after all.
    gui_test_open(bad);
    lookup_ends();
    CHECK(gui_test_record_name() && !strcmp(gui_test_record_name(), "From the mirror"));
    gui_test_reset(NULL);
}

static void checks_what_is_already_downloaded_and_reuses_the_result(void) {
    // The window's part: what a check finds is shown, kept for the next check
    // of the same package and folder, and not used for another.
    char path[300], out[300], file[400];
    snprintf(path, sizeof path, "%s/check.zip", scratch);
    snprintf(out, sizeof out, "%s/check-out", scratch);
    snprintf(file, sizeof file, "%s/game.bin", out);
    mkdir(out, 0755);
    DepotFiles depots[] = {{123, {{"game.bin", "all of the game"}, {"more.bin", "and some more"}}, 2}};
    package_zip(path, depots, 1, 0);
    gui_test_reset(NULL);
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    stub.checks = 0;
    gui_test_set_output(out);
    gui_test_open(path);
    // Nothing downloaded yet.
    CHECK(gui_test_settle());
    Progress *progress = gui_test_progress();
    CHECK(stub.checks == 1 && progress->done == 0 && progress->total == 28 && !stub.last_previous);
    frames(3);
    HAS("28 B");
    HAS("to download");
    HAS("Download");
    HAS("1 of 1 depots");
    // An interrupted download: one of the two files.
    write_file(file, "all of the game");
    gui_test_choose(path);
    CHECK(gui_test_settle());
    progress = gui_test_progress();
    CHECK(stub.checks == 2 && progress->done == 15 && !stub.last_previous);     // Read again: nothing from before.
    frames(3);
    HAS("53.6%");
    HAS("downloaded\n15 B of 28 B");
    HAS("Resume");
    shot("check-resume-small");
    CHECK(gui_test_has_previous());
    // No folder: nothing is there, and nothing is checked.
    gui_test_set_output("");
    CHECK(gui_test_settle() && stub.checks == 2);
    progress = gui_test_progress();
    CHECK(progress->done == 0 && progress->total == 0 && !gui_test_has_previous());
    frames(3);
    HAS("28 B");
    // Back in the folder: the check starts from the one before.
    gui_test_set_output(out);
    CHECK(gui_test_settle() && stub.checks == 3 && stub.last_previous);
    // What a check could not do is said at the foot, in a few words.
    stub.fail = "Permission denied (os error 13)";
    gui_test_choose(path);
    CHECK(gui_test_settle());
    frames(3);
    CHECK(any_contains("Could not read"));
    shot("check-failed");
    stub.fail = NULL;
    gui_test_reset(NULL);
    CHECK(stub.live_on_disk == 0);
}

// ---------------------------------------------------------------------------
// The window as a whole: what a press does, and pictures to look at

static const char *canned_record(const char *path, char **body) {
    if (!strcmp(path, "/2440760")) {
        nap_ms(400);                            // Long enough to see the window wait for it.
        *body = strdup("{\"status\": \"success\", \"data\": {\"2440760\": {\"common\": {\"name\": \"GRAVHOUNDS\"}, \"depots\": {"
                       "\"228989\": {\"config\": {\"oslist\": \"windows\"}, \"depotfromapp\": \"228980\"},"
                       "\"228990\": {\"config\": {\"oslist\": \"windows\"}, \"depotfromapp\": \"228980\"},"
                       "\"2440761\": {\"config\": {\"oslist\": \"windows,linux\"}},"
                       "\"branches\": {\"public\": {\"buildid\": \"26772776\"}}}}}}");
    } else *body = strdup("{}");
    return "200 OK";
}

// A game in fourteen languages with twenty DLC, each a depot.
static Package *big_package(Record **record) {
    const char *languages[] = {"english", "german", "french", "italian", "koreana", "spanish", "schinese", "tchinese", "russian",
                               "japanese", "brazilian", "polish", "turkish", "ukrainian"};
    Buf json = {0};
    uint32_t ids[40];
    Depot *depots[40];
    size_t count = 0;
    buf_puts(&json, "{\"status\":\"success\",\"data\":{\"400\":{\"common\":{\"name\":\"Raccoons of the Lost Bin\"},\"depots\":{");
    buf_puts(&json, "\"401\":{\"config\":{\"oslist\":\"windows\",\"osarch\":\"64\"}},\"402\":{\"config\":{\"oslist\":\"linux\",\"osarch\":\"64\"}},"
                    "\"403\":{\"config\":{\"oslist\":\"macos\"}},\"404\":{},\"405\":{\"config\":{\"oslist\":\"windows\",\"osarch\":\"32\"}},");
    for (uint32_t id = 401; id <= 405; id++) ids[count++] = id;
    for (int i = 0; i < 14; i++) {
        buf_fmt(&json, "\"%u\":{\"config\":{\"language\":\"%s\"}},", (uint64_t)(410 + i), languages[i]);
        ids[count++] = 410 + (uint32_t)i;
    }
    for (int i = 0; i < 20; i++) {
        buf_fmt(&json, "\"%u\":{\"dlcappid\":\"%u\"}%s", (uint64_t)(430 + i), (uint64_t)(900 + i), i < 19 ? "," : "");
        ids[count++] = 430 + (uint32_t)i;
    }
    buf_puts(&json, "}}}}");
    for (size_t i = 0; i < count; i++) {
        depots[i] = depot_of(ids[i], i == 0 ? "Game.exe" : i == 1 ? "Game.x86_64" : "data.pak");
        depots[i]->size = depots[i]->entries[0].size = (uint64_t)(i + 1) * 123456789ull % 4000000000ull + 5000;
    }
    depots[3]->size = depots[3]->entries[0].size = 61ull << 30;
    depots[0]->name = "Windows binaries";
    *record = record_of(json.ptr, 400);
    buf_free(&json);
    return package_of(400, "Raccoons (from the .lua)", "31415926 (public branch)", depots, count);
}

static void name_the_dlc(void) {
    const char *names[] = {"Soundtrack", "Art Book", "The Alley Expansion", "Supporter Pack", "Midnight Snack Skins",
                           "Raccoons of the Lost Bin: Definitive Dumpster Edition Upgrade with a Name That Goes On and On"};
    for (uint32_t i = 0; i < 6; i++) gui_test_name(900 + i, names[i]);
}

static void pictures(void) {
    char out[300], real[300], path[300];
    snprintf(out, sizeof out, "%s/pictures-out", scratch);
    mkdir(out, 0755);
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    ui_snapshot_window(1, 0);
    ui_snapshot_pointer_leave();

    // The window as it opens.
    gui_test_reset(NULL);
    frames(3);
    HAS("Trash Panda");
    HAS("v0.4.0");
    HAS("To begin, choose a package and an output folder");
    HAS("Package");
    HAS("Download to");
    HAS("Download");
    // With nothing under way the window is at rest: no frame asks for another.
    CHECK(!ui_snapshot_requests()->repaint && !ui_snapshot_requests()->repaint_ms);
    shot("welcome");
    ui_snapshot_resize(640, 420);
    frames(3);
    shot("welcome-640x420");
    CHECK(right_edge() <= 640);
    ui_snapshot_resize(1000, 700);
    frames(2);

    // The checks on a real package need one beside the program: it holds
    // depot keys, so the repository does not carry it.
    snprintf(real, sizeof real, "%s/2440760.zip", getcwd(path, sizeof path));
    int have_real = access(real, R_OK) == 0;
    Buf log = {0};
    if (!have_real) printf("gui: no 2440760.zip here, skipping the checks on a real package\n");
    if (have_real) {
    // Browse opens the dialog for the package, and its answer is read.
    Rect browse = where("Browse…");
    click_at(browse.x + browse.w / 2, browse.y + browse.h / 2);
    CHECK(ui_snapshot_dialog_kind() == DIALOG_OPEN_ZIP && gui_test_picking() == PICK_PACKAGE);
    snprintf(real, sizeof real, "%s/2440760.zip", getcwd(path, sizeof path));
    ui_snapshot_dialog(real);
    frames(3);
    CHECK(gui_test_picking() == PICK_NONE);
    // The real package, with no mirror: the systems are worked out from the files.
    HAS("GRAVHOUNDS");
    HAS("Build 26772776");
    HAS("6.3 GiB");
    HAS("to download");
    HAS("3 of 3 depots");
    frames(2);
    CHECK(!ui_snapshot_requests()->repaint && !ui_snapshot_requests()->repaint_ms);
    shot("real-package-no-mirror");
    // The other Browse asks for a folder, and choosing one starts a check, which finds nothing there.
    Rect to = where("Download to");
    click_at(browse.x + browse.w / 2, to.y + to.h / 2);
    CHECK(ui_snapshot_dialog_kind() == DIALOG_FOLDER && gui_test_picking() == PICK_OUTPUT);
    // While it is open neither Browse can be pressed again.
    click_at(browse.x + browse.w / 2, browse.y + browse.h / 2);
    CHECK(ui_snapshot_dialog_kind() == DIALOG_FOLDER && gui_test_picking() == PICK_OUTPUT);
    ui_snapshot_dialog(NULL);                   // Cancelled: nothing changes.
    frames(2);
    CHECK(gui_test_picking() == PICK_NONE && !has(out));
    click_at(browse.x + browse.w / 2, to.y + to.h / 2);
    int checks = stub.checks;
    ui_snapshot_dialog(out);
    frames(2);
    HAS(out);
    CHECK(gui_test_settle() && stub.checks == checks + 1);
    frames(3);
    HAS("6.3 GiB");
    shot("real-package-folder");

    // The same with Steam's record, from a stand-in for the mirror.
    serve_with(canned_record);
    gui_test_reset(server.url);
    gui_test_open(real);
    frames(2);
    // Until the record comes: the systems from the files, and a spinner by the name.
    HAS("3 of 3 depots");
    CHECK(ui_snapshot_requests()->repaint || ui_snapshot_requests()->repaint_ms > 0);
    Rect build = where("Build 26772776");
    ui_snapshot_pointer(build.x + build.w + 8 + 9, build.y + build.h - 9);
    frames(2);
    ui_snapshot_advance(600);
    frames(2);
    CHECK(any_contains("Fetching Steam's record of the app and its DLC"));
    shot("real-package-looking-up");
    ui_snapshot_pointer_leave();
    lookup_ends();
    frames(3);
    HAS("GRAVHOUNDS");
    HAS("SYSTEM");
    HAS("Windows");
    HAS("Linux");
    shot("real-package-record");
    // Windows takes the redistributables too; Linux only the game.
    HAS("1 of 3 depots");
    click("Windows");
    HAS("3 of 3 depots");
    shot("real-package-windows");
    // The build is a link to SteamDB.
    click("Build 26772776");
    CHECK(ui_snapshot_requests()->url == NULL);     // Asked for in the frame of the click, two frames ago.
    hover("Build 26772776");
    shot("tooltip-build");
    CHECK(any_contains("The app's builds on SteamDB"));

    // The depots, in their window.
    click("3 of 3 depots");
    HAS("Depots");
    HAS("3 of 3 depots chosen");
    HAS("2440761");
    HAS("98.2 MiB");
    shot("depots-real");
    hover("228989");
    shot("depots-real-tooltip");
    CHECK(any_contains("Manifest 5753583882400741046"));
    gui_test_windows(0, 0);
    }

    // A package that cannot be read.
    snprintf(path, sizeof path, "%s/not-a-package.zip", scratch);
    write_file(path, "this is not a zip file");
    gui_test_reset(NULL);
    gui_test_open(path);
    frames(3);
    HAS("The package is not a zip file");
    shot("unreadable-package");
    gui_test_open("/nonexistent/package.zip");
    frames(3);
    HAS("Could not read the package: it does not exist");
    shot("missing-package");

    // A game with a great deal to choose.
    Record *record;
    Package *big = big_package(&record);
    gui_test_reset(NULL);
    gui_test_show(big, record);
    name_the_dlc();
    frames(3);
    HAS("Raccoons of the Lost Bin");
    HAS("SYSTEM");
    HAS("ARCHITECTURE");
    HAS("LANGUAGE");
    HAS("14 to choose from");
    shot("big-1000x700");
    // The kinds scroll as a whole when the window is too short for them.
    ui_snapshot_pointer(500, 250);
    frames(2);
    ui_snapshot_wheel(0, 420);
    frames(3);
    shot("big-scrolled");
    HAS("DLC");
    HAS("20 of 20 chosen");
    HAS("Soundtrack");
    // None, All and a search in the DLC's list.
    click("None");
    HAS("0 of 20 chosen");
    shot("big-none");
    click("All");
    HAS("20 of 20 chosen");
    ui_snapshot_wheel(0, -1000);
    frames(3);
    Rect search = where("Search");
    click_at(search.x + 20, search.y + search.h / 2);
    ui_snapshot_text("ch");
    frames(3);
    CHECK(has("French") && has("Chinese (Simplified)") && has("Chinese (Traditional)") && !has("German") && !has("No extra"));
    shot("big-search");
    for (int i = 0; i < 2; i++) { ui_snapshot_key(KEY_BACKSPACE, 0); frames(1); }
    frames(2);
    HAS("German");
    ui_snapshot_pointer_leave();
    ui_snapshot_resize(640, 420);
    frames(4);
    CHECK(right_edge() <= 640);
    shot("big-640x420");
    ui_snapshot_resize(1000, 700);
    frames(3);
    // The depots window, with chips and what there is no room for counted.
    gui_test_windows(0, 1);
    frames(3);
    HAS("23 of 39 depots chosen");               // Those for Linux, 64-bit, English and every DLC.
    HAS("64-bit");
    HAS("no tags");
    CHECK(has("402") && !has("401"));
    shot("depots-big");
    click("All");
    frames(2);
    HAS("401");
    shot("depots-big-all");
    // Ticking one by hand takes it in; unticking leaves it out again.
    Rect row = where("401");
    click_at(row.x - 17, row.y + row.h / 2);
    HAS("24 of 39 depots chosen");
    CHECK(!skipped(401));
    click_at(row.x - 17, row.y + row.h / 2);
    HAS("23 of 39 depots chosen");
    CHECK(skipped(401));
    hover("401");
    CHECK(any_contains("Manifest 1000000000000000401\nWindows binaries\nWindows\n64-bit"));
    shot("depots-big-tooltip");
    ui_snapshot_pointer_leave();
    ui_snapshot_resize(640, 420);
    frames(3);
    shot("depots-big-640x420");
    CHECK(right_edge() <= 640);
    ui_snapshot_resize(1000, 700);
    frames(2);
    // Its close button closes it.
    Rect title = where("Depots");
    click_at(title.x + title.w / 2 + (1000 - 2 * 48) / 2 - 16, title.y + title.h / 2);
    CHECK(!has("Depots") && !has("23 of 39 depots chosen"));
    frames(2);

    // A check under way, held until it is let go.
    gui_test_set_output(out);
    stub.hold = 1;
    frames(3);
    HAS("Checking…");
    HAS("checking what is\nalready downloaded…");
    shot("checking");
    // Something to resume, as a check found it.
    stub.hold = 0;
    stub.scripted = 1;
    stub.total = 80ull << 30;
    stub.done = 30ull << 30;
    gui_test_pause();
    CHECK(gui_test_settle());
    gui_test_choose("(in memory)");            // Not a file: but the check before is set aside.
    frames(1);
    gui_test_show(big, NULL);
    gui_test_show(big, record_of("{\"status\":\"success\",\"data\":{\"400\":{\"common\":{\"name\":\"Raccoons of the Lost Bin\"},\"depots\":{\"401\":{\"config\":{\"oslist\":\"windows\"}},\"402\":{\"config\":{\"oslist\":\"linux\"}}}}}}", 400));
    CHECK(gui_test_settle());
    frames(3);
    HAS("37.5%");
    HAS("Resume");
    HAS("downloaded\n30.0 GiB of 80.0 GiB");
    shot("resume");
    // Another version is there: a patch, and what only has to be moved.
    stub.update = 1;
    stub.elsewhere = 29ull << 30;
    gui_test_set_output(scratch);
    CHECK(gui_test_settle());
    gui_test_set_output(out);
    CHECK(gui_test_settle());
    frames(3);
    HAS("Patch");
    HAS("downloaded\n30.0 GiB of 80.0 GiB\nand 29.0 GiB more only has to be moved");
    shot("patch");
    // Everything is there.
    stub.update = 0;
    stub.elsewhere = 0;
    stub.done = stub.total;
    gui_test_set_output(scratch);
    CHECK(gui_test_settle());
    gui_test_set_output(out);
    CHECK(gui_test_settle());
    frames(3);
    HAS("100.0%");
    HAS("Download");
    shot("all-there");

    // A download: press the button, and it runs.
    stub.done = 30ull << 30;
    stub.fetched = 1ull << 30;
    stub.received = 900ull << 20;
    stub.rates = (Rates){1, 1, 48.2 * (1 << 20), 375};
    gui_test_set_output(scratch);
    CHECK(gui_test_settle());
    gui_test_set_output(out);
    CHECK(gui_test_settle());
    frames(3);
    int downloads = stub.downloads;
    click("Resume");
    for (int i = 0; i < 50 && stub.downloads == downloads; i++) nap_ms(10);
    CHECK(stub.downloads == downloads + 1 && stub.last_previous);
    nap_ms(30);
    frames(3);
    HAS("Pause");
    HAS("37.5%");
    HAS("6m 15s");
    HAS("left");
    HAS("30.0 GiB of 80.0 GiB\n48.2 MiB/s");
    CHECK(ui_snapshot_requests()->repaint_ms > 0 && ui_snapshot_requests()->repaint_ms <= 250);
    shot("downloading");
    // The fields and the choices cannot be changed meanwhile.
    Rect field = where("(in memory)");
    click_at(field.x + 5, field.y + 5);
    ui_snapshot_text("x");
    frames(2);
    HAS("(in memory)");
    hover("Pause");
    shot("downloading-hover");
    ui_snapshot_pointer_leave();
    // Before it downloads, it copies what an older version has in other places.
    gui_test_progress()->local = 1;
    frames(2);
    HAS("30.0 GiB of 80.0 GiB\nusing what is already here");
    shot("downloading-copying");
    gui_test_progress()->local = 0;
    // No estimate yet.
    stub.rates = (Rates){0};
    frames(2);
    HAS("30.0 GiB of 80.0 GiB\n--");
    stub.rates = (Rates){1, 1, 48.2 * (1 << 20), 7500};
    // Narrow: the time left joins the small lines.
    ui_snapshot_resize(760, 500);
    frames(3);
    HAS("30.0 GiB of 80.0 GiB\n48.2 MiB/s   ·   2h 05m left");
    CHECK(right_edge() <= 760);
    shot("downloading-narrow");
    ui_snapshot_resize(640, 420);
    frames(3);
    shot("downloading-640x420");
    ui_snapshot_resize(1000, 700);
    frames(2);
    // An update on offer cannot be installed while a download runs.
    Version version = {9, 9, 9};
    gui_test_update(UPDATE_AVAILABLE, &version, NULL, NULL);
    frames(2);
    HAS("Update to 9.9.9");
    hover("Update to 9.9.9");
    CHECK(any_contains("Pause the download first"));
    shot("update-blocked");
    ui_snapshot_pointer_leave();
    // Pause.
    click("Pause");
    for (int i = 0; i < 100 && !gui_test_settle(); i++) nap_ms(10);
    frames(3);
    HAS("Resume");
    CHECK(gui_test_has_previous());
    shot("paused");

    // An update on offer, being installed, and gone wrong.
    hover("Update to 9.9.9");
    CHECK(any_contains("Install version 9.9.9"));
    shot("update-available");
    ui_snapshot_pointer_leave();
    gui_test_update(UPDATE_INSTALLING, &version, NULL, NULL);
    frames(2);
    HAS("Updating to 9.9.9…");
    shot("update-installing");
    gui_test_update(UPDATE_RESTARTING, &version, NULL, NULL);
    frames(2);
    HAS("Restarting…");
    gui_test_update(UPDATE_FAILED, &version, "Cannot update: /usr/local/bin cannot be written to. Download the new version by hand.",
                    "https://github.com/DLialios/trashpanda/releases/tag/v9.9.9");
    frames(2);
    HAS("Release page");
    shot("update-failed");
    click("Release page");
    gui_test_update(UPDATE_FAILED, &version, "Refusing the download of version 9.9.9: it is not signed with the trashpanda release key (signature verification failed), "
                    "which is a long way of saying that something is wrong with it and that it will not be installed", NULL);
    ui_snapshot_resize(640, 420);
    frames(2);
    shot("update-failed-640x420");
    CHECK(right_edge() <= 640);
    ui_snapshot_resize(1000, 700);
    gui_test_update(UPDATE_IDLE, NULL, NULL, NULL);

    // What went wrong, at the foot.
    gui_test_error("Giving up after 20 chunks failed to download: could not connect; check the internet connection");
    frames(2);
    shot("error");
    gui_test_error(NULL);

    // The log, in its window, and saving it.
    for (int i = 0; i < 300; i++)
        log_fmt("chunk failed: https://cache%u.steamcontent.com/depot/2440761/chunk/0123456789abcdef0123456789abcdef01234567 (%q at %u, 1048576 bytes), round 0, after 10004 ms: the connection timed out",
                (uint64_t)(i % 7), "Game/Content/Paks/pakchunk0-Windows.pak", (uint64_t)i << 20);
    frames(2);
    Rect foot = where("Resume");
    click_at(foot.x - (140 - foot.w) / 2 - 8 - 20, foot.y + 5);     // The square button beside it.
    frames(2);
    HAS("Log");
    HAS("Export log…");
    CHECK(any_contains("chunk failed: https://cache"));
    shot("log");
    click("Export log…");
    CHECK(ui_snapshot_dialog_kind() == DIALOG_SAVE && gui_test_picking() == PICK_LOG);
    frames(1);
    shot("log-exporting");
    snprintf(path, sizeof path, "%s/saved-log.txt", scratch);
    ui_snapshot_dialog(path);
    frames(3);
    FILE *saved = fopen(path, "rb");
    CHECK(saved != NULL);
    if (saved) {
        char line[64] = "";
        CHECK(fgets(line, sizeof line, saved) && strstr(line, "0.0"));
        fclose(saved);
    }
    // It cannot be saved where there is no folder: said at the foot.
    click("Export log…");
    ui_snapshot_dialog("/nonexistent/folder/log.txt");
    frames(3);
    HAS("Could not save the log: it does not exist");
    ui_snapshot_resize(640, 420);
    frames(3);
    shot("log-640x420");
    ui_snapshot_resize(1000, 700);
    gui_test_windows(0, 0);
    gui_test_error(NULL);
    frames(2);

    // A file dropped on the window is the package.
    if (have_real) {
        ui_snapshot_drop(real);
        frames(3);
        HAS("GRAVHOUNDS");
    }
    // The window's own buttons, and its edges.
    ui_snapshot_pointer(1000 - 23, 26);
    frames(2);
    shot("close-hover");
    ui_snapshot_button(1); frames(1);
    ui_snapshot_button(0); frames(1);
    CHECK(ui_snapshot_requests()->close);
    ui_snapshot_pointer(1000 - 23 - 46, 26); frames(2);
    ui_snapshot_button(1); frames(1);
    ui_snapshot_button(0); frames(1);
    CHECK(ui_snapshot_requests()->maximize == 1);
    ui_snapshot_window(1, 0);
    ui_snapshot_pointer(1000 - 23 - 92, 26); frames(2);
    ui_snapshot_button(1); frames(1);
    ui_snapshot_button(0); frames(1);
    CHECK(ui_snapshot_requests()->minimize);
    ui_snapshot_pointer(400, 20); frames(2);
    ui_snapshot_button(1); frames(1);
    ui_snapshot_pointer(420, 30); frames(1);
    CHECK(ui_snapshot_requests()->move);
    ui_snapshot_button(0); frames(2);
    ui_snapshot_pointer(998, 690); frames(2);
    CHECK(ui_snapshot_requests()->cursor == 3 + EDGE_SE);
    ui_snapshot_button(1); frames(1);
    CHECK(ui_snapshot_requests()->resize == EDGE_SE + 1);
    ui_snapshot_button(0); frames(2);
    // A window that fills the screen has no edges to resize it by.
    ui_snapshot_window(1, 1);
    ui_snapshot_pointer(998, 690); frames(3);
    CHECK(ui_snapshot_requests()->cursor == 0);
    shot("maximized");
    ui_snapshot_window(1, 0);
    ui_snapshot_pointer_leave();
    frames(2);
    buf_free(&log);
    gui_test_reset(NULL);
    int live = stub.live_on_disk;
    stub = (struct Stub){0};
    stub.live_on_disk = live;
}

// What the window makes of a check for a newer version and of an install,
// as their threads hand the results back.
static void update_ends(void) {
    for (int i = 0; i < 200 && (gui_test_update_state() == UPDATE_CHECKING || gui_test_update_state() == UPDATE_INSTALLING); i++) {
        nap_ms(5);
        frames(1);
    }
    frames(2);
}

static void takes_what_an_update_check_and_an_install_end_with(void) {
    Version version = {9, 9, 9};
    gui_test_reset(NULL);
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    frames(2);
    // A check that fails, or finds nothing newer, shows nothing: only the log hears of it.
    gui_test_update_job(0, err_make(err_io(111), "could not check for updates"), 0, &version, NULL);
    CHECK(ui_snapshot_requests()->repaint_ms == 0);
    frames(1);
    update_ends();
    CHECK(gui_test_update_state() == UPDATE_IDLE && !any_contains("Update to"));
    gui_test_update_job(0, NULL, 0, &version, NULL);
    update_ends();
    CHECK(gui_test_update_state() == UPDATE_IDLE && !any_contains("Update to"));
    // A newer release is offered on the banner.
    gui_test_update_job(0, NULL, 1, &version, NULL);
    update_ends();
    CHECK(gui_test_update_state() == UPDATE_AVAILABLE);
    HAS("Update to 9.9.9");
    // Installed, but the new program does not start: say so.
    gui_test_update_job(1, NULL, 0, &version, "/nonexistent/trashpanda");
    frames(1);
    HAS("Updating to 9.9.9…");
    update_ends();
    CHECK(gui_test_update_state() == UPDATE_FAILED);
    HAS("Updated to 9.9.9. Close this window and start Trash Panda again.");
    CHECK(!has("Release page"));
    // The program's folder cannot be written to: where to get it by hand.
    Err *unwritable = err_make(NULL, "cannot write to /somewhere (Permission denied (os error 13)); download the new version by hand from https://github.com/DLialios/trashpanda/releases/tag/v9.9.9");
    unwritable->kind = 6;
    gui_test_update_job(1, unwritable, 0, &version, NULL);
    update_ends();
    CHECK(gui_test_update_state() == UPDATE_FAILED);
    char here[400], said[600];
    ssize_t length = readlink("/proc/self/exe", here, sizeof here - 1);
    here[length > 0 ? length : 0] = 0;
    *strrchr(here, '/') = 0;
    snprintf(said, sizeof said, "Cannot update: %s cannot be written to. Download the new version by hand.", here);
    HAS(said);
    HAS("Release page");
    click("Release page");
    // Anything else: in a few words.
    gui_test_update_job(1, err_make(err_make(NULL, "it is not signed with the trashpanda release key"), "refusing the download of version 9.9.9"),
                        0, &version, NULL);
    update_ends();
    HAS("Refusing the download of version 9.9.9");
    CHECK(!has("Release page"));
    // Installed and started: the pill says so, and the window closes.
    gui_test_update_job(1, NULL, 0, &version, "/bin/true");
    frames(1);
    int closed = 0;
    for (int i = 0; i < 200 && gui_test_update_state() == UPDATE_INSTALLING; i++) {
        nap_ms(5);
        frames(1);
        closed |= ui_snapshot_requests()->close;
    }
    CHECK(gui_test_update_state() == UPDATE_RESTARTING && closed);
    frames(2);
    HAS("Restarting…");
    shot("update-restarting");
    gui_test_reset(NULL);
}

// Tags there is no room for are counted.
static void tags_without_room_are_counted(void) {
    const char *json = "{\"status\":\"success\",\"data\":{\"500\":{\"common\":{\"name\":\"Tags\"},\"depots\":{"
        "\"501\":{\"config\":{\"oslist\":\"windows,macos,linux\",\"osarch\":\"64\",\"language\":\"brazilian\",\"lowviolence\":\"1\","
        "\"realm\":\"steamchina\",\"tier\":\"gold\"},\"dlcappid\":\"900\"},"
        "\"502\":{\"config\":{\"oslist\":\"linux\"}}}}}}";
    uint32_t ids[] = {501, 502};
    Package *package = package_for(json, 500, NULL, ids, 2);
    gui_test_reset(NULL);
    gui_test_show(package, record_of(json, 500));
    gui_test_name(900, "A Downloadable Content With a Very Long Name Indeed, Second Edition");
    gui_test_windows(0, 1);
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    frames(3);
    click("All");
    frames(2);
    const char *all[] = {"Windows", "macOS", "Linux", "64-bit", "Portuguese (Brazil)", "Low violence", "realm: steamchina", "tier: gold"};
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) HAS(all[i]);
    shot("depots-tags");
    ui_snapshot_resize(640, 420);
    frames(3);
    CHECK(any_contains("+"));
    CHECK(right_edge() <= 640);
    shot("depots-tags-640x420");
    // The unknown kinds are offered too, under Steam's names for them.
    gui_test_windows(0, 0);
    ui_snapshot_resize(1000, 700);
    frames(3);
    HAS("REALM");
    HAS("TIER");
    HAS("None");
    HAS("steamchina");
    shot("unknown-kinds");
    gui_test_reset(NULL);
}

// A long session with a package open must not grow.
static void an_idle_window_does_not_grow(void) {
    Record *record;
    Package *big = big_package(&record);
    gui_test_reset(NULL);
    gui_test_show(big, record);
    name_the_dlc();
    frame_proc = gui_frame;
    ui_snapshot_resize(1000, 700);
    gui_test_windows(1, 1);
    for (int i = 0; i < 300; i++) { ui_snapshot_pointer(100 + i % 700, 80 + i % 500); frames(1); }
    size_t before = mallinfo2().uordblks;
    for (int i = 0; i < 3000; i++) {
        ui_snapshot_pointer(100 + i % 700, 80 + i * 7 % 500);
        if (i % 50 == 0) ui_snapshot_wheel(0, i % 100 ? 40 : -40);
        if (i % 400 == 0) gui_test_windows(i % 800 == 0, 1);
        frames(1);
    }
    size_t after = mallinfo2().uordblks;
    long grown = (long)after - (long)before;
    printf("3000 frames: %ld bytes more in use (%zu -> %zu)\n", grown, before, after);
    CHECK(grown < 64 * 1024);
    gui_test_windows(0, 0);
    // Opening packages over and over, with lookups and checks: nothing is left behind.
    char path[300], out[300];
    snprintf(path, sizeof path, "%s/2862860.zip", scratch);
    snprintf(out, sizeof out, "%s/replaced-out", scratch);
    gui_test_reset(NULL);
    for (int i = 0; i < 20; i++) { gui_test_set_output(out); gui_test_choose(path); gui_test_settle(); frames(2); gui_test_reset(NULL); }
    // The session log grows with every package; what it takes is not counted.
    Buf log = {0};
    log_text(&log);
    long log_before = (long)log.len, lines_before = 0, lines_after = 0;
    for (size_t i = 0; i < log.len; i++) lines_before += log.ptr[i] == '\n';
    buf_free(&log);
    before = mallinfo2().uordblks;
    for (int i = 0; i < 200; i++) { gui_test_set_output(out); gui_test_choose(path); gui_test_settle(); frames(2); gui_test_reset(NULL); }
    after = mallinfo2().uordblks;
    log_text(&log);
    for (size_t i = 0; i < log.len; i++) lines_after += log.ptr[i] == '\n';
    long logged = (long)log.len - log_before + (lines_after - lines_before) * 40;
    buf_free(&log);
    grown = (long)after - (long)before;
    printf("200 packages opened and checked: %ld bytes more in use, about %ld of them the log's\n", grown, logged);
    CHECK(grown - logged < 64 * 1024);
    CHECK(stub.live_on_disk == 0);
}

// ---------------------------------------------------------------------------

static double quit_after;
static int window_frames;
static void window_frame(void) {
    gui_frame();
    window_frames++;
    if (ui_in.time > quit_after) ui_close();
    ui_request_repaint_after(50);               // So that the time to close comes.
}

int main(int argc, char **argv) {
    crypto_init();
    http_init();
    log_start("window", argc, argv);
    if (argc > 2 && !strcmp(argv[1], "--window")) {
        quit_after = atof(argv[2]);
        // As the program opens it: looking the app up on the real mirror, and
        // checking the real releases for a newer version.
        gui_test_reset("https://api.steamcmd.net/v1/info");
        if (argc > 3) gui_test_choose(argv[3]);
        gui_test_check_for_update();
        Err *err = ui_run(window_frame);
        if (err) { printf("no window: %s\n", err->msg); return 1; }
        const char *name = gui_test_record_name();
        printf("window: ok after %d frames; update state %ld; record %s\n", window_frames, gui_test_update_state(), name ? name : "(none)");
        gui_test_reset(NULL);
        return 0;
    }
    if (argc > 1) out_dir = argv[1];
    char command[600];
    snprintf(command, sizeof command, "mkdir -p '%s'", out_dir);
    if (system(command) || !mkdtemp(scratch)) return 1;

    window_icon_is_a_square_png();
    banner_mark_is_three_times_the_size_it_is_drawn_at();
    the_banner_runs_from_navy_to_a_bright_blue();
    a_press_resizes_the_window_only_near_its_edges();
    tells_an_update_from_a_first_download();
    draws_a_short_choice_as_tiles_and_a_long_one_as_a_list();
    says_what_to_press_when_there_is_nothing_to_choose();

    CHECK(ui_snapshot_begin(1000, 700) == 0);
    the_window_shows_the_game_its_build_and_its_choices();
    a_narrow_window_wraps_the_title_and_the_buttons();
    a_tile_a_round_row_and_a_tick_each_change_the_choice();
    long_lists_keep_their_rows_and_their_scroll_bars_clear_of_the_windows();
    a_package_replaced_under_the_same_name_is_read_again();
    a_lookup_for_an_earlier_package_changes_nothing();
    a_package_that_carries_the_record_needs_no_mirror();
    checks_what_is_already_downloaded_and_reuses_the_result();
    pictures();
    takes_what_an_update_check_and_an_install_end_with();
    tags_without_room_are_counted();
    an_idle_window_does_not_grow();
    ui_snapshot_end();

    snprintf(command, sizeof command, "rm -rf '%s'", scratch);
    if (system(command)) failures++;
    printf(failures ? "gui: %d FAILED\n" : "gui: ok\n", failures);
    return failures != 0;
}
