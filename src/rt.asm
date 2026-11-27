; rt.asm - the runtime: what the rest of the program is written with.
; Buffers and formatting, a hash map, an arena, errors, files, threads and
; the clock. Layouts are in rt.inc.

%define MODULE_RT
%include "rt.inc"

section .text

; ---------------------------------------------------------------------------
; Giving up

; oom: out of memory. Does not return.
public oom
oom:
    and rsp, -16
    lea rdi, [.msg]
    call die
    rodata
.msg: db "trashpanda: out of memory", 10, 0
    section .text

; die(text): write text to stderr and abort. Does not return.
public die
die:
    and rsp, -16
    mov rbx, rdi
    call strlen wrt ..plt
    mov rdx, rax
    mov rsi, rbx
    mov edi, 2
    call write wrt ..plt
    call abort wrt ..plt

; ---------------------------------------------------------------------------
; Buf

; buf_reserve(buf, extra) -> the buffer's memory, with room for `extra`
; more bytes and the 0 after them.
proc buf_reserve
    frame rbx, r12
    mov rbx, rdi
    mov rax, [rbx+Buf.len]
    lea r12, [rax+rsi+1]
    cmp r12, [rbx+Buf.cap]
    jbe .ok
    mov rax, [rbx+Buf.cap]
    add rax, rax
    cmp rax, r12
    cmovb rax, r12
    mov ecx, 64
    cmp rax, rcx
    cmovb rax, rcx
    mov r12, rax
    ccall realloc, [rbx+Buf.ptr], r12
    test rax, rax
    jz oom
    mov [rbx+Buf.ptr], rax
    mov [rbx+Buf.cap], r12
.ok:
    mov rax, [rbx+Buf.ptr]
    done
endproc

; buf_put(buf, bytes, count)
proc buf_put
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall buf_reserve, rbx, r13
    mov rdi, [rbx+Buf.len]
    add rdi, rax
    test r13, r13
    jz .end
    ccall memcpy, rdi, r12, r13
    add [rbx+Buf.len], r13
.end:
    mov rax, [rbx+Buf.ptr]
    mov rcx, [rbx+Buf.len]
    mov byte [rax+rcx], 0
    done
endproc

; buf_putc(buf, byte)
proc buf_putc
    frame rbx, r12
    mov rbx, rdi
    mov r12d, esi
    ccall buf_reserve, rbx, 1
    mov rcx, [rbx+Buf.len]
    mov [rax+rcx], r12b
    mov byte [rax+rcx+1], 0
    inc qword [rbx+Buf.len]
    done
endproc

; buf_puts(buf, text): append a C string; a null pointer adds nothing.
proc buf_puts
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    test rsi, rsi
    jz .end
    ccall strlen, r12
    ccall buf_put, rbx, r12, rax
.end:
    done
endproc

; buf_pad(buf, byte, count): append `byte` count times.
proc buf_pad
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    test r13, r13
    jle .end
    ccall buf_reserve, rbx, r13
    mov rdi, [rbx+Buf.len]
    add rdi, rax
    ccall memset, rdi, r12, r13
    add [rbx+Buf.len], r13
    mov rax, [rbx+Buf.ptr]
    mov rcx, [rbx+Buf.len]
    mov byte [rax+rcx], 0
.end:
    done
endproc

; buf_alloc(buf, count) -> `count` new bytes at the end, all 0.
proc buf_alloc
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall buf_reserve, rbx, r12
    mov rdi, [rbx+Buf.len]
    add rdi, rax
    add [rbx+Buf.len], r12
    lea rdx, [r12+1]
    ccall memset, rdi, 0, rdx
    done
endproc

; buf_push8(buf, value): append 8 bytes.
proc buf_push8
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall buf_reserve, rbx, 8
    mov rcx, [rbx+Buf.len]
    mov [rax+rcx], r12
    mov byte [rax+rcx+8], 0
    add qword [rbx+Buf.len], 8
    done
endproc

; buf_free(buf): free the memory; the buffer is empty and usable again.
proc buf_free
    frame rbx
    mov rbx, rdi
    ccall free, [rbx+Buf.ptr]
    xor eax, eax
    mov [rbx+Buf.ptr], rax
    mov [rbx+Buf.len], rax
    mov [rbx+Buf.cap], rax
    done
endproc

; buf_clear(buf): empty it, keeping its memory.
public buf_clear
buf_clear:
    mov qword [rdi+Buf.len], 0
    mov rax, [rdi+Buf.ptr]
    test rax, rax
    jz .end
    mov byte [rax], 0
.end:
    ret

; buf_cstr(buf) -> its text as a C string, never null.
proc buf_cstr
    frame rbx
    mov rbx, rdi
    ccall buf_reserve, rbx, 0
    mov rcx, [rbx+Buf.len]
    mov byte [rax+rcx], 0
    done
endproc

