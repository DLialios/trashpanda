// Exercises the window toolkit (src/ui*.asm) with a stand-in for the real
// window: the same banner, path fields, package heading, tiles, list,
// readout and modals, with made-up data, built only from the toolkit.
//
//   ui_test [DIR]          run the checks without a screen; pictures go to DIR (default /tmp/tp-ui-out)
//   ui_test --window [S]   open the real window with the stand-in, and close it after S seconds
//   ui_test --events       open the real window and send it GTK events of our own making, ending
//                          with a click on its close button (both for trying the GTK side; under
//                          GDK_BACKEND=broadway they need no screen)
#define _GNU_SOURCE
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { char *ptr; size_t len, cap; } Buf;
typedef struct { double x, y, w, h; } Rect;
typedef struct { void *layout; double w, h, ascent, ox; uint32_t color, flags; char *text; } Text;
typedef struct { char *text; double x, y, w, h; } TextItem;
typedef struct { double at; uint32_t color, pad; } Stop;
typedef struct { uint32_t bg_fill, weak_bg_fill, bg_stroke, fg_stroke; double bg_stroke_w, fg_stroke_w, expansion; } Visuals;
typedef struct { uint32_t font, text_color, fill, flags; double size, radius, min_w, min_h; } ButtonStyle;
typedef struct { double x, y, w, h, off_x, off_y; } ScrollView;
typedef struct { int close, minimize, maximize, move, resize, cursor, repaint, repaint_ms; char *url; } Requests;
typedef struct {
    double w, h, mx, my, dx, dy, wheel_x, wheel_y, time, dt;
    int has_pointer, down, pressed, released, focused, maximized, fullscreen, nkeys;
    int keys[64];
    Buf text;
    char *dropped;
} UiInput;
typedef struct Err { char *msg; struct Err *cause; int kind, code; } Err;

enum { HOVER = 0, CLICK = 1, DRAG = 2 };
enum { HOVERED = 1, PRESSED = 2, CLICKED = 4, DOUBLE = 8, DRAG_STARTED = 16, DRAGGING = 32, PRESS_STARTED = 64, HOVER_DISABLED = 128 };
enum { REGULAR = 0, BOLD = 1, MONO = 2, WRAP = 0x100, TRUNCATE = 0x200, CENTER = 0x400 };
enum { TE_CHANGED = 1, TE_FOCUSED = 2, TE_ENTER = 4 };
enum { SCROLL_V = 1, SCROLL_H = 2, SCROLL_STICK = 4, SCROLL_SOLID = 8 };
enum { KEY_BACKSPACE = 1, KEY_DELETE, KEY_LEFT, KEY_RIGHT, KEY_HOME, KEY_END, KEY_ENTER, KEY_ESCAPE, KEY_TAB };
enum { MOD_SHIFT = 1, MOD_CTRL = 2 };
enum { STROKE_INSIDE = 0, STROKE_MIDDLE = 1 };
enum { CURSOR_DEFAULT, CURSOR_POINTER, CURSOR_TEXT, CURSOR_N };
enum { DIALOG_OPEN_ZIP = 1, DIALOG_FOLDER, DIALOG_SAVE };

#define PANEL 0x1b1b1bffu
#define EXTREME 0x0a0a0affu
#define FAINT 0x202020ffu
#define TEXT_COLOR 0x8c8c8cffu
#define WEAK 0x8c8c8c99u
#define STRONG 0xffffffffu
#define WHITE 0xffffffffu
#define HYPERLINK 0x5aaaffffu
#define STROKE 0x3c3c3cffu

extern UiInput ui_in;
extern Visuals ui_vis_noninteractive, ui_vis_inactive, ui_vis_hovered;
extern ButtonStyle ui_style_big;
uint64_t ui_id(const char *);
uint64_t ui_id_mix(uint64_t, uint64_t);
int ui_interact(uint64_t, Rect *, int);
Visuals *ui_visuals(int);
int ui_pointer_in(Rect *);
void ui_clip_push(Rect *);
void ui_clip_pop(void);
int ui_visible(Rect *);
void ui_enable_push(int);
void ui_enable_pop(void);
char *ui_fmt(const char *, ...);
void ui_set_accent(uint32_t);
uint32_t ui_accent(void);
uint32_t ui_color_lerp(uint32_t, uint32_t, double);
uint32_t ui_color_fade(uint32_t, double);
uint32_t ui_gradient_at(Stop *, long, double);
void ui_request_repaint(void);
void ui_request_repaint_after(int);
void ui_close(void);
void ui_minimize(void);
void ui_set_maximized(int);
void ui_start_move(void);
void ui_start_resize(int);
void ui_set_cursor(int);
void ui_open_url(const char *);
long ui_text_count(void);
TextItem *ui_text_item(long);
int ui_text_find(const char *, Rect *);
void ui_fill_rect(Rect *, uint32_t, double);
void ui_stroke_rect(Rect *, uint32_t, int, double, double);
void ui_fill_circle(uint32_t, double, double, double);
void ui_line(double *, long, uint32_t, double);
void ui_fill_gradient(Rect *, Stop *, long);
void *ui_image_load(const void *, size_t);
void ui_image(void *, Rect *);
Text *ui_text(const char *, int, uint32_t, double, double, double);
void ui_text_draw(Text *, uint32_t, double, double);
Text *ui_label(const char *, int, uint32_t, double, double, double, double);
int ui_button(uint64_t, Rect *, const char *, ButtonStyle *);
void ui_button_size(const char *, ButtonStyle *, double *);
int ui_link(uint64_t, const char *, int, Rect *, double, double, double);
int ui_checkbox(uint64_t, Rect *, int *);
int ui_selectable(uint64_t, Rect *, const char *, int);
int ui_text_edit(uint64_t, Rect *, Buf *, const char *, double, double);
void ui_spinner(Rect *);
void ui_tooltip(uint64_t, const char *);
void ui_scroll_begin(uint64_t, Rect *, int, ScrollView *);
void ui_scroll_end(double, double);
void ui_scroll_content(uint64_t, double *);
void *ui_state(uint64_t, size_t);
int ui_key_pressed(int, int);
void ui_stroke_circle(uint32_t, double, double, double, double);
int ui_enabled(void);
void ui_clip_get(Rect *);
typedef struct { long first, end; } Rows;
Rows ui_scroll_rows(ScrollView *, long, double);
int ui_modal_begin(uint64_t, const char *, int *, Rect *, double, double);
void ui_modal_end(void);
Err *ui_run(void (*)(void));
int ui_dialog_open(int, const char *);
int ui_dialog_poll(Buf *);
void ui_clipboard_set(const char *);
char *ui_clipboard_get(void);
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
void ui_snapshot_dialog(const char *);
int ui_snapshot_dialog_kind(void);
Requests *ui_snapshot_requests(void);
int ui_snapshot_png(const char *);
void buf_puts(Buf *, const char *);
void buf_clear(Buf *);

// ---------------------------------------------------------------------------
// The stand-in window.

