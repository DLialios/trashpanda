; update.asm - updates from the project's GitHub releases.
;
; A release holds a build per platform, a minisign signature for each, and
; latest.json, which names the version and each platform's build. A
; signature's trusted comment, `trashpanda <version> <platform>`, is signed
; along with the build. A build is installed only if it is signed with the
; key assembled in here, for this platform, as the version latest.json
; offers, and that version is newer than this one. Access to the GitHub
; account alone can hold updates back, but cannot ship one.
;
; The build is written next to the running program and renamed into its
; place: the running program keeps the file it was started from, which goes
; once it exits.
;
; The Rust program's Windows-only parts are not translated: there a running
; program cannot be replaced, only renamed, so it is moved aside
; (swap_aside, OLD) and deleted by the next start (remove_old). On Linux
; none of that is needed, and nothing here does it.
;
; Minisign's formats are read here; the two primitives under them, Ed25519
; and BLAKE2b, are OpenSSL's.

%define MODULE_UPDATE
%include "defs.inc"

cextern EVP_PKEY_new_raw_public_key, EVP_PKEY_free, EVP_MD_CTX_new, EVP_MD_CTX_free
cextern EVP_DigestVerifyInit, EVP_DigestVerify, EVP_Digest, EVP_blake2b512
cextern pipe2

EVP_PKEY_ED25519 equ 1087

; GitHub redirects <RELEASES>/latest/download/<file> to that file in the
; newest published release.
%define RELEASES "https://github.com/DLialios/trashpanda/releases"
; How the name of the file a new build is written to, next to the running
; program, starts. Each update attempt writes to a file of its own.
%define STAGED ".trashpanda-update"

; Where updates come from, and what this build is.
struc Updater
    .releases:  resq 1              ; without a / at the end
    .platform:  resq 1
    .current:   resb Version_size
    .key_id:    resb 8              ; the public half of the release signing key:
    .key:       resb 32             ;   which key it is, and the key
    .http:      resq 1
endstruc

; A signature file, taken apart.
struc Sig
    .key_id:    resb 8
    .sig:       resb 64             ; of the build, or of its BLAKE2b hash
    .global:    resb 64             ; of .sig and the trusted comment
    .prehashed: resq 1
    .comment:   resq 1              ; the trusted comment, in the file's text
    .comment_len: resq 1
endstruc

; What can be wrong with a key or a signature, in the minisign-verify
; crate's words (see minisign_words_).
MS_ENCODING     equ 1
MS_SIGNATURE    equ 2
MS_LEGACY       equ 3
MS_KEY_ID       equ 4
MS_ALGORITHM    equ 5

%macro bufzero 1
    xor eax, eax
    mov [%1+Buf.ptr], rax
    mov [%1+Buf.len], rax
    mov [%1+Buf.cap], rax
%endmacro

section .rodata
; The public half of the release signing key: the text of minisign.pub.
public_key:
    incbin "minisign.pub"
    db 0

section .data
    align 8
; Counts the files made for new builds, so that each gets a name of its own.
staged_attempt: dq 0

section .text

; ---------------------------------------------------------------------------
; Versions

; version_parse(text, length, &version) -> 1 if the text is
; major.minor.patch: three numbers, of digits only, with dots between.
; The Version may be half filled in when it is not.
public version_parse
version_parse:
    lea r8, [rdi+rsi]
    xor r9d, r9d                    ; how many parts are read
    mov esi, 10
.part:
    xor eax, eax
    xor r10d, r10d                  ; how many digits the part has
.digit:
    cmp rdi, r8
    jae .part_end
    movzx ecx, byte [rdi]
    cmp cl, '.'
    je .part_end
    sub ecx, '0'
    cmp ecx, 9
    ja .bad
    mov r11, rdx
    mul rsi
    jc .bad
    mov rdx, r11
    add rax, rcx
    jc .bad
    inc rdi
    inc r10d
    jmp .digit
.part_end:
    test r10d, r10d
    jz .bad
    cmp r9d, 3
    jae .bad
    mov [rdx+r9*8], rax
    inc r9d
    cmp rdi, r8
    jae .end
    inc rdi
    jmp .part
.end:
    cmp r9d, 3
    jne .bad
    mov eax, 1
    ret
.bad:
    xor eax, eax
    ret

; version_cmp(a, b) -> -1, 0 or 1: versions compare by number, part by part.
public version_cmp
version_cmp:
    xor ecx, ecx
.next:
    mov rax, [rdi+rcx*8]
    cmp rax, [rsi+rcx*8]
    ja .greater
    jb .less
    inc ecx
    cmp ecx, 3
    jb .next
    xor eax, eax
    ret
.greater:
    mov eax, 1
    ret
.less:
    mov eax, -1
    ret

; ---------------------------------------------------------------------------
; Minisign

