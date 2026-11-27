// Exercises src/log.asm, src/http.asm and src/common.asm.
// With an argument it also tries the network.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;
void crypto_init(void);
void log_start(const char *, int, char **);
void log_write(const char *);
void log_fmt(const char *, ...);
void log_text(Buf *);
Err *log_save(const char *);
void log_redact_keys(Buf *, const char *);
size_t log_clip(const char *, size_t, size_t);
void log_brief(Buf *, Err *);
Err *err_make(Err *, const char *, ...);
Err *err_io(int);
void err_free(Err *);
void buf_free(Buf *);
void buf_clear(Buf *);
void buf_fmt(Buf *, const char *, ...);
void http_init(void);
void *http_new(long, long, long);
void http_free(void *);
Err *http_get(void *, const char *, size_t, Buf *);
long http_status(void *);
void *progress_new(void);
void progress_log(void *, const char *, ...);
char *progress_line(void *, size_t);
void progress_release(void *);
Err *check_name(const char *);
Err *destination(const char *, const char *, Buf *);
size_t path_parent(const char *);

int main(int argc, char **argv) {
    Buf b = {0};
    log_start("terminal", argc, argv);
    log_write("one\ntwo");
    log_fmt("number %u and %s", 7ul, "text");
    log_text(&b);
    printf("%s", b.ptr);
    assert(strstr(b.ptr, "  one\n            two\n") && strstr(b.ptr, "  number 7 and text\n"));
    assert(strstr(b.ptr, "trashpanda 0.4.0 for linux-x86_64, terminal, started 20"));
    buf_clear(&b);

    log_redact_keys(&b, "addappid(1, 1, \"0123456789abcdef0123456789ABCDEF0123456789abcdef0123456789abcdef\") deadbeef 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0");
    assert(!strcmp(b.ptr, "addappid(1, 1, \"<key>\") deadbeef 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0"));
    buf_clear(&b);
    assert(log_clip("h\xc3\xa9llo", 6, 2) == 1 && log_clip("hello", 5, 9) == 5 && log_clip("hello", 5, 3) == 3);

    Err *e = err_make(err_make(err_io(2), "could not read x"), "the package is missing");
    log_brief(&b, e);
    assert(!strcmp(b.ptr, "The package is missing: it does not exist"));
    buf_clear(&b);
    err_free(e);
    e = err_make(NULL, "plain words");
    log_brief(&b, e);
    assert(!strcmp(b.ptr, "Plain words"));
    buf_clear(&b);
    err_free(e);

    // The log stays small: the start is kept, then the newest lines.
    for (int i = 0; i < 30000; i++) log_fmt("line %u", (uint64_t)i);
    log_text(&b);
    assert(strstr(b.ptr, "  line 0\n") && strstr(b.ptr, "  line 29999\n") && !strstr(b.ptr, "  line 3000\n"));
    assert(strstr(b.ptr, "            (15000 lines dropped here to keep the log small)\n"));
    size_t lines = 0;
    for (char *p = b.ptr; *p; p++) lines += *p == '\n';
    assert(lines > 15000 && lines <= 20002);
    buf_clear(&b);

    void *progress = progress_new();
    progress_log(progress, "Depot %u: %H", 228989ul, 25674515ul);
    progress_log(progress, "second");
    char *line = progress_line(progress, 0);
    assert(!strcmp(line, "Depot 228989: 24.5 MiB") && !progress_line(progress, 2));
    free(line);
    progress_release(progress);

    const char *bad[] = {"/abs", "a//b", "a/../b", "..", ".", "a/./b", "a/ /b", "a:b", "a\\b", "", "a/", "a/. ./b"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++) {
        Err *err = check_name(bad[i]);
        if (!err) { printf("should be unsafe: %s\n", bad[i]); return 1; }
        err_free(err);
    }
    const char *good[] = {"a", "a/b.txt", ".hidden", "a b/c.d", "..a", "a..b/c"};
    for (size_t i = 0; i < sizeof good / sizeof *good; i++) assert(!check_name(good[i]));
    e = check_name("a/../b");
    assert(!strcmp(e->msg, "unsafe path in manifest: \"a/../b\""));
    err_free(e);

    char dir[] = "/tmp/tp-base-test-XXXXXX", cmd[256];
    assert(mkdtemp(dir));
    assert(!destination(dir, "sub/file.bin", &b));
    snprintf(cmd, sizeof cmd, "%s/sub/file.bin", dir);
    assert(!strcmp(b.ptr, cmd));
    snprintf(cmd, sizeof cmd, "ln -s /tmp %s/link", dir);
    assert(system(cmd) == 0);
    e = destination(dir, "link/file", &b);
    assert(e && strstr(e->msg, "output path contains a symbolic link: "));
    err_free(e);
    assert(!destination("", "a/b", &b) && !strcmp(b.ptr, "a/b"));
    assert(!destination("/root/", "a", &b) && !strcmp(b.ptr, "/root/a"));
    assert(path_parent("a/b/c") == 3 && path_parent("abc") == 0 && path_parent("/abc") == 1);
    buf_clear(&b);

    if (argc > 1) {
        const char *servers = "https://api.steampowered.com/IContentServerDirectoryService/GetServersForSteamPipe/v1/?cell_id=0&max_servers=20";
        http_init();
        void *http = http_new(10000, 10, 120);
        e = http_get(http, servers, 10 << 20, &b);
        assert(!e && http_status(http) == 200 && strstr(b.ptr, "\"servers\""));
        printf("%zu bytes: %.200s\n", b.len, b.ptr);
        buf_clear(&b);
        e = http_get(http, "https://api.steampowered.com/nothing/here", 10 << 20, &b);
        assert(e && e->kind == 2);
        printf("status error: %s (code %d)\n", e->msg, e->code);
        err_free(e);
        e = http_get(http, servers, 100, &b);
        assert(e && e->kind == 5);
        printf("limit error: %s\n", e->msg);
        err_free(e);
        buf_clear(&b);
        e = http_get(http, "https://no-such-host.invalid/", 100, &b);
        assert(e && e->kind == 4);
        Err *wrapped = err_make(e, "could not get the list of download servers from Steam");
        log_brief(&b, wrapped);
        printf("connect error: %s -> %s\n", e->msg, b.ptr);
        err_free(wrapped);
        http_free(http);
    }
    buf_free(&b);
    printf("base: ok\n");
    return 0;
}