static Stop blues[] = {{0, 0x0b1830ff}, {0.28, 0x0d2550ff}, {0.68, 0x144b7eff}, {1, 0x1387b8ff}};
static void *mark;
static Buf package, output, search;
static int system_chosen = 2, language = 1, log_open, depots_open, list_all = 1;
static int depot_wanted[40];
static int downloads, browses, pill_clicks, disabled_clicks, tile_clicks, last_tile_bits;
static int field_bits, last_answer;
static double quit_after;
static const char *systems[] = {"Windows", "macOS", "Linux"};
static const char *languages[] = {"No extra", "English", "German", "French", "Italian", "Korean", "Spanish (Spain)",
                                  "Chinese (Simplified)", "Japanese", "Portuguese (Brazil)", "Polish", "Russian", "Turkish", "Ukrainian"};

enum { ICON_LOG, ICON_MINIMIZE, ICON_MAXIMIZE, ICON_RESTORE, ICON_CLOSE };

static void icon_line(double cx, double cy, double scale, const double *grid, int n, uint32_t color, double width) {
    double points[16];
    for (int i = 0; i < n; i++) {
        points[2 * i] = cx + (grid[2 * i] - 10) * scale;
        points[2 * i + 1] = cy + (grid[2 * i + 1] - 10) * scale;
    }
    ui_line(points, n, color, width);
}

static void icon_square(double cx, double cy, double scale, double x0, double y0, double x1, double y1, uint32_t color, double width) {
    Rect r = {cx + (x0 - 10) * scale, cy + (y0 - 10) * scale, (x1 - x0) * scale, (y1 - y0) * scale};
    ui_stroke_rect(&r, color, STROKE_MIDDLE, 2 * scale, width);
}

// gui.rs's draw_icon: from a drawing on a 20 by 20 grid.
static void draw_icon(int icon, double cx, double cy, double size, uint32_t color, double width) {
    double s = size / 20;
    switch (icon) {
    case ICON_LOG:
        icon_square(cx, cy, s, 2, 3.5, 18, 16.5, color, width);
        icon_line(cx, cy, s, (double[]){5.5, 8, 8.5, 10.3, 5.5, 12.6}, 3, color, width);
        icon_line(cx, cy, s, (double[]){10.5, 13, 14.5, 13}, 2, color, width);
        break;
    case ICON_MINIMIZE:
        icon_line(cx, cy, s, (double[]){2, 10, 18, 10}, 2, color, width);
        break;
    case ICON_MAXIMIZE:
        icon_square(cx, cy, s, 2, 2, 18, 18, color, width);
        break;
    case ICON_RESTORE:
        icon_square(cx, cy, s, 2, 5.5, 14.5, 18, color, width);
        icon_line(cx, cy, s, (double[]){5.5, 5.5, 5.5, 2, 18, 2, 18, 14.5, 14.5, 14.5}, 5, color, width);
        break;
    case ICON_CLOSE:
        icon_line(cx, cy, s, (double[]){2, 2, 18, 18}, 2, color, width);
        icon_line(cx, cy, s, (double[]){18, 2, 2, 18}, 2, color, width);
        break;
    }
}

static void banner(void) {
    double W = ui_in.w, middle = 26;
    Rect rect = {0, 0, W, 52};
    int bar = ui_interact(ui_id("banner"), &rect, CLICK | DRAG);
    if (bar & DOUBLE) ui_set_maximized(!ui_in.maximized);
    else if (bar & DRAG_STARTED) ui_start_move();
    ui_fill_gradient(&rect, blues, 4);
    Rect mark_rect = {15, middle - 15, 36, 30};
    if (mark) ui_image(mark, &mark_rect);
    Text *title = ui_text("Trash Panda", BOLD, WHITE, 25, 0, 0);
    double title_x = mark_rect.x + mark_rect.w + 9, title_y = middle - title->h / 2;
    ui_text_draw(title, 0, title_x, title_y);
    Text *version = ui_text("v0.4.0", REGULAR, ui_color_fade(WHITE, 0.6), 13, 0, 0);
    double version_x = title_x + title->w + 9;
    ui_text_draw(version, 0, version_x, title_y + title->ascent - version->ascent);

    double buttons = W - 3 * 46;
    Rect news = {version_x + version->w + 12, 0, buttons - 8 - (version_x + version->w + 12), 52};
    if (news.w > 0) {
        ui_clip_push(&news);
        Text *words = ui_text("Update to 9.9.9", REGULAR, WHITE, 13, 0, 0);
        Rect pill = {news.x, middle - 12, words->w + 35, 24};
        uint64_t id = ui_id("pill");
        int bits = ui_interact(id, &pill, CLICK);
        pill_clicks += !!(bits & CLICKED);
        ui_fill_rect(&pill, ui_color_fade(WHITE, bits & HOVERED ? 0.28 : 0.16), 12);
        ui_fill_circle(0xff8f00ff, pill.x + 13, middle, 4);
        ui_text_draw(words, 0, pill.x + 23, middle - words->h / 2);
        ui_tooltip(id, "Install version 9.9.9");
        ui_clip_pop();
    }
    int icons[] = {ICON_CLOSE, ui_in.maximized ? ICON_RESTORE : ICON_MAXIMIZE, ICON_MINIMIZE};
    const char *names[] = {"Close", ui_in.maximized ? "Restore" : "Maximize", "Minimize"};
    for (int i = 0; i < 3; i++) {
        Rect button = {W - 46 * (i + 1), 0, 46, 52};
        uint64_t id = ui_id_mix(ui_id("window button"), i);
        int bits = ui_interact(id, &button, CLICK);
        uint32_t fill = !(bits & HOVERED) ? 0 : i == 0 ? 0xc42b1cff : ui_color_fade(WHITE, 0.14);
        ui_fill_rect(&button, fill, 0);
        draw_icon(icons[i], button.x + 23, middle, 12.5, WHITE, 1);
        ui_tooltip(id, names[i]);
        if (bits & CLICKED) {
            if (i == 0) ui_close();
            if (i == 1) ui_set_maximized(!ui_in.maximized);
            if (i == 2) ui_minimize();
        }
    }
}

// A labelled text field filling the row, with a Browse button. Returns the row's height.
static double path_field(const char *label, const char *hint, Buf *text, double x, double y, double w, int pick) {
    double height = 22;
    Text *words = ui_text(label, REGULAR, TEXT_COLOR, 13, 0, 0);
    ui_text_draw(words, 0, x, y + (height - words->h) / 2);
    double field_x = x + 96 + 8;
    Rect field = {field_x, y, w - (field_x - x) - 80, height};
    int bits = ui_text_edit(ui_id(label), &field, text, hint, 13, 4);
    if (!strcmp(label, "Package")) field_bits = bits;
    double size[2];
    ui_button_size("Browse…", NULL, size);
    Rect browse = {field.x + field.w + 8, y + (height - size[1]) / 2, size[0], size[1]};
    if (ui_button(ui_id_mix(ui_id("browse"), pick), &browse, "Browse…", NULL) & CLICKED) {
        browses++;
        ui_dialog_open(pick, pick == DIALOG_FOLDER ? output.ptr : NULL);
    }
    return height;
}