; minisign_words_(what) -> what is wrong, as the minisign-verify crate says it.
minisign_words_:
    lea rax, [.encoding]
    cmp edi, MS_SIGNATURE
    jne .legacy
    lea rax, [.signature]
.legacy:
    cmp edi, MS_LEGACY
    jne .key_id
    lea rax, [.unexpected]
.key_id:
    cmp edi, MS_KEY_ID
    jne .algorithm
    lea rax, [.other_key]
.algorithm:
    cmp edi, MS_ALGORITHM
    jne .end
    lea rax, [.unsupported]
.end:
    ret
    rodata
.encoding:    db "Invalid encoding in minisign data", 0
.signature:   db "The signature verification failed", 0
.unexpected:  db "Unexpected signature algorithm", 0
.other_key:   db "The signature was created with a different key than the one provided", 0
.unsupported: db "This signature algorithm is not supported by this implementation", 0
    section .text

; base64_(text, length, memory, room) -> how many bytes were decoded into
; `memory`, or -1 if the text is not base64 of at most `room` bytes: the
; standard alphabet, with exactly the padding its length calls for and
; nothing after it.
base64_:
    push rbx
    mov rbx, rcx
    lea r8, [rdi+rsi]
    xor r9d, r9d                    ; bits not yet written out
    xor r10d, r10d                  ; how many of them
    xor eax, eax
.next:
    xor r11d, r11d                  ; whether a byte that is no digit ended it
    cmp rdi, r8
    jae .ended
    movzx esi, byte [rdi]
    lea r11d, [rsi-'A']
    cmp r11d, 25
    jbe .digit
    lea r11d, [rsi-'a']
    cmp r11d, 25
    ja .number
    add r11d, 26
    jmp .digit
.number:
    lea r11d, [rsi-'0']
    cmp r11d, 9
    ja .plus
    add r11d, 52
    jmp .digit
.plus:
    mov r11d, 62
    cmp esi, '+'
    je .digit
    mov r11d, 63
    cmp esi, '/'
    je .digit
    mov r11d, 1
    jmp .ended
.digit:
    shl r9d, 6
    add r9d, r11d
    and r9d, 0xffff
    add r10d, 6
    inc rdi
    cmp r10d, 8
    jb .next
    sub r10d, 8
    cmp rax, rbx
    jae .bad
    mov ecx, r10d
    mov esi, r9d
    shr esi, cl
    mov [rdx+rax], sil
    inc rax
    jmp .next
.ended:
    ; The bits left over have to be zero, and too few for a byte.
    cmp r10d, 4
    ja .bad
    mov ecx, r10d
    mov esi, 1
    shl esi, cl
    dec esi
    test r9d, esi
    jnz .bad
    shr r10d, 1                     ; how many = they call for
    test r11d, r11d
    jz .no_padding
.padding:
    test r10d, r10d
    jz .padded
    cmp rdi, r8
    jae .bad
    cmp byte [rdi], '='
    jne .bad
    inc rdi
    dec r10d
    jmp .padding
.padded:
    cmp rdi, r8
    jne .bad
    pop rbx
    ret
.no_padding:
    test r10d, r10d
    jnz .bad
    pop rbx
    ret
.bad:
    mov rax, -1
    pop rbx
    ret

; next_line_() -> rax: the next line of the text from r12 to r13, or 0 if
; there is none; rdx: its length, without the line break. Moves r12 past it.
next_line_:
    xor eax, eax
    cmp r12, r13
    jae .end
    mov rax, r12
.scan:
    cmp r12, r13
    jae .last
    cmp byte [r12], 10
    je .broken
    inc r12
    jmp .scan
.last:
    mov rdx, r12
    sub rdx, rax
    ret
.broken:
    mov rdx, r12
    sub rdx, rax
    inc r12
    test rdx, rdx
    jz .end
    cmp byte [rax+rdx-1], 13
    jne .end
    dec rdx
.end:
    ret

; public_key_decode_(text, key) -> 0, or what is wrong with the text of a
; minisign.pub: a comment line, then the base64 of the algorithm "Ed", the
; 8-byte ID of the key and its 32 bytes. Writes the ID and the key, 40 bytes.
proc public_key_decode_
    lvar .bin, 48
    frame rbx, r12, r13
    mov rbx, rsi
    mov r12, rdi
    ccall strlen, rdi
    lea r13, [r12+rax]
    call next_line_
    test rax, rax
    jz .encoding
    call next_line_
    test rax, rax
    jz .encoding
    ccall base64_, rax, rdx, &rbp+.bin, 48
    cmp rax, 42
    jne .encoding
    mov eax, MS_ALGORITHM
    cmp byte [rbp+.bin], 'E'
    jne .end
    cmp byte [rbp+.bin+1], 'd'
    je .known
    cmp byte [rbp+.bin+1], 'D'
    jne .end
