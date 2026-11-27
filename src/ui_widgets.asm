; ui_widgets.asm - the things egui gives a program ready-made: buttons,
; links, boxes to tick, a text field, scroll areas, modals, tooltips and a
; spinner. Each draws itself in the rectangle it is given and says what the
; pointer did to it. Their looks follow egui's dark theme.

%define MODULE_UI
%define UI_PART_WIDGETS
%include "ui.inc"

cextern sin

; What a scroll area keeps from frame to frame, under its id.
struc ScrollState
    .off_x:     resq 1
    .off_y:     resq 1
    .content_w: resq 1
    .content_h: resq 1
    .seen:      resd 1              ; ui_scroll_end has run at least once
    .at_bottom: resd 1
endstruc

; A scroll area that has begun and not ended.
struc ScrollFrame
    .st:        resq 1
    .id:        resq 1
    .rect:      resb Rect_size
    .view_w:    resq 1
    .view_h:    resq 1
    .flags:     resq 1
endstruc

; Where a modal was dragged to, from the middle of the window.
struc ModalState
    .off_x:     resq 1
    .off_y:     resq 1
endstruc

section .rodata
    align 8
global ui_style_button:data hidden
global ui_style_big:data hidden
ui_style_button:
    dd UI_FONT_REGULAR, 0, 0, 0
    dq 13.0, 2.0, 0.0, 18.0
ui_style_big:
    dd UI_FONT_BOLD, UI_WHITE, 0, UI_BUTTON_ACCENT
    dq 17.0, 8.0, 140.0, 40.0

f_zero:         dq 0.0
f_half:         dq 0.5
f_one:          dq 1.0
f_two:          dq 2.0
f_three:        dq 3.0
f_four:         dq 4.0
f_six:          dq 6.0
f_seven:        dq 7.0
f_eight:        dq 8.0
f_ten:          dq 10.0
f_twelve:       dq 12.0
f_sixteen:      dq 16.0
f_scale:        dq 1024.0
f_1000:         dq 1000.0
f_2pi:          dq 6.283185307179586
f_spin:         dq 4.1887902047863905   ; 240 degrees
f_tip_delay:    dq 0.5
f_tip_width:    dq 400.0
f_13:           dq 13.0
f_18:           dq 18.0
f_title_h:      dq 32.0
f_modal_w:      dq 16.0
f_modal_h:      dq 44.0
f_body_top:     dq 38.0
f_bar_room:     dq 10.0

section .text

; ---------------------------------------------------------------------------
; Buttons

; ui_button(id, &rect, text, style or 0) -> UI_* bits.
proc ui_button
    lvar .resp
    lvar .r, Rect_size
    frame rbx, r12, r13, r14
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    test r14, r14
    jnz .styled
    lea r14, [ui_style_button]
.styled:
    ccall ui_interact, rdi, r12, UI_CLICK
    mov [rbp+.resp], rax
    ccall ui_visible, r12
    test eax, eax
    jz .end
    ccall ui_visuals, [rbp+.resp]
    mov rbx, rax
    ; Under the pointer it is drawn a little larger.
    movsd xmm0, [rbx+WidgetVisuals.expansion]
    movsd xmm1, [r12+Rect.x]
    subsd xmm1, xmm0
    movsd [rbp+.r+Rect.x], xmm1
    movsd xmm1, [r12+Rect.y]
    subsd xmm1, xmm0
    movsd [rbp+.r+Rect.y], xmm1
    addsd xmm0, xmm0
    movsd xmm1, [r12+Rect.w]
    addsd xmm1, xmm0
    movsd [rbp+.r+Rect.w], xmm1
    movsd xmm1, [r12+Rect.h]
    addsd xmm1, xmm0
    movsd [rbp+.r+Rect.h], xmm1
    mov esi, [r14+ButtonStyle.fill]
    test dword [r14+ButtonStyle.flags], UI_BUTTON_ACCENT
    jz .fill
    call ui_accent
    mov esi, eax
.fill:
    test esi, esi
    jnz .filled
    mov esi, [rbx+WidgetVisuals.weak_bg_fill]
.filled:
    movsd xmm0, [r14+ButtonStyle.radius]
    ccall ui_fill_rect, &rbp+.r, rsi
    movsd xmm1, [rbx+WidgetVisuals.bg_stroke_w]
    comisd xmm1, [f_zero]
    jbe .text
    movsd xmm0, [r14+ButtonStyle.radius]
    mov esi, [rbx+WidgetVisuals.bg_stroke]
    ccall ui_stroke_rect, &rbp+.r, rsi, UI_STROKE_INSIDE
.text:
    mov edx, [r14+ButtonStyle.text_color]
    test edx, edx
    jnz .coloured
    mov edx, [rbx+WidgetVisuals.fg_stroke]
.coloured:
    mov esi, [r14+ButtonStyle.font]
    movsd xmm0, [r14+ButtonStyle.size]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    ccall ui_text, r13, rsi, rdx
    movsd xmm0, [r12+Rect.w]
    subsd xmm0, [rax+Text.w]
    mulsd xmm0, [f_half]
    addsd xmm0, [r12+Rect.x]
    movsd xmm1, [r12+Rect.h]
    subsd xmm1, [rax+Text.h]
    mulsd xmm1, [f_half]
    addsd xmm1, [r12+Rect.y]
    ccall ui_text_draw, rax, 0
.end:
    mov eax, [rbp+.resp]
    done
endproc

; ui_button_size(text, style or 0, &size): the width and height the button
; wants: its text, egui's padding round it, and the style's least size.
proc ui_button_size
    frame rbx, r12
    mov r12, rdx
    mov rbx, rsi
    test rbx, rbx
    jnz .styled
    lea rbx, [ui_style_button]
.styled:
    mov esi, [rbx+ButtonStyle.font]
    movsd xmm0, [rbx+ButtonStyle.size]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    ccall ui_text, rdi, rsi, UI_WHITE
    movsd xmm0, [rax+Text.w]
    addsd xmm0, [f_eight]
    maxsd xmm0, [rbx+ButtonStyle.min_w]
    movsd [r12], xmm0
    movsd xmm0, [rax+Text.h]
    addsd xmm0, [f_two]
    maxsd xmm0, [rbx+ButtonStyle.min_h]
    movsd [r12+8], xmm0
    done
endproc

; ui_link(id, text, font, &rect or 0; xmm0: x, xmm1: y, xmm2: font size)
; -> UI_* bits. Text to click, in the hyperlink colour.
proc ui_link
    lvar .r, Rect_size
    lvar .resp
    lvar .line, 32
    frame rbx, r12, r13
    mov r12, rdi
    mov r13, rcx
    movsd [rbp+.r+Rect.x], xmm0
    movsd [rbp+.r+Rect.y], xmm1
    movsd xmm0, xmm2
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    mov rdi, rsi
    mov esi, edx
    mov edx, UI_HYPERLINK
    call ui_text
    mov rbx, rax
    mov rax, [rbx+Text.w]
    mov [rbp+.r+Rect.w], rax
    mov rax, [rbx+Text.h]
    mov [rbp+.r+Rect.h], rax
    ccall ui_interact, r12, &rbp+.r, UI_CLICK
    mov [rbp+.resp], rax
    movsd xmm0, [rbp+.r+Rect.x]
    movsd xmm1, [rbp+.r+Rect.y]
    ccall ui_text_draw, rbx, 0
    test dword [rbp+.resp], UI_HOVERED
    jz .out
    ; Underlined, a point and a half under the line it is written on.
    movsd xmm0, [rbp+.r+Rect.x]
    movsd [rbp+.line], xmm0
    addsd xmm0, [rbx+Text.w]
    movsd [rbp+.line+16], xmm0
    movsd xmm0, [rbp+.r+Rect.y]
    addsd xmm0, [rbx+Text.ascent]
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    addsd xmm0, [f_one]
    addsd xmm0, [f_half]
    movsd [rbp+.line+8], xmm0
    movsd [rbp+.line+24], xmm0
    movsd xmm0, [f_one]
    ccall ui_line, &rbp+.line, 2, UI_HYPERLINK
    ccall ui_set_cursor, UI_CURSOR_POINTER