static int tile(uint64_t id, const char *text, int chosen, Rect *rect) {
    int bits = ui_interact(id, rect, CLICK);
    if (ui_visible(rect)) {
        uint32_t ground = ui_vis_noninteractive.bg_fill, fill, stroke, color = ui_vis_inactive.fg_stroke;
        double width = 1;
        if (chosen) {
            fill = ui_color_lerp(ground, ui_accent(), 0.25);
            stroke = ui_color_lerp(ui_accent(), HYPERLINK, 0.5);
            width = 1.5;
        } else {
            fill = ui_color_lerp(ground, ui_vis_inactive.weak_bg_fill, bits & HOVERED ? 0.7 : 0.4);
            stroke = bits & HOVERED ? ui_visuals(bits)->bg_stroke : ui_vis_noninteractive.bg_stroke;
        }
        ui_fill_rect(rect, fill, 8);
        ui_stroke_rect(rect, stroke, STROKE_INSIDE, 8, width);
        Text *words = ui_text(text, (chosen ? BOLD : REGULAR) | TRUNCATE, chosen ? STRONG : color, 16, rect->w - 24, 0);
        ui_text_draw(words, 0, rect->x + (rect->w - words->w) / 2, rect->y + (rect->h - words->h) / 2);
    }
    return bits;
}

// A row of a list: a round mark or a box to tick, the name, and a size at the right.
static int list_row(uint64_t id, int tick, int on, const char *name, const char *size, Rect *rect) {
    int bits = ui_interact(id, rect, CLICK);
    if (!ui_visible(rect)) return bits;
    Visuals *state = ui_visuals(bits);
    if (bits & HOVERED) ui_fill_rect(rect, ui_color_fade(ui_vis_hovered.weak_bg_fill, 0.25), 0);
    double left = rect->x + 16, right = rect->x + rect->w - 16, cy = rect->y + rect->h / 2;
    if (tick) {
        Rect box = {left, cy - 8, 16, 16};
        ui_fill_rect(&box, state->bg_fill, 2);
        if (on) ui_line((double[]){left + 3.5, cy, left + 7, cy + 4.5, left + 12.5, cy - 4.5}, 3, STRONG, 2);
    } else {
        ui_fill_circle(state->bg_fill, left + 8, cy, 7.5);
        if (on) ui_fill_circle(STRONG, left + 8, cy, 3.5);
    }
    double room = right - (left + 28);
    if (size) {
        Text *amount = ui_text(size, REGULAR, TEXT_COLOR, 15, 0, 0);
        ui_text_draw(amount, 0, right - amount->w, cy - amount->h / 2);
        room -= amount->w + 16;
    }
    Text *words = ui_text(name, REGULAR | TRUNCATE, ui_vis_inactive.fg_stroke, 15, room > 0 ? room : 1, 0);
    ui_text_draw(words, 0, left + 28, cy - words->h / 2);
    return bits;
}

static void heading(const char *label, const char *note, double x, double y) {
    Text *words = ui_text(label, REGULAR, TEXT_COLOR, 14, 0, 0.7);
    ui_text_draw(words, 0, x, y);
    if (note) {
        Text *weak = ui_text(note, REGULAR, WEAK, 13, 0, 0);
        ui_text_draw(weak, 0, x + words->w + 8, y + words->ascent - weak->ascent);
    }
}

static void readout(double top, double height) {
    double W = ui_in.w, x = 8;
    Rect line = {0, top, W, 1};
    ui_fill_rect(&line, STROKE, 0);
    Text *number = ui_text("6.2 GiB", BOLD, STRONG, 64, 0, 0);
    double number_y = top + 10;
    ui_text_draw(number, 0, x, number_y);
    // Beside the foot of the number, from the bottom up.
    double note_x = x + number->w + 8, foot = number_y + number->h - 12;
    Text *note = ui_text("to download", REGULAR, WEAK, 16, 0, 0);
    ui_text_draw(note, 0, note_x, foot - note->h);
    Rect link;
    uint64_t id = ui_id("depots link");
    Text *measure = ui_text("3 of 3 depots", REGULAR, HYPERLINK, 14, 0, 0);
    if (ui_link(id, "3 of 3 depots", REGULAR, &link, note_x, foot - note->h - 3 - measure->h, 14) & CLICKED) depots_open = !depots_open;
    ui_tooltip(id, "Show the depots");
    double middle = number_y + number->h / 2, size[2];
    ui_button_size("Download", &ui_style_big, size);
    Rect big = {W - 8 - size[0], middle - 20, size[0], 40};
    downloads += !!(ui_button(ui_id("download"), &big, "Download", &ui_style_big) & CLICKED);
    Rect log_button = {big.x - 8 - 40, middle - 20, 40, 40};
    uint64_t log_id = ui_id("log button");
    int bits = ui_interact(log_id, &log_button, CLICK);
    Visuals *state = ui_visuals(bits);
    ui_fill_rect(&log_button, state->weak_bg_fill, 8);
    draw_icon(ICON_LOG, log_button.x + 20, middle, 20, state->fg_stroke, 1.5);
    ui_tooltip(log_id, log_open ? "Hide the log" : "Show the log");
    if (bits & CLICKED) log_open = !log_open;
    // A region that cannot be pressed.
    ui_enable_push(0);
    Rect off = {log_button.x - 8 - 70, middle - 9, 70, 18};
    int off_bits = ui_button(ui_id("disabled"), &off, "Disabled", NULL);
    disabled_clicks += !!(off_bits & CLICKED);
    ui_tooltip(ui_id("disabled"), "Pause the download first");
    ui_enable_pop();
    (void)height;
}

static void central(double top, double bottom) {
    double W = ui_in.w, x = 8, w = W - 16, y = top + 6;
    y += path_field("Package", "Choose a package .zip, or drop one on the window", &package, x, y, w, DIALOG_OPEN_ZIP) + 3;
    y += path_field("Download to", "Choose a folder for the game's files", &output, x, y, w, DIALOG_FOLDER) + 3;
    y += 8;
    // The game's name, its build, and a spinner, lined up on their bottoms.
    Text *name = ui_text("GRAVHOUNDS", BOLD, STRONG, 28, 0, 0);
    ui_text_draw(name, 0, x, y);
    Text *measure = ui_text("Build 26772776", REGULAR, HYPERLINK, 14, 0, 0);
    uint64_t build = ui_id("build");
    Rect link;
    if (ui_link(build, "Build 26772776", REGULAR, &link, x + name->w + 8, y + name->h - measure->h, 14) & CLICKED)
        ui_open_url("https://steamdb.info/app/2440760/patchnotes/");
    ui_tooltip(build, "The app's builds on SteamDB, to see whether there is a newer one");
    Rect spinner = {link.x + link.w + 8, y + name->h - 18, 18, 18};
    ui_spinner(&spinner);
    y += name->h + 12;

    // Tiles.
    heading("SYSTEM", NULL, x, y);
    y += 19 + 5;
    double tile_w = floor((w - 8 * 2) / 3);
    for (int i = 0; i < 3; i++) {
        Rect rect = {x + i * (tile_w + 8), y, tile_w, 52};
        int bits = tile(ui_id_mix(ui_id("system"), i), systems[i], i == system_chosen, &rect);
        if (i == 0) last_tile_bits = bits;
        if (bits & CLICKED) { tile_clicks++; system_chosen = i; }
    }
    y += 52 + 14;

    // A list in a box, with a search field.
    heading("LANGUAGE", ui_fmt("%u to choose from", (uint64_t)13), x, y);
    Rect field = {x + w - 230, y - 3, 230, 24};
    ui_text_edit(ui_id("search"), &field, &search, "Search", 14, 10);
    y += 19 + 8;
    double box_h = bottom - y - 8;
    if (box_h < 80) box_h = 80;
    Rect box = {x, y, w, box_h};
    ui_fill_rect(&box, FAINT, 8);
    ui_stroke_rect(&box, ui_vis_noninteractive.bg_stroke, STROKE_INSIDE, 8, 1);
    Rect inside = {x + 1, y + 4, w - 2, box_h - 8};
    ScrollView view;
    ui_scroll_begin(ui_id("languages"), &inside, SCROLL_V, &view);
    int shown[14], count = 0;
    for (int i = 0; i < 14; i++)
        if (!search.len || strcasestr(languages[i], search.ptr)) shown[count++] = i;
    Rows rows = ui_scroll_rows(&view, count, 36);
    for (long r = rows.first; r < rows.end; r++) {
        int i = shown[r];
        Rect row = {view.x, view.y + r * 36, view.w, 36};
        const char *size = i ? ui_fmt("%H", (uint64_t)(i * 37000000)) : NULL;
        if (list_row(ui_id_mix(ui_id("language"), i), 0, i == language, languages[i], size, &row) & CLICKED) language = i;
    }
    ui_scroll_end(view.w, count * 36.0);
}

