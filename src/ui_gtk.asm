; ui_gtk.asm - the window itself, through GTK 3: one undecorated window
; with one drawing area. GTK brings the events, which are noted for the
; next frame; drawing the area runs the frame; and what the frame asked of
; the window is done once it is drawn. File dialogs and the clipboard are
; here too, with stand-ins for when there is no window (ui_snap.asm).
; Nothing here is particular to X11 or Wayland.

%define MODULE_UI
%define UI_PART_GTK
%include "ui.inc"

cextern gtk_init_check, gtk_main, gtk_main_quit, gtk_settings_get_default, g_object_set
cextern gtk_window_new, gtk_window_set_title, gtk_window_set_default_size, gtk_window_set_decorated
cextern gtk_window_set_icon, gtk_window_close, gtk_window_iconify, gtk_window_maximize
cextern gtk_window_unmaximize, gtk_window_begin_move_drag, gtk_window_begin_resize_drag
cextern gtk_window_is_active, gtk_drawing_area_new, gtk_container_add, gtk_widget_add_events
cextern gtk_widget_set_can_focus, gtk_widget_grab_focus, gtk_widget_show_all, gtk_widget_queue_draw
cextern gtk_widget_set_size_request, gtk_widget_get_allocated_width, gtk_widget_get_allocated_height
cextern gtk_widget_get_window, gtk_widget_get_display, gtk_show_uri_on_window
cextern g_signal_connect_data, g_timeout_add, g_source_remove, g_idle_add, g_strfreev
cextern g_filename_from_uri
cextern gdk_event_get_coords, gdk_event_get_root_coords, gdk_event_get_button, gdk_event_get_time
cextern gdk_event_get_scroll_deltas, gdk_event_get_scroll_direction, gdk_event_get_keyval
cextern gdk_event_get_state, gdk_window_get_state, gdk_window_set_cursor, gdk_cursor_new_from_name
cextern gdk_pixbuf_loader_new, gdk_pixbuf_loader_write, gdk_pixbuf_loader_close
cextern gdk_pixbuf_loader_get_pixbuf
cextern gtk_im_multicontext_new, gtk_im_context_set_client_window, gtk_im_context_filter_keypress
cextern gtk_im_context_focus_in, gtk_im_context_focus_out
cextern gtk_drag_dest_set, gtk_drag_dest_add_uri_targets, gtk_selection_data_get_uris
cextern gtk_file_chooser_native_new, gtk_file_filter_new, gtk_file_filter_set_name
cextern gtk_file_filter_add_pattern, gtk_file_chooser_add_filter, gtk_file_chooser_set_current_folder
cextern gtk_file_chooser_set_current_name, gtk_file_chooser_set_do_overwrite_confirmation
cextern gtk_file_chooser_get_filename, gtk_native_dialog_show, gtk_native_dialog_destroy
cextern gtk_clipboard_get, gtk_clipboard_set_text, gtk_clipboard_wait_for_text

WINDOW_W    equ 1000
WINDOW_H    equ 700
WINDOW_MIN_W equ 640
WINDOW_MIN_H equ 420

; The events the drawing area wants: the pointer moving, pressing, leaving
; and scrolling, keys, and the keyboard coming and going.
AREA_EVENTS equ (1 << 2) | (1 << 8) | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 12) | (1 << 13) | (1 << 14) | (1 << 21) | (1 << 23)

GDK_BUTTON_PRESS    equ 4
STATE_MAXIMIZED     equ 1 << 2
STATE_FULLSCREEN    equ 1 << 4
GDK_SHIFT           equ 1 << 0
GDK_CONTROL         equ 1 << 2
GDK_ALT             equ 1 << 3
RESPONSE_ACCEPT     equ -3
CLIPBOARD_ATOM      equ 69          ; GDK_SELECTION_CLIPBOARD

section .rodata
icon_png:
    incbin "assets/icon.png"
icon_png_end:

    align 8
f_wheel:    dq 50.0                 ; points to scroll for one notch of a wheel