.out:
    test r13, r13
    jz .end
    movdqu xmm0, [rbp+.r]
    movdqu xmm1, [rbp+.r+16]
    movdqu [r13], xmm0
    movdqu [r13+16], xmm1
.end:
    mov eax, [rbp+.resp]
    done
endproc

; ui_checkbox(id, &rect, &value) -> UI_* bits. A box to tick, in the middle
; of the rectangle; a click turns the dword at `value` over.
proc ui_checkbox
    lvar .resp
    lvar .r, Rect_size
    lvar .tick, 48
    lvar .cx
    lvar .cy
    frame rbx, r12, r13
    mov r12, rsi
    mov r13, rdx
    ccall ui_interact, rdi, r12, UI_CLICK
    mov [rbp+.resp], rax
    test eax, UI_CLICKED
    jz .draw
    xor dword [r13], 1
    cmp dword [r13], 1
    jbe .draw
    mov dword [r13], 0              ; whatever it was, it is a truth value now
.draw:
    ccall ui_visible, r12
    test eax, eax
    jz .end
    ccall ui_visuals, [rbp+.resp]
    mov rbx, rax
    movsd xmm0, [r12+Rect.w]
    mulsd xmm0, [f_half]
    addsd xmm0, [r12+Rect.x]
    movsd [rbp+.cx], xmm0
    movsd xmm1, [r12+Rect.h]
    mulsd xmm1, [f_half]
    addsd xmm1, [r12+Rect.y]
    movsd [rbp+.cy], xmm1
    ; The box: 14 points, and a little more under the pointer.
    movsd xmm2, [f_seven]
    addsd xmm2, [rbx+WidgetVisuals.expansion]
    subsd xmm0, xmm2
    subsd xmm1, xmm2
    addsd xmm2, xmm2
    movsd [rbp+.r+Rect.x], xmm0
    movsd [rbp+.r+Rect.y], xmm1
    movsd [rbp+.r+Rect.w], xmm2
    movsd [rbp+.r+Rect.h], xmm2
    movsd xmm0, [f_two]
    mov esi, [rbx+WidgetVisuals.bg_fill]
    ccall ui_fill_rect, &rbp+.r, rsi
    movsd xmm1, [rbx+WidgetVisuals.bg_stroke_w]
    comisd xmm1, [f_zero]
    jbe .tick_
    movsd xmm0, [f_two]
    mov esi, [rbx+WidgetVisuals.bg_stroke]
    ccall ui_stroke_rect, &rbp+.r, rsi, UI_STROKE_INSIDE
.tick_:
    cmp dword [r13], 0
    je .end
    ; The tick, in the 8 points at the box's middle.
    movsd xmm0, [rbp+.cx]
    movsd xmm1, [rbp+.cy]
    movsd xmm2, xmm0
    subsd xmm2, [f_four]
    movsd [rbp+.tick], xmm2
    movsd [rbp+.tick+8], xmm1
    movsd xmm2, xmm0
    subsd xmm2, [f_one]
    movsd [rbp+.tick+16], xmm2
    movsd xmm2, xmm1
    addsd xmm2, [f_four]
    movsd [rbp+.tick+24], xmm2
    addsd xmm0, [f_four]
    movsd [rbp+.tick+32], xmm0
    subsd xmm1, [f_four]
    movsd [rbp+.tick+40], xmm1
    movsd xmm0, [rbx+WidgetVisuals.fg_stroke_w]
    maxsd xmm0, [f_one]
    mov edx, [rbx+WidgetVisuals.fg_stroke]
    ccall ui_line, &rbp+.tick, 3, rdx
.end:
    mov eax, [rbp+.resp]
    done
endproc

; ui_selectable(id, &rect, text, selected) -> UI_* bits. A word to click
; that is lit with the accent colour while it is the one selected.
proc ui_selectable
    lvar .resp
    lvar .r, Rect_size
    frame rbx, r12, r13, r14
    mov r12, rsi
    mov r13, rdx
    mov r14d, ecx
    ccall ui_interact, rdi, r12, UI_CLICK
    mov [rbp+.resp], rax
    ccall ui_visible, r12
    test eax, eax
    jz .end
    ccall ui_visuals, [rbp+.resp]
    mov rbx, rax
    test r14d, r14d
    jnz .lit
    test dword [rbp+.resp], UI_HOVERED | UI_PRESSED
    jz .text
.lit:
    movsd xmm0, [rbx+WidgetVisuals.expansion]
    movsd xmm1, [r12+Rect.x]
    subsd xmm1, xmm0
    movsd [rbp+.r+Rect.x], xmm1
    movsd xmm1, [r12+Rect.y]
    subsd xmm1, xmm0
    movsd [rbp+.r+Rect.y], xmm1
    addsd xmm0, xmm0
    movsd xmm1, [r12+Rect.w]
    addsd xmm1, xmm0
    movsd [rbp+.r+Rect.w], xmm1
    movsd xmm1, [r12+Rect.h]
    addsd xmm1, xmm0
    movsd [rbp+.r+Rect.h], xmm1
    mov esi, [rbx+WidgetVisuals.weak_bg_fill]
    test r14d, r14d
    jz .fill
    call ui_accent
    mov esi, eax
.fill:
    movsd xmm0, [f_two]
    ccall ui_fill_rect, &rbp+.r, rsi
    movsd xmm1, [rbx+WidgetVisuals.bg_stroke_w]
    comisd xmm1, [f_zero]
    jbe .text
    movsd xmm0, [f_two]
    mov esi, [rbx+WidgetVisuals.bg_stroke]
    ccall ui_stroke_rect, &rbp+.r, rsi, UI_STROKE_INSIDE
.text:
    mov edx, [rbx+WidgetVisuals.fg_stroke]
    test r14d, r14d
    jz .coloured
    mov edx, UI_SELECTION_STROKE
.coloured:
    movsd xmm0, [f_13]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    ccall ui_text, r13, UI_FONT_REGULAR, rdx
    movsd xmm0, [r12+Rect.w]
    subsd xmm0, [rax+Text.w]
    mulsd xmm0, [f_half]
    addsd xmm0, [r12+Rect.x]
    movsd xmm1, [r12+Rect.h]
    subsd xmm1, [rax+Text.h]
    mulsd xmm1, [f_half]
    addsd xmm1, [r12+Rect.y]
    ccall ui_text_draw, rax, 0
.end:
    mov eax, [rbp+.resp]
    done
endproc

; ui_spinner(&rect): an arc that turns, to say that something is under
; way. It asks for the next frame itself.
proc ui_spinner
    lvar .cx
    lvar .cy
    lvar .r
    lvar .from
    lvar .to
    frame rbx
    mov rbx, rdi
    movsd xmm0, [rbx+Rect.w]
    mulsd xmm0, [f_half]
    movsd xmm2, xmm0
    addsd xmm0, [rbx+Rect.x]
    movsd [rbp+.cx], xmm0
    movsd xmm1, [rbx+Rect.h]
    mulsd xmm1, [f_half]
    minsd xmm2, xmm1
    addsd xmm1, [rbx+Rect.y]
    movsd [rbp+.cy], xmm1
    subsd xmm2, [f_two]
    maxsd xmm2, [f_one]
    movsd [rbp+.r], xmm2
    ; As egui turns it: once round a second, its length swelling and shrinking.
    movsd xmm0, [ui_in+UiInput.time]
    call sin wrt ..plt
    mulsd xmm0, [f_spin]
    movsd xmm1, [ui_in+UiInput.time]
    mulsd xmm1, [f_2pi]
    addsd xmm0, xmm1
    movsd xmm2, xmm1
    minsd xmm2, xmm0
    maxsd xmm1, xmm0
    movsd [rbp+.from], xmm2
    movsd [rbp+.to], xmm1
    ccall ui_source_, UI_TEXT_STRONG
    ccall cairo_new_sub_path, [ui_s+UiState.cr]
    crcall cairo_arc, [rbp+.cx], [rbp+.cy], [rbp+.r], [rbp+.from], [rbp+.to]
    crcall cairo_set_line_width, [f_three]
    ccall cairo_stroke, [ui_s+UiState.cr]
    call ui_request_repaint
    done
endproc

; ---------------------------------------------------------------------------
; Tooltips

