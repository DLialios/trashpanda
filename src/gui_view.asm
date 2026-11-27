; gui_view.asm - what the window draws round the package: the banner that
; is its title bar, the two path fields, the readout at its foot, the log
; and the depots in windows of their own, and the edges that resize it.

%define MODULE_GUI
%define GUI_PART_VIEW
%include "gui.inc"

%strcat VERSION_TEXT "v", VERSION

; Where the row at the foot of the window lies, for its parts.
struc Readout
    .right:     resq 1              ; where its content ends
    .rowy:      resq 1              ; the top of the row
    .rowh:      resq 1              ; its height: that of the big number
    .mid:       resq 1              ; the line its buttons are centred on
    .bottom:    resq 1
    .notex:     resq 1              ; where the small lines beside the number begin
endstruc

section .bss
    align 8
ro:     resb Readout_size

section .rodata
    align 8
f32_100:    dd 100.0
    align 8
mark_png:   incbin "assets/mark.png"
mark_png_end:

; The drawings, each on a 20 by 20 grid: 1, a count and that many points
; for a line; 2 and two corners for a rounded square; 0 ends one.
    align 8
icon_log:
    dq 2, 2.0, 3.5, 18.0, 16.5
    dq 1, 3, 5.5, 8.0, 8.5, 10.3, 5.5, 12.6
    dq 1, 2, 10.5, 13.0, 14.5, 13.0
    dq 0
icon_minimize:
    dq 1, 2, 2.0, 10.0, 18.0, 10.0
    dq 0
icon_maximize:
    dq 2, 2.0, 2.0, 18.0, 18.0
    dq 0
icon_restore:
    dq 2, 2.0, 5.5, 14.5, 18.0
    dq 1, 5, 5.5, 5.5, 5.5, 2.0, 18.0, 2.0, 18.0, 14.5, 14.5, 14.5
    dq 0
icon_close:
    dq 1, 2, 2.0, 2.0, 18.0, 18.0
    dq 1, 2, 18.0, 2.0, 2.0, 18.0
    dq 0
icons:
    dd icon_log - icons, icon_minimize - icons, icon_maximize - icons, icon_restore - icons, icon_close - icons

section .text

; ---------------------------------------------------------------------------
; Icons

; draw_icon_(ICON_*, colour; xmm0: centre x, xmm1: centre y, xmm2: size,
; xmm3: line width): draw the icon round its centre, `size` points across,
; from its drawing on a 20 by 20 grid. The window's buttons fill the grid
; from 2 to 18.
proc draw_icon_
    lvar .cx
    lvar .cy
    lvar .scale
    lvar .width
    lvar .points, 96
    lvar .r, Rect_size
    lvar .radius
    frame rbx, r12, r13, r14
    movsd [rbp+.cx], xmm0
    movsd [rbp+.cy], xmm1
    movsd [rbp+.width], xmm3
    fcalc [rbp+.scale], xmm2, div, 20.0
    mov r12d, esi
    lea rax, [icons]
    movsxd rbx, dword [rax+rdi*4]
    add rbx, rax
.next:
    mov rax, [rbx]
    add rbx, 8
    cmp rax, 1
    je .line
    cmp rax, 2
    jne .end
    ; A square with rounded corners, from one corner to the other.
    fcalc [rbp+.r+Rect.x], [rbx], sub, 10.0, mul, [rbp+.scale], add, [rbp+.cx]
    fcalc [rbp+.r+Rect.y], [rbx+8], sub, 10.0, mul, [rbp+.scale], add, [rbp+.cy]
    fcalc [rbp+.r+Rect.w], [rbx+16], sub, [rbx], mul, [rbp+.scale]
    fcalc [rbp+.r+Rect.h], [rbx+24], sub, [rbx+8], mul, [rbp+.scale]
    add rbx, 32
    fcalc [rbp+.radius], [rbp+.scale], mul, 2.0
    fargs [rbp+.radius], [rbp+.width]
    ccall ui_stroke_rect, &rbp+.r, r12, UI_STROKE_MIDDLE
    jmp .next
.line:
    mov r13, [rbx]
    add rbx, 8
    xor r14d, r14d
.point:
    cmp r14, r13
    jae .stroke
    mov rax, r14
    shl rax, 4
    fcalc [rbp+.points+rax], [rbx], sub, 10.0, mul, [rbp+.scale], add, [rbp+.cx]
    fcalc [rbp+.points+rax+8], [rbx+8], sub, 10.0, mul, [rbp+.scale], add, [rbp+.cy]
    add rbx, 16
    inc r14
    jmp .point
.stroke:
    fargs [rbp+.width]
    ccall ui_line, &rbp+.points, r13, r12
    jmp .next
.end:
    done
endproc

; gui_centered(text, font, colour, &pos; xmm0: size) -> the Text, drawn
; with each line centred. pos is three doubles: x, y and the width to
; centre in.
proc gui_centered
    lvar .text
    frame rbx
    mov rbx, rcx
    or esi, UI_TEXT_CENTER
    movsd xmm1, [rbx+16]
    pxor xmm2, xmm2
    call ui_text
    mov [rbp+.text], rax
    uidraw [rbp+.text], [rbx], [rbx+8]
    mov rax, [rbp+.text]
    done
endproc

; ---------------------------------------------------------------------------
; The banner

; pill_(words; xmm0: x) -> UI_* bits. News of a release, on the banner: a
; dot in the colour of news and the words, in a pill to press.
proc pill_
    lvar .x
    lvar .words
    lvar .r, Rect_size
    lvar .id
    lvar .bits
    lvar .v
    frame rbx
    movsd [rbp+.x], xmm0
    uitext [rbp+.words], rdi, UI_FONT_REGULAR, UI_WHITE, 13.0
    mov rax, [rbp+.words]
    fcalc [rbp+.r+Rect.w], [rax+Text.w], add, 35.0
    fcalc [rbp+.r+Rect.x], [rbp+.x]
    fcalc [rbp+.r+Rect.y], 14.0
    fcalc [rbp+.r+Rect.h], 24.0
    ccall ui_id, "release pill"
    mov [rbp+.id], rax
    ccall ui_interact, rax, &rbp+.r, UI_CLICK
    mov [rbp+.bits], rax
    fargs 0.16
    test eax, UI_HOVERED
    jz .fill
    fargs 0.28
.fill:
    ccall ui_color_fade, UI_WHITE
    fargs 12.0
    ccall ui_fill_rect, &rbp+.r, rax
    fcalc [rbp+.v], [rbp+.x], add, 13.0
    fargs [rbp+.v], 26.0, 4.0
    ccall ui_fill_circle, NEWS
    mov rax, [rbp+.words]
    fcalc [rbp+.v], [rax+Text.h], mul, -0.5, add, 26.0
    fcalc [rbp+.x], [rbp+.x], add, 23.0
    uidraw [rbp+.words], [rbp+.x], [rbp+.v]
    mov eax, [rbp+.bits]
    done
endproc

; release_news_(xmm0: x): on the banner, beside the version: a newer
; version, in a pill that installs it when pressed, and then says how that
; is going.
proc release_news_
    lvar .x
    lvar .blocked
    frame rbx, r12
    movsd [rbp+.x], xmm0
    mov rax, [app+App.update]
    cmp rax, UPDATE_AVAILABLE
    je .available
    cmp rax, UPDATE_INSTALLING
    je .installing
    cmp rax, UPDATE_RESTARTING
    jne .end
    ccall ui_enable_push, 0
    fargs [rbp+.x]
    ccall pill_, "Restarting…"
    call ui_enable_pop
    jmp .end
.installing:
    ; The pill stays while it does, with nothing left to press.
    ccall ui_fmt, "Updating to %u.%u.%u…", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch]
    mov rbx, rax
    ccall ui_enable_push, 0
    fargs [rbp+.x]
    ccall pill_, rbx
    call ui_enable_pop
    jmp .end
