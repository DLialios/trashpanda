; ui.asm - the heart of the window toolkit: the frame, what came in since
; the last one, who the pointer belongs to, clipping, and colours. The
; contract, and how it all fits together, is in ui.inc.

%define MODULE_UI
%define UI_PART_CORE
%include "ui.inc"

section .bss
    align 16
global ui_in:data hidden
ui_in:      resb UiInput_size
    align 16
global ui_s:data hidden
ui_s:       resb UiState_size

section .rodata
    align 8
global ui_vis_noninteractive:data hidden
global ui_vis_inactive:data hidden
global ui_vis_hovered:data hidden
global ui_vis_active:data hidden
ui_vis_noninteractive:
    dd 0x1b1b1bff, 0x1b1b1bff, 0x3c3c3cff, 0x8c8c8cff
    dq 1.0, 1.0, 0.0
ui_vis_inactive:
    dd 0x3c3c3cff, 0x3c3c3cff, 0x00000000, 0xb4b4b4ff
    dq 0.0, 1.0, 0.0
ui_vis_hovered:
    dd 0x464646ff, 0x464646ff, 0x969696ff, 0xf0f0f0ff
    dq 1.0, 1.5, 1.0
ui_vis_active:
    dd 0x373737ff, 0x373737ff, 0xffffffff, 0xffffffff
    dq 1.0, 2.0, 1.0

f_billion:      dq 1000000000.0
f_one:          dq 1.0
f_half:         dq 0.5
f_drag2:        dq 36.0             ; the square of how far a press may move and still be a click
f_double:       dq 0.3              ; seconds within which a second click makes a double click

section .text

; ---------------------------------------------------------------------------
; Ids, and what is kept under them

; ui_id(name) -> id
proc ui_id
    frame rbx
    mov rbx, rdi
    ccall strlen, rbx
    ccall map_hash, rbx, rax
    test rax, rax
    jnz .end
    inc rax
.end:
    done
endproc

; ui_id_mix(id, number) -> another id
public ui_id_mix
ui_id_mix:
    mov rax, 0x9e3779b97f4a7c15
    inc rsi
    imul rax, rsi
    xor rax, rdi
    mov rcx, 0xff51afd7ed558ccd
    imul rax, rcx
    mov rcx, rax
    shr rcx, 33
    xor rax, rcx
    jnz .end
    inc rax
.end:
    ret

; ui_state(id, bytes) -> memory kept for the id, all 0 the first time.
proc ui_state
    lvar .id
    frame rbx, r12
    mov [rbp+.id], rdi
    mov r12, rsi
    ccall map_get, &ui_s+UiState.states, &rbp+.id, 8
    test rax, rax
    jz .new
    mov rax, [rax+MAP_VAL]
    done
.new:
    lea rsi, [r12+8]
    ccall calloc, 1, rsi
    test rax, rax
    jz oom
    mov rbx, rax
    mov rcx, [rbp+.id]
    mov [rbx], rcx
    ccall map_entry, &ui_s+UiState.states, rbx, 8
    lea rcx, [rbx+8]
    mov [rax+MAP_VAL], rcx
    mov rax, rcx
    done
endproc

; ---------------------------------------------------------------------------
; The frame

; ui_time_() -> xmm0: seconds since the first frame.
proc ui_time_
    frame
    cmp dword [ui_s+UiState.headless], 0
    jne .fake
    call now_ns
    mov rcx, [ui_s+UiState.time0]
    test rcx, rcx
    jnz .since
    mov rcx, rax
    mov [ui_s+UiState.time0], rcx
.since:
    sub rax, rcx
    jmp .seconds
.fake:
    mov rax, [ui_s+UiState.fake_ns]
.seconds:
    cvtsi2sd xmm0, rax
    divsd xmm0, [f_billion]
    done
endproc

; ui_frame_(cairo context, frame procedure): one frame, start to finish.
proc ui_frame_
    frame rbx
    mov rbx, rsi
    call ui_begin_
    call rbx
    call ui_end_
    done
endproc

; The claim of the last frame that the pointer is on: the latest made.
ui_hit_:
    mov rdx, [ui_s+UiState.prev+Buf.ptr]
    mov rcx, [ui_s+UiState.prev+Buf.len]
    movsd xmm0, [ui_in+UiInput.mx]
    movsd xmm1, [ui_in+UiInput.my]
.next:
    test rcx, rcx
    jz .none
    sub rcx, UiEnt_size
    lea rax, [rdx+rcx]
    comisd xmm0, [rax+UiEnt.x0]
    jb .next
    comisd xmm0, [rax+UiEnt.x1]
    jae .next
    comisd xmm1, [rax+UiEnt.y0]
    jb .next
    comisd xmm1, [rax+UiEnt.y1]
    jae .next
    ret