static void show_log(void) {
    Rect body;
    double w = ui_in.w - 2 * 48 - 16, h = ui_in.h - 2 * 48 - 44;
    if (!ui_modal_begin(ui_id("log"), "Log", &log_open, &body, w > 200 ? w : 200, h > 120 ? h : 120)) return;
    double size[2];
    ui_button_size("Export log…", NULL, size);
    Rect export = {body.x, body.y, size[0], size[1]};
    uint64_t id = ui_id("export");
    if (ui_button(id, &export, "Export log…", NULL) & CLICKED) ui_dialog_open(DIALOG_SAVE, "trashpanda-log.txt");
    ui_tooltip(id, "Save the log to a text file, for a bug report");
    Rect frame = {body.x, body.y + size[1] + 3, body.w, body.h - size[1] - 3};
    ui_fill_rect(&frame, EXTREME, 6);
    Rect inside = {frame.x + 8, frame.y + 8, frame.w - 16, frame.h - 16};
    ScrollView view;
    ui_scroll_begin(ui_id("log rows"), &inside, SCROLL_V | SCROLL_H | SCROLL_STICK, &view);
    long count = 200;
    double widest = 0;
    Rows rows = ui_scroll_rows(&view, count, 16);
    for (long r = rows.first; r < rows.end; r++) {
        const char *line = ui_fmt("%10.3f  download: chunk %u of depot 2440761 written at offset %u after a while, and a long tail so that this line is wider than the window",
                                  (uint64_t)0x3ff0000000000000 /* 1.0 */, (uint64_t)r, (uint64_t)(r * 1048576));
        Text *text = ui_label(line, MONO, TEXT_COLOR, view.x, view.y + r * 16, 12, 0);
        if (text->w > widest) widest = text->w;
    }
    ui_scroll_end(widest, count * 16.0);
    ui_modal_end();
}

static void show_depots(void) {
    Rect body;
    double w = ui_in.w - 2 * 48 - 16, h = ui_in.h - 2 * 48 - 44;
    if (!ui_modal_begin(ui_id("depots"), "Depots", &depots_open, &body, w > 200 ? w : 200, h > 120 ? h : 120)) return;
    Text *chosen = ui_text("38 of 40 depots chosen", REGULAR, WEAK, 13, 0, 0);
    ui_text_draw(chosen, 0, body.x, body.y + (18 - chosen->h) / 2);
    double size[2], right = body.x + body.w;
    ui_button_size("All", NULL, size);
    Rect all = {right - size[0], body.y, size[0], 18};
    if (ui_selectable(ui_id("all"), &all, "All", list_all) & CLICKED) list_all = 1;
    ui_button_size("Chosen", NULL, size);
    Rect only = {all.x - 8 - size[0], body.y, size[0], 18};
    if (ui_selectable(ui_id("chosen"), &only, "Chosen", !list_all) & CLICKED) list_all = 0;
    Rect frame = {body.x, body.y + 21, body.w, body.h - 21};
    ui_fill_rect(&frame, EXTREME, 6);
    Rect inside = {frame.x + 8, frame.y + 8, frame.w - 16, frame.h - 16};
    ScrollView view;
    ui_scroll_begin(ui_id("depot rows"), &inside, SCROLL_V, &view);
    Rows rows = ui_scroll_rows(&view, 40, 21);
    for (long r = rows.first; r < rows.end; r++) {
        double y = view.y + r * 21;
        Rect box = {view.x, y, 18, 18};
        ui_checkbox(ui_id_mix(ui_id("depot"), r), &box, &depot_wanted[r]);
        ui_label(ui_fmt("%u", (uint64_t)(2440761 + r)), REGULAR, TEXT_COLOR, view.x + 26, y, 13, 0);
        Text *amount = ui_text(ui_fmt("%H", (uint64_t)(r * 150000000 + 5000)), REGULAR, TEXT_COLOR, 13, 0, 0);
        ui_text_draw(amount, 0, view.x + view.w - amount->w - 12, y);
        // Tags in small outlined chips.
        const char *words[] = {systems[r % 3], "64-bit", r % 4 ? NULL : "English"};
        double cx = view.x + 26 + 70;
        for (int c = 0; c < 3 && words[c]; c++) {
            Text *word = ui_text(words[c], REGULAR, TEXT_COLOR, 11, 0, 0);
            Rect chip = {cx, y + 1, word->w + 14, 16};
            ui_stroke_rect(&chip, ui_vis_noninteractive.bg_stroke, STROKE_INSIDE, 8, 1);
            ui_text_draw(word, 0, cx + 7, y + 1 + (16 - word->h) / 2);
            cx += chip.w + 8;
        }
    }
    ui_scroll_end(view.w, 40 * 21.0);
    ui_modal_end();
}

// The strips along the window's edges that resize it.
static void resize_edges(void) {
    if (ui_in.maximized) return;
    double W = ui_in.w, H = ui_in.h, e = 5, c = 14;
    Rect strips[] = {{0, 0, W, e}, {0, H - e, W, e}, {0, 0, e, H}, {W - e, 0, e, H}};
    for (int i = 0; i < 4; i++) {
        int bits = ui_interact(ui_id_mix(ui_id("edge"), i), &strips[i], CLICK | DRAG);
        if (!(bits & HOVERED)) continue;
        int north = ui_in.my < c, south = H - ui_in.my < c, west = ui_in.mx < c, east = W - ui_in.mx < c;
        int edge = north && west ? 4 : north && east ? 5 : south && west ? 6 : south && east ? 7 : north ? 0 : south ? 1 : west ? 2 : 3;
        ui_set_cursor(CURSOR_N + edge);
        if (ui_in.pressed) ui_start_resize(edge);
    }
}

static void demo(void) {
    ui_set_accent(ui_gradient_at(blues, 4, 0.84));
    if (ui_in.dropped) { buf_clear(&package); buf_puts(&package, ui_in.dropped); }
    Buf *target[] = {NULL, &package, &output, NULL};
    int kind = ui_snapshot_dialog_kind();
    static int waiting_kind;
    if (kind) waiting_kind = kind;
    Buf picked = {0};
    int answer = ui_dialog_poll(&picked);
    if (answer >= 2) last_answer = answer;
    if (answer == 2 && target[waiting_kind]) {
        buf_clear(target[waiting_kind]);
        buf_puts(target[waiting_kind], picked.ptr);
    }
    free(picked.ptr);
    double readout_h = 10 + 88 + 6, top = ui_in.h - readout_h;
    readout(top, readout_h);
    banner();
    Rect middle = {0, 52, ui_in.w, top - 52};
    ui_clip_push(&middle);
    central(52, top);
    ui_clip_pop();
    show_log();
    show_depots();
    resize_edges();
    if (quit_after > 0 && ui_in.time > quit_after) ui_close();
    if (quit_after > 0) ui_request_repaint_after(100);
}

