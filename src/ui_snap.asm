; ui_snap.asm - frames without a window, for tests: a picture in memory to
; draw on, a pointer and a keyboard that do what the test says, and a clock
; that only moves when told to. The frame procedure, and all it calls, run
; exactly as they do in the window.

%define MODULE_UI
%define UI_PART_SNAP
%include "ui.inc"

FRAME_NS equ 16000000               ; the time one frame takes

section .bss
    align 8
snap_surface:   resq 1
snap_cr:        resq 1

section .text

; ui_snapshot_begin(width, height) -> 0, or -1 if cairo made no picture.
proc ui_snapshot_begin
    frame
    mov dword [ui_s+UiState.headless], 1
    mov dword [ui_s+UiState.pending+UiPending.focused], 1
    call ui_snapshot_resize
    done
endproc

; ui_snapshot_resize(width, height) -> 0 or -1. A new picture of that size.
proc ui_snapshot_resize
    frame rbx, r12
    mov ebx, edi
    mov r12d, esi
    call ui_snapshot_end
    cvtsi2sd xmm0, ebx
    movsd [ui_s+UiState.pending+UiPending.w], xmm0
    cvtsi2sd xmm0, r12d
    movsd [ui_s+UiState.pending+UiPending.h], xmm0
    ccall cairo_image_surface_create, 0, rbx, r12   ; CAIRO_FORMAT_ARGB32
    mov [snap_surface], rax
    ccall cairo_surface_status, rax
    test eax, eax
    jnz .failed
    ccall cairo_create, [snap_surface]
    mov [snap_cr], rax
    xor eax, eax
    done
.failed:
    call ui_snapshot_end
    mov eax, -1
    done
endproc

; ui_snapshot_end(): let go of the picture.
proc ui_snapshot_end
    frame
    mov rdi, [snap_cr]
    test rdi, rdi
    jz .surface
    call cairo_destroy wrt ..plt
    mov qword [snap_cr], 0
.surface:
    mov rdi, [snap_surface]
    test rdi, rdi
    jz .end
    call cairo_surface_destroy wrt ..plt
    mov qword [snap_surface], 0
.end:
    done
endproc

; ui_snapshot_frame(frame procedure): let 16 ms pass and run one frame.
proc ui_snapshot_frame
    frame rbx
    mov rbx, rdi
    add qword [ui_s+UiState.fake_ns], FRAME_NS
    ccall ui_frame_, [snap_cr], rbx
    ; There is no window to maximize, but the next frame is told it was.
    mov eax, [ui_s+UiState.req+UiRequests.maximize]
    test eax, eax
    jz .end
    xor ecx, ecx
    cmp eax, 1
    sete cl
    mov [ui_s+UiState.pending+UiPending.maximized], ecx
.end:
    done
endproc

; ui_snapshot_frames(frame procedure, count)
proc ui_snapshot_frames
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
.next:
    test r12, r12
    jz .end
    ccall ui_snapshot_frame, rbx
    dec r12
    jmp .next
.end:
    done
endproc

; ui_snapshot_advance(milliseconds): let that much time pass.
public ui_snapshot_advance
ui_snapshot_advance:
    imul rdi, rdi, 1000000
    add [ui_s+UiState.fake_ns], rdi
    ret

; ui_snapshot_pointer(xmm0: x, xmm1: y)
public ui_snapshot_pointer
ui_snapshot_pointer:
    movsd [ui_s+UiState.pending+UiPending.mx], xmm0
    movsd [ui_s+UiState.pending+UiPending.my], xmm1
    mov dword [ui_s+UiState.pending+UiPending.has_pointer], 1
    ret

; ui_snapshot_pointer_leave()
public ui_snapshot_pointer_leave
ui_snapshot_pointer_leave:
    mov dword [ui_s+UiState.pending+UiPending.has_pointer], 0
    ret

; ui_snapshot_button(down)
public ui_snapshot_button
ui_snapshot_button:
    test edi, edi
    jz .up
    mov dword [ui_s+UiState.pending+UiPending.down], 1
    mov dword [ui_s+UiState.pending+UiPending.pressed], 1
    ret
.up:
    mov dword [ui_s+UiState.pending+UiPending.down], 0
    mov dword [ui_s+UiState.pending+UiPending.released], 1
    ret

; ui_snapshot_wheel(xmm0: x, xmm1: y)
public ui_snapshot_wheel
ui_snapshot_wheel:
    addsd xmm0, [ui_s+UiState.pending+UiPending.wheel_x]
    movsd [ui_s+UiState.pending+UiPending.wheel_x], xmm0
    addsd xmm1, [ui_s+UiState.pending+UiPending.wheel_y]
    movsd [ui_s+UiState.pending+UiPending.wheel_y], xmm1
    ret

; ui_snapshot_text(text): type it.
proc ui_snapshot_text
    frame
    mov rsi, rdi
    ccall buf_puts, &ui_s+UiState.pending+UiPending.text, rsi
    done
endproc

; ui_snapshot_key(key, modifiers)
public ui_snapshot_key
ui_snapshot_key:
    mov eax, [ui_s+UiState.pending+UiPending.nkeys]
    cmp eax, UI_MAX_KEYS
    jae .end
    lea rcx, [ui_s+UiState.pending+UiPending.keys]
    mov [rcx+rax*8], edi
    mov [rcx+rax*8+4], esi
    inc eax
    mov [ui_s+UiState.pending+UiPending.nkeys], eax
.end:
    ret

; ui_snapshot_drop(path): a file dropped on the window.
proc ui_snapshot_drop
    frame rbx
    mov rbx, rdi
    ccall free, [ui_s+UiState.pending+UiPending.dropped]
    ccall strdup, rbx
    mov [ui_s+UiState.pending+UiPending.dropped], rax
    done
endproc

; ui_snapshot_window(focused, maximized)
public ui_snapshot_window
ui_snapshot_window:
    mov [ui_s+UiState.pending+UiPending.focused], edi
    mov [ui_s+UiState.pending+UiPending.maximized], esi
    ret

; ui_snapshot_dialog(path or 0): answer the file dialog that is open.
proc ui_snapshot_dialog
    frame rbx
    mov rbx, rdi
    cmp dword [ui_s+UiState.dialog], UI_DIALOG_WAITING
    jne .end
    mov dword [ui_s+UiState.dialog], UI_DIALOG_CANCELLED
    test rbx, rbx
    jz .end
    ccall strdup, rbx
    mov [ui_s+UiState.dialog_path], rax
    mov dword [ui_s+UiState.dialog], UI_DIALOG_CHOSEN
.end:
    done
endproc

; ui_snapshot_dialog_kind() -> the UI_DIALOG_* that waits for an answer.
public ui_snapshot_dialog_kind
ui_snapshot_dialog_kind:
    xor eax, eax
    cmp dword [ui_s+UiState.dialog], UI_DIALOG_WAITING
    jne .end
    mov eax, [ui_s+UiState.dialog_kind]
.end:
    ret

; ui_snapshot_requests() -> what the last frame asked of the window.
public ui_snapshot_requests
ui_snapshot_requests:
    lea rax, [ui_s+UiState.req]
    ret

; ui_snapshot_png(path) -> 0 if the picture was written.
proc ui_snapshot_png
    frame rbx
    mov rbx, rdi
    ccall cairo_surface_flush, [snap_surface]
    ccall cairo_surface_write_to_png, [snap_surface], rbx
    done
endproc