; ui_tooltip(id, text): show the text by the pointer once it has been on
; that id's claim for half a second.
proc ui_tooltip
    frame rbx
    mov rbx, rsi
    cmp rdi, [ui_s+UiState.hot_id]
    jne .end
    cmp dword [ui_in+UiInput.has_pointer], 0
    je .end
    cmp dword [ui_in+UiInput.down], 0
    jne .end
    movsd xmm0, [ui_in+UiInput.time]
    subsd xmm0, [ui_s+UiState.hot_since]
    movsd xmm1, [f_tip_delay]
    comisd xmm0, xmm1
    jae .show
    ; Not yet: come back when it is time.
    subsd xmm1, xmm0
    mulsd xmm1, [f_1000]
    cvttsd2si edi, xmm1
    add edi, 2
    call ui_request_repaint_after
    done
.show:
    ccall ui_strdup, rbx
    mov [ui_s+UiState.tip], rax
.end:
    done
endproc

; Draw the frame's tooltip, over everything else.
proc ui_tooltip_draw_
    lvar .r, Rect_size
    lvar .text
    frame rbx
    mov rdi, [ui_s+UiState.tip]
    test rdi, rdi
    jz .end
    movsd xmm0, [f_one]
    movsd [ui_s+UiState.opacity], xmm0
    movsd xmm0, [f_13]
    movsd xmm1, [f_tip_width]
    pxor xmm2, xmm2
    ccall ui_text, rdi, UI_FONT_REGULAR | UI_TEXT_WRAP, UI_TEXT
    mov rbx, rax
    movsd xmm0, [rbx+Text.w]
    addsd xmm0, [f_twelve]
    movsd [rbp+.r+Rect.w], xmm0
    movsd xmm1, [rbx+Text.h]
    addsd xmm1, [f_eight]
    movsd [rbp+.r+Rect.h], xmm1
    ; Below and right of the pointer, but inside the window.
    movsd xmm2, [ui_in+UiInput.mx]
    addsd xmm2, [f_twelve]
    movsd xmm3, [ui_in+UiInput.w]
    subsd xmm3, xmm0
    subsd xmm3, [f_two]
    minsd xmm2, xmm3
    maxsd xmm2, [f_zero]
    cvtsd2si rax, xmm2
    cvtsi2sd xmm2, rax
    movsd [rbp+.r+Rect.x], xmm2
    movsd xmm2, [ui_in+UiInput.my]
    addsd xmm2, [f_sixteen]
    movsd xmm3, xmm2
    addsd xmm3, xmm1
    comisd xmm3, [ui_in+UiInput.h]
    jbe .placed
    movsd xmm2, [ui_in+UiInput.my]
    subsd xmm2, xmm1
    subsd xmm2, [f_four]
.placed:
    maxsd xmm2, [f_zero]
    cvtsd2si rax, xmm2
    cvtsi2sd xmm2, rax
    movsd [rbp+.r+Rect.y], xmm2
    movsd xmm0, [f_four]
    ccall ui_fill_rect, &rbp+.r, UI_PANEL
    movsd xmm0, [f_four]
    movsd xmm1, [f_one]
    ccall ui_stroke_rect, &rbp+.r, UI_WINDOW_STROKE, UI_STROKE_INSIDE
    movsd xmm0, [rbp+.r+Rect.x]
    addsd xmm0, [f_six]
    movsd xmm1, [rbp+.r+Rect.y]
    addsd xmm1, [f_four]
    ccall ui_text_draw, rbx, 0
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Scroll areas

; ui_scroll_begin(id, &rect, flags, &view): a scroll area fills the
; rectangle. The content is as large as ui_scroll_end was told last frame;
; `view` says where to draw it now.
proc ui_scroll_begin
    lvar .f, ScrollFrame_size
    lvar .vr, Rect_size
    lvar .max_x
    lvar .max_y
    lvar .ent
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov r15, rcx
    ccall ui_state, r12, ScrollState_size
    mov rbx, rax
    ; How much shows: all of the rectangle, less the room of a solid bar.
    movsd xmm0, [r13+Rect.w]
    movsd xmm1, [r13+Rect.h]
    xor ecx, ecx                    ; which ways there is somewhere to go
    test r14d, UI_SCROLL_V
    jz .needs_h
    movsd xmm2, [rbx+ScrollState.content_h]
    subsd xmm2, [f_half]
    comisd xmm2, xmm1
    jbe .needs_h
    or ecx, UI_ENT_SCROLL_V
    test r14d, UI_SCROLL_SOLID
    jz .needs_h
    subsd xmm0, [f_bar_room]
.needs_h:
    test r14d, UI_SCROLL_H
    jz .sized
    movsd xmm2, [rbx+ScrollState.content_w]
    subsd xmm2, [f_half]
    comisd xmm2, xmm0
    jbe .sized
    or ecx, UI_ENT_SCROLL_H
    test r14d, UI_SCROLL_SOLID
    jz .sized
    subsd xmm1, [f_bar_room]
.sized:
    maxsd xmm0, [f_zero]
    maxsd xmm1, [f_zero]
    movsd [rbp+.f+ScrollFrame.view_w], xmm0
    movsd [rbp+.f+ScrollFrame.view_h], xmm1
    mov [rbp+.ent], rcx
    ; How far it can go.
    movsd xmm2, [rbx+ScrollState.content_w]
    subsd xmm2, xmm0
    maxsd xmm2, [f_zero]
    movsd [rbp+.max_x], xmm2
    movsd xmm3, [rbx+ScrollState.content_h]
    subsd xmm3, xmm1
    maxsd xmm3, [f_zero]
    movsd [rbp+.max_y], xmm3
    ; A log stays at its end while it is there.
    test r14d, UI_SCROLL_STICK
    jz .wheel
    cmp dword [rbx+ScrollState.seen], 0
    je .stick
    cmp dword [rbx+ScrollState.at_bottom], 0
    je .wheel
.stick:
    movsd [rbx+ScrollState.off_y], xmm3
.wheel:
    cmp r12, [ui_s+UiState.wheel_id]
    jne .clamp
    test r14d, UI_SCROLL_V
    jz .wheel_h
    movsd xmm4, [rbx+ScrollState.off_y]
    addsd xmm4, [ui_in+UiInput.wheel_y]
    movsd [rbx+ScrollState.off_y], xmm4
.wheel_h:
    test r14d, UI_SCROLL_H
    jz .clamp
    movsd xmm4, [rbx+ScrollState.off_x]
    addsd xmm4, [ui_in+UiInput.wheel_x]
    movsd [rbx+ScrollState.off_x], xmm4
.clamp:
    movsd xmm4, [rbx+ScrollState.off_x]
    minsd xmm4, xmm2
    maxsd xmm4, [f_zero]
    movsd [rbx+ScrollState.off_x], xmm4
    movsd xmm5, [rbx+ScrollState.off_y]
    minsd xmm5, xmm3
    maxsd xmm5, [f_zero]
    movsd [rbx+ScrollState.off_y], xmm5
    xor eax, eax
    subsd xmm3, [f_one]
    comisd xmm5, xmm3
    setae al
    mov [rbx+ScrollState.at_bottom], eax
    ; Tell the caller where the content goes, on whole pixels.
    movsd [r15+ScrollView.off_x], xmm4
    movsd [r15+ScrollView.off_y], xmm5
    movsd xmm0, [r13+Rect.x]
    subsd xmm0, xmm4
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [r15+ScrollView.x], xmm0
    movsd xmm0, [r13+Rect.y]
    subsd xmm0, xmm5
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [r15+ScrollView.y], xmm0
    mov rax, [rbp+.f+ScrollFrame.view_w]
    mov [r15+ScrollView.w], rax
    mov [rbp+.vr+Rect.w], rax
    mov rax, [rbp+.f+ScrollFrame.view_h]
    mov [r15+ScrollView.h], rax
    mov [rbp+.vr+Rect.h], rax
    mov rax, [r13+Rect.x]
    mov [rbp+.vr+Rect.x], rax
    mov rax, [r13+Rect.y]
    mov [rbp+.vr+Rect.y], rax
    ; The area's claim, which is what the wheel finds.
    ccall ui_claim_, r12, r13, [rbp+.ent]
    ccall ui_clip_push, &rbp+.vr
    mov [rbp+.f+ScrollFrame.st], rbx
    mov [rbp+.f+ScrollFrame.id], r12
    movdqu xmm0, [r13]
    movdqu xmm1, [r13+16]
    movdqu [rbp+.f+ScrollFrame.rect], xmm0
    movdqu [rbp+.f+ScrollFrame.rect+16], xmm1
    mov [rbp+.f+ScrollFrame.flags], r14
    ccall buf_put, &ui_s+UiState.scrolls, &rbp+.f, ScrollFrame_size
    done