// A second screen, for what the stand-in has no use for: the words the real
// window greets with, a scroll area whose bar has room of its own, memory
// kept under an id, and keys.
static int key_hits, frames_counted, toggled;
static double solid_view_w, solid_content[2], solid_first_y;

static void extras(void) {
    Text *title = ui_text("To begin, choose a package and an output folder", BOLD | CENTER, STRONG, 20, 600, 0);
    ui_text_draw(title, 0, 20, 20);
    Text *words = ui_text("The package is a .zip with a .lua file and .manifest files;\nyou can also drop it onto this window. Then press Download.",
                          CENTER, WEAK, 15, 600, 0);
    ui_text_draw(words, 0, 20, 20 + title->h + 8);
    Rect box = {20, 20, 600, title->h + 8 + words->h};
    ui_stroke_rect(&box, STROKE, STROKE_MIDDLE, 0, 1);

    Rect area = {20, 130, 300, 150};
    ui_fill_rect(&area, FAINT, 0);
    ScrollView view;
    ui_scroll_begin(ui_id("solid"), &area, SCROLL_V | SCROLL_SOLID, &view);
    for (int i = 0; i < 30; i++) ui_label(ui_fmt("solid row %u", (uint64_t)i), REGULAR, TEXT_COLOR, view.x + 4, view.y + i * 20, 13, 0);
    solid_view_w = view.w;
    solid_first_y = view.y;
    ui_scroll_end(view.w, 600);
    ui_scroll_content(ui_id("solid"), solid_content);

    int *counter = ui_state(ui_id("counter"), sizeof *counter);
    frames_counted = ++*counter;
    if (ui_key_pressed('s', MOD_CTRL)) key_hits++;
    if (ui_key_pressed('s', MOD_CTRL)) key_hits += 100;      // Taken already.

    ui_stroke_circle(STRONG, 400, 200, 30, 2);
    Rect wrap = {460, 130, 150, 150};
    ui_stroke_rect(&wrap, STROKE, STROKE_INSIDE, 4, 1);
    ui_label("A sentence long enough that it has to be broken over several lines of the box.", WRAP, TEXT_COLOR, 464, 134, 13, 142);
    ui_label("A name far too long for its room", TRUNCATE, STRONG, 464, 250, 13, 142);
    Rect toggle = {340, 250, 60, 18};
    if (ui_selectable(ui_id("toggle"), &toggle, "Toggle", toggled) & CLICKED) toggled = !toggled;
    ui_enable_push(0);
    ui_enable_push(1);                                       // Still disabled inside a disabled region.
    Rect inner = {340, 130, 100, 18};
    ui_button(ui_id("inner"), &inner, ui_enabled() ? "enabled" : "disabled twice", NULL);
    ui_enable_pop();
    ui_enable_pop();
    Rect clip;
    ui_clip_get(&clip);
    ui_label(ui_fmt("clip %u x %u", (uint64_t)clip.w, (uint64_t)clip.h), MONO, TEXT_COLOR, 340, 290, 12, 0);
}

// ---------------------------------------------------------------------------
// The checks.

static const char *out_dir = "/tmp/tp-ui-out";
static int failures;

#define CHECK(what) do { if (!(what)) { printf("FAILED line %d: %s\n", __LINE__, #what); failures++; } } while (0)

static void png(const char *name) {
    char path[512];
    snprintf(path, sizeof path, "%s/%s.png", out_dir, name);
    if (ui_snapshot_png(path)) { printf("could not write %s\n", path); failures++; }
}

static void frames(int n) { ui_snapshot_frames(demo, n); }

static Rect where(const char *text) {
    Rect r = {0};
    if (!ui_text_find(text, &r)) { printf("no text \"%s\" on the window\n", text); failures++; }
    return r;
}

static void move_to(double x, double y) { ui_snapshot_pointer(x, y); frames(2); }
static void hover(const char *text) { Rect r = where(text); move_to(r.x + r.w / 2, r.y + r.h / 2); }
static void press(void) { ui_snapshot_button(1); frames(1); }
static void release(void) { ui_snapshot_button(0); frames(2); }
static void click_at(double x, double y) { move_to(x, y); press(); release(); }
static void click(const char *text) { Rect r = where(text); click_at(r.x + r.w / 2, r.y + r.h / 2); }
static void key(int code, int mods) { ui_snapshot_key(code, mods); frames(1); }
static void type(const char *text) { ui_snapshot_text(text); frames(1); }

static uint32_t pixel(const char *name, int x, int y);