.none:
    xor eax, eax
    ret

; Take in what happened since the last frame, and work out what the
; pointer is on and what it did there.
proc ui_begin_
    lvar .time
    frame rbx, r12, r13
    mov [ui_s+UiState.cr], rdi
    mov dword [ui_s+UiState.in_frame], 1

    ; What the frame before made is let go of only now, so that a test can
    ; still read the texts it drew.
    ccall arena_free, &ui_s+UiState.arena
    mov qword [ui_s+UiState.items+Buf.len], 0
    ; Its claims are what the pointer is tested against.
    lea rsi, [ui_s+UiState.cur]
    lea rdi, [ui_s+UiState.prev]
    movdqu xmm0, [rsi]
    mov rax, [rsi+16]
    movdqu xmm1, [rdi]
    mov rcx, [rdi+16]
    movdqu [rdi], xmm0
    mov [rdi+16], rax
    movdqu [rsi], xmm1
    mov [rsi+16], rcx
    mov qword [rsi+Buf.len], 0

    call ui_time_
    movsd [rbp+.time], xmm0
    movsd xmm1, xmm0
    subsd xmm1, [ui_in+UiInput.time]
    movsd [ui_in+UiInput.dt], xmm1
    movsd [ui_in+UiInput.time], xmm0

    ; The window and the pointer.
    lea rbx, [ui_s+UiState.pending]
    mov rax, [rbx+UiPending.w]
    mov [ui_in+UiInput.w], rax
    mov rax, [rbx+UiPending.h]
    mov [ui_in+UiInput.h], rax
    mov eax, [ui_in+UiInput.has_pointer]
    mov ecx, [rbx+UiPending.has_pointer]
    mov [ui_in+UiInput.has_pointer], ecx
    pxor xmm2, xmm2
    pxor xmm3, xmm3
    test eax, eax
    jz .moved
    test ecx, ecx
    jz .moved
    movsd xmm2, [rbx+UiPending.mx]
    subsd xmm2, [ui_in+UiInput.mx]
    movsd xmm3, [rbx+UiPending.my]
    subsd xmm3, [ui_in+UiInput.my]
.moved:
    movsd [ui_in+UiInput.dx], xmm2
    movsd [ui_in+UiInput.dy], xmm3
    mov rax, [rbx+UiPending.mx]
    mov [ui_in+UiInput.mx], rax
    mov rax, [rbx+UiPending.my]
    mov [ui_in+UiInput.my], rax
    xor eax, eax
    mov rcx, [rbx+UiPending.wheel_x]
    mov [ui_in+UiInput.wheel_x], rcx
    mov rcx, [rbx+UiPending.wheel_y]
    mov [ui_in+UiInput.wheel_y], rcx
    mov [rbx+UiPending.wheel_x], rax
    mov [rbx+UiPending.wheel_y], rax
    mov ecx, [rbx+UiPending.down]
    mov [ui_in+UiInput.down], ecx
    mov ecx, [rbx+UiPending.pressed]
    mov [ui_in+UiInput.pressed], ecx
    mov ecx, [rbx+UiPending.released]
    mov [ui_in+UiInput.released], ecx
    mov [rbx+UiPending.pressed], eax
    mov [rbx+UiPending.released], eax
    mov ecx, [rbx+UiPending.focused]
    mov [ui_in+UiInput.focused], ecx
    mov ecx, [rbx+UiPending.maximized]
    mov [ui_in+UiInput.maximized], ecx
    mov ecx, [rbx+UiPending.fullscreen]
    mov [ui_in+UiInput.fullscreen], ecx
    ; The keyboard.
    mov ecx, [rbx+UiPending.nkeys]
    mov [ui_in+UiInput.nkeys], ecx
    mov [rbx+UiPending.nkeys], eax
    ccall memcpy, &ui_in+UiInput.keys, &rbx+UiPending.keys, 8 * UI_MAX_KEYS
    movdqu xmm0, [ui_in+UiInput.text]
    mov rax, [ui_in+UiInput.text+16]
    movdqu xmm1, [rbx+UiPending.text]
    mov rcx, [rbx+UiPending.text+16]
    movdqu [rbx+UiPending.text], xmm0
    mov [rbx+UiPending.text+16], rax
    movdqu [ui_in+UiInput.text], xmm1
    mov [ui_in+UiInput.text+16], rcx
    ccall buf_clear, &rbx+UiPending.text
    ccall buf_cstr, &ui_in+UiInput.text
    ; A file dropped on the window.
    ccall free, [ui_in+UiInput.dropped]
    mov rax, [rbx+UiPending.dropped]
    mov [ui_in+UiInput.dropped], rax
    mov qword [rbx+UiPending.dropped], 0

    ; What the pointer is on.
    xor r12d, r12d
    xor r13d, r13d
    cmp dword [ui_in+UiInput.has_pointer], 0
    je .hot
    call ui_hit_
    test rax, rax
    jz .hot
    mov r12, [rax+UiEnt.id]
    mov r13d, [rax+UiEnt.flags]