.available:
    ; Why it cannot be installed now. (A debug build of the Rust program is
    ; never replaced by an update; this program has no such build.)
    xor eax, eax
    cmp dword [fst+FrameState.downloading], 0
    je .reason
    lea rax, [.s_pause]
.reason:
    mov [rbp+.blocked], rax
    ccall ui_fmt, "Update to %u.%u.%u", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch]
    mov rbx, rax
    xor edi, edi
    cmp qword [rbp+.blocked], 0
    sete dil
    call ui_enable_push
    fargs [rbp+.x]
    ccall pill_, rbx
    mov r12d, eax
    call ui_enable_pop
    ccall ui_fmt, "Install version %u.%u.%u", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch]
    mov rcx, [rbp+.blocked]
    test rcx, rcx
    cmovnz rax, rcx
    mov rbx, rax
    ccall ui_id, "release pill"
    ccall ui_tooltip, rax, rbx
    test r12d, UI_CLICKED
    jz .end
    call gui_install_update
.end:
    done
    rodata
.s_pause: db "Pause the download first; Resume continues it afterwards", 0
endproc

; gui_banner(): the banner across the top, which is the window's title bar
; too: the raccoon, the name and the version, news of a release, and the
; buttons that minimise, maximise and close the window. Dragging it moves
; the window, and a double click maximises it or puts it back.
proc gui_banner
    lvar .rect, Rect_size
    lvar .r, Rect_size
    lvar .title
    lvar .version
    lvar .tx
    lvar .ty
    lvar .vx
    lvar .vy
    lvar .id
    lvar .cx
    frame rbx, r12, r13
    rset rbp+.rect, 0.0, 0.0, [ui_in+UiInput.w], BANNER
    ; Before what is on it, so that the buttons on it take their own presses.
    ccall ui_id, "banner"
    ccall ui_interact, rax, &rbp+.rect, UI_CLICK | UI_DRAG
    test eax, UI_DOUBLE
    jz .drag
    xor edi, edi
    cmp dword [ui_in+UiInput.maximized], 0
    sete dil
    call ui_set_maximized
    jmp .fill
.drag:
    test eax, UI_DRAG_STARTED
    jz .fill
    call ui_start_move
.fill:
    ccall ui_fill_gradient, &rbp+.rect, &banner_stops, 4
    ; The raccoon's head, drawn three times the size it is shown at, so
    ; that it stays sharp on a dense screen.
    cmp qword [app+App.mark], 0
    jne .mark
    ccall ui_image_load, &mark_png, mark_png_end - mark_png
    mov [app+App.mark], rax
.mark:
    rset rbp+.r, 15.0, 11.0, MARK_W, MARK_H
    mov rdi, [app+App.mark]
    test rdi, rdi
    jz .words
    ccall ui_image, rdi, &rbp+.r
.words:
    uitext [rbp+.title], "Trash Panda", UI_FONT_BOLD, UI_WHITE, 25.0
    mov rax, [rbp+.title]
    fcalc [rbp+.tx], 60.0
    fcalc [rbp+.ty], [rax+Text.h], mul, -0.5, add, 26.0
    uidraw [rbp+.title], [rbp+.tx], [rbp+.ty]
    ; The version stands on the line the name is written on.
    fargs 0.6
    ccall ui_color_fade, UI_WHITE
    uitext [rbp+.version], VERSION_TEXT, UI_FONT_REGULAR, rax, 13.0
    mov rax, [rbp+.title]
    mov rcx, [rbp+.version]
    fcalc [rbp+.vx], [rbp+.tx], add, [rax+Text.w], add, 9.0
    fcalc [rbp+.vy], [rbp+.ty], add, [rax+Text.ascent], sub, [rcx+Text.ascent]
    uidraw [rbp+.version], [rbp+.vx], [rbp+.vy]
    ; News of a release, in the room up to the window's buttons.
    mov rcx, [rbp+.version]
    fcalc [rbp+.r+Rect.x], [rbp+.vx], add, [rcx+Text.w], add, 12.0
    fcalc [rbp+.r+Rect.y], 0.0
    fcalc [rbp+.r+Rect.h], BANNER
    fcalc [rbp+.r+Rect.w], [ui_in+UiInput.w], sub, 146.0, sub, [rbp+.r+Rect.x]
    fcmp [rbp+.r+Rect.w], 0.0
    jbe .buttons
    ccall ui_clip_push, &rbp+.r
    fargs [rbp+.r+Rect.x]
    call release_news_
    call ui_clip_pop
.buttons:
    ; Close, maximise or restore, minimise, from the right. Each lights up
    ; under the pointer, and the one that closes the window does so in red.
    xor ebx, ebx
.button:
    lea rax, [rbx+1]
    cvtsi2sd xmm15, rax
    mulsd xmm15, [.button_w]
    movsd xmm14, [ui_in+UiInput.w]
    subsd xmm14, xmm15
    movsd [rbp+.r+Rect.x], xmm14
    fcalc [rbp+.r+Rect.y], 0.0
    fcalc [rbp+.r+Rect.w], WINDOW_BUTTON
    fcalc [rbp+.r+Rect.h], BANNER
    ccall ui_id, "window button"
    ccall ui_id_mix, rax, rbx
    mov [rbp+.id], rax
    ccall ui_interact, rax, &rbp+.r, UI_CLICK
    mov r12d, eax
    test eax, UI_HOVERED
    jz .icon
    mov eax, 0xc42b1cff
    test ebx, ebx
    jz .lit
    fargs 0.14
    ccall ui_color_fade, UI_WHITE
.lit:
    fargs 0.0
    ccall ui_fill_rect, &rbp+.r, rax
.icon:
    ; Which drawing, and what it is called.
    mov r13d, ICON_CLOSE
    test ebx, ebx
    jz .draw
    mov r13d, ICON_MINIMIZE
    cmp ebx, 2
    je .draw
    mov r13d, ICON_MAXIMIZE
    cmp dword [ui_in+UiInput.maximized], 0
    je .draw
    mov r13d, ICON_RESTORE
.draw:
    fcalc [rbp+.cx], [rbp+.r+Rect.x], add, 23.0
    fargs [rbp+.cx], 26.0, 12.5, 1.0
    ccall draw_icon_, r13, UI_WHITE
    lea rax, [.names]
    mov ecx, r13d
    shl ecx, 4
    add rax, rcx
    ccall ui_tooltip, [rbp+.id], rax
    test r12d, UI_CLICKED
    jz .next
    test ebx, ebx
    jnz .not_close
    call ui_close
    jmp .next
.not_close:
    cmp ebx, 2
    jne .maximize
    call ui_minimize
    jmp .next
.maximize:
    xor edi, edi
    cmp dword [ui_in+UiInput.maximized], 0
    sete dil
    call ui_set_maximized
.next:
    inc ebx
    cmp ebx, 3
    jb .button
    done
    rodata
    align 8
.button_w: dq WINDOW_BUTTON
; What each button is for, for a pointer resting on it; 16 bytes each.
.names:
    db "Log", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db "Minimize", 0, 0, 0, 0, 0, 0, 0, 0
    db "Maximize", 0, 0, 0, 0, 0, 0, 0, 0
    db "Restore", 0, 0, 0, 0, 0, 0, 0, 0, 0
    db "Close", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
endproc

; ---------------------------------------------------------------------------
; The readout at the foot

