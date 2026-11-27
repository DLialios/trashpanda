// Exercises src/json.asm.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { void *head, *cur, *end; } Arena;
typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct JVal JVal;
JVal *json_parse(const char *, size_t, Arena *);
int json_type(JVal *);
JVal *json_get(JVal *, const char *);
const char *json_str(JVal *);
size_t json_len(JVal *);
JVal *json_at(JVal *, size_t);
const char *json_key(JVal *, size_t);
void json_put_string(Buf *, const char *);
void arena_free(Arena *);
void buf_free(Buf *);

static Arena arena;
static JVal *parse(const char *text) { return json_parse(text, strlen(text), &arena); }

int main(void) {
    JVal *v = parse(" {\"a\": [1, -2.5e+3, true, false, null, \"x\\n\\u00e9\\ud83d\\ude00\\\"\\\\\\/\"],\n \"b\": {\"c\": \"d\", \"c\": \"e\"}, \"empty\": {}, \"none\": []} ");
    assert(v && json_type(v) == 6 && json_len(v) == 4);
    JVal *a = json_get(v, "a");
    assert(json_type(a) == 5 && json_len(a) == 6);
    assert(json_type(json_at(a, 0)) == 3 && json_type(json_at(a, 1)) == 3);
    assert(json_type(json_at(a, 2)) == 2 && json_type(json_at(a, 3)) == 1 && json_type(json_at(a, 4)) == 0);
    assert(!strcmp(json_str(json_at(a, 5)), "x\n\xc3\xa9\xf0\x9f\x98\x80\"\\/"));
    assert(!json_at(a, 6) && !json_str(json_at(a, 0)));
    assert(!strcmp(json_str(json_get(json_get(v, "b"), "c")), "e"));       // The last of two counts.
    assert(!strcmp(json_key(v, 1), "b") && json_at(v, 1) == json_get(v, "b"));
    assert(json_len(json_get(v, "empty")) == 0 && json_type(json_get(v, "empty")) == 6);
    assert(json_len(json_get(v, "none")) == 0 && json_type(json_get(v, "none")) == 5);
    assert(!json_get(v, "missing") && !json_get(json_get(v, "missing"), "x") && json_type(NULL) == 0);
    assert(!json_get(a, "a") && !json_str(NULL) && json_len(NULL) == 0);

    const char *good[] = {"0", "-0", "1.5", "1e9", "1E-9", "\"\"", "[]", "{}", "[[[]]]", " null ", "true", "[1,2]", "{\"a\":1}"};
    for (size_t i = 0; i < sizeof good / sizeof *good; i++)
        if (!parse(good[i])) { printf("should parse: %s\n", good[i]); return 1; }
    const char *bad[] = {"", " ", "01", "1.", ".5", "1e", "-", "+1", "[1,]", "[1 2]", "{\"a\"}", "{\"a\":}", "{a:1}", "{\"a\":1,}",
                         "\"abc", "\"\\x\"", "\"\\u12\"", "\"\\ud800\"", "\"\\udc00\"", "\"a\nb\"", "tru", "nul", "[", "{", "1 2", "{}x",
                         "\"\\ud800\\u0041\""};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++)
        if (parse(bad[i])) { printf("should not parse: %s\n", bad[i]); return 1; }
    // Nesting has a limit, so that a hostile answer cannot overflow the stack.
    static char deep[100002];
    memset(deep, '[', 50000); memset(deep + 50000, ']', 50000);
    assert(!json_parse(deep, 100000, &arena));
    memset(deep, '[', 100); memset(deep + 100, ']', 100);
    assert(json_parse(deep, 200, &arena));

    Buf b = {0};
    json_put_string(&b, "a\"b\\c\n\t\r\b\f\x01\xc3\xa9/");
    assert(!strcmp(b.ptr, "\"a\\\"b\\\\c\\n\\t\\r\\b\\f\\u0001\xc3\xa9/\""));
    buf_free(&b);
    arena_free(&arena);
    printf("json: ok\n");
    return 0;
}