static int run_checks(void) {
    char command[600];
    snprintf(command, sizeof command, "mkdir -p '%s'", out_dir);
    if (system(command)) return 1;
    CHECK(ui_snapshot_begin(1000, 700) == 0);
    for (int i = 0; i < 40; i++) depot_wanted[i] = i != 3 && i != 7;
    frames(3);
    png("main-1000x700");

    // What is drawn can be found by its text.
    CHECK(ui_text_count() > 15);
    Rect title = where("Trash Panda"), version = where("v0.4.0");
    CHECK(title.x == 60 && title.h > 30 && title.h < 40 && version.x > title.x + title.w);
    CHECK(ui_text_find("GRAVHOUNDS", NULL) && ui_text_find("Download", NULL) && ui_text_find("6.2 GiB", NULL));
    CHECK(ui_text_find("Choose a package .zip, or drop one on the window", NULL));
    CHECK(!ui_text_find("No such text", NULL));
    // The fonts are the program's own: the semibold is wider than the regular.
    {
        ui_snapshot_frame(demo);
        Rect bold_rect = where("GRAVHOUNDS");
        CHECK(bold_rect.w > 150 && bold_rect.w < 260 && bold_rect.h > 34 && bold_rect.h < 44);
    }

    // Hovering a tile changes how it looks, and says so.
    Rect windows = where("Windows");
    uint32_t before = pixel("tile-before", (int)windows.x - 40, (int)windows.y);
    hover("Windows");
    CHECK(last_tile_bits & HOVERED);
    uint32_t after = pixel("tile-hover", (int)windows.x - 40, (int)windows.y);
    CHECK(before != after);
    // Clicking it reports the click once, and chooses it.
    int clicks = tile_clicks;
    press();
    CHECK(last_tile_bits & PRESSED);
    release();
    frames(3);
    CHECK(tile_clicks == clicks + 1 && system_chosen == 0);
    // A press that leaves before the release is no click.
    hover("macOS");
    press();
    move_to(900, 300);
    release();
    CHECK(tile_clicks == clicks + 1 && system_chosen == 0);

    // Buttons.
    click("Download");
    CHECK(downloads == 1);
    click("Update to 9.9.9");
    CHECK(pill_clicks == 1);
    // A disabled region ignores clicks, though the pointer is seen on it.
    click("Disabled");
    CHECK(disabled_clicks == 0);

    // A row of the list.
    CHECK(language == 1);
    click("German");
    CHECK(language == 2);

    // The wheel scrolls the list, and its bar shows how far.
    hover("French");
    CHECK(ui_text_find("No extra", NULL));
    Rect list = where("French");
    ui_snapshot_wheel(0, 90);
    frames(3);
    CHECK(!ui_text_find("No extra", NULL) && ui_text_find("Polish", NULL));
    CHECK(where("French").y == list.y - 90);
    png("list-scrolled");
    // The bar is at the right of the list; dragging it scrolls back.
    {
        Rect french = where("French");
        double bar_x = ui_in.w - 8 - 6, y0 = french.y + 60;
        move_to(bar_x, y0);
        pixel("list-bar-hover", 0, 0);
        // Find the handle: the bright pixels down the bar.
        int top = -1, bottom = -1;
        for (int y = 300; y < 590; y++) {
            uint32_t p = pixel(NULL, (int)bar_x, y);
            if ((p >> 24) > 0x70 && top < 0) top = y;
            if ((p >> 24) > 0x70) bottom = y;
        }
        CHECK(top > 0 && bottom > top + 16);
        move_to(bar_x, (top + bottom) / 2.0);
        press();
        move_to(bar_x, (top + bottom) / 2.0 - 200);
        release();
        frames(2);
        CHECK(ui_text_find("No extra", NULL));
    }

    // The search field: typing, the caret keys, selecting, the clipboard.
    click("Search");
    CHECK(!ui_text_find("Search", NULL) || search.len == 0);
    type("german");
    CHECK(!strcmp(search.ptr, "german"));
    CHECK(ui_text_find("German", NULL) && !ui_text_find("French", NULL));
    png("search-typed");
    key(KEY_BACKSPACE, 0);
    CHECK(!strcmp(search.ptr, "germa"));
    key(KEY_HOME, 0);
    key(KEY_DELETE, 0);
    CHECK(!strcmp(search.ptr, "erma"));
    key(KEY_RIGHT, 0);
    type("é");
    CHECK(!strcmp(search.ptr, "eérma"));
    key(KEY_BACKSPACE, 0);                    // One character, though two bytes.
    CHECK(!strcmp(search.ptr, "erma"));
    key(KEY_END, 0);
    key(KEY_LEFT, MOD_SHIFT);
    key(KEY_LEFT, MOD_SHIFT);
    type("X");                                // In place of the two selected.
    CHECK(!strcmp(search.ptr, "erX"));
    key('a', MOD_CTRL);
    key('c', MOD_CTRL);
    char *copied = ui_clipboard_get();
    CHECK(copied && !strcmp(copied, "erX"));
    free(copied);
    key('x', MOD_CTRL);
    CHECK(search.len == 0);
    ui_clipboard_set("pol\nish");
    key('v', MOD_CTRL);
    CHECK(!strcmp(search.ptr, "pol ish"));
    key('a', MOD_CTRL);
    type("ru");
    CHECK(!strcmp(search.ptr, "ru") && ui_text_find("Russian", NULL));
    key(KEY_ESCAPE, 0);
    type("zzz");                              // It no longer has the keyboard.
    CHECK(!strcmp(search.ptr, "ru"));
    click("ru");
    key('a', MOD_CTRL);
    key(KEY_DELETE, 0);
    CHECK(search.len == 0);
    // A long path scrolls sideways under the caret.
    click("Choose a package .zip, or drop one on the window");
    CHECK(field_bits & TE_FOCUSED);
    for (int i = 0; i < 12; i++) type("/a/very/long/folder/name");
    CHECK(package.len == 12 * 24);
    png("field-long");
    key('a', MOD_CTRL);
    key(KEY_BACKSPACE, 0);
    CHECK(package.len == 0);
    key(KEY_ENTER, 0);
    CHECK(!(field_bits & TE_FOCUSED));

    // Browse opens a dialog without holding the frames up; its answer lands in the field.
    {
        Rect browse = where("Browse…");
        click_at(browse.x + 5, browse.y + 5);
        CHECK(browses == 1 && ui_snapshot_dialog_kind() == DIALOG_OPEN_ZIP);
        frames(3);
        ui_snapshot_dialog("/tmp/2440760.zip");
        frames(2);
        CHECK(ui_snapshot_dialog_kind() == 0 && package.ptr && !strcmp(package.ptr, "/tmp/2440760.zip"));
    }
    // A file dropped on the window.
    ui_snapshot_drop("/tmp/dropped.zip");
    frames(2);
    CHECK(!strcmp(package.ptr, "/tmp/dropped.zip"));
    buf_clear(&package);

    // The tooltip appears once the pointer has been on something for a while.
    hover("3 of 3 depots");
    CHECK(!ui_text_find("Show the depots", NULL));
    CHECK(ui_snapshot_requests()->cursor == CURSOR_POINTER);
    CHECK(ui_snapshot_requests()->repaint_ms > 0);
    ui_snapshot_advance(600);
    frames(2);
    CHECK(ui_text_find("Show the depots", NULL));
    png("tooltip");
    move_to(500, 400);
    CHECK(!ui_text_find("Show the depots", NULL));
    // A disabled thing still says why.
    hover("Disabled");
    ui_snapshot_advance(600);
    frames(2);
    CHECK(ui_text_find("Pause the download first", NULL));

    // The link opens the depots; the modal blocks what is under it.
    click("3 of 3 depots");
    CHECK(depots_open);
    frames(2);
    png("modal-depots");
    CHECK(ui_text_find("Depots", NULL) && ui_text_find("38 of 40 depots chosen", NULL));
    clicks = tile_clicks;
    {
        Rect middle = where("2440765");
        click_at(middle.x + 300, middle.y + 4);     // Over a tile or the list, but on the modal.
        CHECK(tile_clicks == clicks && language == 2 && downloads == 1);
    }
    // A box in it ticks and unticks.
    {
        Rect row = where("2440762");
        CHECK(depot_wanted[1] == 1);
        click_at(row.x - 26 + 9, row.y + 9);
        CHECK(depot_wanted[1] == 0);
        click_at(row.x - 26 + 9, row.y + 9);
        CHECK(depot_wanted[1] == 1);
    }
    // All / Chosen.
    click("Chosen");
    CHECK(list_all == 0);
    click("All");
    CHECK(list_all == 1);
    // The wheel scrolls the modal's rows, not the list under it.
    {
        Rect row = where("2440765");
        move_to(row.x + 200, row.y + 5);
        ui_snapshot_wheel(0, 63);
        frames(3);
        CHECK(where("2440765").y == row.y - 63);
        CHECK(!ui_text_find("German", NULL) || where("German").y > 0);
    }
    // Dragging its title moves it.
    {
        Rect t = where("Depots");
        move_to(t.x - 100, t.y + 8);
        press();
        move_to(t.x - 100 + 37, t.y + 8 + 21);
        release();
        frames(2);
        Rect moved = where("Depots");
        CHECK(fabs(moved.x - (t.x + 37)) <= 1 && fabs(moved.y - (t.y + 21)) <= 1);
        png("modal-moved");
        // Its close button closes it.
        Rect chosen = where("38 of 40 depots chosen");
        double right = chosen.x - 8 + (ui_in.w - 2 * 48);
        click_at(right - 16, moved.y + 8);
        CHECK(!depots_open);
        frames(2);
        CHECK(!ui_text_find("Depots", NULL));
    }

    // The log: its button opens it, and it starts at its end.
    {
        Rect d = where("Download");
        click_at(d.x - 60, d.y + 5);
        CHECK(log_open);
        frames(3);
        png("modal-log");
        CHECK(ui_text_find("Log", NULL) && ui_text_find("Export log…", NULL));
        int last = 0, first = 0;
        for (long i = 0; i < ui_text_count(); i++) {
            last |= strstr(ui_text_item(i)->text, "chunk 199 of") != NULL;
            first |= strstr(ui_text_item(i)->text, "chunk 0 of") != NULL;
        }
        CHECK(last && !first);
        // It scrolls sideways too.
        Rect e = where("Export log…");
        move_to(e.x + 300, e.y + 200);
        ui_snapshot_wheel(120, -160);
        frames(3);
        png("modal-log-scrolled");
        int line = 0;
        for (long i = 0; i < ui_text_count(); i++)
            if (strstr(ui_text_item(i)->text, "chunk 189 of")) { line = 1; CHECK(ui_text_item(i)->x < e.x); }
        CHECK(line);
        click("Export log…");
        CHECK(ui_snapshot_dialog_kind() == DIALOG_SAVE);
        ui_snapshot_dialog(NULL);
        frames(2);
        CHECK(ui_snapshot_dialog_kind() == 0);
        // Both modals at once: the later one is on top.
        depots_open = 1;
        frames(3);
        png("modals-both");
        depots_open = 0;
        log_open = 0;
        frames(2);
    }

    // The banner: a drag moves the window, a double click maximizes it.
    move_to(400, 20);
    press();
    CHECK(!ui_snapshot_requests()->move);
    ui_snapshot_pointer(420, 30);
    frames(1);
    CHECK(ui_snapshot_requests()->move == 1);
    frames(1);
    CHECK(!ui_snapshot_requests()->move);     // Once.
    release();
    move_to(400, 20);
    press(); ui_snapshot_button(0); frames(1);
    CHECK(!ui_snapshot_requests()->maximize);
    press(); ui_snapshot_button(0); frames(1);
    CHECK(ui_snapshot_requests()->maximize == 1);
    frames(2);
    CHECK(ui_in.maximized);
    png("maximized");
    // Its buttons.
    click_at(ui_in.w - 46 - 23, 26);
    CHECK(!ui_in.maximized);
    move_to(ui_in.w - 3 * 46 + 23, 26);
    press();
    ui_snapshot_button(0);
    frames(1);
    CHECK(ui_snapshot_requests()->minimize == 1);
    move_to(ui_in.w - 23, 26);
    png("close-hover");
    press();
    ui_snapshot_button(0);
    frames(1);
    CHECK(ui_snapshot_requests()->close == 1);
    frames(2);
    // The edges resize, and take the press from what is under them.
    move_to(2, 300);
    CHECK(ui_snapshot_requests()->cursor == CURSOR_N + 2);
    press();
    CHECK(ui_snapshot_requests()->resize == 2 + 1);
    release();
    move_to(ui_in.w - 3, ui_in.h - 3);
    CHECK(ui_snapshot_requests()->cursor == CURSOR_N + 7);
    downloads = 0;
    press();
    release();
    CHECK(downloads == 0);
    // The link asks for its page.
    hover("Build 26772776");
    press();
    ui_snapshot_button(0);
    frames(1);
    CHECK(ui_snapshot_requests()->url && !strcmp(ui_snapshot_requests()->url, "https://steamdb.info/app/2440760/patchnotes/"));
    frames(2);

    // The second screen.
    ui_snapshot_pointer_leave();
    CHECK(ui_snapshot_resize(640, 320) == 0);
    ui_snapshot_frames(extras, 3);
    {
        char path[512];
        snprintf(path, sizeof path, "%s/extras.png", out_dir);
        CHECK(ui_snapshot_png(path) == 0);
        Rect t = where("To begin, choose a package and an output folder");
        CHECK(fabs(t.x - (20 + (600 - t.w) / 2)) <= 1 && t.w < 600 && t.w > 300);   // Centred.
        CHECK(solid_view_w == 290 && solid_content[0] == 290 && solid_content[1] == 600);
        CHECK(frames_counted == 3);
        CHECK(ui_text_find("disabled twice", NULL) && ui_text_find("clip 640 x 320", NULL));
        ui_snapshot_key('s', MOD_CTRL);
        ui_snapshot_frame(extras);
        ui_snapshot_frame(extras);
        CHECK(key_hits == 1);
        // The solid bar: the wheel, then a press on its track beside the handle.
        ui_snapshot_pointer(100, 200);
        ui_snapshot_frames(extras, 2);
        ui_snapshot_wheel(0, 100);
        ui_snapshot_frames(extras, 2);
        CHECK(solid_first_y == 130 - 100);
        ui_snapshot_pointer(315, 275);
        ui_snapshot_frames(extras, 2);
        ui_snapshot_button(1);
        ui_snapshot_frames(extras, 2);
        ui_snapshot_button(0);
        ui_snapshot_frames(extras, 2);
        CHECK(solid_first_y == 130 - 450);
        CHECK(ui_text_find("solid row 29", NULL) && !ui_text_find("solid row 5", NULL));
        ui_snapshot_pointer(370, 259);
        ui_snapshot_frames(extras, 2);
        ui_snapshot_button(1); ui_snapshot_button(0);
        ui_snapshot_frames(extras, 2);
        CHECK(toggled == 1);
        snprintf(path, sizeof path, "%s/extras-scrolled.png", out_dir);
        CHECK(ui_snapshot_png(path) == 0);
        ui_snapshot_pointer_leave();
    }

    // A small window.
    ui_snapshot_pointer_leave();
    CHECK(ui_snapshot_resize(640, 420) == 0);
    frames(3);
    png("main-640x420");
    CHECK(ui_text_find("Trash Panda", NULL) && ui_text_find("Download", NULL));
    log_open = 1;
    frames(3);
    png("log-640x420");
    log_open = 0;
    depots_open = 1;
    frames(3);
    png("depots-640x420");
    depots_open = 0;
    frames(1);
    ui_snapshot_end();
    printf(failures ? "ui: %d FAILED\n" : "ui: ok\n", failures);
    return failures != 0;
}

