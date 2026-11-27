; ui.inc - the window toolkit: what egui, eframe and rfd are to the Rust
; program. GTK 3 opens the window and brings the events, cairo draws and
; pango sets the text; the rest is in ui.asm and ui_*.asm.
;
; HOW IT WORKS
;
; Immediate mode, as in egui. The program hands ui_run one procedure, the
; frame procedure, which takes no arguments and is called for every repaint
; of the window, on the window's thread. It reads what happened from the
; global `ui_in`, works out where everything goes with rectangles of its
; own, and calls the procedures below to draw and to ask what the pointer
; did to each thing. Nothing is kept between frames except what the caller
; keeps, and the little the toolkit keeps under ids: which scroll area is
; scrolled how far, where a modal was dragged to, where the caret is.
;
; COORDINATES
;
; Points, as doubles: x to the right and y down from the window's top left
; corner. A rectangle is a Rect in memory (x, y, width, height) passed by
; address. A single number (a radius, a font size, a position) is passed as
; a double in xmm0, xmm1, ... in the order listed; pointers and integers go
; in rdi, rsi, ... as usual, so `ccall` fills those and the caller loads the
; xmm registers before it:
;
;       fconst xmm0, 8.0                    ; the radius
;       ccall ui_fill_rect, &rbp+.rect, UI_PANEL
;
; Every procedure here may change every xmm register, so a double that has
; to outlive a call lives in memory. Results that are doubles come back in
; a structure, never in a register.
;
; COLOURS
;
; 0xRRGGBBAA, not premultiplied: 0xff0000ff is opaque red, 0xffffff80 white
; at half strength.
;
; IDS
;
; Anything that can be pointed at has an id: 64 bits, never 0, made with
; ui_id from a name and ui_id_mix to tell the rows of a list apart. An id
; has to be the same from frame to frame and name one thing per frame.
;
; WHAT IS ON TOP
;
; Whatever is drawn later is on top, for the eye and for the pointer alike:
; ui_interact, and every widget, lays claim to its rectangle (cut to the
; clip rectangle), and where claims overlap the latest wins. So draw a
; background that can be pressed (the banner) before the buttons on it, the
; modals after the window's own content, and the resize strips last of all.
; Which claim the pointer is over is worked out from the claims of the
; frame before, as egui does, so a thing answers the pointer one frame
; after it first appears; every event repaints, and a frame that took a
; press, a key or the wheel is followed by one more, so that is never seen.
; A modal claims all of itself, so nothing under it is hovered or pressed.
;
; A FRAME, IN OUTLINE
;
;       my_frame:
;           ... read ui_in.w and ui_in.h, lay out ...
;           ccall ui_fill_rect / ui_text / ui_text_draw ...     ; draw
;           ccall ui_button, id, &rect, "Browse…", 0            ; eax & UI_CLICKED
;           ccall ui_scroll_begin, id, &rect, UI_SCROLL_V, &view
;               ... draw rows at view.x, view.y + n * height ...
;           ccall ui_scroll_end                                 ; xmm0, xmm1: the content's size
;           ccall ui_modal_begin, id, "Log", &open, &body       ; if eax: draw in body, then
;           ccall ui_modal_end
;           ret
;
; The frame is clipped to the window, starts enabled, with the default
; pointer, and the window is already filled with UI_PANEL. Text made with
; ui_text, strings from ui_fmt and memory from ui_alloc live until the next
; frame begins.

%ifndef UI_INC
%define UI_INC

%include "rt.inc"

; fconst xmm, 1.5: load a constant double. Write the decimal point.
%macro fconst 2
    [section .rodata]
    align 8
%%c: dq %2
    __SECT__
    movsd %1, [%%c]
%endmacro

struc Rect
    .x:     resq 1
    .y:     resq 1
    .w:     resq 1
    .h:     resq 1
endstruc

; ---------------------------------------------------------------------------
; Input: the global `ui_in`, filled in before each frame.

UI_MAX_KEYS equ 32