.hot:
    cmp r12, [ui_s+UiState.hot_id]
    je .still
    mov [ui_s+UiState.hot_id], r12
    mov rax, [rbp+.time]
    mov [ui_s+UiState.hot_since], rax
.still:
    mov [ui_s+UiState.hot_flags], r13d

    ; The button went down: on what?
    cmp dword [ui_in+UiInput.pressed], 0
    je .held
    xor eax, eax
    test r13d, UI_CLICK | UI_DRAG
    jz .active
    test r13d, UI_ENT_DISABLED
    jnz .active
    mov rax, r12
.active:
    mov [ui_s+UiState.active_id], rax
    mov dword [ui_s+UiState.dragged], 0
    mov rax, [ui_in+UiInput.mx]
    mov [ui_s+UiState.press_x], rax
    mov rax, [ui_in+UiInput.my]
    mov [ui_s+UiState.press_y], rax
    ; A press anywhere but on the text field takes the keyboard from it.
    cmp r12, [ui_s+UiState.focus_id]
    je .held
    mov qword [ui_s+UiState.focus_id], 0
.held:
    ; Held and moved far enough to be a drag?
    mov dword [ui_s+UiState.drag_started], 0
    cmp qword [ui_s+UiState.active_id], 0
    je .release
    cmp dword [ui_in+UiInput.down], 0
    je .release
    cmp dword [ui_s+UiState.dragged], 0
    jne .release
    movsd xmm0, [ui_in+UiInput.mx]
    subsd xmm0, [ui_s+UiState.press_x]
    mulsd xmm0, xmm0
    movsd xmm1, [ui_in+UiInput.my]
    subsd xmm1, [ui_s+UiState.press_y]
    mulsd xmm1, xmm1
    addsd xmm0, xmm1
    comisd xmm0, [f_drag2]
    jbe .release
    mov dword [ui_s+UiState.dragged], 1
    mov dword [ui_s+UiState.drag_started], 1
.release:
    ; The button came up: a click, if it is where it went down.
    mov qword [ui_s+UiState.click_id], 0
    mov dword [ui_s+UiState.double], 0
    cmp dword [ui_in+UiInput.released], 0
    je .wheel
    mov rax, [ui_s+UiState.active_id]
    test rax, rax
    jz .wheel
    cmp rax, r12
    jne .wheel
    cmp dword [ui_s+UiState.dragged], 0
    jne .wheel
    mov [ui_s+UiState.click_id], rax
    cmp rax, [ui_s+UiState.last_click_id]
    jne .single
    movsd xmm0, [rbp+.time]
    subsd xmm0, [ui_s+UiState.last_click_time]
    comisd xmm0, [f_double]
    jae .single
    mov dword [ui_s+UiState.double], 1
    xor eax, eax                    ; a third click starts over
.single:
    mov [ui_s+UiState.last_click_id], rax
    mov rax, [rbp+.time]
    mov [ui_s+UiState.last_click_time], rax

.wheel:
    ; The wheel goes to the scroll area on top under the pointer that has
    ; somewhere to go that way.
    mov qword [ui_s+UiState.wheel_id], 0
    cmp dword [ui_in+UiInput.has_pointer], 0
    je .wheel_done
    xor r8d, r8d
    pxor xmm2, xmm2
    ucomisd xmm2, [ui_in+UiInput.wheel_y]
    setne al
    setp cl
    or al, cl
    jz .wheel_x
    or r8d, UI_ENT_SCROLL_V
.wheel_x:
    ucomisd xmm2, [ui_in+UiInput.wheel_x]
    setne al
    setp cl
    or al, cl
    jz .wheel_way
    or r8d, UI_ENT_SCROLL_H
.wheel_way:
    test r8d, r8d
    jz .wheel_done
    mov rdx, [ui_s+UiState.prev+Buf.ptr]
    mov rcx, [ui_s+UiState.prev+Buf.len]
    movsd xmm0, [ui_in+UiInput.mx]
    movsd xmm1, [ui_in+UiInput.my]