; GDK's keys, and the toolkit's for each.
keymap:
    dd 0xff08, UI_KEY_BACKSPACE
    dd 0xffff, UI_KEY_DELETE
    dd 0xff9f, UI_KEY_DELETE        ; on the number pad
    dd 0xff51, UI_KEY_LEFT
    dd 0xff53, UI_KEY_RIGHT
    dd 0xff50, UI_KEY_HOME
    dd 0xff57, UI_KEY_END
    dd 0xff0d, UI_KEY_ENTER
    dd 0xff8d, UI_KEY_ENTER
    dd 0xff1b, UI_KEY_ESCAPE
    dd 0xff09, UI_KEY_TAB
    dd 0xfe20, UI_KEY_TAB           ; with Shift
    dd 0xff52, UI_KEY_UP
    dd 0xff54, UI_KEY_DOWN
    dd 0xff55, UI_KEY_PAGE_UP
    dd 0xff56, UI_KEY_PAGE_DOWN
    dd 0, 0

; GdkWindowEdge for each UI_EDGE_*.
edges:      db 1, 6, 3, 4, 0, 2, 5, 7

; The CSS name of each UI_CURSOR_*, each 12 bytes.
cursors:
    db "default", 0, 0, 0, 0, 0
    db "pointer", 0, 0, 0, 0, 0
    db "text", 0, 0, 0, 0, 0, 0, 0, 0
    db "n-resize", 0, 0, 0, 0
    db "s-resize", 0, 0, 0, 0
    db "w-resize", 0, 0, 0, 0
    db "e-resize", 0, 0, 0, 0
    db "nw-resize", 0, 0, 0
    db "ne-resize", 0, 0, 0
    db "sw-resize", 0, 0, 0
    db "se-resize", 0, 0, 0

section .bss
    align 8
window:         resq 1
area:           resq 1
im:             resq 1
dialog_native:  resq 1
root_x:         resq 1              ; where the pointer last was on the screen, doubles
root_y:         resq 1
event_time:     resd 1              ; and when the button last went down
timer:          resd 1              ; the timeout that will repaint, 0 if none
cursor_now:     resd 1              ; the UI_CURSOR_* the window shows

section .text

; connect object, "signal", handler
%macro connect 3
    ccall g_signal_connect_data, %1, %2, &%3, 0, 0, 0
%endmacro

; ui_run(frame procedure) -> Err if there is no screen to open a window on,
; otherwise 0 once the window has closed.
proc ui_run
    frame rbx
    mov [ui_s+UiState.frame_fn], rdi
    mov dword [ui_s+UiState.headless], 0
    ; The fonts, before GTK asks pango for any.
    call ui_draw_init_
    ccall gtk_init_check, 0, 0
    test eax, eax
    jnz .screen
    ccall err_make, 0, "there is no display to open it on"
    done
.screen:
    call gtk_settings_get_default wrt ..plt
    test rax, rax
    jz .window
    vcall g_object_set, rax, "gtk-application-prefer-dark-theme", 1, 0
.window:
    ccall gtk_window_new, 0
    mov [window], rax
    ccall gtk_window_set_title, [window], "Trash Panda"
    ccall gtk_window_set_default_size, [window], WINDOW_W, WINDOW_H
    ; No frame from the system: the program draws its own title bar.
    ccall gtk_window_set_decorated, [window], 0
    ; The icon.
    call gdk_pixbuf_loader_new wrt ..plt
    mov rbx, rax
    ccall gdk_pixbuf_loader_write, rbx, &icon_png, icon_png_end - icon_png, 0
    ccall gdk_pixbuf_loader_close, rbx, 0
    ccall gdk_pixbuf_loader_get_pixbuf, rbx
    test rax, rax
    jz .no_icon
    ccall gtk_window_set_icon, [window], rax