.known:
    mov rax, [rbp+.bin+2]
    mov [rbx], rax
    movdqu xmm0, [rbp+.bin+10]
    movdqu xmm1, [rbp+.bin+26]
    movdqu [rbx+8], xmm0
    movdqu [rbx+24], xmm1
    xor eax, eax
    done
.encoding:
    mov eax, MS_ENCODING
.end:
    done
endproc

; signature_decode_(text, length, sig) -> 0, or what is wrong with the text
; of a signature file: an untrusted comment line; the base64 of the
; algorithm, the key's ID and the signature; a line "trusted comment: ..."
; and the base64 of the signature over the first signature and that comment.
proc signature_decode_
    lvar .bin, 80
    lvar .comment
    lvar .comment_len
    frame rbx, r12, r13
    mov rbx, rdx
    mov r12, rdi
    lea r13, [rdi+rsi]
    call next_line_
    test rax, rax
    jz .encoding
    call next_line_
    test rax, rax
    jz .encoding
    ccall base64_, rax, rdx, &rbp+.bin, 80
    cmp rax, 74
    jne .encoding
    call next_line_
    test rax, rax
    jz .encoding
    mov [rbp+.comment], rax
    mov [rbp+.comment_len], rdx
    call next_line_
    test rax, rax
    jz .encoding
    ccall base64_, rax, rdx, &rbx+Sig.global, 64
    cmp rax, 64
    jne .encoding
    cmp qword [rbp+.comment_len], 17
    jb .encoding
    ccall memcmp, [rbp+.comment], "trusted comment: ", 17
    test eax, eax
    jnz .encoding
    ; "Ed" signs the file itself, "ED" its BLAKE2b hash.
    mov eax, MS_ALGORITHM
    cmp byte [rbp+.bin], 'E'
    jne .end
    xor ecx, ecx
    cmp byte [rbp+.bin+1], 'd'
    je .known
    mov ecx, 1
    cmp byte [rbp+.bin+1], 'D'
    jne .end
.known:
    mov [rbx+Sig.prehashed], rcx
    mov rax, [rbp+.bin+2]
    mov [rbx+Sig.key_id], rax
    movdqu xmm0, [rbp+.bin+10]
    movdqu xmm1, [rbp+.bin+26]
    movdqu xmm2, [rbp+.bin+42]
    movdqu xmm3, [rbp+.bin+58]
    movdqu [rbx+Sig.sig], xmm0
    movdqu [rbx+Sig.sig+16], xmm1
    movdqu [rbx+Sig.sig+32], xmm2
    movdqu [rbx+Sig.sig+48], xmm3
    mov rax, [rbp+.comment]
    add rax, 17
    mov [rbx+Sig.comment], rax
    mov rax, [rbp+.comment_len]
    sub rax, 17
    mov [rbx+Sig.comment_len], rax
    xor eax, eax
    done
.encoding:
    mov eax, MS_ENCODING
.end:
    done
endproc

; ed25519_verify_(key, signature, message, length) -> 1 if the 64-byte
; signature of the message was made with the secret half of the 32-byte key.
proc ed25519_verify_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    ccall EVP_PKEY_new_raw_public_key, EVP_PKEY_ED25519, 0, rbx, 32
    test rax, rax
    jz .no
    mov r15, rax
    call EVP_MD_CTX_new wrt ..plt
    mov rbx, rax
    test rax, rax
    jz .no_context
    ccall EVP_DigestVerifyInit, rbx, 0, 0, 0, r15
    cmp eax, 1
    jne .checked
    ccall EVP_DigestVerify, rbx, r12, 64, r13, r14
.checked:
    xor r12d, r12d
    cmp eax, 1
    sete r12b
    ccall EVP_MD_CTX_free, rbx
    ccall EVP_PKEY_free, r15
    mov eax, r12d
    done
.no_context:
    ccall EVP_PKEY_free, r15
.no:
    xor eax, eax
    done
endproc

; minisign_verify_(key ID and key, build, length, sig) -> 0, or why the
; signature does not hold for the build. A signature over the file itself,
; which older versions of minisign made, is not taken.
proc minisign_verify_
    lvar .hash, 64
    lvar .global, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov eax, MS_KEY_ID
    mov rcx, [r14+Sig.key_id]
    cmp rcx, [rbx]
    jne .end
    mov eax, MS_LEGACY
    cmp qword [r14+Sig.prehashed], 0
    je .end
    call EVP_blake2b512 wrt ..plt
    ccall EVP_Digest, r12, r13, &rbp+.hash, 0, rax, 0
    cmp eax, 1
    jne .bad
    ccall ed25519_verify_, &rbx+8, &r14+Sig.sig, &rbp+.hash, 64
    test eax, eax
    jz .bad
    ; The trusted comment is signed with the signature it comes with.
    bufzero rbp+.global
    ccall buf_put, &rbp+.global, &r14+Sig.sig, 64
    ccall buf_put, &rbp+.global, [r14+Sig.comment], [r14+Sig.comment_len]
    ccall ed25519_verify_, &rbx+8, &r14+Sig.global, [rbp+.global+Buf.ptr], [rbp+.global+Buf.len]
    mov r12d, eax
    ccall buf_free, &rbp+.global
    test r12d, r12d
    jz .bad
    xor eax, eax
    done