.wheel_next:
    test rcx, rcx
    jz .wheel_done
    sub rcx, UiEnt_size
    lea rax, [rdx+rcx]
    comisd xmm0, [rax+UiEnt.x0]
    jb .wheel_next
    comisd xmm0, [rax+UiEnt.x1]
    jae .wheel_next
    comisd xmm1, [rax+UiEnt.y0]
    jb .wheel_next
    comisd xmm1, [rax+UiEnt.y1]
    jae .wheel_next
    test [rax+UiEnt.flags], r8d
    jnz .wheel_owner
    test dword [rax+UiEnt.flags], UI_ENT_BLOCK
    jz .wheel_next
    jmp .wheel_done
.wheel_owner:
    mov rax, [rax+UiEnt.id]
    mov [ui_s+UiState.wheel_id], rax
.wheel_done:

    ; A clean slate to draw on.
    xor eax, eax
    mov [ui_s+UiState.clip+UiEnt.x0], rax
    mov [ui_s+UiState.clip+UiEnt.y0], rax
    mov rcx, [ui_in+UiInput.w]
    mov [ui_s+UiState.clip+UiEnt.x1], rcx
    mov rcx, [ui_in+UiInput.h]
    mov [ui_s+UiState.clip+UiEnt.y1], rcx
    mov [ui_s+UiState.clips+Buf.len], rax
    mov [ui_s+UiState.enables+Buf.len], rax
    mov [ui_s+UiState.scrolls+Buf.len], rax
    mov [ui_s+UiState.disabled], eax
    mov [ui_s+UiState.tip], rax
    mov rcx, [f_one]
    mov [ui_s+UiState.opacity], rcx
    ccall memset, &ui_s+UiState.req, 0, UiRequests_size
    call ui_frame_text_begin_
    ccall ui_source_, UI_PANEL
    ccall cairo_paint, [ui_s+UiState.cr]
    done
endproc

; Finish the frame: the tooltip over everything, and let go of the press
; once the button is up.
proc ui_end_
    frame
    call ui_tooltip_draw_
    ; A frame that took a press, a key or the wheel is followed by another,
    ; as in egui: what it changed may change what is under the pointer.
    mov eax, [ui_in+UiInput.pressed]
    or eax, [ui_in+UiInput.released]
    or eax, [ui_in+UiInput.nkeys]
    or rax, [ui_in+UiInput.text+Buf.len]
    or rax, [ui_s+UiState.wheel_id]
    or rax, [ui_in+UiInput.dropped]
    jz .unclip
    mov dword [ui_s+UiState.req+UiRequests.repaint], 1
.unclip:
    cmp qword [ui_s+UiState.clips+Buf.len], 0
    je .unclipped
    call ui_clip_pop
    jmp .unclip
.unclipped:
    call ui_frame_text_end_
    cmp dword [ui_in+UiInput.down], 0
    jne .end
    mov qword [ui_s+UiState.active_id], 0
    mov dword [ui_s+UiState.dragged], 0
.end:
    mov dword [ui_s+UiState.in_frame], 0
    done
endproc

; ---------------------------------------------------------------------------
; Claims

; ui_claim_(id, &rect, flags) -> rax: the claim on the part of the rectangle
; inside the clip, or 0 if none of it is.
proc ui_claim_
    lvar .x0
    lvar .y0
    lvar .x1
    lvar .y1
    frame rbx, r12
    mov rbx, rdi
    mov r12d, edx
    movsd xmm0, [rsi+Rect.x]
    movsd xmm1, [rsi+Rect.y]
    movsd xmm2, xmm0
    addsd xmm2, [rsi+Rect.w]
    movsd xmm3, xmm1
    addsd xmm3, [rsi+Rect.h]
    maxsd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    maxsd xmm1, [ui_s+UiState.clip+UiEnt.y0]
    minsd xmm2, [ui_s+UiState.clip+UiEnt.x1]
    minsd xmm3, [ui_s+UiState.clip+UiEnt.y1]
    comisd xmm0, xmm2
    jae .none
    comisd xmm1, xmm3
    jae .none
    movsd [rbp+.x0], xmm0
    movsd [rbp+.y0], xmm1
    movsd [rbp+.x1], xmm2
    movsd [rbp+.y1], xmm3
    cmp dword [ui_s+UiState.disabled], 0
    je .add
    or r12d, UI_ENT_DISABLED
