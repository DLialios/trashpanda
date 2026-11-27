; log.asm - the session log: a detailed, timestamped record of what the
; program did, written for whoever (or whatever) debugs it rather than for
; its users. People see short messages; the log keeps the whole story,
; including the full chain of every error. Depot keys are never written to it.

%define MODULE_LOG
%include "defs.inc"

; The most lines the session log holds, a few megabytes. A download on a bad
; connection logs every failed request, so without a limit it could grow by
; hundreds of megabytes.
LOG_LIMIT equ 20000

section .bss
    align 8
log_mutex:      resb MUTEX_SIZE
log_lines:      resb Buf_size       ; C strings
log_head:       resq 1              ; how many lines at the start are always kept
log_dropped:    resq 1              ; how many lines were dropped after those
log_began:      resq 1              ; now_ns() at the first line, plus 1

section .text

; log_write(text): add a line, stamped with the seconds since the log began.
proc log_write
    lvar .line, Buf_size
    frame rbx, r12, r13
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.line+Buf.ptr], rax
    mov [rbp+.line+Buf.len], rax
    mov [rbp+.line+Buf.cap], rax
    ccall pthread_mutex_lock, &log_mutex
    call now_ns
    mov rcx, [log_began]
    test rcx, rcx
    jnz .began
    lea rcx, [rax+1]
    mov [log_began], rcx
.began:
    dec rcx
    sub rax, rcx
    cvtsi2sd xmm0, rax
    divsd xmm0, [.billion]
    movq rdx, xmm0
    ccall buf_fmt, &rbp+.line, "%10.3f  ", rdx
    ; Later lines of a long entry are indented, so that every entry starts
    ; with its time.
.part:
    ccall strchr, rbx, 10
    test rax, rax
    jz .last
    mov r12, rax
    mov rdx, rax
    sub rdx, rbx
    ccall buf_put, &rbp+.line, rbx, rdx
    ccall buf_puts, &rbp+.line, `\n            `
    lea rbx, [r12+1]
    jmp .part
.last:
    ccall buf_puts, &rbp+.line, rbx
    ccall buf_take, &rbp+.line
    ccall log_push_, rax
    ccall pthread_mutex_unlock, &log_mutex
    done
    rodata
    align 8
.billion: dq 1000000000.0
endproc

; log_push_(line): add a line the log now owns. Past the limit, the oldest
; lines after the first tenth are dropped, a quarter at once, so that a long
; log keeps how the session began and how it is going.
proc log_push_
    frame rbx, r12, r13
    mov rbx, rdi
    mov rax, [log_lines+Buf.len]
    shr rax, 3
    cmp rax, LOG_LIMIT
    jb .push
    mov qword [log_head], LOG_LIMIT / 10
    add qword [log_dropped], LOG_LIMIT / 4
    mov r12, [log_lines+Buf.ptr]
    add r12, (LOG_LIMIT / 10) * 8
    xor r13d, r13d
.free:
    ccall free, [r12+r13*8]
    inc r13
    cmp r13, LOG_LIMIT / 4
    jb .free
    lea rsi, [r12+(LOG_LIMIT / 4) * 8]
    mov rdx, [log_lines+Buf.ptr]
    add rdx, [log_lines+Buf.len]
    sub rdx, rsi
    ccall memmove, r12, rsi, rdx
    sub qword [log_lines+Buf.len], (LOG_LIMIT / 4) * 8
.push:
    ccall buf_push8, &log_lines, rbx
    done
endproc

; log_fmt(format, ...): log_write of the formatted text.
proc log_fmt
    va_enter 1
    lvar .line, Buf_size
    frame
    xor eax, eax
    mov [rbp+.line+Buf.ptr], rax
    mov [rbp+.line+Buf.len], rax
    mov [rbp+.line+Buf.cap], rax
    mov rsi, rdi
    ccall buf_vfmt, &rbp+.line, rsi, &rbp+16
    ccall buf_cstr, &rbp+.line
    ccall log_write, rax
    ccall buf_free, &rbp+.line
    done