; buf_take(buf) -> its text as a C string to free(); the buffer is empty after.
proc buf_take
    frame rbx
    mov rbx, rdi
    ccall buf_cstr, rbx
    xor ecx, ecx
    mov [rbx+Buf.ptr], rcx
    mov [rbx+Buf.len], rcx
    mov [rbx+Buf.cap], rcx
    done
endproc

; buf_put_quoted(buf, bytes, count): text in double quotes with the escapes
; Rust's {:?} uses.
proc buf_put_quoted
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi+rdx]
    ccall buf_putc, rbx, '"'
.next:
    cmp r12, r13
    jae .close
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .backslashed
    cmp al, '\'
    je .backslashed
    cmp al, 10
    je .n
    cmp al, 13
    je .r
    cmp al, 9
    je .t
    test al, al
    jz .zero
    cmp al, 32
    jb .hex
    cmp al, 127
    je .hex
    ccall buf_putc, rbx, rax
    jmp .next
.backslashed:
    mov r14d, eax
    ccall buf_putc, rbx, '\'
    ccall buf_putc, rbx, r14
    jmp .next
.n: ccall buf_puts, rbx, "\n"
    jmp .next
.r: ccall buf_puts, rbx, "\r"
    jmp .next
.t: ccall buf_puts, rbx, "\t"
    jmp .next
.zero:
    ccall buf_puts, rbx, "\0"
    jmp .next
.hex:
    ccall buf_fmt, rbx, "\u{%x}", rax
    jmp .next
.close:
    ccall buf_putc, rbx, '"'
    done
endproc

; ---------------------------------------------------------------------------
; Formatting
;
; buf_vfmt(buf, format, arguments): append `format`, with each directive
; replaced by the next of `arguments`, an array of 8-byte values:
;
;   %s  a C string              %S  bytes and their count (two arguments)
;   %q  a C string, quoted      %Q  bytes and their count, quoted
;   %u  unsigned decimal        %d  signed decimal
;   %x  hexadecimal             %c  one byte
;   %f  a double, as its bits   %b  true or false
;   %H  a size in bytes, as "1.5 GiB"
;   %T  a time in seconds, as "6m 15s"
;   %D  a Unix time, as its date
;   %e  an Err and its causes   %%  a percent sign
;
; Between the % and the letter may come `0` (pad numbers with zeros), `-`
; (pad on the right), a width, and for %f a `.` and the digits after the
; point.
proc buf_vfmt
    lvar .prec
    lvar .p
    lvar .n
    lvar .tmp, 96
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
.next:
    mov rsi, r12
.scan:
    movzx eax, byte [r12]
    test al, al
    jz .tail
    cmp al, '%'
    je .directive
    inc r12
    jmp .scan
.tail:
    mov rdx, r12
    sub rdx, rsi
    jz .end
    ccall buf_put, rbx, rsi, rdx
.end:
    done
.directive:
    mov rdx, r12
    sub rdx, rsi
    jz .parse
    ccall buf_put, rbx, rsi, rdx
.parse:
    inc r12
    xor r14d, r14d                  ; width
    xor r15d, r15d                  ; 1: zeros, 2: pad on the right
    mov qword [rbp+.prec], -1
.flags:
    movzx eax, byte [r12]
    cmp al, '0'
    jne .minus
    or r15d, 1
    inc r12
    jmp .flags
.minus:
    cmp al, '-'
    jne .width
    or r15d, 2
    inc r12
    jmp .flags
.width:
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .dot
    imul r14, r14, 10
    add r14, rax
    inc r12
    jmp .width
.dot:
    cmp byte [r12], '.'
    jne .conv
    inc r12
    xor ecx, ecx
.digits:
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .digits_done
    imul rcx, rcx, 10
    add rcx, rax
    inc r12
    jmp .digits
.digits_done:
    mov [rbp+.prec], rcx
.conv:
    movzx eax, byte [r12]
    test al, al
    jz .end
    inc r12
    cmp al, 's'
    je .s
    cmp al, 'S'
    je .S
    cmp al, 'u'
    je .u
    cmp al, 'd'
    je .d
    cmp al, 'x'
    je .x
    cmp al, 'q'
    je .q
    cmp al, 'Q'
    je .Q
    cmp al, 'c'
    je .c
    cmp al, 'f'
    je .f
    cmp al, 'b'
    je .b
    cmp al, 'H'
    je .H
    cmp al, 'T'
    je .T
    cmp al, 'D'
    je .D
    cmp al, 'e'
    je .e
    ccall buf_putc, rbx, rax        ; %% and anything unknown
    jmp .next

.s: mov rax, [r13]
    add r13, 8
    test rax, rax
    jnz .s_len
    lea rax, [.null]
.s_len:
    mov [rbp+.p], rax
    ccall strlen, rax
    mov [rbp+.n], rax
    jmp .emit
.S: mov rax, [r13]
    mov [rbp+.p], rax
    mov rax, [r13+8]
    mov [rbp+.n], rax
    add r13, 16
    jmp .emit
.c: mov rax, [r13]
    add r13, 8
    mov [rbp+.tmp], al
    lea rax, [rbp+.tmp]
    mov [rbp+.p], rax
    mov qword [rbp+.n], 1
    jmp .emit