; log_button_(xmm0: its right edge): the button that shows or hides the
; log: a square with a terminal's prompt drawn on it, as tall as the big
; button it is beside and as round at the corners.
proc log_button_
    lvar .r, Rect_size
    lvar .id
    lvar .cx
    frame rbx, r12
    movsd [rbp+.cx], xmm0
    fcalc [rbp+.r+Rect.x], [rbp+.cx], sub, ICON_BUTTON
    fcalc [rbp+.r+Rect.y], [ro+Readout.mid], sub, 20.0
    fcalc [rbp+.r+Rect.w], ICON_BUTTON
    fcalc [rbp+.r+Rect.h], ICON_BUTTON
    ccall ui_id, "log button"
    mov [rbp+.id], rax
    ccall ui_interact, rax, &rbp+.r, UI_CLICK
    mov r12d, eax
    ccall ui_visuals, r12
    mov rbx, rax
    fargs 8.0
    mov esi, [rbx+WidgetVisuals.weak_bg_fill]
    ccall ui_fill_rect, &rbp+.r, rsi
    fcalc [rbp+.cx], [rbp+.r+Rect.x], add, 20.0
    fargs [rbp+.cx], [ro+Readout.mid], 20.0, 1.5
    mov esi, [rbx+WidgetVisuals.fg_stroke]
    ccall draw_icon_, ICON_LOG, rsi
    lea rax, [.show]
    lea rcx, [.hide]
    cmp dword [app+App.log_open], 0
    cmovne rax, rcx
    ccall ui_tooltip, [rbp+.id], rax
    test r12d, UI_CLICKED
    jz .end
    xor dword [app+App.log_open], 1
.end:
    done
    rodata
.show: db "Show the log", 0
.hide: db "Hide the log", 0
endproc

; big_button_(text, enabled; xmm0: its right edge) -> UI_* bits. A large
; button in the accent colour: the one thing to press next. Leaves where
; it begins in [ro+Readout.right].
proc big_button_
    lvar .r, Rect_size
    lvar .size, 16
    lvar .right
    frame rbx, r12
    mov rbx, rdi
    mov r12d, esi
    movsd [rbp+.right], xmm0
    ccall ui_button_size, rbx, &ui_style_big, &rbp+.size
    fcalc [rbp+.r+Rect.x], [rbp+.right], sub, [rbp+.size]
    fcalc [rbp+.r+Rect.y], [ro+Readout.mid], sub, 20.0
    fcalc [rbp+.r+Rect.w], [rbp+.size]
    fcalc [rbp+.r+Rect.h], BIG_BUTTON_H
    ccall ui_enable_push, r12
    ccall ui_id, "main button"
    ccall ui_button, rax, &rbp+.r, rbx, &ui_style_big
    mov r12d, eax
    call ui_enable_pop
    fcalc [ro+Readout.right], [rbp+.r+Rect.x], sub, UI_SPACING_X
    mov eax, r12d
    done
endproc

; gui_readout(): the progress in big type with the Pause button, or before
; a download, how much there is to download with the Download, Resume or
; Patch button. The log's button is beside either, and both are one row of
; the same height, so that the foot of the window stays where it is. Sets
; where the readout begins, for what is drawn above it.
proc gui_readout
    lvar .percent
    lvar .amount
    lvar .note
    lvar .number
    lvar .err
    lvar .height
    lvar .r, Rect_size
    lvar .t
    lvar .y
    lvar .w
    lvar .id
    lvar .rates, Rates_size
    lvar .speed, 40
    lvar .left, 40
    lvar .large
    lvar .word
    lvar .time_w
    lvar .roomy
    lvar .x
    frame rbx, r12, r13, r14
    mov rdi, [app+App.progress]
    call progress_fraction
    mulss xmm0, [f32_100]
    cvtss2sd xmm0, xmm0
    movq rax, xmm0
    ccall ui_fmt, "%.1f%%", rax
    mov [rbp+.percent], rax
    ; How much the depots ticked hold; r13 says whether any is.
    xor r12d, r12d
    xor r13d, r13d
    call gui_parsed
    mov rbx, rax
    test rbx, rbx
    jz .sized
    xor r14d, r14d
.depot:
    cmp r14, [rbx+Package.ndepots]
    jae .sized
    mov rax, [rbx+Package.depots]
    mov r8, [rax+r14*8]
    inc r14
    mov edi, [r8+Depot.id]
    call gui_skip_has
    test eax, eax
    jnz .depot
    add r12, [r8+Depot.size]
    mov r13d, 1
    jmp .depot
.sized:
    ; The big figure, and the small lines beside it.
    mov rax, [rbp+.percent]
    mov [rbp+.amount], rax
    lea rax, [.s_empty]
    mov [rbp+.note], rax
    cmp dword [fst+FrameState.downloading], 0
    jne .layout
    mov r8, [fst+FrameState.done]
    mov r9, [fst+FrameState.total]
    ; What an older version has in other places is copied, not downloaded.
    mov rax, [app+App.progress]
    mov r14, [rax+Progress.elsewhere]
    test r8, r8
    jz .not_started
    test r9, r9
    jz .not_started
    test r14, r14
    jz .started
    ccall ui_fmt, `downloaded\n%H of %H\nand %H more only has to be moved`, r8, r9, r14
    mov [rbp+.note], rax
    jmp .checking
.started:
    ccall ui_fmt, `downloaded\n%H of %H`, r8, r9
    mov [rbp+.note], rax
    jmp .checking
.not_started:
    lea rax, [.s_empty]
    mov [rbp+.amount], rax
    test r13d, r13d
    jz .checking
    mov rax, r12
    sub rax, r14
    mov ecx, 0
    cmovb rax, rcx
    ccall ui_fmt, "%H", rax
    mov [rbp+.amount], rax
    lea rax, [.s_to_download]
    mov [rbp+.note], rax
.checking:
    cmp dword [fst+FrameState.checking], 0
    je .layout
    lea rax, [.s_checking]
    mov [rbp+.note], rax

.layout:
    ; The row is as tall as the big digits, whatever the figure is.
    uitext [rbp+.t], "0", UI_FONT_BOLD, UI_TEXT_STRONG, 64.0
    mov rax, [rbp+.t]
    fcalc [ro+Readout.rowh], [rax+Text.h]
    ; The panel: its margin, a space, the row, what went wrong, a space.
    fcalc [rbp+.height], [ro+Readout.rowh], add, 23.0
    mov qword [rbp+.err], 0
    cmp qword [app+App.error], 0
    je .placed
    fcalc [rbp+.w], [ui_in+UiInput.w], sub, 16.0
    uitext [rbp+.err], [app+App.error], UI_FONT_REGULAR | UI_TEXT_WRAP, UI_ERROR, UI_SIZE_BODY, [rbp+.w]
    mov rax, [rbp+.err]
    fcalc [rbp+.height], [rbp+.height], add, [rax+Text.h], add, UI_SPACING_Y
.placed:
    fcalc [fst+FrameState.top], [ui_in+UiInput.h], sub, [rbp+.height]
    rset rbp+.r, 0.0, [fst+FrameState.top], [ui_in+UiInput.w], 1.0
    fargs 0.0
    ccall ui_fill_rect, &rbp+.r, UI_WINDOW_STROKE
    fcalc [ro+Readout.rowy], [fst+FrameState.top], add, 12.0
    fcalc [ro+Readout.mid], [ro+Readout.rowh], mul, 0.5, add, [ro+Readout.rowy]
    fcalc [ro+Readout.bottom], [ro+Readout.rowy], add, [ro+Readout.rowh]
    fcalc [ro+Readout.right], [ui_in+UiInput.w], sub, PANEL_MARGIN
    uitext [rbp+.number], [rbp+.amount], UI_FONT_BOLD, UI_TEXT_STRONG, 64.0
    uidraw [rbp+.number], PANEL_MARGIN, [ro+Readout.rowy]
    mov rax, [rbp+.number]
    fcalc [ro+Readout.notex], [rax+Text.w], add, 16.0
    ; Beside the foot of the number, from the bottom up: the space is about
    ; what the big digits leave under their baseline.
    fcalc [rbp+.y], [ro+Readout.bottom], sub, 12.0
    cmp dword [fst+FrameState.downloading], 0
    jne .downloading

    ; Before a download: the depots, as a link that shows them.
    test rbx, rbx
    jz .small
    xor r14d, r14d
    xor r12d, r12d