endproc

; log_text(buf): append the lines, each ending in a line break, with a note
; where any were dropped.
proc log_text
    frame rbx, r12, r13
    mov rbx, rdi
    ccall pthread_mutex_lock, &log_mutex
    xor r12d, r12d
    mov r13, [log_lines+Buf.len]
    shr r13, 3
.next:
    cmp qword [log_dropped], 0
    je .line
    cmp r12, [log_head]
    jne .line
    ccall buf_fmt, rbx, `%10s  (%u lines dropped here to keep the log small)\n`, "", [log_dropped]
.line:
    cmp r12, r13
    jae .end
    mov rax, [log_lines+Buf.ptr]
    ccall buf_puts, rbx, [rax+r12*8]
    ccall buf_putc, rbx, 10
    inc r12
    jmp .next
.end:
    ccall pthread_mutex_unlock, &log_mutex
    done
endproc

; log_save(path) -> Err. Save the whole log to a file.
proc log_save
    lvar .text, Buf_size
    frame rbx, r12
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    ccall log_text, &rbp+.text
    ccall file_write_all, rbx, [rbp+.text+Buf.ptr], [rbp+.text+Buf.len]
    mov r12, rax
    ccall buf_free, &rbp+.text
    mov rax, r12
    done
endproc

; log_start(mode, argc, argv): begin the log with what program this is and
; how it was started.
proc log_start
    lvar .text, Buf_size
    lvar .path, 4096
    lvar .hours
    lvar .minutes
    lvar .seconds
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    ccall time, 0
    mov r14, rax
    xor edx, edx
    mov ecx, 60
    div rcx
    mov [rbp+.seconds], rdx
    xor edx, edx
    div rcx
    mov [rbp+.minutes], rdx
    xor edx, edx
    mov ecx, 24
    div rcx
    mov [rbp+.hours], rdx
    ccall log_fmt, "trashpanda %s for %s, %s, started %D %02u:%02u:%02u UTC", VERSION, PLATFORM, rbx, r14, [rbp+.hours], [rbp+.minutes], [rbp+.seconds]

    xor eax, eax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    ccall buf_puts, &rbp+.text, "args: ["
    mov ebx, 1
.arg:
    cmp ebx, r12d
    jae .args_done
    cmp ebx, 1
    je .first
    ccall buf_puts, &rbp+.text, ", "
.first:
    ccall buf_fmt, &rbp+.text, "%q", [r13+rbx*8]
    inc ebx
    jmp .arg
.args_done:
    ccall buf_putc, &rbp+.text, ']'
    ccall log_write, [rbp+.text+Buf.ptr]
    ccall buf_free, &rbp+.text

    ccall readlink, "/proc/self/exe", &rbp+.path, 4095
    xor ecx, ecx
    test rax, rax
    cmovs rax, rcx
    mov byte [rbp+.path+rax], 0
    ccall log_fmt, "program: %q", &rbp+.path
    mov byte [rbp+.path], 0
    ccall getcwd, &rbp+.path, 4096
    ccall log_fmt, "current directory: %q", &rbp+.path
    call cpu_count
    ccall log_fmt, "cpus: %u", rax
    done
endproc

; log_brief(buf, err): append what went wrong, in a few words for people:
; the outermost description of the error, and its cause if that is a common
; one. The log keeps the rest.
proc log_brief
    lvar .start
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    mov rax, [rbx+Buf.len]
    mov [rbp+.start], rax
    ccall buf_puts, rbx, [r12+Err.msg]
.cause:
    mov r12, [r12+Err.cause]
    test r12, r12
    jz .capital
    mov eax, [r12+Err.kind]
    cmp eax, ERR_STATUS
    je .status
    cmp eax, ERR_TIMEOUT
    je .timeout
    cmp eax, ERR_CONNECT
    je .connect
    cmp eax, ERR_NETWORK
    je .network
    cmp eax, ERR_IO
    jne .cause
    ; An operating system error, in the words Rust has for its kind.
    mov eax, [r12+Err.code]
    lea rsi, [.kinds]