.b: mov rax, [r13]
    add r13, 8
    lea rcx, [.true]
    lea rdx, [.false]
    test rax, rax
    cmovz rcx, rdx
    mov [rbp+.p], rcx
    mov eax, 4
    mov edx, 5
    cmovz eax, edx
    mov [rbp+.n], rax
    jmp .emit
.d: mov rax, [r13]
    add r13, 8
    test rax, rax
    jns .decimal
    neg rax
    lea rdi, [rbp+.tmp+95]
    call .digits_of
    dec rdi
    mov byte [rdi], '-'
    jmp .number
.u: mov rax, [r13]
    add r13, 8
.decimal:
    lea rdi, [rbp+.tmp+95]
    call .digits_of
.number:
    mov [rbp+.p], rdi
    lea rax, [rbp+.tmp+95]
    sub rax, rdi
    mov [rbp+.n], rax
    jmp .emit
.x: mov rax, [r13]
    add r13, 8
    lea rdi, [rbp+.tmp+95]
    lea rsi, [.hexdigits]
.x_loop:
    mov ecx, eax
    and ecx, 15
    movzx ecx, byte [rsi+rcx]
    dec rdi
    mov [rdi], cl
    shr rax, 4
    jnz .x_loop
    jmp .number
.f: mov rax, [r13]
    add r13, 8
    movq xmm0, rax
    mov rcx, [rbp+.prec]
    test rcx, rcx
    jns .f_print
    mov ecx, 6
.f_print:
    lea rdi, [rbp+.tmp]
    mov esi, 96
    lea rdx, [.float]
    mov eax, 1
    call snprintf wrt ..plt
    jmp .tmp_text
.H: mov rsi, [r13]
    add r13, 8
    lea rdi, [rbp+.tmp]
    call human_into
    jmp .tmp_text
.T: mov rsi, [r13]
    add r13, 8
    lea rdi, [rbp+.tmp]
    call duration_into
    jmp .tmp_text
.D: mov rsi, [r13]
    add r13, 8
    lea rdi, [rbp+.tmp]
    call date_into
.tmp_text:
    cdqe
    mov [rbp+.n], rax
    lea rax, [rbp+.tmp]
    mov [rbp+.p], rax
    jmp .emit
.q: mov rax, [r13]
    add r13, 8
    test rax, rax
    jnz .q_len
    lea rax, [.null]
.q_len:
    mov [rbp+.p], rax
    ccall strlen, rax
    ccall buf_put_quoted, rbx, [rbp+.p], rax
    jmp .next
.Q: ccall buf_put_quoted, rbx, [r13], [r13+8]
    add r13, 16
    jmp .next
.e: ccall err_chain, rbx, [r13]
    add r13, 8
    jmp .next

; Append the text at .p, .n bytes long, padded to the width.
.emit:
    mov rdx, r14
    sub rdx, [rbp+.n]
    jle .plain
    test r15d, 2
    jnz .left
    mov esi, ' '
    test r15d, 1
    jz .pad
    mov esi, '0'
.pad:
    ccall buf_pad, rbx, rsi, rdx
.plain:
    ccall buf_put, rbx, [rbp+.p], [rbp+.n]
    jmp .next
.left:
    ccall buf_put, rbx, [rbp+.p], [rbp+.n]
    mov rdx, r14
    sub rdx, [rbp+.n]
    ccall buf_pad, rbx, ' ', rdx
    jmp .next

; Write the decimal digits of rax ending just before rdi; rdi -> the first.
.digits_of:
    mov ecx, 10
.digits_loop:
    xor edx, edx
    div rcx
    add dl, '0'
    dec rdi
    mov [rdi], dl
    test rax, rax
    jnz .digits_loop
    ret

    rodata
.null:      db "(null)", 0
.true:      db "true", 0
.false:     db "false", 0
.float:     db "%.*f", 0
.hexdigits: db "0123456789abcdef"
endproc

; buf_fmt(buf, format, ...)
proc buf_fmt
    va_enter 2
    frame
    ccall buf_vfmt, rdi, rsi, &rbp+16
    done
endproc

; human_into(text, bytes) -> length. "512 B", "1.5 KiB" ... "2.0 TiB".
proc human_into
    frame
    cmp rsi, 1024
    jae .scaled
    mov rcx, rsi
    lea rdx, [.plain]
    mov esi, 40
    xor eax, eax
    call snprintf wrt ..plt
    done
.scaled:
    cvtsi2sd xmm0, rsi
    test rsi, rsi
    jns .loop_start
    ; Above 2^63: halve, convert, double.
    mov rax, rsi
    shr rax, 1
    cvtsi2sd xmm0, rax
    addsd xmm0, xmm0
.loop_start:
    xor ecx, ecx
    movsd xmm1, [.k]
.loop:
    ucomisd xmm0, xmm1
    jb .print
    cmp ecx, 4
    jae .print
    divsd xmm0, xmm1
    inc ecx
    jmp .loop
