; http.asm - HTTPS requests, through libcurl.
;
; An Http is one connection pool for one thread: a download worker makes
; its own and keeps it, so that its requests to a server share a connection.

%define MODULE_HTTP
%include "defs.inc"

cextern curl_global_init, curl_easy_init, curl_easy_setopt, curl_easy_perform
cextern curl_easy_getinfo, curl_easy_cleanup, curl_easy_strerror

CURLOPT_WRITEDATA           equ 10001
CURLOPT_URL                 equ 10002
CURLOPT_ERRORBUFFER         equ 10010
CURLOPT_USERAGENT           equ 10018
CURLOPT_LOW_SPEED_LIMIT     equ 19
CURLOPT_LOW_SPEED_TIME      equ 20
CURLOPT_FOLLOWLOCATION      equ 52
CURLOPT_MAXREDIRS           equ 68
CURLOPT_NOSIGNAL            equ 99
CURLOPT_TIMEOUT_MS          equ 155
CURLOPT_CONNECTTIMEOUT_MS   equ 156
CURLOPT_PROTOCOLS_STR       equ 10318
CURLOPT_WRITEFUNCTION       equ 20011
CURLINFO_RESPONSE_CODE      equ 0x200002

CURLE_COULDNT_RESOLVE_HOST  equ 6
CURLE_COULDNT_CONNECT       equ 7
CURLE_WRITE_ERROR           equ 23
CURLE_OPERATION_TIMEDOUT    equ 28
CURLE_GOT_NOTHING           equ 52
CURLE_SEND_ERROR            equ 55
CURLE_RECV_ERROR            equ 56

struc Http
    .curl:      resq 1
    .status:    resq 1
    .body:      resq 1              ; the Buf the answer in flight goes to
    .limit:     resq 1              ; the most bytes it may have
    .over:      resq 1              ; set when it had more
    .error:     resb 256            ; libcurl's words for what went wrong
endstruc

section .text

; http_init(): once, before any other thread starts.
proc http_init
    frame
    ccall curl_global_init, 3
    done
endproc

; http_new(connect ms, stall s, total s) -> Http. A server that takes longer
; than `connect` to connect, or then sends nothing for `stall` seconds, is
; given up on; so is a request that takes longer than `total` in all, unless
; that is 0.
proc http_new
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    ccall calloc, 1, Http_size
    test rax, rax
    jz oom
    mov rbx, rax
    call curl_easy_init wrt ..plt
    test rax, rax
    jz oom
    mov [rbx+Http.curl], rax
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_NOSIGNAL, 1
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_USERAGENT, USER_AGENT
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_PROTOCOLS_STR, "http,https"
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_FOLLOWLOCATION, 1
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_MAXREDIRS, 10
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_CONNECTTIMEOUT_MS, r12
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_LOW_SPEED_LIMIT, 1
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_LOW_SPEED_TIME, r13
    imul r14, r14, 1000
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_TIMEOUT_MS, r14
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_WRITEFUNCTION, &http_write_
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_WRITEDATA, rbx
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_ERRORBUFFER, &rbx+Http.error
    mov rax, rbx
    done
endproc

; http_free(http)
proc http_free
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    ccall curl_easy_cleanup, [rbx+Http.curl]
    ccall free, rbx
.end:
    done
endproc

; libcurl hands the answer over a piece at a time.
proc http_write_
    frame rbx, r12, r13
    mov rbx, rcx
    mov r13, rdi
    mov r12, rsi
    imul r12, rdx
    mov rax, [rbx+Http.body]
    mov rax, [rax+Buf.len]
    add rax, r12
    cmp rax, [rbx+Http.limit]
    ja .over
    ccall buf_put, [rbx+Http.body], r13, r12
    mov rax, r12
    done
.over:
    mov qword [rbx+Http.over], 1
    xor eax, eax
    done
endproc

; http_get(http, url, most, body) -> Err. Append the answer's body to the
; Buf `body`, which may then have at most `most` bytes. A status of 400 or
; more is an error.
proc http_get
    lvar .status
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov [rbx+Http.limit], rdx
    mov [rbx+Http.body], rcx
    mov r14, rdx
    xor eax, eax
    mov [rbx+Http.over], rax
    mov [rbx+Http.status], rax
    mov [rbx+Http.error], al
    vcall curl_easy_setopt, [rbx+Http.curl], CURLOPT_URL, r12
    ccall curl_easy_perform, [rbx+Http.curl]
    mov r13d, eax
    test eax, eax
    jnz .failed
    mov qword [rbp+.status], 0
    vcall curl_easy_getinfo, [rbx+Http.curl], CURLINFO_RESPONSE_CODE, &rbp+.status
    mov rax, [rbp+.status]
    mov [rbx+Http.status], rax
    cmp rax, 400
    jae .status_error
    xor eax, eax
    done
.status_error:
    ccall err_make, 0, "http status: %u", rax
    mov dword [rax+Err.kind], ERR_STATUS
    mov rcx, [rbp+.status]
    mov [rax+Err.code], ecx
    done
.failed:
    cmp qword [rbx+Http.over], 0
    je .curl_error
    ccall err_make, 0, "the answer is larger than %u bytes", r14
    mov dword [rax+Err.kind], ERR_NETWORK
    done
.curl_error:
    lea r12, [rbx+Http.error]
    cmp byte [r12], 0
    jne .worded
    ccall curl_easy_strerror, r13
    mov r12, rax
.worded:
    ccall err_make, 0, "%s", r12
    mov ecx, ERR_TIMEOUT
    cmp r13d, CURLE_OPERATION_TIMEDOUT
    je .kind
    mov ecx, ERR_CONNECT
    cmp r13d, CURLE_COULDNT_RESOLVE_HOST
    je .kind
    cmp r13d, CURLE_COULDNT_CONNECT
    je .kind
    cmp r13d, CURLE_GOT_NOTHING
    je .kind
    cmp r13d, CURLE_SEND_ERROR
    je .kind
    cmp r13d, CURLE_RECV_ERROR
    je .kind
    mov ecx, ERR_NETWORK
.kind:
    mov [rax+Err.kind], ecx
    mov [rax+Err.code], r13d
    done
endproc

; http_status(http) -> the status of the last answer, 0 if there was none.
public http_status
http_status:
    mov rax, [rdi+Http.status]
    ret