.kind:
    movzx ecx, byte [rsi]
    inc rsi
    cmp ecx, 255
    je .words
    cmp ecx, eax
    je .words
.skip:
    cmp byte [rsi], 0
    lea rsi, [rsi+1]
    jne .skip
    jmp .kind
.status:
    mov eax, [r12+Err.code]
    ccall buf_fmt, rbx, ": the server answered with error %u", rax
    jmp .capital
.timeout:
    lea rsi, [.s_timeout]
    jmp .words
.connect:
    lea rsi, [.s_connect]
    jmp .words
.network:
    lea rsi, [.s_network]
.words:
    mov rax, rsi
    ccall buf_fmt, rbx, ": %s", rax
.capital:
    mov rax, [rbx+Buf.ptr]
    add rax, [rbp+.start]
    movzx ecx, byte [rax]
    lea edx, [rcx-'a']
    cmp edx, 25
    ja .end
    and cl, 0xdf
    mov [rax], cl
.end:
    done
    rodata
.s_timeout: db "the connection timed out", 0
.s_connect: db "could not connect; check the internet connection", 0
.s_network: db "a network error", 0
; errno, then the words; 255 ends the list and matches any other.
.kinds:
    db 2, "it does not exist", 0
    db 13, "permission denied", 0
    db 1, "permission denied", 0
    db 28, "the drive is full", 0
    db 30, "the drive is read-only", 0
    db 0, "unexpected end of file", 0
    db 17, "entity already exists", 0
    db 20, "not a directory", 0
    db 21, "is a directory", 0
    db 39, "directory not empty", 0
    db 16, "resource busy", 0
    db 26, "executable file busy", 0
    db 27, "file too large", 0
    db 18, "cross-device link or rename", 0
    db 36, "invalid filename", 0
    db 40, "filesystem loop or indirection limit (e.g. symlink loop)", 0
    db 12, "out of memory", 0
    db 122, "quota exceeded", 0
    db 22, "invalid input parameter", 0
    db 4, "operation interrupted", 0
    db 255, "uncategorized error", 0
endproc

; log_redact_keys(buf, text): append text with every run of exactly 64 hex
; digits, a depot key, replaced by <key>.
proc log_redact_keys
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
.next:
    ; Up to the next hex digit.
    mov r13, r12
.plain:
    movzx eax, byte [r13]
    test al, al
    jz .rest
    call .is_hex
    je .run
    inc r13
    jmp .plain
.run:
    mov rdx, r13
    sub rdx, r12
    ccall buf_put, rbx, r12, rdx
    mov r12, r13
.digits:
    movzx eax, byte [r13]
    call .is_hex
    jne .run_end
    inc r13
    jmp .digits
.run_end:
    mov rdx, r13
    sub rdx, r12
    cmp rdx, 64
    jne .keep
    ccall buf_puts, rbx, "<key>"
    mov r12, r13
    jmp .next
.keep:
    ccall buf_put, rbx, r12, rdx
    mov r12, r13
    jmp .next
.rest:
    mov rdx, r13
    sub rdx, r12
    ccall buf_put, rbx, r12, rdx
    done

; Sets the zero flag if al is a hex digit.
.is_hex:
    lea ecx, [rax-'0']
    cmp ecx, 9
    jbe .hex
    or eax, 0x20
    lea ecx, [rax-'a']
    cmp ecx, 5
    jbe .hex
    or ecx, 1                       ; clears the zero flag
    ret
.hex:
    cmp eax, eax
    ret
endproc

; log_clip(text, length, most) -> at most `most`, moved back to where a
; character starts.
public log_clip
log_clip:
    mov rax, rsi
    cmp rsi, rdx
    jbe .end
    mov rax, rdx
.back:
    test rax, rax
    jz .end
    movzx ecx, byte [rdi+rax]
    and cl, 0xc0
    cmp cl, 0x80
    jne .end
    dec rax
    jmp .back
.end:
    ret