.print:
    lea rax, [.units]
    lea rcx, [rax+rcx*4-4]
    lea rdx, [.unit]
    mov esi, 40
    mov eax, 1
    call snprintf wrt ..plt
    done
    rodata
    align 8
.k:     dq 1024.0
.plain: db "%lu B", 0
.unit:  db "%.1f %s", 0
.units: db "KiB", 0, "MiB", 0, "GiB", 0, "TiB", 0
endproc

; duration_into(text, seconds) -> length. "45s", "6m 15s", "2h 05m".
proc duration_into
    frame
    mov rax, rsi
    cmp rax, 60
    jae .minutes
    mov rcx, rax
    lea rdx, [.s]
    jmp .print
.minutes:
    cmp rax, 3600
    jae .hours
    xor edx, edx
    mov ecx, 60
    div rcx
    mov r8, rdx
    mov rcx, rax
    lea rdx, [.ms]
    jmp .print
.hours:
    xor edx, edx
    mov ecx, 3600
    div rcx
    mov r9, rax
    mov rax, rdx
    xor edx, edx
    mov ecx, 60
    div rcx
    mov r8, rax
    mov rcx, r9
    lea rdx, [.hm]
.print:
    mov esi, 40
    xor eax, eax
    call snprintf wrt ..plt
    done
    rodata
.s:  db "%lus", 0
.ms: db "%lum %02lus", 0
.hm: db "%luh %02lum", 0
endproc

; date_into(text, unix time) -> length. "2026-11-18" (UTC).
; Howard Hinnant's civil_from_days, with days counted from 0000-03-01.
proc date_into
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov rax, rsi
    xor edx, edx
    mov ecx, 86400
    div rcx
    add rax, 719468                 ; days
    xor edx, edx
    mov ecx, 146097
    div rcx
    mov r12, rax                    ; era
    mov r13, rdx                    ; day of era
    ; year of era = (doe - doe/1460 + doe/36524 - doe/146096) / 365
    mov rax, r13
    xor edx, edx
    mov ecx, 1460
    div rcx
    mov r8, r13
    sub r8, rax
    mov rax, r13
    xor edx, edx
    mov ecx, 36524
    div rcx
    add r8, rax
    mov rax, r13
    xor edx, edx
    mov ecx, 146096
    div rcx
    sub r8, rax
    mov rax, r8
    xor edx, edx
    mov ecx, 365
    div rcx
    mov r14, rax                    ; year of era
    ; day of year = doe - (365*yoe + yoe/4 - yoe/100)
    imul r8, r14, 365
    mov rax, r14
    shr rax, 2
    add r8, rax
    mov rax, r14
    xor edx, edx
    mov ecx, 100
    div rcx
    sub r8, rax
    sub r13, r8                     ; day of year
    ; month from March = (5*doy + 2) / 153
    lea rax, [r13+r13*4+2]
    xor edx, edx
    mov ecx, 153
    div rcx
    mov r9, rax                     ; month from March
    ; day = doy - (153*mp + 2)/5 + 1
    imul rax, r9, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    sub r13, rax
    inc r13                         ; day
    lea r8, [r9+3]
    cmp r9, 10
    jb .month
    lea r8, [r9-9]
.month:
    imul rcx, r12, 400
    add rcx, r14                    ; year
    cmp r8, 2
    ja .print
    inc rcx
.print:
    mov r9, r13
    lea rdx, [.fmt]
    mov esi, 40
    mov rdi, rbx
    xor eax, eax
    call snprintf wrt ..plt
    done
    rodata
.fmt: db "%lu-%02lu-%02lu", 0
endproc

; ---------------------------------------------------------------------------
; Errors

; err_make(cause, format, ...) -> a new Err saying `format`, caused by
; `cause`, which may be null.
proc err_make
    va_enter 2
    lvar .buf, Buf_size
    frame rbx, r12
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.buf+Buf.ptr], rax
    mov [rbp+.buf+Buf.len], rax
    mov [rbp+.buf+Buf.cap], rax
    ccall buf_vfmt, &rbp+.buf, rsi, &rbp+16
    ccall buf_cstr, &rbp+.buf
    mov r12, rax
    ccall malloc, Err_size
    test rax, rax
    jz oom
    mov [rax+Err.msg], r12
    mov [rax+Err.cause], rbx
    mov qword [rax+Err.kind], 0
    done
endproc

; err_io(errno) -> an Err for an operating system error, worded as Rust
; words them: "No such file or directory (os error 2)".
proc err_io
    lvar .text, 256
    frame rbx
    mov ebx, edi
    ccall strerror_r, rbx, &rbp+.text, 256
    ccall err_make, 0, "%s (os error %u)", rax, rbx
    mov dword [rax+Err.kind], ERR_IO
    mov [rax+Err.code], ebx
    done
endproc

; err_errno() -> err_io for the error the last library call left.
proc err_errno
    frame
    call __errno_location wrt ..plt
    mov edi, [rax]
    call err_io
    done
endproc