.add:
    ccall buf_alloc, &ui_s+UiState.cur, UiEnt_size
    mov [rax+UiEnt.id], rbx
    mov [rax+UiEnt.flags], r12d
    mov rcx, [rbp+.x0]
    mov [rax+UiEnt.x0], rcx
    mov rcx, [rbp+.y0]
    mov [rax+UiEnt.y0], rcx
    mov rcx, [rbp+.x1]
    mov [rax+UiEnt.x1], rcx
    mov rcx, [rbp+.y1]
    mov [rax+UiEnt.y1], rcx
    done
.none:
    xor eax, eax
    done
endproc

; ui_interact(id, &rect, sense) -> eax: UI_* bits.
proc ui_interact
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12d, edx
    ccall ui_claim_, rbx, rsi, r12
    test rax, rax
    jz .nothing
    xor r13d, r13d
    cmp rbx, [ui_s+UiState.hot_id]
    jne .pressed
    cmp dword [ui_in+UiInput.has_pointer], 0
    je .pressed
    ; It was under the pointer last frame; is it now?
    movsd xmm0, [ui_in+UiInput.mx]
    comisd xmm0, [rax+UiEnt.x0]
    jb .pressed
    comisd xmm0, [rax+UiEnt.x1]
    jae .pressed
    movsd xmm0, [ui_in+UiInput.my]
    comisd xmm0, [rax+UiEnt.y0]
    jb .pressed
    comisd xmm0, [rax+UiEnt.y1]
    jae .pressed
    cmp dword [ui_s+UiState.disabled], 0
    jne .hover_disabled
    ; While something else is held, nothing else is hovered.
    mov rcx, [ui_s+UiState.active_id]
    test rcx, rcx
    jz .hovered
    cmp rcx, rbx
    jne .pressed
.hovered:
    mov r13d, UI_HOVERED
.pressed:
    cmp dword [ui_s+UiState.disabled], 0
    jne .nothing
    cmp rbx, [ui_s+UiState.active_id]
    jne .clicked
    cmp dword [ui_in+UiInput.down], 0
    je .press_started
    or r13d, UI_PRESSED
.press_started:
    cmp dword [ui_in+UiInput.pressed], 0
    je .drag
    or r13d, UI_PRESS_STARTED
.drag:
    test r12d, UI_DRAG
    jz .clicked
    cmp dword [ui_s+UiState.drag_started], 0
    je .dragging
    or r13d, UI_DRAG_STARTED
.dragging:
    cmp dword [ui_s+UiState.dragged], 0
    je .clicked
    cmp dword [ui_in+UiInput.down], 0
    je .clicked
    or r13d, UI_DRAGGING
.clicked:
    test r12d, UI_CLICK
    jz .end
    cmp rbx, [ui_s+UiState.click_id]
    jne .end
    or r13d, UI_CLICKED
    cmp dword [ui_s+UiState.double], 0
    je .end
    or r13d, UI_DOUBLE
.end:
    mov eax, r13d
    done
.hover_disabled:
    mov eax, UI_HOVER_DISABLED
    done
.nothing:
    xor eax, eax
    done
endproc

; ui_block(id, &rect): a claim that keeps the pointer and the wheel from
; whatever is under it.
proc ui_block
    frame
    mov edx, UI_ENT_BLOCK
    call ui_claim_
    done
endproc

; ui_visuals(UI_* bits) -> the WidgetVisuals for that state.
public ui_visuals
ui_visuals:
    lea rax, [ui_vis_active]
    test edi, UI_PRESSED
    jnz .end
    lea rax, [ui_vis_hovered]
    test edi, UI_HOVERED
    jnz .end
    lea rax, [ui_vis_inactive]
.end:
    ret

; ui_pointer_in(&rect) -> 1 if the pointer is in the rectangle and the clip.
public ui_pointer_in
ui_pointer_in:
    xor eax, eax
    cmp dword [ui_in+UiInput.has_pointer], 0
    je .end
    movsd xmm0, [ui_in+UiInput.mx]
    movsd xmm1, [ui_in+UiInput.my]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    jb .end
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x1]
    jae .end
    comisd xmm1, [ui_s+UiState.clip+UiEnt.y0]
    jb .end
    comisd xmm1, [ui_s+UiState.clip+UiEnt.y1]
    jae .end
    movsd xmm2, [rdi+Rect.x]
    comisd xmm0, xmm2
    jb .end
    addsd xmm2, [rdi+Rect.w]
    comisd xmm0, xmm2
    jae .end
    movsd xmm2, [rdi+Rect.y]
    comisd xmm1, xmm2
    jb .end
    addsd xmm2, [rdi+Rect.h]
    comisd xmm1, xmm2
    jae .end
    mov eax, 1