.bad:
    mov eax, MS_SIGNATURE
.end:
    done
endproc

; ---------------------------------------------------------------------------
; The updater

; updater_with(releases, platform, &current, public key, &updater) -> Err.
; An updater for the releases at the URL `releases`, signed with the key in
; `public key` (the text of a minisign.pub), for a build that is version
; `current` for `platform`.
proc updater_with
    lvar .key, 40
    lvar .length
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, r8
    ccall public_key_decode_, rcx, &rbp+.key
    test eax, eax
    jz .decoded
    mov edi, eax
    call minisign_words_
    ccall err_make, 0, "bad public key: %s", rax
    done
.decoded:
    ccall calloc, 1, Updater_size
    test rax, rax
    jz oom
    mov rbx, rax
    ccall strlen, r12
.trim:
    test rax, rax
    jz .trimmed
    cmp byte [r12+rax-1], '/'
    jne .trimmed
    dec rax
    jmp .trim
.trimmed:
    mov [rbp+.length], rax
    lea rdi, [rax+1]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov [rbx+Updater.releases], rax
    mov rcx, [rbp+.length]
    mov byte [rax+rcx], 0
    ccall memcpy, rax, r12, rcx
    ccall strdup, r13
    test rax, rax
    jz oom
    mov [rbx+Updater.platform], rax
    movdqu xmm0, [r14]
    movdqu [rbx+Updater.current], xmm0
    mov rax, [r14+16]
    mov [rbx+Updater.current+16], rax
    mov rax, [rbp+.key]
    mov [rbx+Updater.key_id], rax
    movdqu xmm0, [rbp+.key+8]
    movdqu xmm1, [rbp+.key+24]
    movdqu [rbx+Updater.key], xmm0
    movdqu [rbx+Updater.key+16], xmm1
    ccall http_new, 15000, 30, 0
    mov [rbx+Updater.http], rax
    mov [r15], rbx
    xor eax, eax
    done
endproc

; updater_new() -> the Updater for the project's releases and this build.
proc updater_new
    lvar .current, Version_size
    lvar .updater
    frame
    mov qword [rbp+.current+Version.major], VERSION_MAJOR
    mov qword [rbp+.current+Version.minor], VERSION_MINOR
    mov qword [rbp+.current+Version.patch], VERSION_PATCH
    ccall updater_with, RELEASES, PLATFORM, &rbp+.current, &public_key, &rbp+.updater
    test rax, rax
    jz .end
    ccall die, `trashpanda: minisign.pub holds no minisign public key\n`
.end:
    mov rax, [rbp+.updater]
    done
endproc

; updater_free(updater); null is fine.
proc updater_free
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    ccall free, [rbx+Updater.releases]
    ccall free, [rbx+Updater.platform]
    ccall http_free, [rbx+Updater.http]
    ccall free, rbx
.end:
    done
endproc

; release_free(&release): free its strings.
proc release_free
    frame rbx
    mov rbx, rdi
    ccall free, [rbx+Release.page]
    ccall free, [rbx+Release.asset]
    xor eax, eax
    mov [rbx+Release.page], rax
    mov [rbx+Release.asset], rax
    done
endproc

; update_get_(updater, path, most, body) -> Err. Append what the releases
; have at `path`, at most `most` bytes, to the Buf `body`.
proc update_get_
    lvar .url, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rdx
    mov r13, rcx
    bufzero rbp+.url
    mov rax, rsi
    ccall buf_fmt, &rbp+.url, "%s/%s", [rbx+Updater.releases], rax
    ccall log_fmt, "update: GET %s", [rbp+.url+Buf.ptr]
    ccall http_get, [rbx+Updater.http], [rbp+.url+Buf.ptr], r12, r13
    mov r14, rax
    test rax, rax
    jnz .end
    ccall log_fmt, "update: %u bytes from %s", [r13+Buf.len], [rbp+.url+Buf.ptr]
.end:
    ccall buf_free, &rbp+.url
    mov rax, r14
    done
endproc