; err_free(err): free an Err and its causes. Null is fine.
proc err_free
    frame rbx, r12
    mov rbx, rdi
.next:
    test rbx, rbx
    jz .end
    mov r12, [rbx+Err.cause]
    ccall free, [rbx+Err.msg]
    ccall free, rbx
    mov rbx, r12
    jmp .next
.end:
    done
endproc

; err_chain(buf, err): append "what went wrong: its cause: that one's cause".
proc err_chain
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
.next:
    test r12, r12
    jz .end
    ccall buf_puts, rbx, [r12+Err.msg]
    mov r12, [r12+Err.cause]
    test r12, r12
    jz .end
    ccall buf_puts, rbx, ": "
    jmp .next
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Map

; map_hash(key, length) -> hash. FNV-1a, then mixed so that the low bits,
; which pick the slot, depend on every byte.
public map_hash
map_hash:
    mov rax, 0xcbf29ce484222325
    mov rcx, 0x100000001b3
    test rsi, rsi
    jz .mix
.byte:
    movzx edx, byte [rdi]
    xor rax, rdx
    imul rax, rcx
    inc rdi
    dec rsi
    jnz .byte
.mix:
    mov rdx, rax
    shr rdx, 32
    xor rax, rdx
    mov rcx, 0x9E3779B97F4A7C15
    imul rax, rcx
    mov rdx, rax
    shr rdx, 29
    xor rax, rdx
    ret

; map_find_(map, key, length, hash) -> rax: the entry, or 0 if there is
; none, and then rdx: the slot to put one in (0 if the map has no slots).
proc map_find_
    lvar .tomb
    lvar .ent
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov qword [rbp+.tomb], 0
    mov rax, [rbx+Map.cap]
    test rax, rax
    jz .none
    lea r15, [rax-1]
    and r15, r14
.probe:
    mov rax, r15
    shl rax, 5
    add rax, [rbx+Map.ents]
    mov rcx, [rax+MAP_KEY]
    test rcx, rcx
    jz .empty
    cmp rcx, 1
    je .tombstone
    cmp [rax+MAP_HASH], r14
    jne .step
    cmp [rax+MAP_LEN], r13
    jne .step
    mov [rbp+.ent], rax
    ccall memcmp, rcx, r12, r13
    test eax, eax
    mov rax, [rbp+.ent]
    jne .step
    xor edx, edx
    done
.tombstone:
    cmp qword [rbp+.tomb], 0
    jne .step
    mov [rbp+.tomb], rax
.step:
    inc r15
    mov rax, [rbx+Map.cap]
    dec rax
    and r15, rax
    jmp .probe
.empty:
    mov rdx, [rbp+.tomb]
    test rdx, rdx
    cmovz rdx, rax
    xor eax, eax
    done
.none:
    xor eax, eax
    xor edx, edx
    done
endproc

; map_grow_(map): give the map more slots, or just clear out the slots of
; deleted entries if those are what filled it.
proc map_grow_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, [rbx+Map.cap]          ; old capacity
    mov r13, [rbx+Map.ents]         ; old entries
    mov r14d, 16
    test r12, r12
    jz .alloc
    mov r14, r12
    mov rax, [rbx+Map.count]
    shl rax, 1
    cmp rax, r12
    jb .alloc
    shl r14, 1
.alloc:
    ccall calloc, r14, MAP_ENT
    test rax, rax
    jz oom
    mov [rbx+Map.ents], rax
    mov [rbx+Map.cap], r14
    mov rax, [rbx+Map.count]
    mov [rbx+Map.used], rax
    dec r14                         ; mask
    xor r15d, r15d
.move:
    cmp r15, r12
    jae .moved
    mov rsi, r15
    shl rsi, 5
    add rsi, r13
    inc r15
    cmp qword [rsi+MAP_KEY], 1
    jbe .move
    mov rcx, [rsi+MAP_HASH]
    and rcx, r14
.slot:
    mov rdi, rcx
    shl rdi, 5
    add rdi, [rbx+Map.ents]
    cmp qword [rdi+MAP_KEY], 0
    je .place
    inc rcx
    and rcx, r14
    jmp .slot
.place:
    movdqu xmm0, [rsi]
    movdqu xmm1, [rsi+16]
    movdqu [rdi], xmm0
    movdqu [rdi+16], xmm1
    jmp .move
.moved:
    ccall free, r13
    done
endproc

; map_get(map, key, length) -> the entry, or 0.
proc map_get
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall map_hash, r12, r13
    ccall map_find_, rbx, r12, r13, rax
    done
endproc

; map_entry(map, key, length) -> rax: the entry for the key, made if there
; was none; rdx: 1 if it was made just now. A new entry has the value 0
; and points at the caller's key, which has to outlive it and may not be
; null.
proc map_entry
    lvar .hash
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall map_hash, r12, r13
    mov [rbp+.hash], rax
    mov rax, [rbx+Map.used]
    inc rax
    shl rax, 2
    mov rcx, [rbx+Map.cap]
    lea rcx, [rcx+rcx*2]
    cmp rax, rcx
    jbe .find
    ccall map_grow_, rbx