.count:
    cmp r14, [rbx+Package.ndepots]
    jae .counted
    mov rax, [rbx+Package.depots]
    mov rax, [rax+r14*8]
    inc r14
    mov edi, [rax+Depot.id]
    call gui_skip_has
    xor eax, 1
    add r12, rax
    jmp .count
.counted:
    ccall ui_fmt, "%u of %u depots", r12, [rbx+Package.ndepots]
    mov r12, rax
    uitext [rbp+.t], r12, UI_FONT_REGULAR, UI_HYPERLINK, 14.0
    mov rax, [rbp+.t]
    fcalc [rbp+.y], [rbp+.y], sub, [rax+Text.h]
    ccall ui_id, "depots link"
    mov [rbp+.id], rax
    fargs [ro+Readout.notex], [rbp+.y], 14.0
    ccall ui_link, [rbp+.id], r12, UI_FONT_REGULAR, 0
    test eax, UI_CLICKED
    jz .link_tip
    xor dword [app+App.picker+Picker.list_open], 1
.link_tip:
    ccall ui_tooltip, [rbp+.id], "Show the depots"
    fcalc [rbp+.y], [rbp+.y], sub, UI_SPACING_Y
.small:
    mov rax, [rbp+.note]
    cmp byte [rax], 0
    je .buttons
    uitext [rbp+.t], [rbp+.note], UI_FONT_REGULAR, UI_TEXT_WEAK, 16.0
    mov rax, [rbp+.t]
    fcalc [rbp+.y], [rbp+.y], sub, [rax+Text.h]
    uidraw [rbp+.t], [ro+Readout.notex], [rbp+.y]
.buttons:
    ; Ready when there is something ticked, somewhere to put it, and
    ; nothing else under way.
    xor esi, esi
    cmp dword [fst+FrameState.checking], 0
    jne .main
    cmp dword [fst+FrameState.updating], 0
    jne .main
    test r13d, r13d
    jz .main
    ccall gui_trimmed, [app+App.output+Buf.ptr]
    xor esi, esi
    test rdx, rdx
    setnz sil
.main:
    mov r12d, esi
    mov edi, [fst+FrameState.next]
    call gui_next_label
    fargs [ro+Readout.right]
    ccall big_button_, rax, r12
    mov r12d, eax
    fargs [ro+Readout.right]
    call log_button_
    test r12d, UI_CLICKED
    jz .error
    call gui_start
    jmp .error

.downloading:
    call now_ns
    ccall meter_update, &app+App.meter, [app+App.progress], rax, &rbp+.rates
    ccall rates_speed_text, &rbp+.rates, &rbp+.speed
    ccall rates_left_text, &rbp+.rates, &rbp+.left
    ; The time left is in large type before the buttons, if all of it fits there.
    uitext [rbp+.large], &rbp+.left, UI_FONT_BOLD, UI_TEXT_STRONG, 40.0
    uitext [rbp+.word], "left", UI_FONT_REGULAR, UI_TEXT_WEAK, 22.0
    mov rax, [rbp+.large]
    mov rcx, [rbp+.word]
    fcalc [rbp+.time_w], [rax+Text.w], add, 8.0, add, [rcx+Text.w]
    ; The room after the number, against the note, the gap, the two buttons
    ; and the spaces between them.
    fcalc [rbp+.w], [ro+Readout.right], sub, [ro+Readout.notex], sub, 484.0, sub, [rbp+.time_w]
    xor eax, eax
    fcmp [rbp+.w], 0.0
    setae al
    mov [rbp+.roomy], rax
    ; Before it downloads, it copies what an older version has in other places.
    mov rcx, [app+App.progress]
    lea r12, [.s_local]
    cmp dword [rcx+Progress.local], 0
    jne .pace
    lea r12, [rbp+.speed]
    test eax, eax
    jnz .pace
    ccall ui_fmt, "%s   ·   %s left", &rbp+.speed, &rbp+.left
    mov r12, rax
.pace:
    ccall ui_fmt, `%H of %H\n%s`, [fst+FrameState.done], [fst+FrameState.total], r12
    mov r12, rax
    uitext [rbp+.t], r12, UI_FONT_REGULAR, UI_TEXT_WEAK, 16.0
    mov rax, [rbp+.t]
    fcalc [rbp+.y], [rbp+.y], sub, [rax+Text.h]
    uidraw [rbp+.t], [ro+Readout.notex], [rbp+.y]
    mov rcx, [app+App.progress]
    lea rdi, [.s_pause]
    mov esi, 1
    cmp dword [rcx+Progress.stop], 0
    je .pause
    lea rdi, [.s_pausing]
    xor esi, esi
.pause:
    fargs [ro+Readout.right]
    call big_button_
    test eax, UI_CLICKED
    jz .log
    ccall log_write, "gui: pause"
    mov rcx, [app+App.progress]
    mov dword [rcx+Progress.stop], 1
.log:
    fargs [ro+Readout.right]
    call log_button_
    cmp qword [rbp+.roomy], 0
    je .error
    ; Level with the buttons, and "left" on the line the figures stand on.
    mov rax, [rbp+.large]
    mov rcx, [rbp+.word]
    fcalc [rbp+.x], [ro+Readout.right], sub, 48.0, sub, TIME_GAP, sub, [rbp+.time_w]
    fcalc [rbp+.y], [rax+Text.h], mul, -0.5, add, [ro+Readout.mid]
    uidraw [rbp+.large], [rbp+.x], [rbp+.y]
    mov rax, [rbp+.large]
    mov rcx, [rbp+.word]
    fcalc [rbp+.x], [rbp+.x], add, [rax+Text.w], add, 8.0
    fcalc [rbp+.y], [rbp+.y], add, [rax+Text.ascent], sub, [rcx+Text.ascent]
    uidraw [rbp+.word], [rbp+.x], [rbp+.y]

.error:
    cmp qword [rbp+.err], 0
    je .end
    fcalc [rbp+.y], [ro+Readout.bottom], add, UI_SPACING_Y
    uidraw [rbp+.err], PANEL_MARGIN, [rbp+.y]
.end:
    done
    rodata
.s_empty:       db 0
.s_to_download: db "to download", 0
.s_checking:    db "checking what is", 10, "already downloaded…", 0
.s_local:       db "using what is already here", 0
.s_pause:       db "Pause", 0
.s_pausing:     db "Pausing…", 0
endproc

; ---------------------------------------------------------------------------
; Between the banner and the readout