struc UiInput
    .w:         resq 1              ; the window's size, doubles
    .h:         resq 1
    .mx:        resq 1              ; where the pointer is, if has_pointer
    .my:        resq 1
    .dx:        resq 1              ; how far it moved since the frame before
    .dy:        resq 1
    .wheel_x:   resq 1              ; how far to scroll, in points; down and right are positive
    .wheel_y:   resq 1
    .time:      resq 1              ; seconds since the window opened, a double
    .dt:        resq 1              ; seconds since the frame before
    .has_pointer: resd 1            ; the pointer is over the window
    .down:      resd 1              ; the primary button is held
    .pressed:   resd 1              ; it went down since the frame before
    .released:  resd 1              ; it came up since the frame before
    .focused:   resd 1              ; the window is in front
    .maximized: resd 1
    .fullscreen: resd 1
    .nkeys:     resd 1
    .keys:      resd 2 * UI_MAX_KEYS ; (UI_KEY_*, UI_MOD_*) of each key pressed; a key someone
                                    ;   took (ui_key_pressed, a text field) has its code set to 0
    .text:      resb Buf_size       ; the text typed, UTF-8
    .dropped:   resq 1              ; the path of a file dropped on the window, or 0; this frame only
endstruc

; Keys. A letter or digit pressed with Ctrl or Alt comes as its lower-case
; ASCII code ('a', 'c', 'v' ...); without them it comes as text instead.
UI_KEY_BACKSPACE equ 1
UI_KEY_DELETE   equ 2
UI_KEY_LEFT     equ 3
UI_KEY_RIGHT    equ 4
UI_KEY_HOME     equ 5
UI_KEY_END      equ 6
UI_KEY_ENTER    equ 7
UI_KEY_ESCAPE   equ 8
UI_KEY_TAB      equ 9
UI_KEY_UP       equ 10
UI_KEY_DOWN     equ 11
UI_KEY_PAGE_UP  equ 12
UI_KEY_PAGE_DOWN equ 13

UI_MOD_SHIFT    equ 1
UI_MOD_CTRL     equ 2
UI_MOD_ALT      equ 4

; ---------------------------------------------------------------------------
; Interaction

; What ui_interact watches a rectangle for. Any claim is hovered.
UI_HOVER        equ 0
UI_CLICK        equ 1
UI_DRAG         equ 2               ; UI_CLICK | UI_DRAG for both, as the banner

; What ui_interact and the widgets return, as bits of eax.
UI_HOVERED      equ 1               ; the pointer is on it, and on nothing over it
UI_PRESSED      equ 2               ; the button went down on it and is still held
UI_CLICKED      equ 4               ; pressed and released on it without moving far; once
UI_DOUBLE       equ 8               ; that, for the second time within 0.3 s (UI_CLICKED is set too)
UI_DRAG_STARTED equ 16              ; held on it, the pointer has now moved 6 points; once
UI_DRAGGING     equ 32              ; held on it and moved; ui_in.dx and .dy say how far this frame
UI_PRESS_STARTED equ 64             ; the button went down on it this frame
UI_HOVER_DISABLED equ 128           ; the pointer is on it, but it is disabled (the only bit then)

; ---------------------------------------------------------------------------
; Text