; updater_check(updater, &release, &newer) -> Err. Ask for the newest
; release. `newer`, 8 bytes, is 1 if it is newer than this build, and then
; `release` is filled in, to be freed with release_free; 0 if it is not.
proc updater_check
    lvar .body, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov qword [r13], 0
    bufzero rbp+.body
    ccall update_get_, rbx, "latest/download/latest.json", 64 << 10, &rbp+.body
    test rax, rax
    jnz .failed
    ccall buf_cstr, &rbp+.body
    ccall log_clip, [rbp+.body+Buf.ptr], [rbp+.body+Buf.len], 4 << 10
    ccall log_fmt, "update: latest.json: %S", [rbp+.body+Buf.ptr], rax
    ccall updater_parse_latest, rbx, [rbp+.body+Buf.ptr], [rbp+.body+Buf.len], r12, r13
    test rax, rax
    jnz .failed
    cmp qword [r13], 0
    je .none
    ccall log_fmt, "update: this is %u.%u.%u for %s; newer release: Some(Release { version: Version(%u, %u, %u), page: %q, asset: %q })", [rbx+Updater.current+Version.major], [rbx+Updater.current+Version.minor], [rbx+Updater.current+Version.patch], [rbx+Updater.platform], [r12+Version.major], [r12+Version.minor], [r12+Version.patch], [r12+Release.page], [r12+Release.asset]
    jmp .ok
.none:
    ccall log_fmt, "update: this is %u.%u.%u for %s; newer release: None", [rbx+Updater.current+Version.major], [rbx+Updater.current+Version.minor], [rbx+Updater.current+Version.patch], [rbx+Updater.platform]
.ok:
    xor r14d, r14d
    jmp .end
.failed:
    ccall err_make, rax, "could not check for updates"
    mov r14, rax
.end:
    ccall buf_free, &rbp+.body
    mov rax, r14
    done
endproc

; updater_parse_latest(updater, json, length, &release, &newer) -> Err.
; The release latest.json describes,
; {"version": "0.3.0", "assets": {"linux-x86_64": "trashpanda-linux-x86_64", ...}},
; with `newer` (8 bytes) 0 if it is not newer than this build.
proc updater_parse_latest
    lvar .arena, Arena_size
    lvar .version, Version_size
    lvar .page, Buf_size
    lvar .asset_len
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rcx
    mov r13, r8
    mov qword [r13], 0
    xor eax, eax
    mov [rbp+.arena+Arena.head], rax
    mov [rbp+.arena+Arena.cur], rax
    mov [rbp+.arena+Arena.end], rax
    ccall json_parse, rsi, rdx, &rbp+.arena
    test rax, rax
    jnz .parsed
    ccall err_make, 0, "invalid JSON at byte %u", rdx
    ccall err_make, rax, "latest.json is not JSON"
    jmp .failed
.parsed:
    mov r14, rax
    ccall json_get, r14, "version"
    ccall json_str, rax
    test rax, rax
    jnz .has_version
    ccall err_make, 0, "latest.json has no version"
    jmp .failed
.has_version:
    mov r15, rax
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [rbp+.version]
    call version_parse
    test eax, eax
    jnz .versioned
    ccall err_make, 0, "%q is not a version", r15
    jmp .failed
.versioned:
    ccall version_cmp, &rbp+.version, &rbx+Updater.current
    cmp eax, 0
    jle .ok
    ccall json_get, r14, "assets"
    ccall json_get, rax, [rbx+Updater.platform]
    ccall json_str, rax
    test rax, rax
    jnz .has_build
    ccall err_make, 0, "version %u.%u.%u has no build for %s", [rbp+.version+Version.major], [rbp+.version+Version.minor], [rbp+.version+Version.patch], [rbx+Updater.platform]
    jmp .failed
.has_build:
    ; The name goes into a URL and no further, but it is still held to
    ; letters, digits, dots, dashes and underscores, and no dot first.
    mov r15, rax
    mov [rbp+.asset_len], rdx
    cmp byte [r15], '.'
    je .odd
    mov rsi, r15
.safe:
    movzx eax, byte [rsi]
    inc rsi
    test al, al
    jz .safe_end
    lea ecx, [rax-'0']
    cmp ecx, 9
    jbe .safe
    cmp al, '.'
    je .safe
    cmp al, '_'
    je .safe
    cmp al, '-'
    je .safe
    or al, 0x20
    lea ecx, [rax-'a']
    cmp ecx, 25
    jbe .safe
.odd:
    ccall err_make, 0, "latest.json names an odd file, %Q", r15, [rbp+.asset_len]
    jmp .failed
.safe_end:
    ; A 0 before the name's end is as odd as any other byte.
    sub rsi, r15
    dec rsi
    cmp rsi, [rbp+.asset_len]
    jne .odd
.named:
    bufzero rbp+.page
    ccall buf_fmt, &rbp+.page, "%s/tag/v%u.%u.%u", [rbx+Updater.releases], [rbp+.version+Version.major], [rbp+.version+Version.minor], [rbp+.version+Version.patch]
    ccall buf_take, &rbp+.page
    mov [r12+Release.page], rax
    ccall strdup, r15
    test rax, rax
    jz oom
    mov [r12+Release.asset], rax
    movdqu xmm0, [rbp+.version]
    movdqu [r12+Release.version], xmm0
    mov rax, [rbp+.version+16]
    mov [r12+Release.version+16], rax
    mov qword [r13], 1
