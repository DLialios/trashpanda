%ifndef UI_INC
%define UI_INC

%include "rt.inc"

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

UI_MAX_KEYS equ 32

struc UiInput
    .w:         resq 1
    .h:         resq 1
    .mx:        resq 1
    .my:        resq 1
    .dx:        resq 1
    .dy:        resq 1
    .wheel_x:   resq 1
    .wheel_y:   resq 1
    .time:      resq 1
    .dt:        resq 1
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

UI_HOVER        equ 0
UI_CLICK        equ 1
UI_DRAG         equ 2

UI_HOVERED      equ 1
UI_PRESSED      equ 2
UI_CLICKED      equ 4
UI_DOUBLE       equ 8
UI_DRAG_STARTED equ 16
UI_DRAGGING     equ 32
UI_PRESS_STARTED equ 64
UI_HOVER_DISABLED equ 128

UI_FONT_REGULAR equ 0
UI_FONT_BOLD    equ 1
UI_FONT_MONO    equ 2
UI_TEXT_WRAP    equ 0x100
UI_TEXT_TRUNCATE equ 0x200
UI_TEXT_CENTER  equ 0x400

struc Text
    .layout:    resq 1
    .w:         resq 1
    .h:         resq 1
    .ascent:    resq 1
    .ox:        resq 1
    .color:     resd 1
    .flags:     resd 1
    .text:      resq 1
endstruc

struc TextItem
    .text:      resq 1
    .x:         resq 1
    .y:         resq 1
    .w:         resq 1
    .h:         resq 1
endstruc

%define UI_SIZE_BODY    13.0
%define UI_SIZE_BUTTON  13.0
%define UI_SIZE_HEADING 18.0
%define UI_SIZE_MONO    12.0
%define UI_SIZE_SMALL   9.0
%define UI_ROW_MONO     16.0
%define UI_INTERACT_H   18.0
%define UI_SPACING_X    8.0
%define UI_SPACING_Y    3.0

UI_PANEL        equ 0x1b1b1bff
UI_EXTREME_BG   equ 0x0a0a0aff
UI_FAINT_BG     equ 0x202020ff
UI_TEXT         equ 0x8c8c8cff
UI_TEXT_WEAK    equ 0x8c8c8c99
UI_TEXT_STRONG  equ 0xffffffff
UI_HYPERLINK    equ 0x5aaaffff
UI_ERROR        equ 0xff0000ff
UI_WARN         equ 0xff8f00ff
UI_SELECTION_STROKE equ 0xc0deffff
UI_ACCENT_DEFAULT equ 0x005c80ff
UI_WINDOW_STROKE equ 0x3c3c3cff
UI_WHITE        equ 0xffffffff
UI_TRANSPARENT  equ 0x00000000

struc WidgetVisuals
    .bg_fill:       resd 1
    .weak_bg_fill:  resd 1
    .bg_stroke:     resd 1
    .fg_stroke:     resd 1
    .bg_stroke_w:   resq 1
    .fg_stroke_w:   resq 1
    .expansion:     resq 1
endstruc

struc ButtonStyle
    .font:      resd 1
    .text_color: resd 1
    .fill:      resd 1
    .flags:     resd 1
    .size:      resq 1
    .radius:    resq 1
    .min_w:     resq 1
    .min_h:     resq 1
endstruc

UI_BUTTON_ACCENT equ 1

UI_TE_CHANGED   equ 1
UI_TE_FOCUSED   equ 2
UI_TE_ENTER     equ 4
UI_TE_HOVERED   equ 8

UI_SCROLL_V     equ 1
UI_SCROLL_H     equ 2
UI_SCROLL_STICK equ 4
UI_SCROLL_SOLID equ 8

struc ScrollView
    .x:         resq 1
    .y:         resq 1
    .w:         resq 1
    .h:         resq 1
    .off_x:     resq 1
    .off_y:     resq 1
endstruc

%define UI_SCROLL_BAR   10.0

%define UI_MODAL_EXTRA_W 16.0
%define UI_MODAL_EXTRA_H 44.0

UI_EDGE_N       equ 0
UI_EDGE_S       equ 1
UI_EDGE_W       equ 2
UI_EDGE_E       equ 3
UI_EDGE_NW      equ 4
UI_EDGE_NE      equ 5
UI_EDGE_SW      equ 6
UI_EDGE_SE      equ 7

UI_CURSOR_DEFAULT   equ 0
UI_CURSOR_POINTER   equ 1
UI_CURSOR_TEXT      equ 2
UI_CURSOR_RESIZE    equ 3
UI_CURSOR_N         equ UI_CURSOR_RESIZE + UI_EDGE_N
UI_CURSOR_S         equ UI_CURSOR_RESIZE + UI_EDGE_S
UI_CURSOR_W         equ UI_CURSOR_RESIZE + UI_EDGE_W
UI_CURSOR_E         equ UI_CURSOR_RESIZE + UI_EDGE_E
UI_CURSOR_NW        equ UI_CURSOR_RESIZE + UI_EDGE_NW
UI_CURSOR_NE        equ UI_CURSOR_RESIZE + UI_EDGE_NE
UI_CURSOR_SW        equ UI_CURSOR_RESIZE + UI_EDGE_SW
UI_CURSOR_SE        equ UI_CURSOR_RESIZE + UI_EDGE_SE

UI_STROKE_INSIDE equ 0
UI_STROKE_MIDDLE equ 1

UI_DIALOG_OPEN_ZIP equ 1
UI_DIALOG_FOLDER   equ 2
UI_DIALOG_SAVE     equ 3
UI_DIALOG_NONE      equ 0
UI_DIALOG_WAITING   equ 1
UI_DIALOG_CHOSEN    equ 2
UI_DIALOG_CANCELLED equ 3