.end:
    ret

; ui_key_pressed(key, modifiers) -> 1 if it was pressed this frame, with
; just those modifiers. Takes it, so that no one else acts on it.
public ui_key_pressed
ui_key_pressed:
    xor ecx, ecx
    lea rdx, [ui_in+UiInput.keys]
.next:
    cmp ecx, [ui_in+UiInput.nkeys]
    jae .none
    cmp [rdx+rcx*8], edi
    jne .step
    cmp [rdx+rcx*8+4], esi
    jne .step
    mov dword [rdx+rcx*8], 0
    mov eax, 1
    ret
.step:
    inc ecx
    jmp .next
.none:
    xor eax, eax
    ret

; ---------------------------------------------------------------------------
; Clipping and disabling

; ui_clip_push(&rect): from here, draw and claim only inside the rectangle,
; and inside the clip there was.
proc ui_clip_push
    lvar .x
    lvar .y
    lvar .w
    lvar .h
    frame rbx
    mov rbx, rdi
    ccall buf_alloc, &ui_s+UiState.clips, 32
    movdqu xmm0, [ui_s+UiState.clip+UiEnt.x0]
    movdqu xmm1, [ui_s+UiState.clip+UiEnt.x1]
    movdqu [rax], xmm0
    movdqu [rax+16], xmm1
    movsd xmm0, [rbx+Rect.x]
    movsd xmm1, [rbx+Rect.y]
    movsd xmm2, xmm0
    addsd xmm2, [rbx+Rect.w]
    movsd xmm3, xmm1
    addsd xmm3, [rbx+Rect.h]
    maxsd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    maxsd xmm1, [ui_s+UiState.clip+UiEnt.y0]
    minsd xmm2, [ui_s+UiState.clip+UiEnt.x1]
    minsd xmm3, [ui_s+UiState.clip+UiEnt.y1]
    maxsd xmm2, xmm0                ; nothing left: an empty rectangle
    maxsd xmm3, xmm1
    movsd [ui_s+UiState.clip+UiEnt.x0], xmm0
    movsd [ui_s+UiState.clip+UiEnt.y0], xmm1
    movsd [ui_s+UiState.clip+UiEnt.x1], xmm2
    movsd [ui_s+UiState.clip+UiEnt.y1], xmm3
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    subsd xmm2, xmm0
    subsd xmm3, xmm1
    movsd [rbp+.w], xmm2
    movsd [rbp+.h], xmm3
    ccall cairo_save, [ui_s+UiState.cr]
    crcall cairo_rectangle, [rbp+.x], [rbp+.y], [rbp+.w], [rbp+.h]
    ccall cairo_clip, [ui_s+UiState.cr]
    done
endproc

; ui_clip_pop(): back to the clip before the last ui_clip_push.
proc ui_clip_pop
    frame
    mov rax, [ui_s+UiState.clips+Buf.len]
    cmp rax, 32
    jb .end
    sub rax, 32
    mov [ui_s+UiState.clips+Buf.len], rax
    add rax, [ui_s+UiState.clips+Buf.ptr]
    movdqu xmm0, [rax]
    movdqu xmm1, [rax+16]
    movdqu [ui_s+UiState.clip+UiEnt.x0], xmm0
    movdqu [ui_s+UiState.clip+UiEnt.x1], xmm1
    ccall cairo_restore, [ui_s+UiState.cr]
.end:
    done
endproc

; ui_clip_get(&rect): the clip rectangle now.
public ui_clip_get
ui_clip_get:
    movsd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    movsd xmm1, [ui_s+UiState.clip+UiEnt.y0]
    movsd [rdi+Rect.x], xmm0
    movsd [rdi+Rect.y], xmm1
    movsd xmm2, [ui_s+UiState.clip+UiEnt.x1]
    subsd xmm2, xmm0
    movsd xmm3, [ui_s+UiState.clip+UiEnt.y1]
    subsd xmm3, xmm1
    movsd [rdi+Rect.w], xmm2
    movsd [rdi+Rect.h], xmm3
    ret

; ui_visible(&rect) -> 1 if any of the rectangle is inside the clip.
public ui_visible
ui_visible:
    xor eax, eax
    movsd xmm0, [rdi+Rect.x]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x1]
    jae .end
    addsd xmm0, [rdi+Rect.w]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    jbe .end
    movsd xmm0, [rdi+Rect.y]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.y1]
    jae .end
    addsd xmm0, [rdi+Rect.h]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.y0]
    jbe .end
    mov eax, 1