.find:
    ccall map_find_, rbx, r12, r13, [rbp+.hash]
    test rax, rax
    jnz .found
    mov rax, rdx
    cmp qword [rax+MAP_KEY], 0
    jne .reuse
    inc qword [rbx+Map.used]
.reuse:
    inc qword [rbx+Map.count]
    mov [rax+MAP_KEY], r12
    mov [rax+MAP_LEN], r13
    mov rcx, [rbp+.hash]
    mov [rax+MAP_HASH], rcx
    mov qword [rax+MAP_VAL], 0
    mov edx, 1
    done
.found:
    xor edx, edx
    done
endproc

; map_del(map, key, length) -> rax: 1 if there was an entry, now gone;
; rdx: its value.
proc map_del
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall map_hash, r12, r13
    ccall map_find_, rbx, r12, r13, rax
    test rax, rax
    jz .end
    mov rdx, [rax+MAP_VAL]
    mov qword [rax+MAP_KEY], 1
    dec qword [rbx+Map.count]
    mov eax, 1
.end:
    done
endproc

; map_iter(map, position) -> the next entry, or 0 after the last. Start
; with the 8 bytes at `position` set to 0.
public map_iter
map_iter:
    mov rcx, [rsi]
.next:
    cmp rcx, [rdi+Map.cap]
    jae .end
    mov rax, rcx
    shl rax, 5
    add rax, [rdi+Map.ents]
    inc rcx
    cmp qword [rax+MAP_KEY], 1
    jbe .next
    mov [rsi], rcx
    ret
.end:
    mov [rsi], rcx
    xor eax, eax
    ret

; map_free(map): free the slots; the map is empty and usable again.
proc map_free
    frame rbx
    mov rbx, rdi
    ccall free, [rbx+Map.ents]
    xor eax, eax
    mov [rbx+Map.ents], rax
    mov [rbx+Map.cap], rax
    mov [rbx+Map.count], rax
    mov [rbx+Map.used], rax
    done
endproc

; ---------------------------------------------------------------------------
; Arena

ARENA_BLOCK equ 1 << 16

; arena_alloc(arena, bytes) -> memory aligned to 8, not cleared.
proc arena_alloc
    frame rbx, r12
    mov rbx, rdi
    lea r12, [rsi+7]
    and r12, -8
    mov rax, [rbx+Arena.cur]
    test rax, rax
    jz .block
    lea rcx, [rax+r12]
    cmp rcx, [rbx+Arena.end]
    ja .block
    mov [rbx+Arena.cur], rcx
    done
.block:
    cmp r12, ARENA_BLOCK / 4
    ja .own
    ccall malloc, ARENA_BLOCK
    test rax, rax
    jz oom
    mov rcx, [rbx+Arena.head]
    mov [rax], rcx
    mov [rbx+Arena.head], rax
    lea rcx, [rax+ARENA_BLOCK]
    mov [rbx+Arena.end], rcx
    add rax, 16
    lea rcx, [rax+r12]
    mov [rbx+Arena.cur], rcx
    done
.own:
    ; A big piece gets a block of its own, behind the one in use.
    lea rdi, [r12+16]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov rcx, [rbx+Arena.head]
    test rcx, rcx
    jz .first
    mov rdx, [rcx]
    mov [rax], rdx
    mov [rcx], rax
    add rax, 16
    done
.first:
    mov qword [rax], 0
    mov [rbx+Arena.head], rax
    add rax, 16
    done
endproc

; arena_zalloc(arena, bytes) -> memory aligned to 8, all 0.
proc arena_zalloc
    frame rbx
    mov rbx, rsi
    call arena_alloc
    ccall memset, rax, 0, rbx
    done
endproc

; arena_dup(arena, bytes, count) -> a copy with a 0 after it.
proc arena_dup
    frame rbx, r12
    mov rbx, rsi
    mov r12, rdx
    lea rsi, [rdx+1]
    call arena_alloc
    mov byte [rax+r12], 0
    ccall memcpy, rax, rbx, r12
    done
endproc

; arena_free(arena): free everything it handed out.
proc arena_free
    frame rbx, r12
    mov r12, rdi
    mov rdi, [r12+Arena.head]
.next:
    test rdi, rdi
    jz .end
    mov rbx, [rdi]
    call free wrt ..plt
    mov rdi, rbx
    jmp .next
.end:
    xor eax, eax
    mov [r12+Arena.head], rax
    mov [r12+Arena.cur], rax
    mov [r12+Arena.end], rax
    done
endproc

; ---------------------------------------------------------------------------
; Files

; file_read_all(path, buf) -> Err or 0. Appends the whole file to buf.
proc file_read_all
    frame rbx, r12, r13
    mov r12, rsi
    vcall open, rdi, O_RDONLY | O_CLOEXEC
    test eax, eax
    js .failed
    mov ebx, eax