.no_icon:
    ccall g_object_unref, rbx

    call gtk_drawing_area_new wrt ..plt
    mov [area], rax
    ccall gtk_widget_set_size_request, [area], WINDOW_MIN_W, WINDOW_MIN_H
    ccall gtk_container_add, [window], [area]
    ccall gtk_widget_add_events, [area], AREA_EVENTS
    ccall gtk_widget_set_can_focus, [area], 1
    call gtk_im_multicontext_new wrt ..plt
    mov [im], rax

    connect [area], "draw", ui_on_draw
    connect [area], "realize", ui_on_realize
    connect [area], "motion-notify-event", ui_on_motion
    connect [area], "leave-notify-event", ui_on_leave
    connect [area], "button-press-event", ui_on_press
    connect [area], "button-release-event", ui_on_release
    connect [area], "scroll-event", ui_on_scroll
    connect [area], "focus-in-event", ui_on_focus_in
    connect [area], "focus-out-event", ui_on_focus_out
    connect [area], "drag-data-received", ui_on_drop
    connect [window], "key-press-event", ui_on_key
    connect [window], "key-release-event", ui_on_key_release
    connect [window], "window-state-event", ui_on_state
    connect [window], "destroy", ui_on_destroy
    connect [im], "commit", ui_on_commit
    ; Files can be dropped on it. Only ever a copy: a move would have the
    ; file manager delete the file it gave.
    ccall gtk_drag_dest_set, [area], 7, 0, 0, 2
    ccall gtk_drag_dest_add_uri_targets, [area]

    ccall gtk_widget_show_all, [window]
    ccall gtk_widget_grab_focus, [area]
    call gtk_main wrt ..plt
    xor eax, eax
    mov [window], rax
    mov [area], rax
    done
endproc

; Draw the window again soon.
proc ui_queue_draw_
    frame
    mov rdi, [area]
    test rdi, rdi
    jz .end
    call gtk_widget_queue_draw wrt ..plt
.end:
    done
endproc

; ui_wake(): repaint soon. Any thread may call it.
proc ui_wake
    frame
    cmp dword [ui_s+UiState.headless], 0
    jne .end
    ccall g_idle_add, &ui_on_timer.idle, 0
.end:
    done
endproc

; ---------------------------------------------------------------------------
; What GTK tells the window

; The area is to be drawn: this is where a frame runs.
proc ui_on_draw
    frame rbx, r12
    mov rbx, rsi
    ccall gtk_widget_get_allocated_width, [area]
    cvtsi2sd xmm0, eax
    movsd [ui_s+UiState.pending+UiPending.w], xmm0
    ccall gtk_widget_get_allocated_height, [area]
    cvtsi2sd xmm0, eax
    movsd [ui_s+UiState.pending+UiPending.h], xmm0
    ccall gtk_widget_get_window, [window]
    xor r12d, r12d
    test rax, rax
    jz .state
    ccall gdk_window_get_state, rax
    mov r12d, eax
.state:
    xor eax, eax
    test r12d, STATE_MAXIMIZED
    setnz al
    mov [ui_s+UiState.pending+UiPending.maximized], eax
    xor eax, eax
    test r12d, STATE_FULLSCREEN
    setnz al
    mov [ui_s+UiState.pending+UiPending.fullscreen], eax
    ccall gtk_window_is_active, [window]
    mov [ui_s+UiState.pending+UiPending.focused], eax
    ccall ui_frame_, rbx, [ui_s+UiState.frame_fn]
    call ui_gtk_requests_
    mov eax, 1
    done
endproc

proc ui_on_realize
    frame
    ccall gtk_widget_get_window, [area]
    ccall gtk_im_context_set_client_window, [im], rax
    done
endproc

; Note where the pointer is, in the window and on the screen.
proc ui_note_pointer_
    lvar .x
    lvar .y
    frame rbx
    mov rbx, rdi
    ccall gdk_event_get_coords, rbx, &rbp+.x, &rbp+.y
    test eax, eax
    jz .root
    mov rax, [rbp+.x]
    mov [ui_s+UiState.pending+UiPending.mx], rax
    mov rax, [rbp+.y]
    mov [ui_s+UiState.pending+UiPending.my], rax
    mov dword [ui_s+UiState.pending+UiPending.has_pointer], 1
.root:
    ccall gdk_event_get_root_coords, rbx, &root_x, &root_y
    done
endproc

proc ui_on_motion
    frame
    mov rdi, rsi
    call ui_note_pointer_
    call ui_queue_draw_
    mov eax, 1
    done