; path_field_(label, hint, text Buf, PICK_*, &y): a labelled text field
; filling the row, with a Browse button, which opens the file dialog for it
; unless one is open. Moves y on to the next row.
proc path_field_
    lvar .label
    lvar .hint
    lvar .rowh
    lvar .r, Rect_size
    lvar .size, 16
    lvar .t
    lvar .v
    lvar .id
    frame rbx, r12, r13, r14
    mov [rbp+.label], rdi
    mov [rbp+.hint], rsi
    mov rbx, rdx
    mov r12d, ecx
    mov r13, r8
    ; The label, as wide as the other's, so that the fields line up.
    uitext [rbp+.t], [rbp+.label], UI_FONT_REGULAR, UI_TEXT, UI_SIZE_BODY
    mov rax, [rbp+.t]
    fcalc [rbp+.rowh], [rax+Text.h], add, 4.0
    fcalc [rbp+.v], [rbp+.rowh], sub, [rax+Text.h], mul, 0.5, add, [r13]
    uidraw [rbp+.t], PANEL_MARGIN, [rbp+.v]
    ; The field takes the room left of the button's.
    fcalc [rbp+.r+Rect.x], PANEL_MARGIN, add, LABEL, add, UI_SPACING_X
    fcalc [rbp+.r+Rect.y], [r13]
    fcalc [rbp+.r+Rect.w], [ui_in+UiInput.w], sub, PANEL_MARGIN, sub, [rbp+.r+Rect.x], sub, 72.0, max, 24.0
    fcalc [rbp+.r+Rect.h], [rbp+.rowh]
    ccall ui_id, [rbp+.label]
    fargs UI_SIZE_BODY, 4.0
    ccall ui_text_edit, rax, &rbp+.r, rbx, [rbp+.hint]
    ccall ui_button_size, "Browse…", 0, &rbp+.size
    fcalc [rbp+.r+Rect.x], [rbp+.r+Rect.x], add, [rbp+.r+Rect.w], add, UI_SPACING_X
    fcalc [rbp+.r+Rect.y], [rbp+.rowh], sub, [rbp+.size+8], mul, 0.5, add, [r13]
    fcalc [rbp+.r+Rect.w], [rbp+.size]
    fcalc [rbp+.r+Rect.h], [rbp+.size+8]
    xor edi, edi
    cmp dword [app+App.picking], PICK_NONE
    sete dil
    call ui_enable_push
    ccall ui_id, "browse"
    ccall ui_id_mix, rax, r12
    ccall ui_button, rax, &rbp+.r, "Browse…", 0
    mov r14d, eax
    call ui_enable_pop
    test r14d, UI_CLICKED
    jz .next
    ccall gui_pick, r12
.next:
    fcalc [r13], [r13], add, [rbp+.rowh], add, UI_SPACING_Y
    done
endproc

; welcome_(&area): what to do first, in the middle of the space left. The
; area is x, y, width and bottom.
proc welcome_
    lvar .pos, 24
    lvar .v
    frame rbx
    mov rbx, rdi
    fcalc [rbp+.v], [rbx+24], sub, [rbx+8], mul, 0.5, sub, 50.0, max, 0.0
    fcalc [rbp+.pos], [rbx]
    fcalc [rbp+.pos+8], [rbx+8], add, [rbp+.v]
    fcalc [rbp+.pos+16], [rbx+16]
    fargs 20.0
    ccall gui_centered, "To begin, choose a package and an output folder", UI_FONT_BOLD, UI_TEXT_STRONG, &rbp+.pos
    fcalc [rbp+.pos+8], [rbp+.pos+8], add, [rax+Text.h], add, UI_SPACING_Y, add, 8.0
    fargs 15.0
    ccall gui_centered, `The package is a .zip with a .lua file and .manifest files;\nyou can also drop it onto this window. Then press Download.`, UI_FONT_REGULAR, UI_TEXT_WEAK, &rbp+.pos
    done
endproc

; gui_central(): the two path fields, and under them the package: its
; choices, or why it cannot be read, or what to do first.
proc gui_central
    lvar .clip, Rect_size
    lvar .y
    lvar .w
    lvar .area, 32
    lvar .t
    lvar .x
    lvar .id
    frame rbx, r12
    rset rbp+.clip, 0.0, BANNER, [ui_in+UiInput.w], [fst+FrameState.top]
    fcalc [rbp+.clip+Rect.h], [rbp+.clip+Rect.h], sub, BANNER, max, 0.0
    ccall ui_clip_push, &rbp+.clip
    fcalc [rbp+.y], BANNER, add, PANEL_MARGIN, add, 6.0
    fcalc [rbp+.w], [ui_in+UiInput.w], sub, PANEL_MARGIN, sub, PANEL_MARGIN
    ; What went wrong with an update, and where to get it by hand.
    cmp qword [app+App.update], UPDATE_FAILED
    jne .fields
    uitext [rbp+.t], [app+App.update_message], UI_FONT_REGULAR | UI_TEXT_WRAP, UI_ERROR, UI_SIZE_BODY, [rbp+.w]
    uidraw [rbp+.t], PANEL_MARGIN, [rbp+.y]
    mov rbx, [rbp+.t]
    cmp qword [app+App.update_page], 0
    je .failed_done
    ; The link follows the words on their line if there is room, else under them.
    uitext [rbp+.id], "Release page", UI_FONT_REGULAR, UI_HYPERLINK, UI_SIZE_BODY
    mov rax, [rbp+.id]
    fcalc [rbp+.x], [rbx+Text.w], add, PANEL_MARGIN, add, UI_SPACING_X
    fcalc [rbp+.clip+Rect.x], [rbp+.x], add, [rax+Text.w]
    fcalc [rbp+.clip+Rect.y], [rax+Text.h], mul, 1.5
    fcmp [rbx+Text.h], [rbp+.clip+Rect.y]
    ja .under
    fcalc [rbp+.clip+Rect.y], [ui_in+UiInput.w], sub, PANEL_MARGIN
    fcmp [rbp+.clip+Rect.x], [rbp+.clip+Rect.y]
    jbe .link
.under:
    fcalc [rbp+.y], [rbp+.y], add, [rbx+Text.h], add, UI_SPACING_Y
    fcalc [rbp+.x], PANEL_MARGIN
    mov rbx, [rbp+.id]
.link:
    ccall ui_id, "release page"
    mov [rbp+.t], rax
    fargs [rbp+.x], [rbp+.y], UI_SIZE_BODY
    ccall ui_link, rax, "Release page", UI_FONT_REGULAR, 0
    mov r12d, eax
    ; As egui does for a link: where it leads, for a pointer resting on it.
    ccall ui_tooltip, [rbp+.t], [app+App.update_page]
    test r12d, UI_CLICKED
    jz .failed_done
    ccall ui_open_url, [app+App.update_page]
.failed_done:
    fcalc [rbp+.y], [rbp+.y], add, [rbx+Text.h], add, UI_SPACING_Y

.fields:
    xor edi, edi
    cmp dword [fst+FrameState.downloading], 0
    sete dil
    mov r12d, edi
    call ui_enable_push
    ccall path_field_, "Package", "Choose a package .zip, or drop one on the window", &app+App.package, PICK_PACKAGE, &rbp+.y
    ccall path_field_, "Download to", "Choose a folder for the game's files", &app+App.output, PICK_OUTPUT, &rbp+.y
    call ui_enable_pop

    fcalc [rbp+.area], PANEL_MARGIN
    fcalc [rbp+.area+8], [rbp+.y]
    fcalc [rbp+.area+16], [rbp+.w]
    fcalc [rbp+.area+24], [fst+FrameState.top], sub, PANEL_MARGIN
    cmp dword [app+App.has_info], 0
    jne .info
    ccall welcome_, &rbp+.area
    jmp .end
.info:
    cmp qword [app+App.info_package], 0
    je .unreadable
    fcalc [rbp+.area+8], [rbp+.y], add, 8.0
    ccall gui_show_package, &rbp+.area, r12, [fst+FrameState.press]
    jmp .end
.unreadable:
    fargs PANEL_MARGIN, [rbp+.y], UI_SIZE_BODY, [rbp+.w]
    ccall ui_label, [app+App.info_error], UI_FONT_REGULAR | UI_TEXT_WRAP, UI_ERROR
.end:
    call ui_clip_pop
    done
endproc

; ---------------------------------------------------------------------------
; The log, in a window of its own

; log_rows_() -> how many lines the log has. Reads the session log into the
; window's own copy and finds where each line begins.
proc log_rows_
    frame rbx
    ccall buf_clear, &app+App.log_text
    ccall buf_clear, &app+App.log_rows
    ccall log_text, &app+App.log_text
    mov rbx, [app+App.log_text+Buf.ptr]
    test rbx, rbx
    jz .end