UI_FONT_REGULAR equ 0               ; Noto Sans
UI_FONT_BOLD    equ 1               ; Noto Sans SemiBold: headings and big numbers
UI_FONT_MONO    equ 2               ; the system's monospace font
; Added to the font:
UI_TEXT_WRAP    equ 0x100           ; break lines at the width given
UI_TEXT_TRUNCATE equ 0x200          ; one line, cut with "…" at the width given
UI_TEXT_CENTER  equ 0x400           ; centre each line in the width given (draw at the box's left)

; A laid-out text, as ui_text returns it. Its size is known before it is
; drawn, so it can be centred or right-aligned.
struc Text
    .layout:    resq 1
    .w:         resq 1              ; doubles
    .h:         resq 1
    .ascent:    resq 1              ; how far under its top the first line's baseline lies
    .ox:        resq 1              ; centred text: how far right of where it is drawn its first line starts
    .color:     resd 1
    .flags:     resd 1
    .text:      resq 1              ; a copy of the text
endstruc

; A text the last frame drew, for tests: ui_text_item, ui_text_find.
struc TextItem
    .text:      resq 1
    .x:         resq 1              ; doubles
    .y:         resq 1
    .w:         resq 1
    .h:         resq 1
endstruc

; Sizes of egui's text styles, for fconst.
%define UI_SIZE_BODY    13.0
%define UI_SIZE_BUTTON  13.0
%define UI_SIZE_HEADING 18.0
%define UI_SIZE_MONO    12.0
%define UI_SIZE_SMALL   9.0
; The height of a line of monospace text, and of the smallest thing to press.
%define UI_ROW_MONO     16.0
%define UI_INTERACT_H   18.0
; egui's spacing between items, across and down.
%define UI_SPACING_X    8.0
%define UI_SPACING_Y    3.0

; ---------------------------------------------------------------------------
; Colours: egui's dark theme.

UI_PANEL        equ 0x1b1b1bff      ; panel_fill and window_fill
UI_EXTREME_BG   equ 0x0a0a0aff      ; extreme_bg_color: text fields, the boxes of the log and depots
UI_FAINT_BG     equ 0x202020ff      ; faint_bg_color, as it looks on the panel
UI_TEXT         equ 0x8c8c8cff      ; text_color
UI_TEXT_WEAK    equ 0x8c8c8c99      ; weak_text_color
UI_TEXT_STRONG  equ 0xffffffff      ; strong_text_color
UI_HYPERLINK    equ 0x5aaaffff      ; hyperlink_color
UI_ERROR        equ 0xff0000ff      ; error_fg_color
UI_WARN         equ 0xff8f00ff      ; warn_fg_color
UI_SELECTION_STROKE equ 0xc0deffff  ; selection.stroke: text on a selection, a focused field's edge
UI_ACCENT_DEFAULT equ 0x005c80ff    ; selection.bg_fill, until ui_set_accent
UI_WINDOW_STROKE equ 0x3c3c3cff     ; the edge of a modal, of a tooltip, a separator line
UI_WHITE        equ 0xffffffff
UI_TRANSPARENT  equ 0x00000000

; How a widget looks in one state: egui's WidgetVisuals. ui_visuals picks
; the one for what ui_interact returned; the four are also there by name.
struc WidgetVisuals
    .bg_fill:       resd 1
    .weak_bg_fill:  resd 1          ; a button's fill
    .bg_stroke:     resd 1          ; the colour of its edge
    .fg_stroke:     resd 1          ; the colour of its text and drawings
    .bg_stroke_w:   resq 1          ; doubles; an edge 0 wide is not drawn
    .fg_stroke_w:   resq 1
    .expansion:     resq 1          ; how much bigger than its rectangle it is drawn
endstruc

; ---------------------------------------------------------------------------
; Widgets

; How ui_button draws: pass 0 for a plain one, ui_style_big for the large
; accent-coloured one, or one of your own.
struc ButtonStyle
    .font:      resd 1              ; UI_FONT_*
    .text_color: resd 1             ; 0: by the state
    .fill:      resd 1              ; 0: by the state
    .flags:     resd 1              ; UI_BUTTON_*
    .size:      resq 1              ; font size, a double
    .radius:    resq 1              ; corner radius
    .min_w:     resq 1              ; ui_button_size gives at least this
    .min_h:     resq 1
endstruc

UI_BUTTON_ACCENT equ 1              ; fill it with the accent colour

; What ui_text_edit returns, as bits of eax.
UI_TE_CHANGED   equ 1               ; the text was edited this frame
UI_TE_FOCUSED   equ 2               ; it has the keyboard
UI_TE_ENTER     equ 4               ; Enter was pressed in it (it then gives up the keyboard)
UI_TE_HOVERED   equ 8

; ui_scroll_begin's flags.
UI_SCROLL_V     equ 1               ; scrolls up and down
UI_SCROLL_H     equ 2               ; scrolls sideways
UI_SCROLL_STICK equ 4               ; stays at the bottom while it is there, as a log does
UI_SCROLL_SOLID equ 8               ; the bar has room of its own beside the content, rather
                                    ;   than floating over its edge when the pointer is near

; Where the content of a scroll area goes, as ui_scroll_begin fills it in.
struc ScrollView
    .x:         resq 1              ; where the content's top left corner is now: draw the
    .y:         resq 1              ;   content from here, as if nothing were cut off
    .w:         resq 1              ; the size of the part that shows (less a solid bar)
    .h:         resq 1
    .off_x:     resq 1              ; how far it is scrolled
    .off_y:     resq 1
endstruc

%define UI_SCROLL_BAR   10.0        ; the width a solid bar takes, with its gap

; A modal is this much larger than the inside size asked for: its frame
; and title bar.
%define UI_MODAL_EXTRA_W 16.0
%define UI_MODAL_EXTRA_H 44.0

; ui_set_cursor's pointers.
UI_CURSOR_DEFAULT   equ 0
UI_CURSOR_POINTER   equ 1           ; the hand, over a link
UI_CURSOR_TEXT      equ 2
UI_CURSOR_N         equ 3           ; resizing: the same order as UI_EDGE_* plus 3
UI_CURSOR_S         equ 4
UI_CURSOR_W         equ 5
UI_CURSOR_E         equ 6
UI_CURSOR_NW        equ 7
UI_CURSOR_NE        equ 8
UI_CURSOR_SW        equ 9
UI_CURSOR_SE        equ 10

; ui_start_resize's edges.
UI_EDGE_N       equ 0
UI_EDGE_S       equ 1
UI_EDGE_W       equ 2
UI_EDGE_E       equ 3
UI_EDGE_NW      equ 4
UI_EDGE_NE      equ 5
UI_EDGE_SW      equ 6
UI_EDGE_SE      equ 7

; ui_stroke_rect's kinds: where the line lies on the rectangle's edge.
UI_STROKE_INSIDE equ 0
UI_STROKE_MIDDLE equ 1

; File dialogs.
UI_DIALOG_OPEN_ZIP equ 1            ; choose a file; "Package" (*.zip) is offered as a filter
UI_DIALOG_FOLDER   equ 2            ; choose a folder; the text is where to start, or 0
UI_DIALOG_SAVE     equ 3            ; choose where to save; the text is the name suggested
; What ui_dialog_poll returns.
UI_DIALOG_NONE      equ 0           ; no dialog is open
UI_DIALOG_WAITING   equ 1           ; one is, and the user has not answered
UI_DIALOG_CHOSEN    equ 2           ; answered: the path was appended to the Buf. Once.
UI_DIALOG_CANCELLED equ 3           ; closed without an answer. Once.

; What the last frame asked of the window: ui_snapshot_requests, for tests.
struc UiRequests
    .close:     resd 1
    .minimize:  resd 1
    .maximize:  resd 1              ; 1: maximize, 2: put back
    .move:      resd 1
    .resize:    resd 1              ; UI_EDGE_* + 1
    .cursor:    resd 1              ; UI_CURSOR_*
    .repaint:   resd 1              ; ui_request_repaint was called, or the frame took a press, a key,
                                    ;   the wheel or a dropped file, which is always followed by another
    .repaint_ms: resd 1             ; the soonest ui_request_repaint_after, 0 if none
    .url:       resq 1              ; what ui_open_url was given, or 0
endstruc

; A stop of a gradient: how far across, from 0 to 1, and the colour there.
struc GradientStop
    .at:        resq 1              ; a double
    .color:     resd 1
    .pad:       resd 1
endstruc

; ---------------------------------------------------------------------------
; ui.asm - the frame, input, claims, clipping, colours

%ifndef UI_PART_CORE
extern ui_in                        ; the UiInput of this frame
extern ui_vis_noninteractive        ; WidgetVisuals: what cannot be pressed
extern ui_vis_inactive              ;   what can, at rest
extern ui_vis_hovered               ;   under the pointer
extern ui_vis_active                ;   being pressed

extern ui_id                        ; (name) -> id
extern ui_id_mix                    ; (id, number) -> another id: a row of a list, a part of a widget
extern ui_state                     ; (id, bytes) -> memory kept for that id from frame to frame,
                                    ;   all 0 the first time; always ask with the same size
extern ui_interact                  ; (id, &rect, UI_HOVER / UI_CLICK / UI_DRAG) -> eax: UI_* bits.
                                    ;   Claims the rectangle. In a disabled region it claims too,
                                    ;   and returns UI_HOVER_DISABLED or 0.
extern ui_block                     ; (id, &rect) claim a rectangle that takes the pointer and the
                                    ;   wheel from all under it, as a modal's own background does
extern ui_visuals                   ; (UI_* bits) -> rax: the WidgetVisuals for that state
extern ui_pointer_in                ; (&rect) -> eax: 1 if the pointer is in the rectangle and the clip
extern ui_key_pressed               ; (UI_KEY_* or letter, UI_MOD_*) -> eax: 1 if pressed this frame
                                    ;   with exactly those modifiers; takes the key, so once

extern ui_clip_push                 ; (&rect) draw and claim only inside it, and inside the clip before
extern ui_clip_pop                  ; ()
extern ui_clip_get                  ; (&rect) the clip rectangle now
extern ui_visible                   ; (&rect) -> eax: 1 if any of it is inside the clip
extern ui_enable_push               ; (enabled) from here, widgets are faded and take no presses if 0;
                                    ;   a region inside a disabled one stays disabled
extern ui_enable_pop                ; ()
extern ui_enabled                   ; () -> eax

extern ui_fmt                       ; (format, ...) -> rax: text formatted as buf_fmt does, until the next frame
extern ui_alloc                     ; (bytes) -> rax: memory until the next frame, not cleared
extern ui_strdup                    ; (text) -> rax: a copy until the next frame

extern ui_set_accent                ; (colour) the accent: selections, ticked things, the big button
extern ui_accent                    ; () -> eax
extern ui_color_lerp                ; (a, b; xmm0: t) -> eax: from a at 0 to b at 1, as lerp_to_gamma
extern ui_color_fade                ; (colour; xmm0: factor) -> eax: gamma_multiply, the alpha scaled
extern ui_gradient_at               ; (stops, count; xmm0: across) -> eax: the gradient's colour there

extern ui_request_repaint           ; () draw another frame straight after this one
extern ui_request_repaint_after     ; (milliseconds) draw another frame by then
extern ui_close                     ; () close the window; ui_run then returns
extern ui_minimize                  ; ()
extern ui_set_maximized             ; (on)
extern ui_start_move                ; () the window follows the pointer until the button is released;
                                    ;   call it while the button is held (UI_DRAG_STARTED)
extern ui_start_resize              ; (UI_EDGE_*) likewise, resizing from that edge (ui_in.pressed)
extern ui_set_cursor                ; (UI_CURSOR_*) the pointer's shape for this frame; the last call counts
extern ui_open_url                  ; (url) in the user's browser
extern ui_text_count                ; () -> how many texts the last frame drew
extern ui_text_item                 ; (index) -> rax: its TextItem, or 0
extern ui_text_find                 ; (text, &rect or 0) -> eax: 1 if the last frame drew exactly that
                                    ;   text, and then the rectangle of the first such is filled in
%endif

; ---------------------------------------------------------------------------
; ui_draw.asm - shapes, images and text

%ifndef UI_PART_DRAW
extern ui_fill_rect                 ; (&rect, colour; xmm0: corner radius)
extern ui_stroke_rect               ; (&rect, colour, UI_STROKE_*; xmm0: corner radius, xmm1: line width)
extern ui_fill_circle               ; (colour; xmm0: centre x, xmm1: centre y, xmm2: radius)
extern ui_stroke_circle             ; (colour; xmm0: centre x, xmm1: centre y, xmm2: radius, xmm3: line width)
extern ui_line                      ; (points, count, colour; xmm0: line width) points: x, y doubles each
extern ui_fill_gradient             ; (&rect, stops, count) colours running left to right
extern ui_image_load                ; (png bytes, length) -> rax: an image to keep, or 0 if it is no PNG
extern ui_image_size                ; (image, &size) its width and height in pixels, two doubles
extern ui_image                     ; (image, &rect) draw it scaled to the rectangle, smoothly
extern ui_text                      ; (text, UI_FONT_* + UI_TEXT_*, colour; xmm0: font size,
                                    ;   xmm1: the width for UI_TEXT_* or 0, xmm2: extra letter spacing)
                                    ;   -> rax: a Text, laid out but not drawn. Line breaks in the
                                    ;   text start new lines.
extern ui_text_draw                 ; (Text, colour or 0 for its own; xmm0: x, xmm1: y) its top left corner
extern ui_label                     ; (text, UI_FONT_* + UI_TEXT_*, colour; xmm0: x, xmm1: y,
                                    ;   xmm2: font size, xmm3: width or 0) -> rax: the Text, drawn
%endif

; ---------------------------------------------------------------------------
; ui_widgets.asm

%ifndef UI_PART_WIDGETS
extern ui_style_button              ; ButtonStyle: egui's plain button
extern ui_style_big                 ; ButtonStyle: 140 x 40 at least, bold 17, white on the accent

extern ui_button                    ; (id, &rect, text, style or 0) -> eax: UI_* bits. Text in the middle.
extern ui_button_size               ; (text, style or 0, &size) the size it wants: two doubles
extern ui_link                      ; (id, text, UI_FONT_*, &rect or 0; xmm0: x, xmm1: y, xmm2: font size)
                                    ;   -> eax: UI_* bits. Text in the hyperlink colour, underlined and
                                    ;   with the hand under the pointer; the rectangle it took is filled in.
extern ui_checkbox                  ; (id, &rect, &value) -> eax: UI_* bits. A box to tick, drawn in the
                                    ;   middle of the rectangle; a click turns the dword at value over.
extern ui_selectable                ; (id, &rect, text, selected) -> eax: UI_* bits. egui's
                                    ;   selectable_value: lit with the accent when selected.
extern ui_text_edit                 ; (id, &rect, text Buf, hint or 0; xmm0: font size, xmm1: margin
                                    ;   left and right) -> eax: UI_TE_* bits. One line, edited in the Buf.
extern ui_focus                     ; (id) give that text field the keyboard; 0 takes it from all
extern ui_spinner                   ; (&rect) a turning arc in the rectangle's middle; keeps repainting
extern ui_tooltip                   ; (id, text) show the text by the pointer once it has been on
                                    ;   that id's claim for half a second. Lines break at \n.
extern ui_scroll_begin              ; (id, &rect, UI_SCROLL_*, &ScrollView) a scroll area in the rectangle:
                                    ;   fills in the view, clips to it, and takes the wheel
extern ui_scroll_end                ; (xmm0: the content's width, xmm1: its height) draws the bars
extern ui_scroll_rows               ; (&ScrollView, rows; xmm0: the height of a row) -> rax: the first
                                    ;   row that shows, rdx: one past the last. Row n is at
                                    ;   view.y + n * height; the content is rows * height high.
extern ui_scroll_content            ; (id, &size) the content's size at the last ui_scroll_end: two
                                    ;   doubles, 0 before the first
extern ui_modal_begin               ; (id, title, &open or 0, &body rect; xmm0: the inside width,
                                    ;   xmm1: the inside height) -> eax: 1 if it shows, and then draw in
                                    ;   `body`, which is clipped to, and call ui_modal_end. The dword at
                                    ;   `open` hides it when 0, and its close button sets that. It opens
                                    ;   in the middle of the window and is dragged by its title.
extern ui_modal_end                 ; ()
%endif

; ---------------------------------------------------------------------------
; ui_gtk.asm - the window

%ifndef UI_PART_GTK
extern ui_run                       ; (frame procedure) -> Err if no window could be opened, else 0
                                    ;   once the window has closed
extern ui_wake                      ; () repaint soon; the one procedure here for other threads
extern ui_dialog_open               ; (UI_DIALOG_*, text or 0) -> eax: 1 if it opened, 0 if one is open already
extern ui_dialog_poll               ; (path Buf) -> eax: UI_DIALOG_NONE / WAITING / CHOSEN / CANCELLED
extern ui_clipboard_set             ; (text)
extern ui_clipboard_get             ; () -> rax: the clipboard's text, to free(), or 0
%endif

; ---------------------------------------------------------------------------
; ui_snap.asm - frames without a window, for tests. Nothing here needs GTK
; or a screen; the frame procedure and everything it calls run as they do
; in the window. Time stands still but for ui_snapshot_frame's 16 ms a
; frame and ui_snapshot_advance.

%ifndef UI_PART_SNAP
extern ui_snapshot_begin            ; (width, height) -> eax: 0, or -1 if cairo could not make the picture
extern ui_snapshot_end              ; ()
extern ui_snapshot_resize           ; (width, height)
extern ui_snapshot_frame            ; (frame procedure) run one frame
extern ui_snapshot_frames           ; (frame procedure, count) run several
extern ui_snapshot_advance          ; (milliseconds) let time pass before the next frame
extern ui_snapshot_pointer          ; (xmm0: x, xmm1: y) move the pointer there
extern ui_snapshot_pointer_leave    ; () the pointer leaves the window
extern ui_snapshot_button           ; (down) press or release the primary button
extern ui_snapshot_wheel            ; (xmm0: x, xmm1: y) scroll by that many points
extern ui_snapshot_text             ; (text) type it
extern ui_snapshot_key              ; (UI_KEY_* or letter, UI_MOD_*) press a key
extern ui_snapshot_drop             ; (path) drop a file on the window
extern ui_snapshot_window           ; (focused, maximized) the window's state
extern ui_snapshot_dialog           ; (path or 0) answer the open file dialog, or cancel it
extern ui_snapshot_dialog_kind      ; () -> eax: the UI_DIALOG_* that is open, 0 if none
extern ui_snapshot_requests         ; () -> rax: the UiRequests of the last frame
extern ui_snapshot_png              ; (path) -> eax: 0 if the picture of the last frame was written
%endif

; ---------------------------------------------------------------------------
; Between the toolkit's own files.

%ifdef MODULE_UI

; A claim on a rectangle.
struc UiEnt
    .id:        resq 1
    .x0:        resq 1
    .y0:        resq 1
    .x1:        resq 1
    .y1:        resq 1
    .flags:     resd 1              ; UI_CLICK, UI_DRAG and UI_ENT_*
    .pad:       resd 1
endstruc

UI_ENT_SCROLL_V equ 0x10            ; a scroll area with somewhere to go, up or down
UI_ENT_SCROLL_H equ 0x20
UI_ENT_BLOCK    equ 0x40            ; the wheel goes to nothing under it
UI_ENT_DISABLED equ 0x80

; The text field that has the keyboard.
struc UiEdit
    .cursor:    resq 1              ; byte offsets into the text
    .anchor:    resq 1              ; where the selection began; the cursor if there is none
    .scroll:    resq 1              ; a double: how far the text is moved left
    .since:     resq 1              ; a double: when the caret last moved, to blink from
endstruc

; What happened since the last frame.
struc UiPending
    .w:         resq 1
    .h:         resq 1
    .mx:        resq 1
    .my:        resq 1
    .wheel_x:   resq 1
    .wheel_y:   resq 1
    .has_pointer: resd 1
    .down:      resd 1
    .pressed:   resd 1
    .released:  resd 1
    .focused:   resd 1
    .maximized: resd 1
    .fullscreen: resd 1
    .nkeys:     resd 1
    .keys:      resd 2 * UI_MAX_KEYS
    .text:      resb Buf_size
    .dropped:   resq 1
endstruc

struc UiState
    .cr:        resq 1              ; cairo's context for this frame
    .pctx:      resq 1              ; pango's
    .headless:  resd 1              ; no window: ui_snap.asm drives the frames
    .in_frame:  resd 1
    .opacity:   resq 1              ; a double: 1, or less in a disabled region
    .accent:    resd 1
    .disabled:  resd 1
    .hot_id:    resq 1              ; the claim the pointer is on
    .hot_flags: resd 1
    .dragged:   resd 1              ; the pointer has moved 6 points since the press
    .hot_since: resq 1              ; a double: when the pointer came to rest on it
    .active_id: resq 1              ; the claim the button went down on
    .focus_id:  resq 1              ; the text field with the keyboard
    .wheel_id:  resq 1              ; the scroll area the wheel goes to this frame
    .click_id:  resq 1              ; the claim clicked this frame
    .last_click_id: resq 1
    .last_click_time: resq 1
    .press_x:   resq 1
    .press_y:   resq 1
    .prev_mx:   resq 1
    .prev_my:   resq 1
    .prev_time: resq 1
    .double:    resd 1
    .drag_started: resd 1
    .clip:      resb UiEnt_size     ; only x0 to y1 are used
    .cur:       resb Buf_size       ; this frame's claims
    .prev:      resb Buf_size       ; the last frame's
    .clips:     resb Buf_size       ; the clip rectangles around the one in use
    .enables:   resb Buf_size       ; (disabled, opacity) around the ones in use
    .scrolls:   resb Buf_size       ; the scroll areas begun and not ended
    .layouts:   resb Buf_size       ; pango layouts to let go of
    .items:     resb Buf_size       ; TextItem of each text drawn
    .arena:     resb Arena_size
    .states:    resb Map_size
    .tip:       resq 1              ; the tooltip to draw at the end of the frame
    .req:       resb UiRequests_size
    .edit:      resb UiEdit_size
    .pending:   resb UiPending_size
    .time0:     resq 1              ; now_ns() when the first frame began
    .fake_ns:   resq 1              ; headless: the time
    .dialog:    resd 1              ; UI_DIALOG_NONE / WAITING / CHOSEN / CANCELLED
    .dialog_kind: resd 1
    .dialog_path: resq 1            ; malloc'd
    .clipboard: resq 1              ; headless: malloc'd
    .frame_fn:  resq 1
endstruc

%ifndef UI_PART_CORE
extern ui_s                         ; the UiState
extern ui_frame_                    ; (cairo context, frame procedure) run one frame
extern ui_time_                     ; () -> xmm0: seconds since the first frame
extern ui_claim_                    ; (id, &rect, flags) -> eax: 1 if any of it is inside the clip
%endif
%ifndef UI_PART_DRAW
extern ui_draw_init_                ; () once: the fonts
extern ui_source_                   ; (colour) what cairo draws with next
extern ui_path_rect_                ; (xmm0-3: x, y, w, h; xmm4: corner radius) a path for cairo
extern ui_frame_text_begin_         ; () pango's context for this frame
extern ui_frame_text_end_           ; () let go of it and of the frame's layouts
%endif
%ifndef UI_PART_WIDGETS
extern ui_tooltip_draw_             ; () at the end of the frame
%endif
%ifndef UI_PART_GTK
extern ui_gtk_requests_             ; () do what the frame asked of the window
%endif

cextern cairo_save, cairo_restore, cairo_rectangle, cairo_clip, cairo_fill, cairo_stroke
cextern cairo_set_source_rgba, cairo_set_line_width, cairo_move_to, cairo_line_to, cairo_arc
cextern cairo_new_path, cairo_new_sub_path, cairo_close_path, cairo_set_line_cap, cairo_set_line_join
cextern cairo_translate, cairo_scale, cairo_set_source_surface, cairo_get_source, cairo_pattern_set_filter
cextern cairo_paint_with_alpha, cairo_paint, cairo_pattern_create_linear, cairo_pattern_add_color_stop_rgba
cextern cairo_set_source, cairo_pattern_destroy, cairo_image_surface_create_from_png_stream
cextern cairo_surface_status, cairo_image_surface_get_width, cairo_image_surface_get_height
cextern cairo_image_surface_create, cairo_create, cairo_destroy, cairo_surface_destroy
cextern cairo_surface_write_to_png, cairo_surface_flush, cairo_set_operator
cextern pango_cairo_create_context, pango_layout_new, pango_layout_set_text, pango_layout_set_width
cextern pango_layout_set_wrap, pango_layout_set_ellipsize, pango_layout_set_alignment
cextern pango_layout_set_font_description, pango_layout_get_size, pango_layout_get_baseline
cextern pango_layout_set_attributes, pango_layout_index_to_pos, pango_layout_xy_to_index
cextern pango_font_description_new, pango_font_description_set_family, pango_font_description_set_weight
cextern pango_font_description_set_absolute_size, pango_font_description_free
cextern pango_attr_list_new, pango_attr_list_insert, pango_attr_list_unref, pango_attr_letter_spacing_new
cextern pango_cairo_show_layout, pango_cairo_context_set_resolution
cextern g_object_unref, g_free
cextern FcConfigAppFontAddFile, memfd_create

; crcall function, a, b, ...: call a cairo function with this frame's
; context and up to six doubles, each a memory operand.
%macro crcall 1-7
    %define %%fn %1
    %assign %%i 0
    %rep %0 - 1
        %rotate 1
        movsd xmm%[%%i], %1
        %assign %%i %%i + 1
    %endrep
    mov rdi, [ui_s+UiState.cr]
    call %%fn wrt ..plt
%endmacro

%endif  ; MODULE_UI

%endif