endproc

; ui_scroll_end(xmm0: the content's width, xmm1: its height): the content
; of the scroll area begun last is drawn. Draws its bars.
proc ui_scroll_end
    lvar .f, ScrollFrame_size
    frame rbx
    mov rax, [ui_s+UiState.scrolls+Buf.len]
    cmp rax, ScrollFrame_size
    jb .end
    sub rax, ScrollFrame_size
    mov [ui_s+UiState.scrolls+Buf.len], rax
    add rax, [ui_s+UiState.scrolls+Buf.ptr]
    mov rbx, [rax+ScrollFrame.st]
    movsd [rbx+ScrollState.content_w], xmm0
    movsd [rbx+ScrollState.content_h], xmm1
    mov dword [rbx+ScrollState.seen], 1
    ccall memcpy, &rbp+.f, rax, ScrollFrame_size
    call ui_clip_pop
    test dword [rbp+.f+ScrollFrame.flags], UI_SCROLL_V
    jz .across
    ccall ui_scroll_bar_, &rbp+.f, 0
.across:
    test dword [rbp+.f+ScrollFrame.flags], UI_SCROLL_H
    jz .end
    ccall ui_scroll_bar_, &rbp+.f, 1
.end:
    done
endproc

; The bar of a scroll area along one axis (0: down its right edge, 1: along
; its bottom): drawn if the content is longer than what shows, and dragged
; or pressed to scroll.
proc ui_scroll_bar_
    lvar .track, Rect_size
    lvar .handle, Rect_size
    lvar .view
    lvar .content
    lvar .max
    lvar .off
    lvar .start
    lvar .len
    lvar .hlen
    lvar .travel
    lvar .pointer
    lvar .delta
    lvar .thick
    lvar .resp
    lvar .old
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12d, esi
    mov r13, [rbx+ScrollFrame.st]
    test r12d, r12d
    jnz .horizontal
    mov rax, [rbx+ScrollFrame.view_h]
    mov [rbp+.view], rax
    mov rax, [r13+ScrollState.content_h]
    mov [rbp+.content], rax
    mov rax, [r13+ScrollState.off_y]
    mov [rbp+.off], rax
    mov rax, [ui_in+UiInput.my]
    mov [rbp+.pointer], rax
    mov rax, [ui_in+UiInput.dy]
    mov [rbp+.delta], rax
    ; The track: the last 10 points of the width, the height that shows.
    movsd xmm0, [rbx+ScrollFrame.rect+Rect.x]
    addsd xmm0, [rbx+ScrollFrame.rect+Rect.w]
    subsd xmm0, [f_ten]
    movsd [rbp+.track+Rect.x], xmm0
    movsd xmm0, [rbx+ScrollFrame.rect+Rect.y]
    addsd xmm0, [f_two]
    movsd [rbp+.track+Rect.y], xmm0
    movsd [rbp+.start], xmm0
    movsd xmm0, [f_ten]
    movsd [rbp+.track+Rect.w], xmm0
    movsd xmm0, [rbx+ScrollFrame.view_h]
    subsd xmm0, [f_four]
    movsd [rbp+.track+Rect.h], xmm0
    movsd [rbp+.len], xmm0
    jmp .measured
.horizontal:
    mov rax, [rbx+ScrollFrame.view_w]
    mov [rbp+.view], rax
    mov rax, [r13+ScrollState.content_w]
    mov [rbp+.content], rax
    mov rax, [r13+ScrollState.off_x]
    mov [rbp+.off], rax
    mov rax, [ui_in+UiInput.mx]
    mov [rbp+.pointer], rax
    mov rax, [ui_in+UiInput.dx]
    mov [rbp+.delta], rax
    movsd xmm0, [rbx+ScrollFrame.rect+Rect.x]
    addsd xmm0, [f_two]
    movsd [rbp+.track+Rect.x], xmm0
    movsd [rbp+.start], xmm0
    movsd xmm0, [rbx+ScrollFrame.rect+Rect.y]
    addsd xmm0, [rbx+ScrollFrame.rect+Rect.h]
    subsd xmm0, [f_ten]
    movsd [rbp+.track+Rect.y], xmm0
    movsd xmm0, [f_ten]
    movsd [rbp+.track+Rect.h], xmm0
    movsd xmm0, [rbx+ScrollFrame.view_w]
    subsd xmm0, [f_four]
    movsd [rbp+.track+Rect.w], xmm0
    movsd [rbp+.len], xmm0
.measured:
    movsd xmm0, [rbp+.content]
    subsd xmm0, [rbp+.view]
    movsd [rbp+.max], xmm0
    comisd xmm0, [f_half]
    jbe .end
    movsd xmm1, [rbp+.len]
    comisd xmm1, [f_sixteen]
    jbe .end
    ; The handle is as much of the track as the view is of the content.
    movsd xmm0, [rbp+.len]
    mulsd xmm0, [rbp+.view]
    divsd xmm0, [rbp+.content]
    maxsd xmm0, [f_sixteen]
    minsd xmm0, [rbp+.len]
    movsd [rbp+.hlen], xmm0
    movsd xmm1, [rbp+.len]
    subsd xmm1, xmm0
    movsd [rbp+.travel], xmm1
    mov rax, [rbp+.off]
    mov [rbp+.old], rax

    mov esi, r12d
    add esi, 0x5ba0
    ccall ui_id_mix, [rbx+ScrollFrame.id], rsi
    ccall ui_interact, rax, &rbp+.track, UI_CLICK
    mov [rbp+.resp], rax
    movsd xmm1, [rbp+.travel]
    comisd xmm1, [f_zero]
    jbe .draw
    test eax, UI_PRESS_STARTED
    jz .drag
    ; A press beside the handle brings the handle's middle there.
    movsd xmm0, [rbp+.off]
    divsd xmm0, [rbp+.max]
    mulsd xmm0, [rbp+.travel]
    addsd xmm0, [rbp+.start]
    movsd xmm2, [rbp+.pointer]
    comisd xmm2, xmm0
    jb .jump
    addsd xmm0, [rbp+.hlen]
    comisd xmm2, xmm0
    jbe .moved
.jump:
    movsd xmm0, [rbp+.hlen]
    mulsd xmm0, [f_half]
    subsd xmm2, xmm0
    subsd xmm2, [rbp+.start]
    divsd xmm2, [rbp+.travel]
    mulsd xmm2, [rbp+.max]
    movsd [rbp+.off], xmm2
    jmp .moved
.drag:
    test eax, UI_PRESSED
    jz .draw
    movsd xmm0, [rbp+.delta]
    divsd xmm0, [rbp+.travel]
    mulsd xmm0, [rbp+.max]
    addsd xmm0, [rbp+.off]
    movsd [rbp+.off], xmm0
.moved:
    movsd xmm0, [rbp+.off]
    minsd xmm0, [rbp+.max]
    maxsd xmm0, [f_zero]
    movsd [rbp+.off], xmm0
    test r12d, r12d
    jnz .store_x
    movsd [r13+ScrollState.off_y], xmm0
    jmp .stored
.store_x:
    movsd [r13+ScrollState.off_x], xmm0
.stored:
    ucomisd xmm0, [rbp+.old]
    jp .changed
    je .draw
.changed:
    call ui_request_repaint

.draw:
    ; A solid bar is always there, on a track of its own. A floating one
    ; shows while the pointer is over the area, thin until it is on the bar.
    mov r14d, 0x505050ff
    movsd xmm0, [f_eight]
    test dword [rbx+ScrollFrame.flags], UI_SCROLL_SOLID
    jnz .solid
    test dword [rbp+.resp], UI_HOVERED | UI_PRESSED
    jnz .state
    ccall ui_pointer_in, &rbx+ScrollFrame.rect
    test eax, eax
    jz .end
    mov r14d, 0x8c8c8c99
    movsd xmm0, [f_four]
    jmp .thickness
.solid:
    movsd [rbp+.thick], xmm0
    movsd xmm0, [f_four]
    ccall ui_fill_rect, &rbp+.track, UI_EXTREME_BG
    movsd xmm0, [f_eight]
.state:
    test dword [rbp+.resp], UI_HOVERED | UI_PRESSED
    jz .thickness
    mov r14d, 0x8c8c8cff
    test dword [rbp+.resp], UI_PRESSED
    jz .thickness
    mov r14d, 0xb4b4b4ff
.thickness:
    movsd [rbp+.thick], xmm0
    ; Where the handle is: along the track by how far it is scrolled, and
    ; against the area's outer edge across it.
    movsd xmm1, [rbp+.off]
    divsd xmm1, [rbp+.max]
    mulsd xmm1, [rbp+.travel]
    addsd xmm1, [rbp+.start]
    test r12d, r12d
    jnz .handle_x
    movsd [rbp+.handle+Rect.y], xmm1
    mov rax, [rbp+.hlen]
    mov [rbp+.handle+Rect.h], rax
    movsd [rbp+.handle+Rect.w], xmm0
    movsd xmm2, [rbp+.track+Rect.x]
    addsd xmm2, [f_ten]
    subsd xmm2, xmm0
    subsd xmm2, [f_one]
    movsd [rbp+.handle+Rect.x], xmm2
    jmp .handle_draw
.handle_x:
    movsd [rbp+.handle+Rect.x], xmm1
    mov rax, [rbp+.hlen]
    mov [rbp+.handle+Rect.w], rax
    movsd [rbp+.handle+Rect.h], xmm0
    movsd xmm2, [rbp+.track+Rect.y]
    addsd xmm2, [f_ten]
    subsd xmm2, xmm0
    subsd xmm2, [f_one]
    movsd [rbp+.handle+Rect.y], xmm2
.handle_draw:
    movsd xmm0, [rbp+.thick]
    mulsd xmm0, [f_half]
    ccall ui_fill_rect, &rbp+.handle, r14
.end:
    done
endproc

; ui_scroll_rows(&view, rows; xmm0: the height of a row) -> rax: the first
; row any of which shows, rdx: one past the last.
public ui_scroll_rows
ui_scroll_rows:
    movsd xmm1, [rdi+ScrollView.off_y]
    divsd xmm1, xmm0
    cvttsd2si rax, xmm1
    movsd xmm1, [rdi+ScrollView.off_y]
    addsd xmm1, [rdi+ScrollView.h]
    divsd xmm1, xmm0
    cvttsd2si rdx, xmm1
    inc rdx
    xor ecx, ecx
    test rax, rax
    cmovs rax, rcx
    cmp rdx, rsi
    cmova rdx, rsi
    cmp rax, rdx
    cmova rax, rdx
    ret

; ui_scroll_content(id, &size): how large the area's content was when it
; was last drawn: two doubles, 0 if it never was.
proc ui_scroll_content
    frame rbx
    mov rbx, rsi
    ccall ui_state, rdi, ScrollState_size
    mov rcx, [rax+ScrollState.content_w]
    mov [rbx], rcx
    mov rcx, [rax+ScrollState.content_h]
    mov [rbx+8], rcx
    done
endproc

; ---------------------------------------------------------------------------
; Modals

; ui_modal_begin(id, title, &open or 0, &body; xmm0: inside width, xmm1:
; inside height) -> 1 if it shows. A window inside the window: a frame, a
; title to drag it by, a button to close it, and `body` to draw in.
proc ui_modal_begin
    lvar .o, Rect_size
    lvar .t, Rect_size
    lvar .line, 32
    lvar .resp
    lvar .cx
    lvar .cy
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    test r14, r14
    jz .shown
    cmp dword [r14], 0
    jne .shown
    xor eax, eax
    done
.shown:
    ; Its size, frame and title included, but no larger than the window.
    addsd xmm0, [f_modal_w]
    minsd xmm0, [ui_in+UiInput.w]
    movsd [rbp+.o+Rect.w], xmm0
    addsd xmm1, [f_modal_h]
    minsd xmm1, [ui_in+UiInput.h]
    movsd [rbp+.o+Rect.h], xmm1
    ccall ui_state, r12, ModalState_size
    mov rbx, rax
    ; In the middle, moved by how far it was dragged, and kept in the window.
    movsd xmm0, [ui_in+UiInput.w]
    subsd xmm0, [rbp+.o+Rect.w]
    movsd xmm2, xmm0
    mulsd xmm0, [f_half]
    movsd xmm3, xmm0
    addsd xmm0, [rbx+ModalState.off_x]
    minsd xmm0, xmm2
    maxsd xmm0, [f_zero]
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [rbp+.o+Rect.x], xmm0
    subsd xmm0, xmm3
    movsd [rbx+ModalState.off_x], xmm0
    movsd xmm0, [ui_in+UiInput.h]
    subsd xmm0, [rbp+.o+Rect.h]
    movsd xmm2, xmm0
    mulsd xmm0, [f_half]
    movsd xmm3, xmm0
    addsd xmm0, [rbx+ModalState.off_y]
    minsd xmm0, xmm2
    maxsd xmm0, [f_zero]
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [rbp+.o+Rect.y], xmm0
    subsd xmm0, xmm3
    movsd [rbx+ModalState.off_y], xmm0

    ccall ui_block, r12, &rbp+.o
    ; A shadow: three dark edges, each wider and fainter than the last.
    movsd xmm0, [rbp+.o+Rect.x]
    subsd xmm0, [f_two]
    movsd [rbp+.t+Rect.x], xmm0
    movsd xmm0, [rbp+.o+Rect.y]
    movsd [rbp+.t+Rect.y], xmm0
    movsd xmm0, [rbp+.o+Rect.w]
    addsd xmm0, [f_four]
    movsd [rbp+.t+Rect.w], xmm0
    movsd xmm0, [rbp+.o+Rect.h]
    addsd xmm0, [f_four]
    movsd [rbp+.t+Rect.h], xmm0
    movsd xmm0, [f_eight]
    ccall ui_fill_rect, &rbp+.t, 0x00000030
    movsd xmm0, [rbp+.t+Rect.x]
    subsd xmm0, [f_two]
    movsd [rbp+.t+Rect.x], xmm0
    movsd xmm0, [rbp+.t+Rect.w]
    addsd xmm0, [f_four]
    movsd [rbp+.t+Rect.w], xmm0
    movsd xmm0, [rbp+.t+Rect.h]
    addsd xmm0, [f_four]
    movsd [rbp+.t+Rect.h], xmm0
    movsd xmm0, [f_ten]
    ccall ui_fill_rect, &rbp+.t, 0x00000020
    movsd xmm0, [f_six]
    ccall ui_fill_rect, &rbp+.o, UI_PANEL
    movsd xmm0, [f_six]
    movsd xmm1, [f_one]
    ccall ui_stroke_rect, &rbp+.o, UI_WINDOW_STROKE, UI_STROKE_INSIDE

    ; The title bar, which moves the modal while it is held.
    mov rax, [rbp+.o+Rect.x]
    mov [rbp+.t+Rect.x], rax
    mov rax, [rbp+.o+Rect.y]
    mov [rbp+.t+Rect.y], rax
    mov rax, [rbp+.o+Rect.w]
    mov [rbp+.t+Rect.w], rax
    mov rax, [f_title_h]
    mov [rbp+.t+Rect.h], rax
    ccall ui_id_mix, r12, 1
    ccall ui_interact, rax, &rbp+.t, UI_CLICK
    test eax, UI_PRESSED
    jz .title
    movsd xmm0, [rbx+ModalState.off_x]
    addsd xmm0, [ui_in+UiInput.dx]
    movsd [rbx+ModalState.off_x], xmm0
    movsd xmm0, [rbx+ModalState.off_y]
    addsd xmm0, [ui_in+UiInput.dy]
    movsd [rbx+ModalState.off_y], xmm0
    call ui_request_repaint
.title:
    movsd xmm0, [f_18]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    ccall ui_text, r13, UI_FONT_REGULAR, 0xdcdcdcff
    movsd xmm0, [rbp+.t+Rect.w]
    subsd xmm0, [rax+Text.w]
    mulsd xmm0, [f_half]
    addsd xmm0, [rbp+.t+Rect.x]
    movsd xmm1, [rbp+.t+Rect.h]
    subsd xmm1, [rax+Text.h]
    mulsd xmm1, [f_half]
    addsd xmm1, [rbp+.t+Rect.y]
    ccall ui_text_draw, rax, 0
    ; A line under it.
    movsd xmm0, [rbp+.o+Rect.x]
    addsd xmm0, [f_one]
    movsd [rbp+.t+Rect.x], xmm0
    movsd xmm0, [rbp+.o+Rect.y]
    addsd xmm0, [f_title_h]
    movsd [rbp+.t+Rect.y], xmm0
    movsd xmm0, [rbp+.o+Rect.w]
    subsd xmm0, [f_two]
    movsd [rbp+.t+Rect.w], xmm0
    mov rax, [f_one]
    mov [rbp+.t+Rect.h], rax
    pxor xmm0, xmm0
    ccall ui_fill_rect, &rbp+.t, UI_WINDOW_STROKE

    ; The button that closes it, at the title's right.
    test r14, r14
    jz .body
    movsd xmm0, [rbp+.o+Rect.x]
    addsd xmm0, [rbp+.o+Rect.w]
    subsd xmm0, [f_six]
    subsd xmm0, [f_sixteen]
    subsd xmm0, [f_four]
    movsd [rbp+.t+Rect.x], xmm0
    addsd xmm0, [f_ten]
    movsd [rbp+.cx], xmm0
    movsd xmm0, [rbp+.o+Rect.y]
    addsd xmm0, [f_six]
    movsd [rbp+.t+Rect.y], xmm0
    addsd xmm0, [f_ten]
    movsd [rbp+.cy], xmm0
    movsd xmm0, [f_ten]
    addsd xmm0, xmm0
    movsd [rbp+.t+Rect.w], xmm0
    movsd [rbp+.t+Rect.h], xmm0
    ccall ui_id_mix, r12, 2
    ccall ui_interact, rax, &rbp+.t, UI_CLICK
    mov [rbp+.resp], rax
    test eax, UI_CLICKED
    jz .cross
    mov dword [r14], 0
    call ui_request_repaint
.cross:
    ccall ui_visuals, [rbp+.resp]
    mov rbx, rax
    test dword [rbp+.resp], UI_HOVERED | UI_PRESSED
    jz .strokes
    movsd xmm0, [rbp+.cx]
    movsd xmm1, [rbp+.cy]
    movsd xmm2, [f_ten]
    mov edi, [rbx+WidgetVisuals.weak_bg_fill]
    call ui_fill_circle
.strokes:
    movsd xmm0, [rbp+.cx]
    subsd xmm0, [f_four]
    movsd [rbp+.line], xmm0
    movsd xmm1, [rbp+.cy]
    subsd xmm1, [f_four]
    movsd [rbp+.line+8], xmm1
    addsd xmm0, [f_eight]
    movsd [rbp+.line+16], xmm0
    addsd xmm1, [f_eight]
    movsd [rbp+.line+24], xmm1
    movsd xmm0, [rbx+WidgetVisuals.fg_stroke_w]
    mov edx, [rbx+WidgetVisuals.fg_stroke]
    ccall ui_line, &rbp+.line, 2, rdx
    mov rax, [rbp+.line+8]
    mov rcx, [rbp+.line+24]
    mov [rbp+.line+8], rcx
    mov [rbp+.line+24], rax
    movsd xmm0, [rbx+WidgetVisuals.fg_stroke_w]
    mov edx, [rbx+WidgetVisuals.fg_stroke]
    ccall ui_line, &rbp+.line, 2, rdx

.body:
    movsd xmm0, [rbp+.o+Rect.x]
    addsd xmm0, [f_eight]
    movsd [r15+Rect.x], xmm0
    movsd xmm0, [rbp+.o+Rect.y]
    addsd xmm0, [f_body_top]
    movsd [r15+Rect.y], xmm0
    movsd xmm0, [rbp+.o+Rect.w]
    subsd xmm0, [f_modal_w]
    maxsd xmm0, [f_zero]
    movsd [r15+Rect.w], xmm0
    movsd xmm0, [rbp+.o+Rect.h]
    subsd xmm0, [f_modal_h]
    maxsd xmm0, [f_zero]
    movsd [r15+Rect.h], xmm0
    ccall ui_clip_push, r15
    mov eax, 1
    done
endproc

; ui_modal_end(): the modal begun last is drawn.
proc ui_modal_end
    frame
    call ui_clip_pop
    done
endproc

; ---------------------------------------------------------------------------
; The text field

; The start of the character before byte `rsi` of the Buf's text.
ui_char_prev_:
    mov rax, rsi
    mov rcx, [rdi+Buf.ptr]
.back:
    test rax, rax
    jz .end
    dec rax
    mov dl, [rcx+rax]
    and dl, 0xc0
    cmp dl, 0x80
    je .back
.end:
    ret

; The start of the character after byte `rsi`.
ui_char_next_:
    mov rax, rsi
    mov rcx, [rdi+Buf.ptr]
    mov r8, [rdi+Buf.len]
    cmp rax, r8
    jae .end
.on:
    inc rax
    cmp rax, r8
    jae .end
    mov dl, [rcx+rax]
    and dl, 0xc0
    cmp dl, 0x80
    je .on
.end:
    ret

; ui_edit_remove_(buf, from, to): take bytes from..to out of the text.
proc ui_edit_remove_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rdi, [rbx+Buf.ptr]
    lea rsi, [rdi+r13]
    add rdi, r12
    mov rdx, [rbx+Buf.len]
    sub rdx, r13
    inc rdx                         ; the 0 at the end comes along
    call memmove wrt ..plt
    sub r13, r12
    sub [rbx+Buf.len], r13
    done
endproc

; ui_edit_cut_(buf) -> 1 if there was a selection, which is now removed.
proc ui_edit_cut_
    frame rbx
    mov rbx, rdi
    mov rsi, [ui_s+UiState.edit+UiEdit.cursor]
    mov rdx, [ui_s+UiState.edit+UiEdit.anchor]
    cmp rsi, rdx
    je .none
    jb .ordered
    xchg rsi, rdx
.ordered:
    mov [ui_s+UiState.edit+UiEdit.cursor], rsi
    mov [ui_s+UiState.edit+UiEdit.anchor], rsi
    ccall ui_edit_remove_, rbx, rsi, rdx
    mov eax, 1
    done
.none:
    xor eax, eax
    done
endproc

; ui_edit_put_(buf, text, length) -> UI_TE_CHANGED if the text changed.
; Type the text at the caret, in place of the selection. A field has one
; line: line breaks and tabs become spaces, other control characters go.
proc ui_edit_put_
    lvar .changed
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall ui_edit_cut_, rbx
    mov [rbp+.changed], rax
    lea rdi, [r13+1]
    call ui_alloc
    mov r14, rax
    xor r15d, r15d                  ; how many bytes are kept
    xor ecx, ecx
.byte:
    cmp rcx, r13
    jae .insert
    movzx eax, byte [r12+rcx]
    inc rcx
    cmp al, 10
    je .space
    cmp al, 9
    je .space
    cmp al, 32
    jb .byte
    cmp al, 127
    je .byte
    jmp .keep
.space:
    mov al, ' '
.keep:
    mov [r14+r15], al
    inc r15
    jmp .byte
.insert:
    test r15, r15
    jz .end
    ccall buf_reserve, rbx, r15
    mov r12, [ui_s+UiState.edit+UiEdit.cursor]
    mov rsi, [rbx+Buf.ptr]
    add rsi, r12
    lea rdi, [rsi+r15]
    mov rdx, [rbx+Buf.len]
    sub rdx, r12
    inc rdx
    call memmove wrt ..plt
    mov rdi, [rbx+Buf.ptr]
    add rdi, r12
    ccall memcpy, rdi, r14, r15
    add [rbx+Buf.len], r15
    add r12, r15
    mov [ui_s+UiState.edit+UiEdit.cursor], r12
    mov [ui_s+UiState.edit+UiEdit.anchor], r12
    mov qword [rbp+.changed], 1
.end:
    mov rax, [rbp+.changed]
    done
endproc

; Put the selection on the clipboard, if there is one.
proc ui_edit_copy_
    frame rbx
    mov rbx, rdi
    mov rsi, [ui_s+UiState.edit+UiEdit.cursor]
    mov rdx, [ui_s+UiState.edit+UiEdit.anchor]
    cmp rsi, rdx
    je .end
    jb .ordered
    xchg rsi, rdx
.ordered:
    sub rdx, rsi
    add rsi, [rbx+Buf.ptr]
    ccall arena_dup, &ui_s+UiState.arena, rsi, rdx
    ccall ui_clipboard_set, rax
.end:
    done
endproc

; ui_edit_keys_(buf) -> UI_TE_CHANGED and UI_TE_ENTER bits. What was typed
; and pressed since the last frame, done to the field with the keyboard.
proc ui_edit_keys_
    lvar .mods
    lvar .pasted
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    lea r12, [ui_s+UiState.edit]
    xor r13d, r13d
    mov rax, [rbx+Buf.len]
    cmp [r12+UiEdit.cursor], rax
    jbe .anchor
    mov [r12+UiEdit.cursor], rax
.anchor:
    cmp [r12+UiEdit.anchor], rax
    jbe .typed
    mov [r12+UiEdit.anchor], rax
.typed:
    mov rdx, [ui_in+UiInput.text+Buf.len]
    test rdx, rdx
    jz .keys
    ccall ui_edit_put_, rbx, [ui_in+UiInput.text+Buf.ptr], rdx
    or r13d, eax
    mov rax, [ui_in+UiInput.time]
    mov [r12+UiEdit.since], rax
.keys:
    xor r14d, r14d
.key:
    cmp r14d, [ui_in+UiInput.nkeys]
    jae .end
    lea rax, [ui_in+UiInput.keys]
    lea r15, [rax+r14*8]
    inc r14d
    mov eax, [r15]
    mov ecx, [r15+4]
    mov [rbp+.mods], rcx
    test ecx, UI_MOD_CTRL
    jnz .with_ctrl
    cmp eax, UI_KEY_LEFT
    je .left
    cmp eax, UI_KEY_RIGHT
    je .right
    cmp eax, UI_KEY_HOME
    je .home
    cmp eax, UI_KEY_END
    je .to_end
    cmp eax, UI_KEY_BACKSPACE
    je .backspace
    cmp eax, UI_KEY_DELETE
    je .delete
    cmp eax, UI_KEY_ENTER
    je .enter
    cmp eax, UI_KEY_ESCAPE
    je .leave
    cmp eax, UI_KEY_TAB
    je .leave
    jmp .key
.with_ctrl:
    cmp eax, 'a'
    je .all
    cmp eax, 'c'
    je .copy
    cmp eax, 'x'
    je .cut
    cmp eax, 'v'
    je .paste
    cmp eax, UI_KEY_LEFT
    je .home
    cmp eax, UI_KEY_RIGHT
    je .to_end
    cmp eax, UI_KEY_BACKSPACE
    je .backspace
    cmp eax, UI_KEY_DELETE
    je .delete
    jmp .key

.left:
    mov rax, [r12+UiEdit.cursor]
    mov rdx, [r12+UiEdit.anchor]
    test dword [rbp+.mods], UI_MOD_SHIFT
    jnz .left_step
    cmp rax, rdx
    je .left_step
    cmova rax, rdx                  ; a selection closes at its left end
    jmp .move
.left_step:
    ccall ui_char_prev_, rbx, rax
    jmp .move
.right:
    mov rax, [r12+UiEdit.cursor]
    mov rdx, [r12+UiEdit.anchor]
    test dword [rbp+.mods], UI_MOD_SHIFT
    jnz .right_step
    cmp rax, rdx
    je .right_step
    cmovb rax, rdx                  ; and at its right end
    jmp .move
.right_step:
    ccall ui_char_next_, rbx, rax
    jmp .move
.home:
    xor eax, eax
    jmp .move
.to_end:
    mov rax, [rbx+Buf.len]
; The caret goes to rax, and the selection's other end with it unless
; Shift is held.
.move:
    mov [r12+UiEdit.cursor], rax
    test dword [rbp+.mods], UI_MOD_SHIFT
    jnz .took
    mov [r12+UiEdit.anchor], rax
    jmp .took
.backspace:
    ccall ui_edit_cut_, rbx
    test eax, eax
    jnz .edited
    mov rax, [r12+UiEdit.cursor]
    test rax, rax
    jz .took
    ccall ui_char_prev_, rbx, rax
    mov rdx, [r12+UiEdit.cursor]
    mov [r12+UiEdit.cursor], rax
    mov [r12+UiEdit.anchor], rax
    ccall ui_edit_remove_, rbx, rax, rdx
    jmp .edited
.delete:
    ccall ui_edit_cut_, rbx
    test eax, eax
    jnz .edited
    mov rax, [r12+UiEdit.cursor]
    cmp rax, [rbx+Buf.len]
    jae .took
    ccall ui_char_next_, rbx, rax
    ccall ui_edit_remove_, rbx, [r12+UiEdit.cursor], rax
.edited:
    or r13d, UI_TE_CHANGED
    jmp .took
.all:
    mov qword [r12+UiEdit.anchor], 0
    mov rax, [rbx+Buf.len]
    mov [r12+UiEdit.cursor], rax
    jmp .took
.copy:
    ccall ui_edit_copy_, rbx
    jmp .took
.cut:
    ccall ui_edit_copy_, rbx
    ccall ui_edit_cut_, rbx
    test eax, eax
    jz .took
    jmp .edited
.paste:
    call ui_clipboard_get
    test rax, rax
    jz .took
    mov [rbp+.pasted], rax
    ccall strlen, rax
    ccall ui_edit_put_, rbx, [rbp+.pasted], rax
    or r13d, eax
    ccall free, [rbp+.pasted]
    jmp .took
.enter:
    or r13d, UI_TE_ENTER
.leave:
    mov qword [ui_s+UiState.focus_id], 0
.took:
    mov dword [r15], 0
    mov rax, [ui_in+UiInput.time]
    mov [r12+UiEdit.since], rax
    jmp .key
.end:
    mov eax, r13d
    done
endproc

; ui_focus(id): give that text field the keyboard, with all its text
; selected; 0 takes the keyboard from whichever has it.
public ui_focus
ui_focus:
    mov [ui_s+UiState.focus_id], rdi
    mov qword [ui_s+UiState.edit+UiEdit.anchor], 0
    mov qword [ui_s+UiState.edit+UiEdit.cursor], -1
    mov qword [ui_s+UiState.edit+UiEdit.scroll], 0
    ret

; ui_text_edit(id, &rect, text Buf, hint or 0; xmm0: font size, xmm1: margin
; left and right) -> UI_TE_* bits. One line of text to edit, in the Buf.
proc ui_text_edit
    lvar .size
    lvar .margin
    lvar .resp
    lvar .text
    lvar .ix
    lvar .iw
    lvar .ty
    lvar .pos, 16
    lvar .index
    lvar .trailing
    lvar .cx
    lvar .ax
    lvar .scroll
    lvar .focused
    lvar .r, Rect_size
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    movsd [rbp+.size], xmm0
    movsd [rbp+.margin], xmm1
    ccall buf_cstr, r14
    ccall ui_interact, r12, r13, UI_CLICK | UI_DRAG
    mov [rbp+.resp], rax
    xor ebx, ebx
    test eax, UI_HOVERED
    jz .press
    or ebx, UI_TE_HOVERED
    ccall ui_set_cursor, UI_CURSOR_TEXT
.press:
    test dword [rbp+.resp], UI_PRESS_STARTED
    jz .keys
    mov [ui_s+UiState.focus_id], r12
    mov qword [ui_s+UiState.edit+UiEdit.scroll], 0
.keys:
    cmp r12, [ui_s+UiState.focus_id]
    jne .layout
    ccall ui_edit_keys_, r14
    or ebx, eax
.layout:
    xor eax, eax
    cmp r12, [ui_s+UiState.focus_id]
    sete al
    mov [rbp+.focused], rax
    movsd xmm0, [rbp+.size]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    ccall ui_text, [r14+Buf.ptr], UI_FONT_REGULAR, 0xb4b4b4ff
    mov [rbp+.text], rax
    movsd xmm0, [r13+Rect.x]
    addsd xmm0, [rbp+.margin]
    movsd [rbp+.ix], xmm0
    movsd xmm0, [r13+Rect.w]
    subsd xmm0, [rbp+.margin]
    subsd xmm0, [rbp+.margin]
    maxsd xmm0, [f_zero]
    movsd [rbp+.iw], xmm0
    movsd xmm0, [r13+Rect.h]
    subsd xmm0, [rax+Text.h]
    mulsd xmm0, [f_half]
    addsd xmm0, [r13+Rect.y]
    cvtsd2si rcx, xmm0
    cvtsi2sd xmm0, rcx
    movsd [rbp+.ty], xmm0
    mov qword [rbp+.scroll], 0
    cmp qword [rbp+.focused], 0
    je .draw
    or ebx, UI_TE_FOCUSED
    mov rax, [r14+Buf.len]
    cmp [ui_s+UiState.edit+UiEdit.cursor], rax
    jbe .anchor
    mov [ui_s+UiState.edit+UiEdit.cursor], rax
.anchor:
    cmp [ui_s+UiState.edit+UiEdit.anchor], rax
    jbe .pointer
    mov [ui_s+UiState.edit+UiEdit.anchor], rax
.pointer:
    ; While the button is held on the field, the caret follows the pointer.
    test dword [rbp+.resp], UI_PRESSED
    jz .caret
    movsd xmm0, [ui_in+UiInput.mx]
    subsd xmm0, [rbp+.ix]
    addsd xmm0, [ui_s+UiState.edit+UiEdit.scroll]
    mulsd xmm0, [f_scale]
    cvtsd2si rsi, xmm0
    mov rax, [rbp+.text]
    movsd xmm0, [rax+Text.h]
    mulsd xmm0, [f_half]
    mulsd xmm0, [f_scale]
    cvtsd2si rdx, xmm0
    mov qword [rbp+.index], 0
    mov qword [rbp+.trailing], 0
    ccall pango_layout_xy_to_index, [rax+Text.layout], rsi, rdx, &rbp+.index, &rbp+.trailing
    movsxd rax, dword [rbp+.index]
.trail:
    cmp dword [rbp+.trailing], 0
    jle .placed
    ccall ui_char_next_, r14, rax
    dec dword [rbp+.trailing]
    jmp .trail
.placed:
    mov [ui_s+UiState.edit+UiEdit.cursor], rax
    test dword [rbp+.resp], UI_PRESS_STARTED
    jz .held
    mov [ui_s+UiState.edit+UiEdit.anchor], rax
.held:
    mov rax, [ui_in+UiInput.time]
    mov [ui_s+UiState.edit+UiEdit.since], rax
.caret:
    ; A double click selects it all.
    test dword [rbp+.resp], UI_DOUBLE
    jz .measure
    mov qword [ui_s+UiState.edit+UiEdit.anchor], 0
    mov rax, [r14+Buf.len]
    mov [ui_s+UiState.edit+UiEdit.cursor], rax
.measure:
    mov rax, [rbp+.text]
    ccall pango_layout_index_to_pos, [rax+Text.layout], [ui_s+UiState.edit+UiEdit.cursor], &rbp+.pos
    cvtsi2sd xmm0, dword [rbp+.pos]
    divsd xmm0, [f_scale]
    movsd [rbp+.cx], xmm0
    mov rax, [rbp+.text]
    ccall pango_layout_index_to_pos, [rax+Text.layout], [ui_s+UiState.edit+UiEdit.anchor], &rbp+.pos
    cvtsi2sd xmm0, dword [rbp+.pos]
    divsd xmm0, [f_scale]
    movsd [rbp+.ax], xmm0
    ; Move the text so that the caret shows.
    movsd xmm0, [ui_s+UiState.edit+UiEdit.scroll]
    movsd xmm1, [rbp+.cx]
    movsd xmm2, [rbp+.iw]
    subsd xmm2, [f_two]
    movsd xmm3, xmm1
    subsd xmm3, xmm2
    maxsd xmm0, xmm3                ; not past the right
    minsd xmm0, xmm1                ; nor the left
    mov rax, [rbp+.text]
    movsd xmm3, [rax+Text.w]
    subsd xmm3, xmm2
    maxsd xmm3, [f_zero]
    minsd xmm0, xmm3                ; and no further than there is text
    maxsd xmm0, [f_zero]
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [ui_s+UiState.edit+UiEdit.scroll], xmm0
    movsd [rbp+.scroll], xmm0

.draw:
    ccall ui_visible, r13
    test eax, eax
    jz .end
    movsd xmm0, [f_two]
    ccall ui_fill_rect, r13, UI_EXTREME_BG
    mov esi, UI_SELECTION_STROKE
    cmp qword [rbp+.focused], 0
    jne .edge
    mov esi, [ui_vis_hovered+WidgetVisuals.bg_stroke]
    test ebx, UI_TE_HOVERED
    jz .inside
.edge:
    movsd xmm0, [f_two]
    movsd xmm1, [f_one]
    ccall ui_stroke_rect, r13, rsi, UI_STROKE_INSIDE
.inside:
    mov rax, [rbp+.ix]
    mov [rbp+.r+Rect.x], rax
    mov rax, [r13+Rect.y]
    mov [rbp+.r+Rect.y], rax
    mov rax, [rbp+.iw]
    mov [rbp+.r+Rect.w], rax
    mov rax, [r13+Rect.h]
    mov [rbp+.r+Rect.h], rax
    ccall ui_clip_push, &rbp+.r
    cmp qword [rbp+.focused], 0
    je .words
    ; The selection, behind the text.
    movsd xmm0, [rbp+.cx]
    movsd xmm1, [rbp+.ax]
    ucomisd xmm0, xmm1
    jp .words
    je .words
    movsd xmm2, xmm0
    minsd xmm2, xmm1
    maxsd xmm0, xmm1
    subsd xmm0, xmm2
    movsd [rbp+.r+Rect.w], xmm0
    addsd xmm2, [rbp+.ix]
    subsd xmm2, [rbp+.scroll]
    movsd [rbp+.r+Rect.x], xmm2
    mov rax, [rbp+.ty]
    mov [rbp+.r+Rect.y], rax
    mov rax, [rbp+.text]
    mov rax, [rax+Text.h]
    mov [rbp+.r+Rect.h], rax
    call ui_accent
    pxor xmm0, xmm0
    ccall ui_fill_rect, &rbp+.r, rax
.words:
    cmp qword [r14+Buf.len], 0
    jne .written
    test r15, r15
    jz .blink
    movsd xmm0, [rbp+.ix]
    movsd xmm1, [rbp+.ty]
    movsd xmm2, [rbp+.size]
    movsd xmm3, [rbp+.iw]
    ccall ui_label, r15, UI_FONT_REGULAR | UI_TEXT_TRUNCATE, UI_TEXT_WEAK
    jmp .blink
.written:
    movsd xmm0, [rbp+.ix]
    subsd xmm0, [rbp+.scroll]
    movsd xmm1, [rbp+.ty]
    ccall ui_text_draw, [rbp+.text], 0
.blink:
    cmp qword [rbp+.focused], 0
    je .unclip
    ; The caret: half a second there, half a second not, from when it last moved.
    movsd xmm0, [ui_in+UiInput.time]
    subsd xmm0, [ui_s+UiState.edit+UiEdit.since]
    addsd xmm0, xmm0
    cvttsd2si rax, xmm0
    test eax, 1
    jnz .again
    movsd xmm0, [rbp+.ix]
    addsd xmm0, [rbp+.cx]
    subsd xmm0, [rbp+.scroll]
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    movsd [rbp+.r+Rect.x], xmm0
    mov rax, [rbp+.ty]
    mov [rbp+.r+Rect.y], rax
    mov rax, [f_one]
    mov [rbp+.r+Rect.w], rax
    mov rax, [rbp+.text]
    mov rax, [rax+Text.h]
    mov [rbp+.r+Rect.h], rax
    pxor xmm0, xmm0
    ccall ui_fill_rect, &rbp+.r, UI_SELECTION_STROKE
.again:
    ccall ui_request_repaint_after, 250
.unclip:
    call ui_clip_pop
.end:
    mov eax, ebx
    done
endproc