.more:
    ccall buf_reserve, r12, 1 << 16
    mov rsi, [r12+Buf.len]
    add rsi, rax
    mov rdx, [r12+Buf.cap]
    sub rdx, [r12+Buf.len]
    dec rdx
    ccall read, rbx, rsi, rdx
    test rax, rax
    js .read_failed
    jz .eof
    add [r12+Buf.len], rax
    jmp .more
.eof:
    ccall buf_cstr, r12
    ccall close, rbx
    xor eax, eax
    done
.read_failed:
    call err_errno
    mov r13, rax
    ccall close, rbx
    mov rax, r13
    done
.failed:
    call err_errno
    done
endproc

; fd_write_all(fd, bytes, count) -> 0 or the errno.
proc fd_write_all
    frame rbx, r12, r13
    mov ebx, edi
    mov r12, rsi
    mov r13, rdx
.more:
    test r13, r13
    jz .ok
    ccall write, rbx, r12, r13
    test rax, rax
    js .failed
    add r12, rax
    sub r13, rax
    jmp .more
.failed:
    call __errno_location wrt ..plt
    mov eax, [rax]
    cmp eax, 4                      ; EINTR
    je .more
    done
.ok:
    xor eax, eax
    done
endproc

; file_write_all(path, bytes, count) -> Err or 0. Replaces the file.
proc file_write_all
    frame rbx, r12, r13
    mov r12, rsi
    mov r13, rdx
    vcall open, rdi, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o666
    test eax, eax
    js .failed
    mov ebx, eax
    ccall fd_write_all, rbx, r12, r13
    mov r12d, eax
    ccall close, rbx
    test r12d, r12d
    jz .ok
    ccall err_io, r12
    done
.ok:
    xor eax, eax
    done
.failed:
    call err_errno
    done
endproc

; pread_exact(fd, memory, count, offset) -> 0, the errno, or -1 if the
; file ends first.
proc pread_exact
    frame rbx, r12, r13, r14
    mov ebx, edi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
.more:
    test r13, r13
    jz .ok
    ccall pread, rbx, r12, r13, r14
    test rax, rax
    js .failed
    jz .short
    add r12, rax
    add r14, rax
    sub r13, rax
    jmp .more
.failed:
    call __errno_location wrt ..plt
    mov eax, [rax]
    cmp eax, 4
    je .more
    done
.short:
    mov eax, -1
    done
.ok:
    xor eax, eax
    done
endproc

; pwrite_all(fd, bytes, count, offset) -> 0 or the errno.
proc pwrite_all
    frame rbx, r12, r13, r14
    mov ebx, edi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
.more:
    test r13, r13
    jz .ok
    ccall pwrite, rbx, r12, r13, r14
    test rax, rax
    js .failed
    add r12, rax
    add r14, rax
    sub r13, rax
    jmp .more
.failed:
    call __errno_location wrt ..plt
    mov eax, [rax]
    cmp eax, 4
    je .more
    done
.ok:
    xor eax, eax
    done
endproc

; mkdir_p(path) -> 0 or the errno. Makes the folder and those above it.
proc mkdir_p
    lvar .stat, STAT_SIZE
    frame rbx, r12, r13
    cmp byte [rdi], 0
    jne .copy
    mov eax, ENOENT
    done
.copy:
    ccall strdup, rdi
    test rax, rax
    jz oom
    mov rbx, rax
    lea r12, [rbx+1]
.next:
    movzx eax, byte [r12]
    test al, al
    jz .last
    cmp al, '/'
    jne .step
    mov byte [r12], 0
    ccall mkdir, rbx, 0o777
    mov byte [r12], '/'
.step:
    inc r12
    jmp .next
.last:
    xor r13d, r13d
    ccall mkdir, rbx, 0o777
    test eax, eax
    jz .end
    call __errno_location wrt ..plt
    mov r13d, [rax]
    cmp r13d, EEXIST
    jne .end
    ccall stat, rbx, &rbp+.stat
    test eax, eax
    jnz .end
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFDIR
    jne .end
    xor r13d, r13d
.end:
    ccall free, rbx
    mov eax, r13d
    done
endproc

; ---------------------------------------------------------------------------
; Threads

; task_spawn(function, argument) -> a Task running function(argument).
proc task_spawn
    frame rbx, r12, r13
    mov r12, rdi
    mov r13, rsi
    ccall calloc, 1, Task_size
    test rax, rax
    jz oom
    mov rbx, rax
    mov [rbx+Task.fn], r12
    mov [rbx+Task.arg], r13
    ccall pthread_create, rbx, 0, &task_run_, rbx
    test eax, eax
    jz .end
    ccall die, `trashpanda: could not start a thread\n`
.end:
    mov rax, rbx
    done
endproc

proc task_run_
    frame rbx
    mov rbx, rdi
    mov rdi, [rbx+Task.arg]
    call [rbx+Task.fn]
    mov [rbx+Task.result], rax
    mov eax, 1
    xchg [rbx+Task.done], rax
    xor eax, eax
    done
endproc

; task_finished(task) -> whether its function has returned.
public task_finished
task_finished:
    mov rax, [rdi+Task.done]
    ret