.end:
    ret

; ui_enable_push(enabled): from here, what is drawn is faded and takes no
; presses unless `enabled`. A disabled region stays so whatever is pushed
; inside it.
proc ui_enable_push
    frame rbx
    mov ebx, edi
    ccall buf_alloc, &ui_s+UiState.enables, 16
    mov ecx, [ui_s+UiState.disabled]
    mov [rax], rcx
    mov rdx, [ui_s+UiState.opacity]
    mov [rax+8], rdx
    test ebx, ebx
    jnz .end
    test ecx, ecx
    jnz .end
    mov dword [ui_s+UiState.disabled], 1
    movsd xmm0, [ui_s+UiState.opacity]
    mulsd xmm0, [f_half]
    movsd [ui_s+UiState.opacity], xmm0
.end:
    done
endproc

; ui_enable_pop()
public ui_enable_pop
ui_enable_pop:
    mov rax, [ui_s+UiState.enables+Buf.len]
    cmp rax, 16
    jb .end
    sub rax, 16
    mov [ui_s+UiState.enables+Buf.len], rax
    add rax, [ui_s+UiState.enables+Buf.ptr]
    mov ecx, [rax]
    mov [ui_s+UiState.disabled], ecx
    mov rcx, [rax+8]
    mov [ui_s+UiState.opacity], rcx
.end:
    ret

; ui_enabled() -> 1 unless in a disabled region.
public ui_enabled
ui_enabled:
    xor eax, eax
    cmp dword [ui_s+UiState.disabled], 0
    sete al
    ret

; ---------------------------------------------------------------------------
; Memory for a frame

; ui_fmt(format, ...) -> formatted text that lasts until the next frame.
proc ui_fmt
    va_enter 1
    lvar .buf, Buf_size
    frame rbx
    xor eax, eax
    mov [rbp+.buf+Buf.ptr], rax
    mov [rbp+.buf+Buf.len], rax
    mov [rbp+.buf+Buf.cap], rax
    mov rsi, rdi
    ccall buf_vfmt, &rbp+.buf, rsi, &rbp+16
    ccall buf_cstr, &rbp+.buf
    ccall arena_dup, &ui_s+UiState.arena, rax, [rbp+.buf+Buf.len]
    mov rbx, rax
    ccall buf_free, &rbp+.buf
    mov rax, rbx
    done
endproc

; ui_alloc(bytes) -> memory that lasts until the next frame.
proc ui_alloc
    frame
    mov rsi, rdi
    ccall arena_alloc, &ui_s+UiState.arena, rsi
    done
endproc

; ui_strdup(text) -> a copy that lasts until the next frame.
proc ui_strdup
    frame rbx
    mov rbx, rdi
    ccall strlen, rbx
    ccall arena_dup, &ui_s+UiState.arena, rbx, rax
    done
endproc

; ---------------------------------------------------------------------------
; Colours

; ui_set_accent(colour)
public ui_set_accent
ui_set_accent:
    mov [ui_s+UiState.accent], edi
    ret

; ui_accent() -> the accent colour.
public ui_accent
ui_accent:
    mov eax, [ui_s+UiState.accent]
    test eax, eax
    jnz .end
    mov eax, UI_ACCENT_DEFAULT
.end:
    ret

; ui_color_lerp(a, b; xmm0: t) -> the colour t of the way from a to b, each
; channel on its own, as egui's lerp_to_gamma.
public ui_color_lerp
ui_color_lerp:
    xor eax, eax
    xor r9d, r9d
    mov r10d, 255
    mov ecx, 24
.channel:
    mov edx, edi
    shr edx, cl
    and edx, 255
    mov r8d, esi
    shr r8d, cl
    and r8d, 255
    sub r8d, edx
    cvtsi2sd xmm1, r8d
    mulsd xmm1, xmm0
    cvtsi2sd xmm2, edx
    addsd xmm1, xmm2
    cvtsd2si r8d, xmm1
    test r8d, r8d
    cmovs r8d, r9d
    cmp r8d, 255
    cmovg r8d, r10d
    shl r8d, cl
    or eax, r8d
    sub ecx, 8
    jns .channel
    ret

; ui_color_fade(colour; xmm0: factor) -> the colour that much as strong: its
; alpha scaled, which is what egui's gamma_multiply comes to.
public ui_color_fade
ui_color_fade:
    mov eax, edi
    and edi, 255
    cvtsi2sd xmm1, edi
    mulsd xmm1, xmm0
    cvtsd2si ecx, xmm1
    xor edx, edx
    test ecx, ecx
    cmovs ecx, edx
    mov edx, 255
    cmp ecx, 255
    cmovg ecx, edx
    and eax, 0xffffff00
    or eax, ecx
    ret