endproc

proc ui_on_leave
    frame
    mov dword [ui_s+UiState.pending+UiPending.has_pointer], 0
    call ui_queue_draw_
    xor eax, eax
    done
endproc

proc ui_on_press
    lvar .button
    frame rbx
    mov rbx, rsi
    ; GTK sends a double click as a third press of its own; the toolkit
    ; counts clicks itself.
    cmp dword [rbx], GDK_BUTTON_PRESS
    jne .taken
    mov qword [rbp+.button], 0
    ccall gdk_event_get_button, rbx, &rbp+.button
    cmp dword [rbp+.button], 1
    jne .other
    ccall ui_note_pointer_, rbx
    ccall gdk_event_get_time, rbx
    mov [event_time], eax
    mov dword [ui_s+UiState.pending+UiPending.down], 1
    mov dword [ui_s+UiState.pending+UiPending.pressed], 1
    ccall gtk_widget_grab_focus, [area]
    call ui_queue_draw_
.taken:
    mov eax, 1
    done
.other:
    xor eax, eax
    done
endproc

proc ui_on_release
    lvar .button
    frame rbx
    mov rbx, rsi
    mov qword [rbp+.button], 0
    ccall gdk_event_get_button, rbx, &rbp+.button
    cmp dword [rbp+.button], 1
    jne .other
    ccall ui_note_pointer_, rbx
    mov dword [ui_s+UiState.pending+UiPending.down], 0
    mov dword [ui_s+UiState.pending+UiPending.released], 1
    call ui_queue_draw_
    mov eax, 1
    done
.other:
    xor eax, eax
    done
endproc

; The wheel, or two fingers on a touchpad.
proc ui_on_scroll
    lvar .dx
    lvar .dy
    lvar .way
    frame rbx
    mov rbx, rsi
    ccall ui_note_pointer_, rbx
    ccall gdk_event_get_scroll_deltas, rbx, &rbp+.dx, &rbp+.dy
    test eax, eax
    jnz .add
    ; A wheel with notches says only which way.
    pxor xmm0, xmm0
    movsd [rbp+.dx], xmm0
    movsd [rbp+.dy], xmm0
    mov qword [rbp+.way], 0
    ccall gdk_event_get_scroll_direction, rbx, &rbp+.way
    test eax, eax
    jz .end
    mov eax, [rbp+.way]
    mov rcx, __float64__(1.0)
    mov rdx, __float64__(-1.0)
    cmp eax, 0
    je .up
    cmp eax, 1
    je .down
    cmp eax, 2
    je .left
    cmp eax, 3
    jne .end
    mov [rbp+.dx], rcx
    jmp .add
.left:
    mov [rbp+.dx], rdx
    jmp .add
.up:
    mov [rbp+.dy], rdx
    jmp .add
.down:
    mov [rbp+.dy], rcx
.add:
    movsd xmm0, [rbp+.dx]
    mulsd xmm0, [f_wheel]
    addsd xmm0, [ui_s+UiState.pending+UiPending.wheel_x]
    movsd [ui_s+UiState.pending+UiPending.wheel_x], xmm0
    movsd xmm0, [rbp+.dy]
    mulsd xmm0, [f_wheel]
    addsd xmm0, [ui_s+UiState.pending+UiPending.wheel_y]
    movsd [ui_s+UiState.pending+UiPending.wheel_y], xmm0
    call ui_queue_draw_
.end:
    mov eax, 1
    done
endproc

; A key went down. What it types comes through the input method, as
; ui_on_commit; the keys that do something else are noted here.
proc ui_on_key
    lvar .key
    lvar .state
    frame rbx, r12, r13
    mov rbx, rsi
    ccall gtk_im_context_filter_keypress, [im], rbx
    test eax, eax
    jnz .taken
    mov qword [rbp+.key], 0
    mov qword [rbp+.state], 0
    ccall gdk_event_get_keyval, rbx, &rbp+.key
    ccall gdk_event_get_state, rbx, &rbp+.state
    mov eax, [rbp+.state]
    xor r12d, r12d
    test eax, GDK_SHIFT
    jz .ctrl
    or r12d, UI_MOD_SHIFT