// The colour of a pixel of the picture, 0xRRGGBBAA, read back through a PNG.
#include <cairo.h>
static uint32_t pixel(const char *name, int x, int y) {
    char path[512];
    snprintf(path, sizeof path, "%s/%s.png", out_dir, name ? name : "probe");
    static char probed[512];
    static cairo_surface_t *surface;
    if (name || !surface) {
        if (ui_snapshot_png(path)) return 0;
        if (surface) cairo_surface_destroy(surface);
        surface = cairo_image_surface_create_from_png(path);
        snprintf(probed, sizeof probed, "%s", path);
    }
    if (x < 0 || y < 0 || x >= cairo_image_surface_get_width(surface) || y >= cairo_image_surface_get_height(surface)) return 0;
    uint32_t argb = *(uint32_t *)(cairo_image_surface_get_data(surface) + y * cairo_image_surface_get_stride(surface) + 4 * x);
    return argb << 8 | argb >> 24;
}

static void *load(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    static unsigned char data[1 << 16];
    size_t n = fread(data, 1, sizeof data, f);
    fclose(f);
    return ui_image_load(data, n);
}

// ---------------------------------------------------------------------------
// With a real window (under GDK_BACKEND=broadway there need be no screen):
// hand GTK events of our own making, and see that they reach the frame.