struc UiRequests
    .close:     resd 1
    .minimize:  resd 1
    .maximize:  resd 1
    .move:      resd 1
    .resize:    resd 1
    .cursor:    resd 1
    .repaint:   resd 1
    .repaint_ms: resd 1
    .url:       resq 1
endstruc

struc GradientStop
    .at:        resq 1
    .color:     resd 1
    .pad:       resd 1
endstruc

%ifndef UI_PART_CORE
extern ui_in
extern ui_vis_noninteractive
extern ui_vis_inactive
extern ui_vis_hovered
extern ui_vis_active

extern ui_id
extern ui_id_mix
extern ui_state
extern ui_interact
extern ui_block
extern ui_visuals
extern ui_pointer_in
extern ui_key_pressed

extern ui_clip_push
extern ui_clip_pop
extern ui_clip_get
extern ui_visible
extern ui_enable_push
extern ui_enable_pop
extern ui_enabled

extern ui_fmt
extern ui_alloc
extern ui_strdup

extern ui_set_accent
extern ui_accent
extern ui_color_lerp
extern ui_color_fade
extern ui_gradient_at

extern ui_request_repaint
extern ui_request_repaint_after
extern ui_close
extern ui_minimize
extern ui_set_maximized
extern ui_start_move
extern ui_start_resize
extern ui_set_cursor
extern ui_open_url
extern ui_text_count
extern ui_text_item
extern ui_text_find
%endif

%ifndef UI_PART_DRAW
extern ui_fill_rect
extern ui_stroke_rect
extern ui_fill_circle
extern ui_stroke_circle
extern ui_line
extern ui_fill_gradient
extern ui_image_load
extern ui_image_size
extern ui_image
extern ui_text
extern ui_text_draw
extern ui_label
%endif

%ifndef UI_PART_WIDGETS
extern ui_style_button
extern ui_style_big

extern ui_button
extern ui_button_size
extern ui_link
extern ui_checkbox
extern ui_selectable
extern ui_text_edit
extern ui_focus
extern ui_spinner
extern ui_tooltip
extern ui_scroll_begin
extern ui_scroll_end
extern ui_scroll_rows
extern ui_scroll_content
extern ui_modal_begin
extern ui_modal_end
%endif

%ifndef UI_PART_GTK
extern ui_run
extern ui_wake
extern ui_dialog_open
extern ui_dialog_poll
extern ui_clipboard_set
extern ui_clipboard_get
%endif

%ifndef UI_PART_SNAP
extern ui_snapshot_begin
extern ui_snapshot_end
extern ui_snapshot_resize
extern ui_snapshot_frame
extern ui_snapshot_frames
extern ui_snapshot_advance
extern ui_snapshot_pointer
extern ui_snapshot_pointer_leave
extern ui_snapshot_button
extern ui_snapshot_wheel
extern ui_snapshot_text
extern ui_snapshot_key
extern ui_snapshot_drop
extern ui_snapshot_window
extern ui_snapshot_dialog
extern ui_snapshot_dialog_kind
extern ui_snapshot_requests
extern ui_snapshot_png
%endif

%ifdef MODULE_UI

struc UiEnt
    .id:        resq 1
    .x0:        resq 1
    .y0:        resq 1
    .x1:        resq 1
    .y1:        resq 1
    .flags:     resd 1
    .pad:       resd 1
endstruc

UI_ENT_SCROLL_V equ 0x10
UI_ENT_SCROLL_H equ 0x20
UI_ENT_BLOCK    equ 0x40
UI_ENT_DISABLED equ 0x80

struc UiEdit
    .cursor:    resq 1
    .anchor:    resq 1
    .scroll:    resq 1
    .since:     resq 1
endstruc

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
    .cr:        resq 1
    .pctx:      resq 1
    .headless:  resd 1
    .in_frame:  resd 1
    .opacity:   resq 1
    .accent:    resd 1
    .disabled:  resd 1
    .hot_id:    resq 1
    .hot_flags: resd 1
    .dragged:   resd 1
    .hot_since: resq 1
    .active_id: resq 1
    .focus_id:  resq 1
    .wheel_id:  resq 1
    .click_id:  resq 1
    .last_click_id: resq 1
    .last_click_time: resq 1
    .press_x:   resq 1
    .press_y:   resq 1
    .prev_mx:   resq 1
    .prev_my:   resq 1
    .prev_time: resq 1
    .double:    resd 1
    .drag_started: resd 1
    .clip:      resb UiEnt_size
    .cur:       resb Buf_size
    .prev:      resb Buf_size
    .clips:     resb Buf_size
    .enables:   resb Buf_size
    .scrolls:   resb Buf_size
    .layouts:   resb Buf_size
    .items:     resb Buf_size
    .arena:     resb Arena_size
    .states:    resb Map_size
    .tip:       resq 1
    .req:       resb UiRequests_size
    .edit:      resb UiEdit_size
    .pending:   resb UiPending_size
    .time0:     resq 1
    .fake_ns:   resq 1
    .dialog:    resd 1
    .dialog_kind: resd 1
    .dialog_path: resq 1
    .clipboard: resq 1
    .frame_fn:  resq 1
endstruc

%ifndef UI_PART_CORE
extern ui_s
extern ui_frame_
extern ui_time_
extern ui_claim_
%endif
%ifndef UI_PART_DRAW
extern ui_draw_init_
extern ui_source_
extern ui_path_rect_
extern ui_frame_text_begin_
extern ui_frame_text_end_
%endif
%ifndef UI_PART_WIDGETS
extern ui_tooltip_draw_
%endif
%ifndef UI_PART_GTK
extern ui_gtk_requests_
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

%endif

%endif