.line:
    cmp byte [rbx], 0
    je .end
    ccall buf_push8, &app+App.log_rows, rbx
    ccall strchr, rbx, 10
    test rax, rax
    jz .end
    mov byte [rax], 0
    lea rbx, [rax+1]
    jmp .line
.end:
    mov rax, [app+App.log_rows+Buf.len]
    shr rax, 3
    done
endproc

; modal_size_(&size): how large the inside of a window that opens over the
; middle of the main one is: a margin in from its edges, less its own title
; and frame.
section .text
modal_size_:
    fcalc [rdi], [ui_in+UiInput.w], sub, MODAL_MARGIN, sub, MODAL_MARGIN, sub, UI_MODAL_EXTRA_W, max, 200.0
    fcalc [rdi+8], [ui_in+UiInput.h], sub, MODAL_MARGIN, sub, MODAL_MARGIN, sub, UI_MODAL_EXTRA_H, max, 120.0
    ret

; gui_show_log(): the session log in a window of its own, with a button to
; save it.
proc gui_show_log
    lvar .body, Rect_size
    lvar .r, Rect_size
    lvar .view, ScrollView_size
    lvar .size, 16
    lvar .id
    lvar .export
    lvar .count
    lvar .widest
    lvar .y
    lvar .h
    frame rbx, r12, r13
    cmp dword [app+App.log_open], 0
    je .end
    lea rdi, [rbp+.size]
    call modal_size_
    ccall ui_id, "log window"
    fargs [rbp+.size], [rbp+.size+8]
    ccall ui_modal_begin, rax, "Log", &app+App.log_open, &rbp+.body
    test eax, eax
    jz .end
    mov qword [rbp+.export], 0
    ccall ui_button_size, "Export log…", 0, &rbp+.size
    rset rbp+.r, [rbp+.body+Rect.x], [rbp+.body+Rect.y], [rbp+.size], [rbp+.size+8]
    xor edi, edi
    cmp dword [app+App.picking], PICK_NONE
    sete dil
    call ui_enable_push
    ccall ui_id, "export log"
    mov [rbp+.id], rax
    ccall ui_button, rax, &rbp+.r, "Export log…", 0
    and eax, UI_CLICKED
    mov [rbp+.export], rax
    ccall ui_tooltip, [rbp+.id], "Save the log to a text file, for a bug report"
    call ui_enable_pop
    ; The lines, in a box that scrolls both ways and stays at the end.
    fcalc [rbp+.r+Rect.y], [rbp+.body+Rect.y], add, [rbp+.size+8], add, UI_SPACING_Y
    fcalc [rbp+.r+Rect.h], [rbp+.body+Rect.h], sub, [rbp+.size+8], sub, UI_SPACING_Y, max, 0.0
    fcalc [rbp+.r+Rect.w], [rbp+.body+Rect.w]
    fargs 6.0
    ccall ui_fill_rect, &rbp+.r, UI_EXTREME_BG
    fcalc [rbp+.r+Rect.x], [rbp+.r+Rect.x], add, 8.0
    fcalc [rbp+.r+Rect.y], [rbp+.r+Rect.y], add, 8.0
    fcalc [rbp+.r+Rect.w], [rbp+.r+Rect.w], sub, 16.0, max, 0.0
    fcalc [rbp+.r+Rect.h], [rbp+.r+Rect.h], sub, 16.0, max, 0.0
    call log_rows_
    mov [rbp+.count], rax
    ccall ui_id, "log rows"
    ccall ui_scroll_begin, rax, &rbp+.r, UI_SCROLL_V | UI_SCROLL_H | UI_SCROLL_STICK, &rbp+.view
    ; Each row on one line, so that only the rows in view need laying out.
    fargs UI_ROW_MONO
    ccall ui_scroll_rows, &rbp+.view, [rbp+.count]
    mov rbx, rax
    mov r12, rdx
    mov qword [rbp+.widest], 0
.row:
    cmp rbx, r12
    jae .rows_done
    cvtsi2sd xmm15, rbx
    mulsd xmm15, [.row_h]
    addsd xmm15, [rbp+.view+ScrollView.y]
    movsd [rbp+.y], xmm15
    mov rax, [app+App.log_rows+Buf.ptr]
    mov r13, [rax+rbx*8]
    fargs [rbp+.view+ScrollView.x], [rbp+.y], UI_SIZE_MONO, 0.0
    ccall ui_label, r13, UI_FONT_MONO, UI_TEXT
    fcalc [rbp+.widest], [rbp+.widest], max, [rax+Text.w]
    inc rbx
    jmp .row
.rows_done:
    cvtsi2sd xmm15, qword [rbp+.count]
    mulsd xmm15, [.row_h]
    movsd [rbp+.h], xmm15
    fargs [rbp+.widest], [rbp+.h]
    call ui_scroll_end
    call ui_modal_end
    cmp qword [rbp+.export], 0
    je .end
    ccall gui_pick, PICK_LOG
.end:
    done
    rodata
    align 8
.row_h: dq UI_ROW_MONO
endproc

; ---------------------------------------------------------------------------
; The depots, in a window of their own

; chips_(words, count; xmm0: x, xmm1: the row's top, xmm2: where the room
; ends): tags in small outlined chips, or a weak "no tags". A tag too long
; for the room left is cut short, and those there is no room for at all
; are counted.
proc chips_
    lvar .x
    lvar .y
    lvar .limit
    lvar .room
    lvar .t
    lvar .r, Rect_size
    lvar .v
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    movsd [rbp+.limit], xmm2
    test r12, r12
    jnz .words
    uitext [rbp+.t], "no tags", UI_FONT_REGULAR, UI_TEXT_WEAK, 12.0
    jmp .plain
.words:
    xor r13d, r13d
.word:
    cmp r13, r12
    jae .end
    ; Keep room for the count, unless this is the last tag.
    fcalc [rbp+.room], [rbp+.limit], sub, [rbp+.x]
    lea rax, [r13+1]
    cmp rax, r12
    jae .last
    fcalc [rbp+.room], [rbp+.room], sub, 40.0
.last:
    fcmp [rbp+.room], 60.0
    jae .chip
    mov rax, r12
    sub rax, r13
    ccall ui_fmt, "+%u", rax
    uitext [rbp+.t], rax, UI_FONT_REGULAR, UI_TEXT_WEAK, 11.0
.plain:
    mov rax, [rbp+.t]
    fcalc [rbp+.v], 18.0, sub, [rax+Text.h], mul, 0.5, add, [rbp+.y]
    uidraw [rbp+.t], [rbp+.x], [rbp+.v]
    jmp .end
.chip:
    ; Less the chip's own margins.
    fcalc [rbp+.room], [rbp+.room], sub, 16.0
    uitext [rbp+.t], [rbx+r13*8], UI_FONT_REGULAR | UI_TEXT_TRUNCATE, UI_TEXT, 11.0, [rbp+.room]
    mov rax, [rbp+.t]
    fcalc [rbp+.r+Rect.x], [rbp+.x]
    fcalc [rbp+.r+Rect.w], [rax+Text.w], add, 14.0
    fcalc [rbp+.r+Rect.h], [rax+Text.h], add, 2.0
    fcalc [rbp+.r+Rect.y], 18.0, sub, [rbp+.r+Rect.h], mul, 0.5, add, [rbp+.y]
    fargs 9.0, 1.0
    mov esi, [ui_vis_noninteractive+WidgetVisuals.bg_stroke]
    ccall ui_stroke_rect, &rbp+.r, rsi, UI_STROKE_INSIDE
    fcalc [rbp+.v], [rbp+.x], add, 7.0
    fcalc [rbp+.r+Rect.y], [rbp+.r+Rect.y], add, 1.0
    uidraw [rbp+.t], [rbp+.v], [rbp+.r+Rect.y]
    fcalc [rbp+.x], [rbp+.x], add, [rbp+.r+Rect.w], add, UI_SPACING_X
    inc r13
    jmp .word