#include <gtk/gtk.h>

static GtkWidget *the_window, *the_area;
static int script_step, script_failures;

static void send(GdkEvent *event, int keyboard) {
    GdkSeat *seat = gdk_display_get_default_seat(gdk_display_get_default());
    gdk_event_set_device(event, keyboard ? gdk_seat_get_keyboard(seat) : gdk_seat_get_pointer(seat));
    gtk_main_do_event(event);
    gdk_event_free(event);
}

static void send_motion(double x, double y) {
    GdkEvent *event = gdk_event_new(GDK_MOTION_NOTIFY);
    event->motion.window = g_object_ref(gtk_widget_get_window(the_area));
    event->motion.x = x; event->motion.y = y; event->motion.x_root = x; event->motion.y_root = y;
    send(event, 0);
}

static void send_button(double x, double y, int down) {
    GdkEvent *event = gdk_event_new(down ? GDK_BUTTON_PRESS : GDK_BUTTON_RELEASE);
    event->button.window = g_object_ref(gtk_widget_get_window(the_area));
    event->button.x = x; event->button.y = y; event->button.x_root = x; event->button.y_root = y;
    event->button.button = 1;
    send(event, 0);
}

static void send_scroll(double x, double y, double dy) {
    GdkEvent *event = gdk_event_new(GDK_SCROLL);
    event->scroll.window = g_object_ref(gtk_widget_get_window(the_area));
    event->scroll.x = x; event->scroll.y = y;
    event->scroll.direction = GDK_SCROLL_SMOOTH;
    event->scroll.delta_y = dy;
    send(event, 0);
}

static void send_key(guint keyval, guint state) {
    for (int down = 1; down >= 0; down--) {
        GdkEvent *event = gdk_event_new(down ? GDK_KEY_PRESS : GDK_KEY_RELEASE);
        event->key.window = g_object_ref(gtk_widget_get_window(the_window));
        event->key.keyval = keyval;
        event->key.state = state;
        send(event, 1);
    }
}

#define EXPECT(what) do { if (!(what)) { printf("gtk events: FAILED at step %d: %s\n", script_step, #what); script_failures++; } } while (0)

static double french_y;

// One step every 150 ms, so that the frames in between take the events in.
static gboolean script(gpointer data) {
    Rect r = {0};
    (void)data;
    if (!the_area) {
        GList *tops = gtk_window_list_toplevels();
        the_window = tops ? tops->data : NULL;
        g_list_free(tops);
        the_area = the_window ? gtk_bin_get_child(GTK_BIN(the_window)) : NULL;
        if (!the_area) { printf("gtk events: no window\n"); script_failures++; return G_SOURCE_REMOVE; }
    }
    switch (script_step++) {
    case 0:
        EXPECT(ui_in.w >= 640 && ui_in.h >= 420);
        EXPECT(ui_text_find("Download", &r));
        send_motion(r.x + r.w / 2, r.y + r.h / 2);
        break;
    case 1:
        EXPECT(ui_in.has_pointer);
        EXPECT(ui_text_find("Download", &r));
        send_button(r.x + r.w / 2, r.y + r.h / 2, 1);
        break;
    case 2:
        EXPECT(ui_text_find("Download", &r));
        send_button(r.x + r.w / 2, r.y + r.h / 2, 0);
        break;
    case 3:
        EXPECT(downloads == 1);
        EXPECT(ui_text_find("Search", &r));
        send_motion(r.x + 5, r.y + 5);
        break;
    case 4:
        EXPECT(ui_text_find("Search", &r));
        send_button(r.x + 5, r.y + 5, 1);
        send_button(r.x + 5, r.y + 5, 0);
        break;
    case 5:
        send_key(GDK_KEY_p, 0);
        send_key(GDK_KEY_o, 0);
        send_key(GDK_KEY_l, 0);
        break;
    case 6:
        EXPECT(search.len == 3 && !strcmp(search.ptr, "pol"));
        send_key(GDK_KEY_BackSpace, 0);
        break;
    case 7:
        EXPECT(search.len == 2 && !strcmp(search.ptr, "po"));
        send_key(GDK_KEY_a, GDK_CONTROL_MASK);
        send_key(GDK_KEY_x, GDK_CONTROL_MASK);
        break;
    case 8: {
        EXPECT(search.len == 0);
        char *text = ui_clipboard_get();
        EXPECT(text && !strcmp(text, "po"));
        free(text);
        send_key(GDK_KEY_Escape, 0);
        EXPECT(ui_text_find("French", &r));
        french_y = r.y;
        send_scroll(r.x + 100, r.y + 5, 1);
        break;
    }
    case 9:
        EXPECT(ui_text_find("French", &r) && r.y == french_y - 50);
        // A file dialog opens and is answered without stopping the frames.
        EXPECT(ui_dialog_open(DIALOG_FOLDER, "/tmp") == 1);
        EXPECT(ui_dialog_open(DIALOG_FOLDER, "/tmp") == 0);
        break;
    case 10: {
        Buf path = {0};
        EXPECT(ui_dialog_poll(&path) == 1);
        GList *tops = gtk_window_list_toplevels();
        int answered = 0;
        for (GList *top = tops; top; top = top->next)
            if (GTK_IS_FILE_CHOOSER_DIALOG(top->data)) { gtk_dialog_response(GTK_DIALOG(top->data), GTK_RESPONSE_CANCEL); answered = 1; }
        g_list_free(tops);
        EXPECT(answered);
        break;
    }
    case 11: {
        Buf path = {0};
        EXPECT(last_answer == 3 && ui_dialog_poll(&path) == 0);
        // The close button, as a click on it.
        send_motion(ui_in.w - 23, 26);
        break;
    }
    case 12:
        send_button(ui_in.w - 23, 26, 1);
        send_button(ui_in.w - 23, 26, 0);
        break;
    default:
        printf("gtk events: the close button did not close the window\n");
        script_failures++;
        gtk_main_quit();
        return G_SOURCE_REMOVE;
    }
    return G_SOURCE_CONTINUE;
}

int main(int argc, char **argv) {
    mark = load("assets/mark.png");
    if (!mark) printf("assets/mark.png not found: run from the repository's root\n");
    if (argc > 1 && !strcmp(argv[1], "--window")) {
        quit_after = argc > 2 ? atof(argv[2]) : 0;
        Err *err = ui_run(demo);
        if (err) { printf("could not open the window: %s\n", err->msg); return 1; }
        printf("window closed\n");
        return 0;
    }
    if (argc > 1 && !strcmp(argv[1], "--events")) {
        for (int i = 0; i < 40; i++) depot_wanted[i] = 1;
        g_timeout_add(150, script, NULL);
        quit_after = 1e9;                       // Keep the frames coming.
        Err *err = ui_run(demo);
        if (err) { printf("could not open the window: %s\n", err->msg); return 1; }
        printf(script_failures || script_step < 13 ? "gtk events: FAILED (%d, stopped at step %d)\n" : "gtk events: ok\n", script_failures, script_step);
        return script_failures || script_step < 13;
    }
    if (argc > 1) out_dir = argv[1];
    return run_checks();
}