; ui_gradient_at(stops, count; xmm0: across) -> the colour of a gradient of
; at least two stops, `across` it from 0 at its left to 1 at its right.
public ui_gradient_at
ui_gradient_at:
    xor ecx, ecx
.find:
    cmp rcx, rsi
    jae .last
    mov rax, rcx
    shl rax, 4
    comisd xmm0, [rdi+rax+GradientStop.at]
    jbe .found
    inc rcx
    jmp .find
.last:
    lea rcx, [rsi-1]
.found:
    test rcx, rcx
    jnz .between
    mov ecx, 1
.between:
    shl rcx, 4
    lea rdx, [rdi+rcx]
    movsd xmm1, [rdx-GradientStop_size+GradientStop.at]
    movsd xmm2, [rdx+GradientStop.at]
    subsd xmm0, xmm1
    subsd xmm2, xmm1
    divsd xmm0, xmm2
    pxor xmm1, xmm1
    maxsd xmm0, xmm1
    minsd xmm0, [f_one]
    mov edi, [rdx-GradientStop_size+GradientStop.color]
    mov esi, [rdx+GradientStop.color]
    jmp ui_color_lerp

; ---------------------------------------------------------------------------
; What the frame asks of the window. The window does it once the frame is
; drawn (ui_gtk.asm); without a window, tests read it back.

public ui_request_repaint
ui_request_repaint:
    mov dword [ui_s+UiState.req+UiRequests.repaint], 1
    ret

public ui_request_repaint_after
ui_request_repaint_after:
    test edi, edi
    jg .set
    mov edi, 1
.set:
    mov eax, [ui_s+UiState.req+UiRequests.repaint_ms]
    test eax, eax
    jz .store
    cmp edi, eax
    jae .end
.store:
    mov [ui_s+UiState.req+UiRequests.repaint_ms], edi
.end:
    ret

public ui_close
ui_close:
    mov dword [ui_s+UiState.req+UiRequests.close], 1
    ret

public ui_minimize
ui_minimize:
    mov dword [ui_s+UiState.req+UiRequests.minimize], 1
    ret

public ui_set_maximized
ui_set_maximized:
    mov eax, 2
    mov ecx, 1
    test edi, edi
    cmovnz eax, ecx
    mov [ui_s+UiState.req+UiRequests.maximize], eax
    ret

public ui_start_move
ui_start_move:
    mov dword [ui_s+UiState.req+UiRequests.move], 1
    ret

public ui_start_resize
ui_start_resize:
    inc edi
    mov [ui_s+UiState.req+UiRequests.resize], edi
    ret

public ui_set_cursor
ui_set_cursor:
    mov [ui_s+UiState.req+UiRequests.cursor], edi
    ret

proc ui_open_url
    frame
    call ui_strdup
    mov [ui_s+UiState.req+UiRequests.url], rax
    done
endproc

; ---------------------------------------------------------------------------
; The texts of the last frame, for tests

; ui_text_count() -> how many texts the last frame drew.
public ui_text_count
ui_text_count:
    mov rax, [ui_s+UiState.items+Buf.len]
    xor edx, edx
    mov ecx, TextItem_size
    div rcx
    ret

; ui_text_item(index) -> its TextItem, or 0.
public ui_text_item
ui_text_item:
    imul rdi, rdi, TextItem_size
    xor eax, eax
    cmp rdi, [ui_s+UiState.items+Buf.len]
    jae .end
    mov rax, [ui_s+UiState.items+Buf.ptr]
    add rax, rdi
.end:
    ret

; ui_text_find(text, &rect or 0) -> 1 if the last frame drew exactly that
; text; the rectangle of the first such is filled in.
proc ui_text_find
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov r13, rsi
    mov rbx, [ui_s+UiState.items+Buf.ptr]
    mov r14, [ui_s+UiState.items+Buf.len]
    add r14, rbx
.next:
    cmp rbx, r14
    jae .none
    ccall strcmp, [rbx+TextItem.text], r12
    test eax, eax
    jz .found
    add rbx, TextItem_size
    jmp .next
.found:
    test r13, r13
    jz .yes
    movdqu xmm0, [rbx+TextItem.x]
    movdqu xmm1, [rbx+TextItem.w]
    movdqu [r13+Rect.x], xmm0
    movdqu [r13+Rect.w], xmm1
.yes:
    mov eax, 1
    done
.none:
    xor eax, eax
    done
endproc