.end:
    done
endproc

; depot_row_(depot, &view, editable; xmm0: its top): a row of the depots
; window: a box to tick, the ID, the tags, the size. Hovering it shows the
; manifest, the package's comment on the depot, and every tag in full, as
; the row may have no room for them all.
proc depot_row_
    lvar .y
    lvar .r, Rect_size
    lvar .id
    lvar .wanted
    lvar .words, Buf_size
    lvar .t
    lvar .v
    lvar .x
    lvar .limit
    lvar .tip, Buf_size
    lvar .bits
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13d, edx
    movsd [rbp+.y], xmm0
    mov r14d, [rbx+Depot.id]
    ; The row as a whole, under its box, for the hover text.
    rset rbp+.r, [r12+ScrollView.x], [rbp+.y], [r12+ScrollView.w], UI_INTERACT_H
    ccall ui_id, "depot row"
    ccall ui_id_mix, rax, r14
    mov [rbp+.id], rax
    ccall ui_interact, rax, &rbp+.r, UI_HOVER
    mov [rbp+.bits], rax
    ; The box to tick.
    ccall gui_skip_has, r14
    xor eax, 1
    mov [rbp+.wanted], rax
    fcalc [rbp+.r+Rect.w], UI_INTERACT_H
    ccall ui_enable_push, r13
    ccall ui_id, "depot tick"
    ccall ui_id_mix, rax, r14
    ccall ui_checkbox, rax, &rbp+.r, &rbp+.wanted
    mov r13d, eax
    call ui_enable_pop
    test r13d, UI_CLICKED
    jz .number
    ccall gui_skip_toggle, r14
.number:
    ccall ui_fmt, "%u", r14
    uitext [rbp+.t], rax, UI_FONT_REGULAR, UI_TEXT, UI_SIZE_BODY
    mov rax, [rbp+.t]
    fcalc [rbp+.v], UI_INTERACT_H, sub, [rax+Text.h], mul, 0.5, add, [rbp+.y]
    fcalc [rbp+.x], [r12+ScrollView.x], add, 26.0
    uidraw [rbp+.t], [rbp+.x], [rbp+.v]
    ; The size, at the right.
    ccall ui_fmt, "%H", [rbx+Depot.size]
    uitext [rbp+.t], rax, UI_FONT_REGULAR, UI_TEXT, UI_SIZE_BODY
    mov rax, [rbp+.t]
    fcalc [rbp+.limit], [r12+ScrollView.x], add, [r12+ScrollView.w], sub, [rax+Text.w]
    uidraw [rbp+.t], [rbp+.limit], [rbp+.v]
    fcalc [rbp+.limit], [rbp+.limit], sub, UI_SPACING_X
    ; The tags, in the room between.
    bufzero rbp+.words
    ccall tagmap_get, &app+App.picker+Picker.tags, r14
    test rax, rax
    jz .chips
    ccall tags_words, rax, &app+App.picker+Picker.names, &rbp+.words
.chips:
    fcalc [rbp+.x], [r12+ScrollView.x], add, 104.0
    fargs [rbp+.x], [rbp+.y], [rbp+.limit]
    mov rsi, [rbp+.words+Buf.len]
    shr rsi, 3
    ccall chips_, [rbp+.words+Buf.ptr], rsi
    test dword [rbp+.bits], UI_HOVERED
    jz .free
    bufzero rbp+.tip
    ccall buf_fmt, &rbp+.tip, "Manifest %u", [rbx+Depot.manifest]
    mov rax, [rbx+Depot.name]
    test rax, rax
    jz .tags
    ccall buf_fmt, &rbp+.tip, `\n%s`, rax
.tags:
    xor r13d, r13d
.tag:
    mov rax, r13
    shl rax, 3
    cmp rax, [rbp+.words+Buf.len]
    jae .tip_done
    add rax, [rbp+.words+Buf.ptr]
    ccall buf_fmt, &rbp+.tip, `\n%s`, [rax]
    inc r13
    jmp .tag
.tip_done:
    ccall ui_tooltip, [rbp+.id], [rbp+.tip+Buf.ptr]
    ccall buf_free, &rbp+.tip
.free:
    ccall words_free, &rbp+.words
    done
endproc

; gui_show_depots(): the depots in a window of its own, in ID order, each
; with its tags and a box to tick it by hand.
proc gui_show_depots
    lvar .body, Rect_size
    lvar .r, Rect_size
    lvar .view, ScrollView_size
    lvar .size, 16
    lvar .t
    lvar .v
    lvar .list
    lvar .count
    lvar .y
    lvar .h
    frame rbx, r12, r13, r14
    call gui_parsed
    test rax, rax
    jz .end
    mov rbx, rax
    cmp dword [app+App.picker+Picker.list_open], 0
    je .end
    lea rdi, [rbp+.size]
    call modal_size_
    ccall ui_id, "depots window"
    fargs [rbp+.size], [rbp+.size+8]
    ccall ui_modal_begin, rax, "Depots", &app+App.picker+Picker.list_open, &rbp+.body
    test eax, eax
    jz .end
    ; How many are chosen, and at the right whether all are listed.
    xor r12d, r12d
    xor r13d, r13d
.count_chosen:
    cmp r12, [rbx+Package.ndepots]
    jae .counted
    mov rax, [rbx+Package.depots]
    mov rax, [rax+r12*8]
    inc r12
    mov edi, [rax+Depot.id]
    call gui_skip_has
    xor eax, 1
    add r13, rax
    jmp .count_chosen
.counted:
    ccall ui_fmt, "%u of %u depots chosen", r13, [rbx+Package.ndepots]
    uitext [rbp+.t], rax, UI_FONT_REGULAR, UI_TEXT_WEAK, UI_SIZE_BODY
    mov rax, [rbp+.t]
    fcalc [rbp+.v], UI_INTERACT_H, sub, [rax+Text.h], mul, 0.5, add, [rbp+.body+Rect.y]
    uidraw [rbp+.t], [rbp+.body+Rect.x], [rbp+.v]
    ccall ui_button_size, "All", 0, &rbp+.size
    fcalc [rbp+.r+Rect.x], [rbp+.body+Rect.x], add, [rbp+.body+Rect.w], sub, [rbp+.size]
    fcalc [rbp+.r+Rect.y], [rbp+.body+Rect.y]
    fcalc [rbp+.r+Rect.w], [rbp+.size]
    fcalc [rbp+.r+Rect.h], UI_INTERACT_H
    ccall ui_id, "depots all"
    mov ecx, [app+App.picker+Picker.list_all]
    ccall ui_selectable, rax, &rbp+.r, "All", rcx
    test eax, UI_CLICKED
    jz .chosen
    mov dword [app+App.picker+Picker.list_all], 1
.chosen:
    ccall ui_button_size, "Chosen", 0, &rbp+.size
    fcalc [rbp+.r+Rect.x], [rbp+.r+Rect.x], sub, UI_SPACING_X, sub, [rbp+.size]
    fcalc [rbp+.r+Rect.w], [rbp+.size]
    ccall ui_id, "depots chosen"
    mov ecx, [app+App.picker+Picker.list_all]
    xor ecx, 1
    ccall ui_selectable, rax, &rbp+.r, "Chosen", rcx
    test eax, UI_CLICKED
    jz .listed
    mov dword [app+App.picker+Picker.list_all], 0