; task_join(task) -> what its function returned. Frees the Task.
proc task_join
    frame rbx, r12
    mov rbx, rdi
    ccall pthread_join, [rbx+Task.thread], 0
    mov r12, [rbx+Task.result]
    ccall free, rbx
    mov rax, r12
    done
endproc

; threads_run(count, function, argument): call function(argument, index)
; on `count` threads, index 0 to count-1, and return when all have.
proc threads_run
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall calloc, rbx, 32
    test rax, rax
    jz oom
    mov r14, rax
    xor r15d, r15d
.start:
    cmp r15, rbx
    jae .started
    mov rax, r15
    shl rax, 5
    add rax, r14
    mov [rax+8], r12
    mov [rax+16], r13
    mov [rax+24], r15
    ccall pthread_create, rax, 0, &threads_run_one_, rax
    test eax, eax
    jz .next
    ; No thread to be had: do its share here.
    mov rax, r15
    shl rax, 5
    mov qword [r14+rax], 0
    ccall r12, r13, r15
.next:
    inc r15
    jmp .start
.started:
    xor r15d, r15d
.join:
    cmp r15, rbx
    jae .joined
    mov rax, r15
    shl rax, 5
    mov rdi, [r14+rax]
    inc r15
    test rdi, rdi
    jz .join
    xor esi, esi
    call pthread_join wrt ..plt
    jmp .join
.joined:
    ccall free, r14
    done
endproc

proc threads_run_one_
    frame
    mov rax, rdi
    mov rdi, [rax+16]
    mov rsi, [rax+24]
    call [rax+8]
    xor eax, eax
    done
endproc

; cpu_count() -> how many processors there are to use, at least 1.
proc cpu_count
    frame
    ccall sysconf, 84               ; _SC_NPROCESSORS_ONLN
    mov ecx, 1
    cmp rax, 1
    cmovl rax, rcx
    done
endproc

; ---------------------------------------------------------------------------
; The clock

; now_ns() -> nanoseconds on a clock that only runs forwards.
proc now_ns
    lvar .ts, 16
    frame
    ccall clock_gettime, 1, &rbp+.ts
    imul rax, [rbp+.ts], 1000000000
    add rax, [rbp+.ts+8]
    done
endproc

; now_ms() -> milliseconds on the same clock.
proc now_ms
    frame
    call now_ns
    xor edx, edx
    mov ecx, 1000000
    div rcx
    done
endproc

; sleep_ms(milliseconds)
proc sleep_ms
    lvar .ts, 16
    frame
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov [rbp+.ts], rax
    imul rdx, rdx, 1000000
    mov [rbp+.ts+8], rdx
    ccall nanosleep, &rbp+.ts, 0
    done
endproc

; ---------------------------------------------------------------------------
; Odds and ends

; parse_u64(text, length, &value) -> 1 if the text is a decimal number that
; fits, as Rust's str::parse takes it: digits, with at most a + before them.
public parse_u64
parse_u64:
    test rsi, rsi
    jz .bad
    cmp byte [rdi], '+'
    jne .digits
    inc rdi
    dec rsi
    jz .bad
.digits:
    xor eax, eax
    mov r8d, 10
.next:
    movzx ecx, byte [rdi]
    sub ecx, '0'
    cmp ecx, 9
    ja .bad
    mov r9, rdx
    mul r8
    mov r10, rdx
    mov rdx, r9
    test r10, r10
    jnz .bad
    add rax, rcx
    jc .bad
    inc rdi
    dec rsi
    jnz .next
    mov [rdx], rax
    mov eax, 1
    ret
.bad:
    xor eax, eax
    ret

; parse_u32(text, length, &value) -> 1 if the text is a number below 2^32.
; The value is stored as 8 bytes.
proc parse_u32
    frame rbx
    mov rbx, rdx
    call parse_u64
    test eax, eax
    jz .end
    mov rcx, [rbx]
    shr rcx, 32
    jz .end
    xor eax, eax
.end:
    done
endproc

; sort_u64(values, count): ascending, unsigned.
proc sort_u64
    frame
    ccall qsort, rdi, rsi, 8, &.compare
    done
.compare:
    mov rax, [rdi]
    cmp rax, [rsi]
    seta al
    setb cl
    movzx eax, al
    movzx ecx, cl
    sub eax, ecx
    ret
endproc

; sort_strs(strings, count): an array of C strings into byte order.
proc sort_strs
    frame
    ccall qsort, rdi, rsi, 8, &.compare
    done
.compare:
    mov rdi, [rdi]
    mov rsi, [rsi]
    jmp strcmp wrt ..plt
endproc

; lower_ascii(text): change A-Z to a-z in place, up to the 0.
public lower_ascii
lower_ascii:
    movzx eax, byte [rdi]
    test al, al
    jz .end
    lea ecx, [rax-'A']
    cmp ecx, 25
    ja .next
    or al, 0x20
    mov [rdi], al
.next:
    inc rdi
    jmp lower_ascii
.end:
    ret
