%define MODULE_COMMON
%include "defs.inc"

section .text

proc progress_new
    frame
    ccall calloc, 1, Progress_size
    test rax, rax
    jz oom
    mov qword [rax+Progress.refs], 1
    done
endproc

public progress_ref
progress_ref:
    lock inc qword [rdi+Progress.refs]
    mov rax, rdi
    ret

proc progress_release
    frame rbx, r12, r13
    mov rbx, rdi
    test rbx, rbx
    jz .end
    lock dec qword [rbx+Progress.refs]
    jnz .end
    mov r12, [rbx+Progress.lines+Buf.ptr]
    mov r13, [rbx+Progress.lines+Buf.len]
    shr r13, 3
.line:
    test r13, r13
    jz .lines_done
    dec r13
    ccall free, [r12+r13*8]
    jmp .line
.lines_done:
    ccall buf_free, &rbx+Progress.lines
    ccall free, rbx
.end:
    done
endproc

proc progress_log
    va_enter 2
    lvar .line, Buf_size
    frame rbx, r12
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.line+Buf.ptr], rax
    mov [rbp+.line+Buf.len], rax
    mov [rbp+.line+Buf.cap], rax
    ccall buf_vfmt, &rbp+.line, rsi, &rbp+16
    ccall buf_take, &rbp+.line
    mov r12, rax
    ccall log_write, r12
    ccall pthread_mutex_lock, &rbx+Progress.mutex
    ccall buf_push8, &rbx+Progress.lines, r12
    ccall pthread_mutex_unlock, &rbx+Progress.mutex
    done
endproc

proc progress_line
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall pthread_mutex_lock, &rbx+Progress.mutex
    mov rax, [rbx+Progress.lines+Buf.len]
    shr rax, 3
    cmp r12, rax
    jae .none
    mov rax, [rbx+Progress.lines+Buf.ptr]
    ccall strdup, [rax+r12*8]
    test rax, rax
    jz oom
    mov r12, rax
    jmp .unlock
.none:
    xor r12d, r12d
.unlock:
    ccall pthread_mutex_unlock, &rbx+Progress.mutex
    mov rax, r12
    done
endproc

public progress_fraction
progress_fraction:
    pxor xmm0, xmm0
    mov rax, [rdi+Progress.total]
    test rax, rax
    jz .end
    cvtsi2ss xmm1, rax
    mov rax, [rdi+Progress.done]
    cvtsi2ss xmm0, rax
    divss xmm0, xmm1
.end:
    ret

proc check_name
    frame rbx
    mov rbx, rdi
    cmp byte [rdi], '/'
    je .unsafe
    mov rsi, rdi
.part:
    xor ecx, ecx
.byte:
    movzx eax, byte [rsi]
    inc rsi
    test al, al
    jz .part_end
    cmp al, '/'
    je .part_end
    cmp al, ':'
    je .unsafe
    cmp al, '\'
    je .unsafe
    cmp al, '.'
    je .byte
    cmp al, ' '
    je .byte
    mov ecx, 1
    jmp .byte
.part_end:
    test ecx, ecx
    jz .unsafe
    test al, al
    jnz .part
    xor eax, eax
    done
.unsafe:
    ccall err_make, 0, "unsafe path in manifest: %q", rbx
    done
endproc

proc destination
    lvar .stat, STAT_SIZE
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
    ccall check_name, r13
    test rax, rax
    jnz .end
    ccall buf_clear, rbx
    ccall buf_puts, rbx, r12
.part:
    mov rcx, [rbx+Buf.len]
    test rcx, rcx
    jz .name
    mov rax, [rbx+Buf.ptr]
    cmp byte [rax+rcx-1], '/'
    je .name
    ccall buf_putc, rbx, '/'
.name:
    mov r14, r13
.scan:
    movzx eax, byte [r14]
    test al, al
    jz .push
    cmp al, '/'
    je .push
    inc r14
    jmp .scan
.push:
    mov rdx, r14
    sub rdx, r13
    ccall buf_put, rbx, r13, rdx
    ccall lstat, [rbx+Buf.ptr], &rbp+.stat
    test eax, eax
    jnz .next
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFLNK
    je .link
.next:
    cmp byte [r14], 0
    je .ok
    lea r13, [r14+1]
    jmp .part
.ok:
    xor eax, eax
.end:
    done
.link:
    ccall err_make, 0, "output path contains a symbolic link: %s", [rbx+Buf.ptr]
    done
endproc

public path_parent
path_parent:
    xor eax, eax
    xor ecx, ecx
.next:
    movzx edx, byte [rdi+rcx]
    test dl, dl
    jz .end
    cmp dl, '/'
    jne .step
    mov rax, rcx
    test rcx, rcx
    jnz .step
    mov eax, 1
.step:
    inc rcx
    jmp .next
.end:
    ret

proc err_rw
    frame
    cmp edi, -1
    je .eof
    call err_io
    done
.eof:
    ccall err_make, 0, "failed to fill whole buffer"
    mov dword [rax+Err.kind], ERR_IO
    done
endproc