.listed:
    ; The depots listed, in ID order.
    mov rdi, [rbx+Package.ndepots]
    shl rdi, 3
    add rdi, 8
    call ui_alloc
    mov [rbp+.list], rax
    xor r12d, r12d
    xor r13d, r13d
.pick:
    cmp r12, [rbx+Package.ndepots]
    jae .picked
    mov rax, [rbx+Package.depots]
    mov r14, [rax+r12*8]
    inc r12
    cmp dword [app+App.picker+Picker.list_all], 0
    jne .take
    mov edi, [r14+Depot.id]
    call gui_skip_has
    test eax, eax
    jnz .pick
.take:
    ; Put it in its place among those before it.
    mov rax, [rbp+.list]
    mov rcx, r13
.shift:
    test rcx, rcx
    jz .put
    mov rdx, [rax+rcx*8-8]
    mov esi, [rdx+Depot.id]
    cmp esi, [r14+Depot.id]
    jbe .put
    mov [rax+rcx*8], rdx
    dec rcx
    jmp .shift
.put:
    mov [rax+rcx*8], r14
    inc r13
    jmp .pick
.picked:
    mov [rbp+.count], r13
    fcalc [rbp+.r+Rect.x], [rbp+.body+Rect.x]
    fcalc [rbp+.r+Rect.y], [rbp+.body+Rect.y], add, 21.0
    fcalc [rbp+.r+Rect.w], [rbp+.body+Rect.w]
    fcalc [rbp+.r+Rect.h], [rbp+.body+Rect.h], sub, 21.0, max, 0.0
    fargs 6.0
    ccall ui_fill_rect, &rbp+.r, UI_EXTREME_BG
    fcalc [rbp+.r+Rect.x], [rbp+.r+Rect.x], add, 8.0
    fcalc [rbp+.r+Rect.y], [rbp+.r+Rect.y], add, 8.0
    fcalc [rbp+.r+Rect.w], [rbp+.r+Rect.w], sub, 16.0, max, 0.0
    fcalc [rbp+.r+Rect.h], [rbp+.r+Rect.h], sub, 16.0, max, 0.0
    ccall ui_id, "depot rows"
    ccall ui_scroll_begin, rax, &rbp+.r, UI_SCROLL_V, &rbp+.view
    fargs 21.0
    ccall ui_scroll_rows, &rbp+.view, [rbp+.count]
    mov r12, rax
    mov r13, rdx
    xor r14d, r14d
    cmp dword [fst+FrameState.downloading], 0
    sete r14b
.row:
    cmp r12, r13
    jae .rows_done
    cvtsi2sd xmm0, r12
    mulsd xmm0, [.pitch]
    addsd xmm0, [rbp+.view+ScrollView.y]
    mov rax, [rbp+.list]
    ccall depot_row_, [rax+r12*8], &rbp+.view, r14
    inc r12
    jmp .row
.rows_done:
    cvtsi2sd xmm15, qword [rbp+.count]
    mulsd xmm15, [.pitch]
    movsd [rbp+.h], xmm15
    fargs [rbp+.view+ScrollView.w], [rbp+.h]
    call ui_scroll_end
    call ui_modal_end
.end:
    done
    rodata
    align 8
.pitch: dq 21.0
endproc

; ---------------------------------------------------------------------------
; The edges

; gui_edge_at(&room; xmm0: x, xmm1: y) -> which way a press there resizes a
; window that fills `room`: UI_EDGE_*, or -1 unless it is within EDGE of an
; edge, and both ways within CORNER of a corner along it.
section .text
public gui_edge_at
gui_edge_at:
    movsd xmm2, xmm0
    subsd xmm2, [rdi+Rect.x]        ; west
    movsd xmm3, [rdi+Rect.x]
    addsd xmm3, [rdi+Rect.w]
    subsd xmm3, xmm0                ; east
    movsd xmm4, xmm1
    subsd xmm4, [rdi+Rect.y]        ; north
    movsd xmm5, [rdi+Rect.y]
    addsd xmm5, [rdi+Rect.h]
    subsd xmm5, xmm1                ; south
    movsd xmm6, xmm2
    minsd xmm6, xmm3
    minsd xmm6, xmm4
    minsd xmm6, xmm5
    mov eax, -1
    comisd xmm6, [.edge]
    jae .end
    movsd xmm7, [.corner]
    xor ecx, ecx                    ; 1: north, 2: south, 4: west, 8: east
    comisd xmm4, xmm7
    jae .south
    or ecx, 1
.south:
    comisd xmm5, xmm7
    jae .west
    or ecx, 2
.west:
    comisd xmm2, xmm7
    jae .east
    or ecx, 4
.east:
    comisd xmm3, xmm7
    jae .which
    or ecx, 8
.which:
    mov eax, UI_EDGE_NW
    mov edx, ecx
    and edx, 5
    cmp edx, 5
    je .end
    mov eax, UI_EDGE_NE
    mov edx, ecx
    and edx, 9
    cmp edx, 9
    je .end
    mov eax, UI_EDGE_SW
    mov edx, ecx
    and edx, 6
    cmp edx, 6
    je .end
    mov eax, UI_EDGE_SE
    mov edx, ecx
    and edx, 10
    cmp edx, 10
    je .end
    mov eax, UI_EDGE_N
    test ecx, 1
    jnz .end
    mov eax, UI_EDGE_S
    test ecx, 2
    jnz .end
    mov eax, UI_EDGE_W
    test ecx, 4
    jnz .end
    mov eax, UI_EDGE_E
.end:
    ret
    rodata
    align 8
.edge:   dq EDGE
.corner: dq CORNER
    section .text

; gui_resize_edges(): the borders the system would have drawn: a strip
; along each edge of the window, where the pointer shows which way a press
; resizes it. They lie over everything else, so that a press there reaches
; nothing underneath. A window that fills the screen has none.
proc gui_resize_edges
    lvar .room, Rect_size
    lvar .r, Rect_size
    frame rbx, r12
    cmp dword [ui_in+UiInput.maximized], 0
    jne .end
    cmp dword [ui_in+UiInput.fullscreen], 0
    jne .end
    rset rbp+.room, 0.0, 0.0, [ui_in+UiInput.w], [ui_in+UiInput.h]
    xor ebx, ebx
.strip:
    rset rbp+.r, 0.0, 0.0, [ui_in+UiInput.w], [ui_in+UiInput.h]
    cmp ebx, 0
    jne .not_north
    fcalc [rbp+.r+Rect.h], EDGE
    jmp .claim
.not_north:
    cmp ebx, 1
    jne .not_south
    fcalc [rbp+.r+Rect.y], [ui_in+UiInput.h], sub, EDGE
    fcalc [rbp+.r+Rect.h], EDGE
    jmp .claim
.not_south:
    cmp ebx, 2
    jne .east
    fcalc [rbp+.r+Rect.w], EDGE
    jmp .claim
.east:
    fcalc [rbp+.r+Rect.x], [ui_in+UiInput.w], sub, EDGE
    fcalc [rbp+.r+Rect.w], EDGE
.claim:
    ccall ui_id, "edge"
    ccall ui_id_mix, rax, rbx
    ccall ui_interact, rax, &rbp+.r, UI_CLICK | UI_DRAG
    test eax, UI_HOVERED
    jz .next
    fargs [ui_in+UiInput.mx], [ui_in+UiInput.my]
    lea rdi, [rbp+.room]
    call gui_edge_at
    test eax, eax
    js .next
    mov r12d, eax
    lea edi, [rax+UI_CURSOR_N]
    call ui_set_cursor
    cmp dword [ui_in+UiInput.pressed], 0
    je .next
    ccall ui_start_resize, r12
.next:
    inc ebx
    cmp ebx, 4
    jb .strip
.end:
    done
endproc