.ok:
    xor eax, eax
.failed:
    mov r15, rax
    ccall arena_free, &rbp+.arena
    mov rax, r15
    done
endproc

; update_verify_(updater, build, length, signature, length, &release) -> Err
; unless the signature file's text shows the build to be signed with the
; release key, as this platform's build of the release's version, and that
; version to be newer than this one.
proc update_verify_
    lvar .sig, Sig_size
    lvar .version, Version_size
    lvar .platform
    lvar .platform_len
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, r9
    ccall signature_decode_, rcx, r8, &rbp+.sig
    test eax, eax
    jz .readable
    mov edi, eax
    call minisign_words_
    ccall err_make, 0, "refusing the download of version %u.%u.%u: unreadable signature (%s)", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], rax
    done
.readable:
    ccall minisign_verify_, &rbx+Updater.key_id, r12, r13, &rbp+.sig
    test eax, eax
    jz .signed
    mov edi, eax
    call minisign_words_
    ccall err_make, 0, "refusing the download of version %u.%u.%u: it is not signed with the trashpanda release key (%s)", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], rax
    done
.signed:
    ; The trusted comment is signed, so it can be believed from here on:
    ; "trashpanda", the version and the platform, with one space between.
    mov r12, [rbp+.sig+Sig.comment]
    mov r13, [rbp+.sig+Sig.comment_len]
    add r13, r12                    ; its end
    mov rax, r13
    sub rax, r12
    cmp rax, 11
    jb .unexpected
    ccall memcmp, r12, "trashpanda ", 11
    test eax, eax
    jnz .unexpected
    add r12, 11
    mov rdx, r13
    sub rdx, r12
    jz .unexpected
    ccall memchr, r12, ' ', rdx
    test rax, rax
    jz .unexpected
    mov r15, rax                    ; the space after the version
    lea rax, [r15+1]
    mov [rbp+.platform], rax
    mov rdx, r13
    sub rdx, rax
    mov [rbp+.platform_len], rdx
    jz .parse
    ccall memchr, rax, ' ', rdx
    test rax, rax
    jnz .unexpected
.parse:
    mov rdi, r12
    mov rsi, r15
    sub rsi, r12
    lea rdx, [rbp+.version]
    call version_parse
    test eax, eax
    jz .unexpected
    ccall strlen, [rbx+Updater.platform]
    cmp rax, [rbp+.platform_len]
    jne .platform_differs
    ccall memcmp, [rbp+.platform], [rbx+Updater.platform], rax
    test eax, eax
    jnz .platform_differs
    ccall version_cmp, &rbp+.version, r14
    test eax, eax
    jnz .version_differs
    ccall version_cmp, &rbp+.version, &rbx+Updater.current
    cmp eax, 0
    jle .not_newer
    xor eax, eax
    done
.unexpected:
    ccall err_make, 0, "refusing the download of version %u.%u.%u: unexpected signed comment %Q", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], [rbp+.sig+Sig.comment], [rbp+.sig+Sig.comment_len]
    done
.platform_differs:
    ccall err_make, 0, "refusing the download of version %u.%u.%u: it is signed as a build for %S, not %s", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], [rbp+.platform], [rbp+.platform_len], [rbx+Updater.platform]
    done
.version_differs:
    ccall err_make, 0, "refusing the download of version %u.%u.%u: it is signed as version %u.%u.%u", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], [rbp+.version+Version.major], [rbp+.version+Version.minor], [rbp+.version+Version.patch]
    done
.not_newer:
    ccall err_make, 0, "refusing the download of version %u.%u.%u: it is not newer than this version, %u.%u.%u", [r14+Version.major], [r14+Version.minor], [r14+Version.patch], [rbx+Updater.current+Version.major], [rbx+Updater.current+Version.minor], [rbx+Updater.current+Version.patch]
    done
endproc

; updater_download(updater, &release, build) -> Err. Download the release's
; build and its signature, and leave the build in the Buf `build` if the
; signature holds.
proc updater_download
    lvar .path, Buf_size
    lvar .signature, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    bufzero rbp+.path
    bufzero rbp+.signature
    ccall buf_fmt, &rbp+.path, "download/v%u.%u.%u/%s", [r12+Version.major], [r12+Version.minor], [r12+Version.patch], [r12+Release.asset]
    ccall update_get_, rbx, [rbp+.path+Buf.ptr], 256 << 20, r13
    test rax, rax
    jz .have_build
    ccall err_make, rax, "could not download version %u.%u.%u", [r12+Version.major], [r12+Version.minor], [r12+Version.patch]
    jmp .end