.ctrl:
    test eax, GDK_CONTROL
    jz .alt
    or r12d, UI_MOD_CTRL
.alt:
    test eax, GDK_ALT
    jz .which
    or r12d, UI_MOD_ALT
.which:
    mov eax, [rbp+.key]
    lea rcx, [keymap]
.look:
    mov edx, [rcx]
    test edx, edx
    jz .letter
    cmp edx, eax
    je .mapped
    add rcx, 8
    jmp .look
.mapped:
    mov r13d, [rcx+4]
    jmp .note
.letter:
    ; A letter or digit counts as a key only with Ctrl or Alt.
    test r12d, UI_MOD_CTRL | UI_MOD_ALT
    jz .not_ours
    lea ecx, [rax-'0']
    cmp ecx, 9
    jbe .plain
    or eax, 0x20
    lea ecx, [rax-'a']
    cmp ecx, 25
    ja .not_ours
.plain:
    mov r13d, eax
.note:
    mov eax, [ui_s+UiState.pending+UiPending.nkeys]
    cmp eax, UI_MAX_KEYS
    jae .taken
    lea rcx, [ui_s+UiState.pending+UiPending.keys]
    mov [rcx+rax*8], r13d
    mov [rcx+rax*8+4], r12d
    inc eax
    mov [ui_s+UiState.pending+UiPending.nkeys], eax
    call ui_queue_draw_
.taken:
    mov eax, 1
    done
.not_ours:
    xor eax, eax
    done
endproc

proc ui_on_key_release
    frame
    ccall gtk_im_context_filter_keypress, [im], rsi
    done
endproc

; The input method has made text of the keys.
proc ui_on_commit
    frame
    ccall buf_puts, &ui_s+UiState.pending+UiPending.text, rsi
    call ui_queue_draw_
    done
endproc

proc ui_on_focus_in
    frame
    ccall gtk_im_context_focus_in, [im]
    call ui_queue_draw_
    xor eax, eax
    done
endproc

proc ui_on_focus_out
    frame
    ccall gtk_im_context_focus_out, [im]
    call ui_queue_draw_
    xor eax, eax
    done
endproc

proc ui_on_state
    frame
    call ui_queue_draw_
    xor eax, eax
    done
endproc

proc ui_on_destroy
    frame
    mov eax, [timer]
    test eax, eax
    jz .quit
    ccall g_source_remove, rax
    mov dword [timer], 0
.quit:
    xor eax, eax
    mov [area], rax
    call gtk_main_quit wrt ..plt
    done
endproc

; The time a frame asked to be repainted after has come. (.idle is the
; same for ui_wake, which has no timer to forget.)
proc ui_on_timer
    frame
    mov dword [timer], 0
    call ui_queue_draw_
    xor eax, eax
    done
.idle:
    sub rsp, 8
    call ui_queue_draw_
    add rsp, 8
    xor eax, eax
    ret
endproc

; Files were dropped on the window: note the first that is on this machine.
proc ui_on_drop
    frame rbx, r12
    ccall gtk_selection_data_get_uris, r8
    test rax, rax
    jz .end
    mov rbx, rax
    mov rdi, [rbx]
    test rdi, rdi
    jz .free
    ccall g_filename_from_uri, rdi, 0, 0
    test rax, rax
    jz .free
    mov r12, rax
    ccall free, [ui_s+UiState.pending+UiPending.dropped]
    ccall strdup, r12
    mov [ui_s+UiState.pending+UiPending.dropped], rax
    ccall g_free, r12
    call ui_queue_draw_
.free:
    ccall g_strfreev, rbx
.end:
    done
endproc

; ---------------------------------------------------------------------------
; What the frame asked of the window

; ui_gtk_requests_(): do it, now that the frame is drawn.
proc ui_gtk_requests_
    lvar .x
    lvar .y
    frame rbx, r12
    lea rbx, [ui_s+UiState.req]
    ; The pointer's shape.
    mov eax, [rbx+UiRequests.cursor]
    cmp eax, [cursor_now]
    je .url
    cmp eax, UI_CURSOR_SE
    ja .url
    mov [cursor_now], eax
    imul eax, eax, 12
    lea r12, [cursors]
    add r12, rax
    ccall gtk_widget_get_display, [area]
    ccall gdk_cursor_new_from_name, rax, r12
    mov r12, rax
    ccall gtk_widget_get_window, [area]
    test rax, rax
    jz .cursor_done
    ccall gdk_window_set_cursor, rax, r12
.cursor_done:
    test r12, r12
    jz .url
    ccall g_object_unref, r12
.url:
    mov rsi, [rbx+UiRequests.url]
    test rsi, rsi
    jz .size
    ccall gtk_show_uri_on_window, [window], rsi, 0, 0
.size:
    cmp dword [rbx+UiRequests.minimize], 0
    je .maximize
    ccall gtk_window_iconify, [window]
.maximize:
    mov eax, [rbx+UiRequests.maximize]
    cmp eax, 1
    jne .restore
    ccall gtk_window_maximize, [window]
    jmp .drag
.restore:
    cmp eax, 2
    jne .drag
    ccall gtk_window_unmaximize, [window]
.drag:
    cvtsd2si eax, [root_x]
    mov [rbp+.x], rax
    cvtsd2si eax, [root_y]
    mov [rbp+.y], rax
    cmp dword [rbx+UiRequests.move], 0
    je .resize
    mov r8d, [event_time]
    ccall gtk_window_begin_move_drag, [window], 1, [rbp+.x], [rbp+.y], r8
    jmp .let_go
.resize:
    mov eax, [rbx+UiRequests.resize]
    test eax, eax
    jz .repaint
    cmp eax, 8
    ja .repaint
    lea rcx, [edges]
    movzx esi, byte [rcx+rax-1]
    mov r9d, [event_time]
    ccall gtk_window_begin_resize_drag, [window], rsi, 1, [rbp+.x], [rbp+.y], r9
.let_go:
    ; The system has the pointer now, and the release will not be seen.
    xor eax, eax
    mov [ui_s+UiState.pending+UiPending.down], eax
    mov [ui_s+UiState.pending+UiPending.pressed], eax
    mov [ui_in+UiInput.down], eax
    mov [ui_s+UiState.active_id], rax
    mov [ui_s+UiState.dragged], eax
.repaint:
    cmp dword [rbx+UiRequests.repaint], 0
    je .later
    call ui_queue_draw_
    jmp .close
.later:
    mov r12d, [rbx+UiRequests.repaint_ms]
    test r12d, r12d
    jz .close
    mov edi, [timer]
    test edi, edi
    jz .timer
    call g_source_remove wrt ..plt
.timer:
    ccall g_timeout_add, r12, &ui_on_timer, 0
    mov [timer], eax
.close:
    cmp dword [rbx+UiRequests.close], 0
    je .end
    ccall gtk_window_close, [window]
.end:
    done
endproc

; ---------------------------------------------------------------------------
; File dialogs

; ui_dialog_open(kind, text or 0) -> 1 if a dialog opened, 0 if one is open
; or its answer has not been taken yet. It does not hold the frames up:
; ui_dialog_poll says when there is an answer.
proc ui_dialog_open
    frame rbx, r12, r13
    mov ebx, edi
    mov r12, rsi
    xor eax, eax
    cmp dword [ui_s+UiState.dialog], UI_DIALOG_NONE
    jne .end
    mov [ui_s+UiState.dialog_kind], ebx
    mov dword [ui_s+UiState.dialog], UI_DIALOG_WAITING
    cmp dword [ui_s+UiState.headless], 0
    jne .opened
    lea rsi, [.t_open]
    xor ecx, ecx
    cmp ebx, UI_DIALOG_OPEN_ZIP
    je .make
    lea rsi, [.t_folder]
    mov ecx, 2
    cmp ebx, UI_DIALOG_FOLDER
    je .make
    lea rsi, [.t_save]
    mov ecx, 1