.have_build:
    ccall buf_puts, &rbp+.path, ".minisig"
    ccall update_get_, rbx, [rbp+.path+Buf.ptr], 4 << 10, &rbp+.signature
    test rax, rax
    jz .have_signature
    ccall err_make, rax, "could not download the signature of version %u.%u.%u", [r12+Version.major], [r12+Version.minor], [r12+Version.patch]
    jmp .end
.have_signature:
    ccall buf_cstr, r13
    ccall buf_cstr, &rbp+.signature
    ccall update_verify_, rbx, [r13+Buf.ptr], [r13+Buf.len], [rbp+.signature+Buf.ptr], [rbp+.signature+Buf.len], r12
    test rax, rax
    jnz .end
    ccall log_fmt, "update: signature of version %u.%u.%u holds", [r12+Version.major], [r12+Version.minor], [r12+Version.patch]
    xor eax, eax
.end:
    mov r14, rax
    ccall buf_free, &rbp+.path
    ccall buf_free, &rbp+.signature
    mov rax, r14
    done
endproc

; ---------------------------------------------------------------------------
; Installing

; update_unwritable_(errno, folder, page) -> the Err that says the
; program's folder cannot be written to, so the update has to be downloaded
; by hand from `page`.
proc update_unwritable_
    frame rbx, r12, r13
    mov r12, rsi
    mov r13, rdx
    call err_io
    mov rbx, rax
    ccall err_make, 0, "cannot write to %s (%s); download the new version by hand from %s", r12, [rbx+Err.msg], r13
    mov dword [rax+Err.kind], ERR_UNWRITABLE
    mov r12, rax
    ccall err_free, rbx
    mov rax, r12
    done
endproc

; update_create_staged_(folder, path, &fd) -> 0 or the errno. Create a new,
; empty file in the folder to write a build to, leaving its path in the Buf
; `path` and it open at `fd`, 8 bytes. Each attempt gets a file of its own,
; so that a second update running at the same time cannot empty or delete a
; build the first has already checked.
proc update_create_staged_
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov rbx, rsi
    mov r13, rdx
.attempt:
    mov r14d, 1
    lock xadd [staged_attempt], r14
    ccall buf_clear, rbx
    ccall buf_puts, rbx, r12
    mov rcx, [rbx+Buf.len]
    test rcx, rcx
    jz .name
    mov rax, [rbx+Buf.ptr]
    cmp byte [rax+rcx-1], '/'
    je .name
    ccall buf_putc, rbx, '/'
.name:
    call getpid wrt ..plt
    mov eax, eax
    ccall buf_fmt, rbx, "%s-%u-%u", STAGED, rax, r14
    vcall open, [rbx+Buf.ptr], O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666
    test eax, eax
    jns .created
    call __errno_location wrt ..plt
    mov eax, [rax]
    cmp eax, EEXIST
    je .attempt
    done
.created:
    mov [r13], rax
    xor eax, eax
    done
endproc

; updater_install(updater, &release, exe) -> Err. Download and check the
; release, and swap it in for the running program. Leaves the program's
; path in the Buf `exe`, to start the new version from.
proc updater_install
    lvar .path, 4096
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall readlink, "/proc/self/exe", &rbp+.path, 4095
    test rax, rax
    jg .found
    call err_errno
    ccall err_make, rax, "could not find the running program"
    done
.found:
    mov r14, rax
    ccall buf_clear, r13
    ccall buf_put, r13, &rbp+.path, r14
    ccall log_fmt, "update: installing version %u.%u.%u over %q", [r12+Version.major], [r12+Version.minor], [r12+Version.patch], [r13+Buf.ptr]
    ccall updater_install_at, rbx, r12, [r13+Buf.ptr]
    done
endproc

; updater_install_at(updater, &release, exe) -> Err. updater_install for
; the program at the path `exe`.
proc updater_install_at
    frame
    xor ecx, ecx
    xor r8d, r8d
    call updater_install_with
    done
endproc

; updater_install_with(updater, &release, exe, swap, argument) -> Err.
; Install the release over the program at `exe`, with
; swap(staged, exe, argument) -> 0 or an errno putting the checked build in
; its place; a null `swap` renames it there. The build is written into the
; program's folder, so that renaming it into place stays on one drive.
proc updater_install_with
    lvar .folder, Buf_size
    lvar .staged, Buf_size
    lvar .build, Buf_size
    lvar .stat, STAT_SIZE
    lvar .fd
    lvar .swap
    lvar .argument
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov [rbp+.swap], rcx
    mov [rbp+.argument], r8
    bufzero rbp+.folder
    bufzero rbp+.staged
    bufzero rbp+.build
    mov qword [rbp+.fd], -1
    ; Only the root, or nothing at all, has no folder.
    mov rsi, r13
.root:
    movzx eax, byte [rsi]
    inc rsi
    cmp al, '/'
    je .root
    test al, al
    jnz .in_folder
    ccall err_make, 0, "the program has no folder"
    mov r15, rax
    jmp .end