.make:
    mov rdi, rsi
    ccall gtk_file_chooser_native_new, rdi, [window], rcx, 0, 0
    mov r13, rax
    mov [dialog_native], rax
    cmp ebx, UI_DIALOG_OPEN_ZIP
    jne .folder
    call gtk_file_filter_new wrt ..plt
    mov rbx, rax
    ccall gtk_file_filter_set_name, rbx, "Package"
    ccall gtk_file_filter_add_pattern, rbx, "*.zip"
    ccall gtk_file_chooser_add_filter, r13, rbx
    jmp .show
.folder:
    cmp ebx, UI_DIALOG_FOLDER
    jne .save
    test r12, r12
    jz .show
    cmp byte [r12], 0
    je .show
    ccall gtk_file_chooser_set_current_folder, r13, r12
    jmp .show
.save:
    ccall gtk_file_chooser_set_do_overwrite_confirmation, r13, 1
    test r12, r12
    jz .show
    ccall gtk_file_chooser_set_current_name, r13, r12
.show:
    connect r13, "response", ui_on_response
    ccall gtk_native_dialog_show, r13
.opened:
    mov eax, 1
.end:
    done
    rodata
.t_open:   db "Choose a package", 0
.t_folder: db "Choose a folder", 0
.t_save:   db "Save the log", 0
endproc

; The user answered the dialog, or closed it.
proc ui_on_response
    frame rbx, r12
    mov rbx, rdi
    mov dword [ui_s+UiState.dialog], UI_DIALOG_CANCELLED
    cmp esi, RESPONSE_ACCEPT
    jne .close
    ccall gtk_file_chooser_get_filename, rbx
    test rax, rax
    jz .close
    mov r12, rax
    ccall free, [ui_s+UiState.dialog_path]
    ccall strdup, r12
    mov [ui_s+UiState.dialog_path], rax
    ccall g_free, r12
    mov dword [ui_s+UiState.dialog], UI_DIALOG_CHOSEN
.close:
    ccall gtk_native_dialog_destroy, rbx
    ccall g_object_unref, rbx
    mov qword [dialog_native], 0
    call ui_queue_draw_
    done
endproc

; ui_dialog_poll(path Buf) -> UI_DIALOG_*. An answer is given once: the
; path chosen is appended to the Buf.
proc ui_dialog_poll
    frame rbx
    mov rbx, rdi
    mov eax, [ui_s+UiState.dialog]
    cmp eax, UI_DIALOG_CHOSEN
    jb .end
    mov dword [ui_s+UiState.dialog], UI_DIALOG_NONE
    jne .end
    ccall buf_puts, rbx, [ui_s+UiState.dialog_path]
    ccall free, [ui_s+UiState.dialog_path]
    mov qword [ui_s+UiState.dialog_path], 0
    mov eax, UI_DIALOG_CHOSEN
.end:
    done
endproc

; ---------------------------------------------------------------------------
; The clipboard

; ui_clipboard_set(text)
proc ui_clipboard_set
    frame rbx
    mov rbx, rdi
    cmp dword [ui_s+UiState.headless], 0
    jne .own
    ccall gtk_clipboard_get, CLIPBOARD_ATOM
    ccall gtk_clipboard_set_text, rax, rbx, -1
    done
.own:
    ccall free, [ui_s+UiState.clipboard]
    ccall strdup, rbx
    mov [ui_s+UiState.clipboard], rax
    done
endproc

; ui_clipboard_get() -> the text on the clipboard, to free(), or 0.
proc ui_clipboard_get
    frame rbx, r12
    cmp dword [ui_s+UiState.headless], 0
    jne .own
    ccall gtk_clipboard_get, CLIPBOARD_ATOM
    ccall gtk_clipboard_wait_for_text, rax
    test rax, rax
    jz .end
    mov rbx, rax
    ccall strdup, rbx
    mov r12, rax
    ccall g_free, rbx
    mov rax, r12
    done
.own:
    mov rdi, [ui_s+UiState.clipboard]
    xor eax, eax
    test rdi, rdi
    jz .end
    call strdup wrt ..plt
.end:
    done
endproc