.in_folder:
    ccall path_parent, r13
    ccall buf_put, &rbp+.folder, r13, rax
    ccall buf_cstr, &rbp+.folder
    ; On Linux a program that was replaced or deleted while it ran is
    ; reported at its old path with " (deleted)" added, and the build would
    ; be installed under that name.
    ccall stat, r13, &rbp+.stat
    test eax, eax
    jnz .gone
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    je .there
.gone:
    ccall err_make, 0, "the program is no longer at %s: it was moved or updated while it ran. Close it and start it again.", r13
    mov r15, rax
    jmp .end
.there:
    ; Find out whether the folder is writable before downloading anything.
    ccall update_create_staged_, [rbp+.folder+Buf.ptr], &rbp+.staged, &rbp+.fd
    test eax, eax
    jz .staged_made
    ccall update_unwritable_, rax, [rbp+.folder+Buf.ptr], [r12+Release.page]
    mov r15, rax
    jmp .end
.staged_made:
    ccall log_fmt, "update: writing the new build to %q", [rbp+.staged+Buf.ptr]
    ccall updater_download, rbx, r12, &rbp+.build
    mov r15, rax
    test rax, rax
    jnz .cleanup
    ccall fd_write_all, [rbp+.fd], [rbp+.build+Buf.ptr], [rbp+.build+Buf.len]
    test eax, eax
    jnz .unwritable
    ccall fsync, [rbp+.fd]
    test eax, eax
    jnz .unwritable_errno
    ccall close, [rbp+.fd]
    mov qword [rbp+.fd], -1
    ccall chmod, [rbp+.staged+Buf.ptr], 0o755
    test eax, eax
    jnz .unwritable_errno
    mov rax, [rbp+.swap]
    test rax, rax
    jz .rename
    ccall rax, [rbp+.staged+Buf.ptr], r13, [rbp+.argument]
    test eax, eax
    jnz .unwritable
    jmp .cleanup
.rename:
    ccall rename, [rbp+.staged+Buf.ptr], r13
    test eax, eax
    jz .cleanup
.unwritable_errno:
    call __errno_location wrt ..plt
    mov eax, [rax]
.unwritable:
    ccall update_unwritable_, rax, [rbp+.folder+Buf.ptr], [r12+Release.page]
    mov r15, rax
.cleanup:
    mov rdi, [rbp+.fd]
    test edi, edi
    js .closed
    call close wrt ..plt
.closed:
    ccall unlink, [rbp+.staged+Buf.ptr]
    lea rax, [.done]
    lea rcx, [.failed]
    test r15, r15
    cmovnz rax, rcx
    ccall log_fmt, "update: install %s", rax
.end:
    ccall buf_free, &rbp+.folder
    ccall buf_free, &rbp+.staged
    ccall buf_free, &rbp+.build
    mov rax, r15
    done
    rodata
.done:   db "done", 0
.failed: db "failed", 0
endproc

; update_restart(exe) -> Err. Start the program at `exe` again, which opens
; its window; this process is left to exit.
proc update_restart
    lvar .argv, 16
    lvar .pipe
    lvar .code
    frame rbx, r12, r13
    mov rbx, rdi
    mov [rbp+.argv], rbx
    mov qword [rbp+.argv+8], 0
    ; The new program closes the pipe by starting; if it cannot start, what
    ; stopped it comes through the pipe instead.
    ccall pipe2, &rbp+.pipe, O_CLOEXEC
    test eax, eax
    jnz .errno
    call fork wrt ..plt
    test eax, eax
    js .no_fork
    jz .child
    mov r12d, eax
    mov edi, [rbp+.pipe+4]
    call close wrt ..plt
    mov qword [rbp+.code], 0
.read:
    mov edi, [rbp+.pipe]
    ccall read, rdi, &rbp+.code, 4
    mov r13, rax
    test rax, rax
    jns .answered
    call __errno_location wrt ..plt
    cmp dword [rax], 4              ; EINTR
    je .read
.answered:
    mov edi, [rbp+.pipe]
    call close wrt ..plt
    cmp r13, 4
    jne .started
    ccall waitpid, r12, 0, 0
    mov edi, [rbp+.code]
    call err_io
    done
.started:
    xor eax, eax
    done
.child:
    ccall execv, rbx, &rbp+.argv
    call __errno_location wrt ..plt
    mov eax, [rax]
    mov [rbp+.code], eax
    mov edi, [rbp+.pipe+4]
    ccall write, rdi, &rbp+.code, 4
    ccall _exit, 127
.no_fork:
    call err_errno
    mov r12, rax
    mov edi, [rbp+.pipe]
    call close wrt ..plt
    mov edi, [rbp+.pipe+4]
    call close wrt ..plt
    mov rax, r12
    done
.errno:
    call err_errno
    done
endproc
