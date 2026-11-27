; depot.asm - Steam content formats: the package zip, depot manifests and
; CDN chunks.

%define MODULE_DEPOT
%include "defs.inc"

cextern ZSTD_createDCtx, ZSTD_freeDCtx, ZSTD_decompressStream, ZSTD_isError, ZSTD_getErrorName
cextern lzma_properties_decode, lzma_raw_decoder, lzma_code, lzma_end

extern zip_open, zip_next, zip_entry_is_dir, zip_read

; An archive and an entry of one, as zip.asm has them.
struc Zip
    .data:      resq 1
    .len:       resq 1
    .base:      resq 1
    .cdir:      resq 1
    .cdend:     resq 1
    .count:     resq 1
    .pos:       resq 1
    .left:      resq 1
endstruc

struc ZipEntry
    .name:      resq 1
    .namelen:   resq 1
    .method:    resq 1
    .crc:       resq 1
    .csize:     resq 1
    .usize:     resq 1
    .data:      resq 1
endstruc

; What a package's .lua file says. The text it points at is in an arena.
struc Lua
    .added:     resb Buf_size       ; LuaAdded: every ID the file adds, in its order
    .keys:      resb Buf_size       ; LuaKey: the depot keys
    .names:     resb Buf_size       ; LuaName: comments naming depots
    .build:     resq 1              ; the build comment, or 0
endstruc

struc LuaAdded
    .id:        resq 1
    .name:      resq 1              ; the comment naming it, or 0
endstruc

struc LuaKey
    .id:        resq 1
    .key:       resb 32
endstruc

struc LuaName
    .id:        resq 1
    .name:      resq 1
endstruc

; A protobuf field as pb_next_ reads it. Varints and fixed-width numbers
; are a value; bytes are a pointer and a length. The other is 0, which is
; what the Rust program's Value::int and Value::bytes give for the wrong kind.
struc PbField
    .number:    resq 1              ; 0 after the last field
    .value:     resq 1
    .ptr:       resq 1
    .len:       resq 1
endstruc

; The first field of each number in a message, as pb_scan_ collects them.
struc PbSlot
    .value:     resq 1
    .ptr:       resq 1
    .len:       resq 1
endstruc

; A manifest read from a package, waiting to be parsed.
struc PackManifest
    .name:      resq 1
    .data:      resq 1              ; malloc'd
    .len:       resq 1
endstruc

SECTION_PAYLOAD  equ 0x71F617D0
SECTION_METADATA equ 0x1F4812BE
SECTION_END      equ 0x32C415AB     ; the end marker; no length follows

LZMA_FILTER_LZMA1 equ 0x4000000000000001
LZMA_STREAM_SIZE  equ 136
LZMA_NEXT_IN      equ 0
LZMA_AVAIL_IN     equ 8
LZMA_NEXT_OUT     equ 24
LZMA_AVAIL_OUT    equ 32

; Set a Buf among the locals to empty. Changes rax only.
%macro empty_buf 1
    xor eax, eax
    mov [%1+Buf.ptr], rax
    mov [%1+Buf.len], rax
    mov [%1+Buf.cap], rax
%endmacro

section .text

; ---------------------------------------------------------------------------
; Small things

; utf8_valid_(bytes, count) -> 1 if they are well-formed UTF-8, as Rust's
; from_utf8 judges it.
utf8_valid_:
    add rsi, rdi
.next:
    cmp rdi, rsi
    jae .yes
    movzx eax, byte [rdi]
    inc rdi
    cmp al, 0x80
    jb .next
    cmp al, 0xc2
    jb .no
    mov r8d, 1                      ; bytes to come after the next one
    cmp al, 0xe0
    jb .tail_first
    ; The byte after the first narrows what the first allows: nothing
    ; written longer than need be, no half of a UTF-16 pair, nothing past
    ; U+10FFFF.
    mov ecx, 0x80
    mov edx, 0xbf
    cmp al, 0xf0
    jae .four
    cmp al, 0xe0
    jne .not_e0
    mov ecx, 0xa0
.not_e0:
    cmp al, 0xed
    jne .second
    mov edx, 0x9f
    jmp .second
.four:
    cmp al, 0xf4
    ja .no
    mov r8d, 2
    cmp al, 0xf0
    jne .not_f0
    mov ecx, 0x90
.not_f0:
    cmp al, 0xf4
    jne .second
    mov edx, 0x8f
.second:
    cmp rdi, rsi
    jae .no
    movzx eax, byte [rdi]
    inc rdi
    cmp eax, ecx
    jb .no
    cmp eax, edx
    ja .no
    jmp .tail
.tail_first:
    xor r8d, r8d
    inc r8d
.tail:
    test r8d, r8d
    jz .next
    dec r8d
    cmp rdi, rsi
    jae .no
    movzx eax, byte [rdi]
    inc rdi
    and al, 0xc0
    cmp al, 0x80
    je .tail
.no:
    xor eax, eax
    ret
.yes:
    mov eax, 1
    ret

; trim_(start, end) -> rax: start, rdx: end, without the white space at
; either end.
trim_:
    cmp rdi, rsi
    jae .end
    movzx eax, byte [rdi]
    cmp al, ' '
    je .front
    sub al, 9
    cmp al, 4
    ja .back
.front:
    inc rdi
    jmp trim_
.back:
    cmp rdi, rsi
    jae .end
    movzx eax, byte [rsi-1]
    cmp al, ' '
    je .cut
    sub al, 9
    cmp al, 4
    ja .end
.cut:
    dec rsi
    jmp .back
.end:
    mov rax, rdi
    mov rdx, rsi
    ret

; ends_with_(text, length, suffix, its length) -> 1 if the text ends so.
ends_with_:
    xor eax, eax
    cmp rsi, rcx
    jb .end
    add rdi, rsi
    sub rdi, rcx
    mov rsi, rdx
    repe cmpsb
    sete al
.end:
    ret

; arena_fmt_(arena, format, ...) -> the formatted text, in the arena.
proc arena_fmt_
    va_enter 2
    lvar .text, Buf_size
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    empty_buf rbp+.text
    ccall buf_vfmt, &rbp+.text, r12, &rbp+16
    ccall buf_cstr, &rbp+.text
    ccall arena_dup, rbx, rax, [rbp+.text+Buf.len]
    mov r12, rax
    ccall buf_free, &rbp+.text
    mov rax, r12
    done
endproc

; parse_key(hex, length, key) -> 1 if the text is 64 hex digits, a depot
; key, which is then in `key`. Otherwise `key` may be partly written.
public parse_key
parse_key:
    cmp rsi, 64
    jne .bad
    xor ecx, ecx
.pair:
    movzx eax, byte [rdi+rcx*2]
    call .digit
    jc .bad
    mov r9d, eax
    shl r9d, 4
    movzx eax, byte [rdi+rcx*2+1]
    call .digit
    jc .bad
    or eax, r9d
    mov [rdx+rcx], al
    inc ecx
    cmp ecx, 32
    jb .pair
    mov eax, 1
    ret
.bad:
    xor eax, eax
    ret
; The value of the hex digit in eax, or carry set if it is none.
.digit:
    lea r8d, [rax-'0']
    cmp r8d, 9
    jbe .digit_ok
    or eax, 0x20
    lea r8d, [rax-'a']
    cmp r8d, 5
    ja .digit_bad
    add r8d, 10
.digit_ok:
    mov eax, r8d
    clc
    ret
.digit_bad:
    stc
    ret

; base64_(text, length, out) -> Err. Decode base64 as Valve writes it: in
; lines, with a line break at the end. `out` is cleared first.
proc base64_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdx
    mov r12, rdi
    lea r13, [rdi+rsi]
    ccall buf_clear, rbx
    ccall buf_reserve, rbx, 0
    ; The padding and white space at the end are not content.
.trim:
    cmp r13, r12
    jbe .trimmed
    movzx eax, byte [r13-1]
    cmp al, '='
    je .cut
    call .is_space
    jne .trimmed
.cut:
    dec r13
    jmp .trim
.trimmed:
    xor r14d, r14d                  ; bits read
    xor r15d, r15d                  ; how many of them are not yet written
.next:
    cmp r12, r13
    jae .ok
    movzx eax, byte [r12]
    inc r12
    call .is_space
    je .next
    lea ecx, [rax-'A']
    cmp ecx, 25
    jbe .value
    lea ecx, [rax-'a']
    cmp ecx, 25
    ja .digit
    add ecx, 26
    jmp .value
.digit:
    lea ecx, [rax-'0']
    cmp ecx, 9
    ja .sign
    add ecx, 52
    jmp .value
.sign:
    mov ecx, 62
    cmp al, '+'
    je .value
    mov ecx, 63
    cmp al, '/'
    jne .bad
.value:
    shl r14d, 6
    or r14d, ecx
    add r15d, 6
    cmp r15d, 8
    jb .next
    sub r15d, 8
    mov eax, r14d
    mov ecx, r15d
    shr eax, cl
    movzx eax, al
    ccall buf_putc, rbx, rax
    jmp .next
.ok:
    xor eax, eax
    done
.bad:
    ccall err_make, 0, "invalid base64 in file name"
    done
; Sets the zero flag if al is white space. Keeps eax.
.is_space:
    cmp al, ' '
    je .space
    cmp al, 9
    je .space
    cmp al, 10
    je .space
    cmp al, 12
    je .space
    cmp al, 13
.space:
    ret
endproc

; ---------------------------------------------------------------------------
; Chunks

; steam_decrypt(data, length, key, out) -> Err. Steam's chunk and file-name
; encryption: an ECB-encrypted IV, then AES-256-CBC with PKCS#7 padding.
; `out` is cleared, then holds the plain content.
proc steam_decrypt
    lvar .context, AES_CTX
    lvar .iv, 16
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r14, rdx
    mov r13, rcx
    ccall buf_clear, r13
    cmp r12, 32
    jb .length
    test r12, 15
    jnz .length
    call aes_available
    test eax, eax
    jz .no_aes
    ccall aes256_decrypt_init, &rbp+.context, r14
    movdqu xmm0, [rbx]
    movdqu [rbp+.iv], xmm0
    ccall aes256_decrypt_block, &rbp+.context, &rbp+.iv
    lea r14, [r12-16]               ; the length of what the IV is for
    ccall buf_reserve, r13, r14
    lea rdx, [rbx+16]
    ccall aes256_cbc_decrypt, &rbp+.context, &rbp+.iv, rdx, rax, r14
    ; Leave no key on the stack.
    ccall memset, &rbp+.context, 0, AES_CTX
    ; The last byte says how many bytes of padding there are, each the same.
    mov rax, [r13+Buf.ptr]
    movzx ecx, byte [rax+r14-1]
    test ecx, ecx
    jz .wrong
    cmp ecx, 16
    ja .wrong
    mov rdx, r14
    sub rdx, rcx
    lea rsi, [rax+rdx]
    mov edi, ecx
.padding:
    cmp [rsi], cl
    jne .wrong
    inc rsi
    dec edi
    jnz .padding
    mov [r13+Buf.len], rdx
    mov byte [rax+rdx], 0
    xor eax, eax
    done
.wrong:
    ccall err_make, 0, "decryption failed (wrong depot key?)"
    done
.length:
    ccall err_make, 0, "invalid encrypted data length"
    done
.no_aes:
    ccall err_make, 0, "this processor lacks the AES instructions that decrypting needs"
    done
endproc

; unzip_(data, length, most, out) -> Err. Append to `out` the one file of a
; ZIP container, or its first `most` bytes (-1 for all of it).
proc unzip_
    lvar .zip, Zip_size
    lvar .entry, ZipEntry_size
    lvar .file, ZipEntry_size
    frame rbx, r12, r13
    mov r12, rdx
    mov r13, rcx
    ccall zip_open, rdi, rsi, &rbp+.zip
    test rax, rax
    jnz .end
    xor ebx, ebx                    ; how many files it has
.next:
    ccall zip_next, &rbp+.zip, &rbp+.entry
    test rax, rax
    jz .usable
    ccall err_free, rax             ; an entry that cannot be read is no file
    jmp .next
.usable:
    test rdx, rdx
    jz .counted
    ccall zip_entry_is_dir, &rbp+.entry
    test eax, eax
    jnz .next
    inc rbx
    lea rsi, [rbp+.entry]
    lea rdi, [rbp+.file]
    mov ecx, ZipEntry_size / 8
    rep movsq
    jmp .next
.counted:
    cmp rbx, 1
    jne .count
    ccall zip_read, &rbp+.zip, &rbp+.file, r12, r13
.end:
    done
.count:
    ccall err_make, 0, "expected exactly one file in ZIP container"
    done
endproc

; zstd_decode_(frame, length, size, out) -> Err. Append what the zstd frame
; unpacks to, but no more than size + 1 bytes of it: enough to tell that it
; is too long.
proc zstd_decode_
    lvar .in, 24                    ; ZSTD_inBuffer: source, size, position
    lvar .out, 24                   ; ZSTD_outBuffer: the same for the output
    frame rbx, r12, r13, r14
    mov [rbp+.in], rdi
    mov [rbp+.in+8], rsi
    mov qword [rbp+.in+16], 0
    lea r13, [rdx+1]
    mov rbx, rcx
    call ZSTD_createDCtx wrt ..plt
    test rax, rax
    jz oom
    mov r12, rax
    ccall buf_reserve, rbx, r13
    add rax, [rbx+Buf.len]
    mov [rbp+.out], rax
    mov [rbp+.out+8], r13
    mov qword [rbp+.out+16], 0
.more:
    ccall ZSTD_decompressStream, r12, &rbp+.out, &rbp+.in
    mov r14, rax
    ccall ZSTD_isError, r14
    test eax, eax
    jnz .failed
    test r14, r14
    jz .unpacked                    ; the frame is at its end
    mov rax, [rbp+.out+16]
    cmp rax, [rbp+.out+8]
    jae .unpacked                   ; as much as is wanted
    mov rax, [rbp+.in+16]
    cmp rax, [rbp+.in+8]
    jb .more
    xor r14d, r14d
    lea rax, [.short]
    jmp .named
.failed:
    ccall ZSTD_getErrorName, r14
.named:
    ccall err_make, 0, "zstd: %s", rax
    mov r14, rax
    jmp .free
.unpacked:
    mov rax, [rbp+.out+16]
    add [rbx+Buf.len], rax
    ccall buf_cstr, rbx
    xor r14d, r14d
.free:
    ccall ZSTD_freeDCtx, r12
    mov rax, r14
    done
    rodata
.short: db "the frame is cut short", 0
endproc

; lzma_decode_(data, length, size, out) -> Err. Append the `size` bytes that
; an LZMA stream unpacks to. The data is the five bytes that say how it was
; packed, then the stream; Steam drops the size that a .lzma file has
; between them.
proc lzma_decode_
    lvar .stream, LZMA_STREAM_SIZE
    lvar .filters, 32               ; two lzma_filter: an ID and its options
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov rbx, rcx
    cmp r13, 5
    jb .properties
    ccall memset, &rbp+.stream, 0, LZMA_STREAM_SIZE
    mov rax, LZMA_FILTER_LZMA1
    mov [rbp+.filters], rax
    mov qword [rbp+.filters+8], 0
    mov qword [rbp+.filters+16], -1 ; the end of the list
    mov qword [rbp+.filters+24], 0
    ccall lzma_properties_decode, &rbp+.filters, 0, r12, 5
    test eax, eax
    jnz .properties
    ; The dictionary it asks for may be far larger than the content, and is
    ; memory to be had at once. One as large as the content does the same:
    ; nothing can be copied from further back than there is content.
    mov rcx, [rbp+.filters+8]
    mov eax, 4096
    cmp r14, rax
    cmova rax, r14
    cmp [rcx], eax
    jbe .dictionary
    mov [rcx], eax
.dictionary:
    ccall lzma_raw_decoder, &rbp+.stream, &rbp+.filters
    mov r15d, eax
    test eax, eax
    jnz .failed
    ccall buf_reserve, rbx, r14
    add rax, [rbx+Buf.len]
    mov [rbp+.stream+LZMA_NEXT_OUT], rax
    mov [rbp+.stream+LZMA_AVAIL_OUT], r14
    lea rax, [r12+5]
    mov [rbp+.stream+LZMA_NEXT_IN], rax
    lea rax, [r13-5]
    mov [rbp+.stream+LZMA_AVAIL_IN], rax
.more:
    ccall lzma_code, &rbp+.stream, 3    ; LZMA_FINISH: this is all the input
    mov r15d, eax
    cmp eax, 1                      ; the stream says it ends here
    je .unpacked
    test eax, eax
    jnz .ended
    cmp qword [rbp+.stream+LZMA_AVAIL_OUT], 0
    jne .more
.unpacked:
    xor r15d, r15d
.ended:
    ccall lzma_end, &rbp+.stream
    ccall free, [rbp+.filters+8]
    test r15d, r15d
    jnz .failed_words
    mov rax, r14
    sub rax, [rbp+.stream+LZMA_AVAIL_OUT]
    add [rbx+Buf.len], rax
    ccall buf_cstr, rbx
    xor eax, eax
    done
.failed:
    ccall free, [rbp+.filters+8]
.failed_words:
    lea rax, [.memory]
    cmp r15d, 5
    je .worded
    cmp r15d, 6
    je .worded
    lea rax, [.short]
    cmp r15d, 10
    je .worded
    lea rax, [.corrupt]
.worded:
    ccall err_make, 0, "lzma: %s", rax
    done
.properties:
    ccall err_make, 0, "lzma: it does not say how it was packed"
    done
    rodata
.memory:  db "not enough memory", 0
.short:   db "the stream is cut short", 0
.corrupt: db "the stream is damaged", 0
endproc

; decompress(data, length, size, out) -> Err. Unpack a decrypted chunk:
; `VSZa` zstd, `VZa` LZMA, or a ZIP container. `out` is cleared, then holds
; the content, which has to be `size` bytes with the checksum the container
; gives.
proc decompress
    lvar .crc
    lvar .declared
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13d, edx
    mov r14, rcx
    ccall buf_clear, r14
    ; VSZa, a CRC, a zstd frame, the CRC again, the size, four bytes, zsv.
    cmp r12, 23
    jb .lzma
    cmp dword [rbx], 'VSZa'
    jne .lzma
    cmp word [rbx+r12-3], 'zs'
    jne .lzma
    cmp byte [rbx+r12-1], 'v'
    jne .lzma
    mov eax, [rbx+r12-15]
    cmp eax, [rbx+4]
    jne .disagree
    mov [rbp+.crc], rax
    mov eax, [rbx+r12-11]
    mov [rbp+.declared], rax
    lea rsi, [r12-23]
    ccall zstd_decode_, &rbx+8, rsi, r13, r14
    test rax, rax
    jnz .end
    jmp .verify
    ; VZa, a CRC, how it was packed, an LZMA stream, the CRC, the size, zv.
.lzma:
    cmp r12, 22
    jb .zip
    cmp word [rbx], 'VZ'
    jne .zip
    cmp byte [rbx+2], 'a'
    jne .zip
    cmp word [rbx+r12-2], 'zv'
    jne .zip
    mov eax, [rbx+r12-6]
    mov [rbp+.declared], rax
    cmp rax, r13
    jne .size
    mov eax, [rbx+r12-10]
    mov [rbp+.crc], rax
    lea rsi, [r12-17]
    ccall lzma_decode_, &rbx+7, rsi, r13, r14
    test rax, rax
    jnz .end
    jmp .verify
.zip:
    cmp r12, 2
    jb .unknown
    cmp word [rbx], 'PK'
    jne .unknown
    lea rdx, [r13+1]
    ccall unzip_, rbx, r12, rdx, r14
    test rax, rax
    jnz .end
    ccall crc32_ieee, [r14+Buf.ptr], [r14+Buf.len]
    mov [rbp+.crc], rax
    mov [rbp+.declared], r13
.verify:
    cmp [r14+Buf.len], r13
    jne .mismatch
    cmp [rbp+.declared], r13
    jne .mismatch
    ccall crc32_ieee, [r14+Buf.ptr], r13
    cmp rax, [rbp+.crc]
    jne .mismatch
    xor eax, eax
.end:
    done
.disagree:
    ccall err_make, 0, "zstd container checksums disagree"
    done
.size:
    ccall err_make, 0, "chunk size mismatch"
    done
.unknown:
    ccall err_make, 0, "unknown chunk compression format"
    done
.mismatch:
    ccall err_make, 0, "chunk size or checksum mismatch"
    done
endproc

; decode_chunk(data, length, key, chunk, out) -> Err. Turn a downloaded
; chunk into its verified plain content, in `out`.
proc decode_chunk
    lvar .plain, Buf_size
    lvar .digest, 24
    frame rbx, r12, r13, r14, r15
    mov r13, rdi
    mov r14, rsi
    mov r15, rdx
    mov rbx, rcx
    mov r12, r8
    empty_buf rbp+.plain
    ccall buf_clear, r12
    ccall steam_decrypt, r13, r14, r15, &rbp+.plain
    test rax, rax
    jnz .out
    mov edx, [rbx+Chunk.size]
    ccall decompress, [rbp+.plain+Buf.ptr], [rbp+.plain+Buf.len], rdx, r12
    test rax, rax
    jnz .out
    ccall sha1, [r12+Buf.ptr], [r12+Buf.len], &rbp+.digest
    movdqu xmm0, [rbp+.digest]
    movdqu xmm1, [rbx+Chunk.sha]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .sha
    mov eax, [rbp+.digest+16]
    cmp eax, [rbx+Chunk.sha+16]
    jne .sha
    xor eax, eax
.out:
    mov r13, rax
    ccall buf_free, &rbp+.plain
    mov rax, r13
    done
.sha:
    ccall err_make, 0, "chunk SHA-1 mismatch"
    jmp .out
endproc

; ---------------------------------------------------------------------------
; Protobuf

; pb_next_(&cursor, end, field) -> Err. Read the field at the cursor and
; move the cursor past it. At the end, the field's number is 0.
proc pb_next_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor eax, eax
    mov [r13+PbField.number], rax
    mov [r13+PbField.value], rax
    mov [r13+PbField.ptr], rax
    mov [r13+PbField.len], rax
    mov rsi, [rbx]
    cmp rsi, r12
    jae .ok
    call .varint
    test ecx, ecx
    jnz .varint_failed
    mov r9, rax                     ; the tag: the field's number, and how its value is written
    shr rax, 3
    jz .field
    mov rdx, rax
    shr rdx, 32
    jnz .field
    mov r10, rax
    and r9d, 7
    jz .int
    cmp r9d, 1
    je .fixed64
    cmp r9d, 2
    je .bytes
    cmp r9d, 5
    je .fixed32
    ccall err_make, 0, "unsupported protobuf wire type %u", r9
    done
.int:
    call .varint
    test ecx, ecx
    jnz .varint_failed
    mov [r13+PbField.value], rax
    jmp .store
.fixed64:
    mov rax, r12
    sub rax, rsi
    cmp rax, 8
    jb .truncated
    mov rax, [rsi]
    add rsi, 8
    mov [r13+PbField.value], rax
    jmp .store
.fixed32:
    mov rax, r12
    sub rax, rsi
    cmp rax, 4
    jb .truncated
    mov eax, [rsi]
    add rsi, 4
    mov [r13+PbField.value], rax
    jmp .store
.bytes:
    call .varint
    test ecx, ecx
    jnz .varint_failed
    mov rdx, r12
    sub rdx, rsi
    cmp rdx, rax
    jb .truncated
    mov [r13+PbField.ptr], rsi
    mov [r13+PbField.len], rax
    add rsi, rax
.store:
    mov [r13+PbField.number], r10
    mov [rbx], rsi
.ok:
    xor eax, eax
    done
.varint_failed:
    cmp ecx, 1
    je .truncated
    ccall err_make, 0, "invalid protobuf integer"
    done
.truncated:
    ccall err_make, 0, "truncated manifest"
    done
.field:
    ccall err_make, 0, "invalid protobuf field"
    done

; The varint at rsi, which may not pass r12 -> rax, with rsi after it.
; ecx: 0, or 1 if the data ends first, or 2 if it is longer than ten bytes.
.varint:
    xor eax, eax
    xor ecx, ecx
.varint_byte:
    cmp rsi, r12
    jae .varint_short
    movzx edx, byte [rsi]
    inc rsi
    mov r8d, edx
    and r8d, 0x7f
    shl r8, cl
    or rax, r8
    test dl, 0x80
    jz .varint_ok
    add ecx, 7
    cmp ecx, 64
    jb .varint_byte
    mov ecx, 2
    ret
.varint_ok:
    xor ecx, ecx
    ret
.varint_short:
    mov ecx, 1
    ret
endproc

; pb_scan_(data, length, slots, highest, counted) -> rax: Err; rdx: how
; many fields have the number `counted`. Read a whole message, and put the
; first field of each number up to `highest` in its PbSlot; a number the
; message does not have gets zeros. `highest` is 62 at most.
proc pb_scan_
    lvar .cursor
    lvar .field, PbField_size
    lvar .seen
    lvar .count
    frame rbx, r12, r13, r14
    mov [rbp+.cursor], rdi
    lea r12, [rdi+rsi]
    mov rbx, rdx
    mov r13, rcx
    mov r14, r8
    xor eax, eax
    mov [rbp+.seen], rax
    mov [rbp+.count], rax
    lea rdx, [r13+1]
    imul rdx, rdx, PbSlot_size
    ccall memset, rbx, 0, rdx
.next:
    ccall pb_next_, &rbp+.cursor, r12, &rbp+.field
    test rax, rax
    jnz .end
    mov rax, [rbp+.field+PbField.number]
    test rax, rax
    jz .ok
    cmp rax, r14
    jne .slot
    inc qword [rbp+.count]
.slot:
    cmp rax, r13
    ja .next
    bts [rbp+.seen], rax
    jc .next
    imul rax, rax, PbSlot_size
    mov rcx, [rbp+.field+PbField.value]
    mov [rbx+rax+PbSlot.value], rcx
    mov rcx, [rbp+.field+PbField.ptr]
    mov [rbx+rax+PbSlot.ptr], rcx
    mov rcx, [rbp+.field+PbField.len]
    mov [rbx+rax+PbSlot.len], rcx
    jmp .next
.ok:
    xor eax, eax
    mov rdx, [rbp+.count]
.end:
    done
endproc

; ---------------------------------------------------------------------------
; The .lua file

; lua_arg_(start, end, index) -> rax: the start of the argument at `index`
; of a call's arguments, which commas separate; rdx: its end. Without the
; white space around it. rax is 0 if there are not that many.
lua_arg_:
    mov rcx, rdi
.arg:
    mov r8, rcx
.find:
    cmp r8, rsi
    jae .last
    cmp byte [r8], ','
    je .comma
    inc r8
    jmp .find
.comma:
    test rdx, rdx
    jz .this
    dec rdx
    lea rcx, [r8+1]
    jmp .arg
.last:
    test rdx, rdx
    jnz .none
.this:
    mov rdi, rcx
    mov rsi, r8
    jmp trim_
.none:
    xor eax, eax
    ret

; lua_key_(lua, id) -> the 32 bytes of the depot's key, or 0.
public lua_key_
lua_key_:
    mov rax, [rdi+Lua.keys+Buf.ptr]
    mov rcx, [rdi+Lua.keys+Buf.len]
    add rcx, rax
.next:
    cmp rax, rcx
    jae .none
    cmp [rax+LuaKey.id], rsi
    je .found
    add rax, LuaKey_size
    jmp .next
.found:
    add rax, LuaKey.key
    ret
.none:
    xor eax, eax
    ret

; lua_name_(lua, id) -> the comment naming the depot, or 0.
public lua_name_
lua_name_:
    mov rax, [rdi+Lua.names+Buf.ptr]
    mov rcx, [rdi+Lua.names+Buf.len]
    add rcx, rax
.next:
    cmp rax, rcx
    jae .none
    cmp [rax+LuaName.id], rsi
    je .found
    add rax, LuaName_size
    jmp .next
.found:
    mov rax, [rax+LuaName.name]
    ret
.none:
    xor eax, eax
    ret

; lua_app(lua, depots, count, &id, &name) -> 1 if the file names an app.
; The app and its name: the first ID the file adds that is not one of
; `depots`, an array of pointers to Depot. The app's line may carry a key
; like a depot's, so only a manifest tells the two apart.
public lua_app
lua_app:
    mov r9, [rdi+Lua.added+Buf.ptr]
    mov r10, [rdi+Lua.added+Buf.len]
    add r10, r9
.next:
    cmp r9, r10
    jae .none
    mov rax, [r9+LuaAdded.id]
    xor edi, edi
.depot:
    cmp rdi, rdx
    jae .found
    mov r11, [rsi+rdi*8]
    inc rdi
    cmp [r11+Depot.id], eax
    jne .depot
    add r9, LuaAdded_size
    jmp .next
.found:
    mov [rcx], rax
    mov rax, [r9+LuaAdded.name]
    mov [r8], rax
    mov eax, 1
    ret
.none:
    xor eax, eax
    ret

; lua_free(lua): free what parse_lua allocated outside the arena.
proc lua_free
    frame rbx
    mov rbx, rdi
    ccall buf_free, &rbx+Lua.added
    ccall buf_free, &rbx+Lua.keys
    ccall buf_free, &rbx+Lua.names
    done
endproc

; parse_lua(text, length, lua, arena): read depot keys from lines like
; `addappid(2862861, 1, "<64 hex digits>")`, and every ID added, one of
; which is the app: `addappid(2862860)`, with or without a key. Comments
; after those calls name the app or depot, and a `-- Build: ...` comment
; gives the build; both are optional. `lua` is filled in from nothing; its
; text goes in the arena, and lua_free frees the rest.
proc parse_lua
    lvar .next                      ; where the line after this one starts
    lvar .code_end
    lvar .comment
    lvar .comment_len
    lvar .args_end
    lvar .id
    lvar .name
    lvar .key, 32
    lvar .depot, 32                 ; "Depot <id>"
    frame rbx, r12, r13, r14, r15
    mov rbx, rdx
    mov r12, rdi
    lea r13, [rdi+rsi]
    mov r14, rcx
    ccall memset, rbx, 0, Lua_size
.line:
    cmp r12, r13
    jae .end
    mov rdx, r13
    sub rdx, r12
    ccall memchr, r12, 10, rdx
    lea rcx, [rax+1]
    test rax, rax
    jnz .line_end
    mov rax, r13
    mov rcx, r13
.line_end:
    mov [rbp+.next], rcx
    mov r15, rax
    cmp r15, r12
    jbe .split
    cmp byte [r15-1], 13
    jne .split
    dec r15
.split:
    ; The code, and after `--` a comment.
    mov [rbp+.code_end], r15
    mov qword [rbp+.comment_len], 0
    mov rsi, r15
    sub rsi, r12
    ccall memmem, r12, rsi, "--", 2
    test rax, rax
    jz .call
    mov [rbp+.code_end], rax
    lea rdi, [rax+2]
    mov rsi, r15
    call trim_
    mov [rbp+.comment], rax
    sub rdx, rax
    mov [rbp+.comment_len], rdx
    ; The first `Build:` comment is the build.
    cmp rdx, 6
    jb .call
    cmp dword [rax], 'Buil'
    jne .call
    cmp word [rax+4], 'd:'
    jne .call
    cmp qword [rbx+Lua.build], 0
    jne .call
    lea rsi, [rax+rdx]
    lea rdi, [rax+6]
    call trim_
    sub rdx, rax
    ccall arena_dup, r14, rax, rdx
    mov [rbx+Lua.build], rax

    ; Each `addappid(` in the code, with what follows it up to the next one.
.call:
    mov rsi, [rbp+.code_end]
    sub rsi, r12
    jbe .line_done
    ccall memmem, r12, rsi, "addappid(", 9
    test rax, rax
    jz .line_done
    lea r12, [rax+9]
    mov rsi, [rbp+.code_end]
    sub rsi, r12
    ccall memmem, r12, rsi, "addappid(", 9
    test rax, rax
    jnz .piece
    mov rax, [rbp+.code_end]
.piece:
    ; Its arguments end at the bracket, if it has one.
    mov r15, rax
    mov rdx, rax
    sub rdx, r12
    ccall memchr, r12, ')', rdx
    test rax, rax
    cmovz rax, r15
    mov [rbp+.args_end], rax
    ccall lua_arg_, r12, rax, 0
    sub rdx, rax
    ccall parse_u32, rax, rdx, &rbp+.id
    test eax, eax
    jz .call
    ; The comment names what is added. Some generators label each depot
    ; with just "Depot <id>", which says nothing the ID does not.
    mov qword [rbp+.name], 0
    mov r15, [rbp+.comment_len]
    test r15, r15
    jz .added
    vcall snprintf, &rbp+.depot, 32, "Depot %lu", [rbp+.id]
    cdqe
    cmp rax, r15
    jne .named
    ccall memcmp, [rbp+.comment], &rbp+.depot, r15
    test eax, eax
    jz .added
.named:
    ccall arena_dup, r14, [rbp+.comment], r15
    mov [rbp+.name], rax
.added:
    ccall buf_alloc, &rbx+Lua.added, LuaAdded_size
    mov rcx, [rbp+.id]
    mov [rax+LuaAdded.id], rcx
    mov rcx, [rbp+.name]
    mov [rax+LuaAdded.name], rcx
    ; A third argument that is 64 hex digits, in quotes or not, is a key.
    ccall lua_arg_, r12, [rbp+.args_end], 2
    test rax, rax
    jz .call
.quote_front:
    cmp rax, rdx
    jae .unquoted
    movzx ecx, byte [rax]
    cmp cl, '"'
    je .quote_skip
    cmp cl, 39
    jne .quote_back
.quote_skip:
    inc rax
    jmp .quote_front
.quote_back:
    cmp rax, rdx
    jae .unquoted
    movzx ecx, byte [rdx-1]
    cmp cl, '"'
    je .quote_cut
    cmp cl, 39
    jne .unquoted
.quote_cut:
    dec rdx
    jmp .quote_back
.unquoted:
    sub rdx, rax
    ccall parse_key, rax, rdx, &rbp+.key
    test eax, eax
    jz .call
    ccall lua_key_, rbx, [rbp+.id]
    test rax, rax
    jnz .key_put
    ccall buf_alloc, &rbx+Lua.keys, LuaKey_size
    mov rcx, [rbp+.id]
    mov [rax+LuaKey.id], rcx
    add rax, LuaKey.key
.key_put:
    movdqu xmm0, [rbp+.key]
    movdqu xmm1, [rbp+.key+16]
    movdqu [rax], xmm0
    movdqu [rax+16], xmm1
    ; Only a line with a key names a depot.
    cmp qword [rbp+.name], 0
    je .call
    mov rax, [rbx+Lua.names+Buf.ptr]
    mov rcx, [rbx+Lua.names+Buf.len]
    add rcx, rax
    mov rdx, [rbp+.id]
.name_slot:
    cmp rax, rcx
    jae .name_new
    cmp [rax+LuaName.id], rdx
    je .name_put
    add rax, LuaName_size
    jmp .name_slot
.name_new:
    ccall buf_alloc, &rbx+Lua.names, LuaName_size
    mov rcx, [rbp+.id]
    mov [rax+LuaName.id], rcx
.name_put:
    mov rcx, [rbp+.name]
    mov [rax+LuaName.name], rcx
    jmp .call
.line_done:
    mov r12, [rbp+.next]
    jmp .line
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Manifests

; For qsort: chunks by where they go in their file.
chunk_by_offset_:
    mov rax, [rdi+Chunk.offset]
    cmp rax, [rsi+Chunk.offset]
    seta al
    setb cl
    movzx eax, al
    movzx ecx, cl
    sub eax, ecx
    ret

; For qsort: records by their first 8 bytes, the app.
record_by_app_:
    mov rax, [rdi]
    cmp rax, [rsi]
    seta al
    setb cl
    movzx eax, al
    movzx ecx, cl
    sub eax, ecx
    ret

; parse_manifest(data, length, lua, warnings, arena, &depot) -> Err. Parse
; a raw or ZIP-wrapped manifest into a Depot in the arena. `depot` is 0
; when `lua` has no key for the manifest's depot. Symbolic links are
; skipped, each with a warning: a C string in the arena, appended to the
; Buf `warnings`.
proc parse_manifest
    lvar .unzipped, Buf_size
    lvar .name, Buf_size
    lvar .base64, Buf_size
    lvar .slots, 8 * PbSlot_size
    lvar .field, PbField_size
    lvar .cursor                    ; in the payload
    lvar .end
    lvar .map_cursor                ; in the mapping of one file
    lvar .map_end
    lvar .payload
    lvar .payload_len
    lvar .metadata
    lvar .metadata_len
    lvar .zipped
    lvar .encrypted
    lvar .lua
    lvar .warnings
    lvar .result
    lvar .key
    lvar .err
    lvar .nchunks
    lvar .filled
    lvar .chunks
    lvar .folders
    frame rbx, r12, r13, r14, r15
    mov [rbp+.lua], rdx
    mov [rbp+.warnings], rcx
    mov rbx, r8
    mov [rbp+.result], r9
    mov r12, rdi
    mov r13, rsi
    xor eax, eax
    mov [r9], rax
    mov [rbp+.err], rax
    mov [rbp+.zipped], rax
    mov [rbp+.payload], rax
    mov [rbp+.metadata], rax
    mov [rbp+.chunks], rax
    mov [rbp+.folders], rax
    empty_buf rbp+.unzipped
    empty_buf rbp+.name
    empty_buf rbp+.base64

    cmp r13, 2
    jb .sections
    cmp word [r12], 'PK'
    jne .sections
    mov qword [rbp+.zipped], 1
    ccall unzip_, r12, r13, -1, &rbp+.unzipped
    test rax, rax
    jnz .fail
    mov r12, [rbp+.unzipped+Buf.ptr]
    mov r13, [rbp+.unzipped+Buf.len]

    ; Sections, each a magic number, a length and that many bytes.
.sections:
    cmp r13, 4
    jb .truncated
    mov eax, [r12]
    cmp eax, SECTION_END
    je .sections_done
    cmp r13, 8
    jb .truncated
    mov ecx, [r12+4]
    lea rdx, [rcx+8]
    cmp r13, rdx
    jb .truncated
    lea rsi, [r12+8]
    cmp eax, SECTION_PAYLOAD
    jne .not_payload
    mov [rbp+.payload], rsi
    mov [rbp+.payload_len], rcx
.not_payload:
    cmp eax, SECTION_METADATA
    jne .section_next
    mov [rbp+.metadata], rsi
    mov [rbp+.metadata_len], rcx
.section_next:
    add r12, rdx
    sub r13, rdx
    jmp .sections
.sections_done:
    cmp qword [rbp+.payload], 0
    je .incomplete
    cmp qword [rbp+.metadata], 0
    je .incomplete

    ; The metadata: the depot, the manifest, when it was made, and whether
    ; the file names are encrypted.
    ccall pb_scan_, [rbp+.metadata], [rbp+.metadata_len], &rbp+.slots, 4, 0
    test rax, rax
    jnz .fail
    mov r12, [rbp+.slots+1*PbSlot_size+PbSlot.value]
    test r12, r12
    jz .no_id
    mov rax, r12
    shr rax, 32
    jnz .no_id
    xor eax, eax
    cmp qword [rbp+.slots+4*PbSlot_size+PbSlot.value], 0
    setne al
    mov [rbp+.encrypted], rax
    mov rax, [rbp+.slots+3*PbSlot_size+PbSlot.value]
    test rax, rax
    jz .log_undated
    ccall log_fmt, "manifest: depot %u, manifest %u, created Some(%u), encrypted names %b, zipped %b", r12, [rbp+.slots+2*PbSlot_size+PbSlot.value], rax, [rbp+.encrypted], [rbp+.zipped]
    jmp .logged
.log_undated:
    ccall log_fmt, "manifest: depot %u, manifest %u, created None, encrypted names %b, zipped %b", r12, [rbp+.slots+2*PbSlot_size+PbSlot.value], [rbp+.encrypted], [rbp+.zipped]
.logged:
    ccall lua_key_, [rbp+.lua], r12
    test rax, rax
    jz .out                         ; no key: no depot, and no error
    mov [rbp+.key], rax

    ccall arena_zalloc, rbx, Depot_size
    mov r14, rax
    mov [r14+Depot.id], r12d
    mov rax, [rbp+.slots+2*PbSlot_size+PbSlot.value]
    mov [r14+Depot.manifest], rax
    mov rax, [rbp+.slots+3*PbSlot_size+PbSlot.value]
    mov [r14+Depot.created], rax
    test rax, rax
    setnz al
    movzx eax, al
    mov [r14+Depot.has_created], eax
    mov rax, [rbp+.key]
    movdqu xmm0, [rax]
    movdqu xmm1, [rax+16]
    movdqu [r14+Depot.key], xmm0
    movdqu [r14+Depot.key+16], xmm1

    ; The payload: a mapping for each file and folder. Read it all once, to
    ; find any damage before anything is made of it and to count them.
    ccall pb_scan_, [rbp+.payload], [rbp+.payload_len], &rbp+.slots, 0, 1
    test rax, rax
    jnz .fail
    imul rsi, rdx, Entry_size
    ccall arena_zalloc, rbx, rsi
    mov [r14+Depot.entries], rax
    mov rax, [rbp+.payload]
    mov [rbp+.cursor], rax
    add rax, [rbp+.payload_len]
    mov [rbp+.end], rax

.mapping:
    ccall pb_next_, &rbp+.cursor, [rbp+.end], &rbp+.field
    test rax, rax
    jnz .fail
    mov rax, [rbp+.field+PbField.number]
    test rax, rax
    jz .mapped
    cmp rax, 1
    jne .mapping
    mov r12, [rbp+.field+PbField.ptr]
    mov r13, [rbp+.field+PbField.len]
    mov [rbp+.map_cursor], r12
    lea rax, [r12+r13]
    mov [rbp+.map_end], rax
    ccall pb_scan_, r12, r13, &rbp+.slots, 7, 6
    test rax, rax
    jnz .fail
    mov [rbp+.nchunks], rdx

    ; The name: as it is, or encrypted with the depot key and then written
    ; in base64.
    mov r12, [rbp+.slots+1*PbSlot_size+PbSlot.ptr]
    mov r13, [rbp+.slots+1*PbSlot_size+PbSlot.len]
    cmp qword [rbp+.encrypted], 0
    je .plain_name
    ccall utf8_valid_, r12, r13
    test eax, eax
    jz .not_base64
    ccall base64_, r12, r13, &rbp+.base64
    test rax, rax
    jnz .fail
    ccall steam_decrypt, [rbp+.base64+Buf.ptr], [rbp+.base64+Buf.len], [rbp+.key], &rbp+.name
    test rax, rax
    jnz .fail
    mov rax, [rbp+.name+Buf.ptr]
    mov rcx, [rbp+.name+Buf.len]
.strip:
    test rcx, rcx
    jz .stripped
    cmp byte [rax+rcx-1], 0
    jne .stripped
    dec rcx
    jmp .strip
.stripped:
    mov [rbp+.name+Buf.len], rcx
    jmp .named
.plain_name:
    ccall buf_clear, &rbp+.name
    ccall buf_put, &rbp+.name, r12, r13
.named:
    ccall utf8_valid_, [rbp+.name+Buf.ptr], [rbp+.name+Buf.len]
    test eax, eax
    jz .not_utf8
    ; Windows wrote the names; here they have `/`.
    mov rax, [rbp+.name+Buf.ptr]
    mov rcx, [rbp+.name+Buf.len]
.slash:
    test rcx, rcx
    jz .slashed
    dec rcx
    cmp byte [rax+rcx], '\'
    jne .slash
    mov byte [rax+rcx], '/'
    jmp .slash
.slashed:
    mov eax, [rbp+.slots+3*PbSlot_size+PbSlot.value]
    test eax, FLAG_SYMLINK
    jnz .link
    cmp qword [rbp+.slots+7*PbSlot_size+PbSlot.len], 0
    je .file
.link:
    ccall arena_fmt_, rbx, "Skipping symbolic link %Q", [rbp+.name+Buf.ptr], [rbp+.name+Buf.len]
    ccall buf_push8, [rbp+.warnings], rax
    jmp .mapping
.file:
    ; A name is a C string from here on, so one with a 0 in it would be
    ; taken for the part before it.
    ccall memchr, [rbp+.name+Buf.ptr], 0, [rbp+.name+Buf.len]
    test rax, rax
    jnz .unsafe
    ccall check_name, [rbp+.name+Buf.ptr]
    test rax, rax
    jnz .fail

    mov r15, [r14+Depot.nentries]
    imul r15, r15, Entry_size
    add r15, [r14+Depot.entries]
    ccall arena_dup, rbx, [rbp+.name+Buf.ptr], [rbp+.name+Buf.len]
    mov [r15+Entry.name], rax
    mov rax, [rbp+.name+Buf.len]
    mov [r15+Entry.namelen], rax
    mov rax, [rbp+.slots+2*PbSlot_size+PbSlot.value]
    mov [r15+Entry.size], rax
    mov eax, [rbp+.slots+3*PbSlot_size+PbSlot.value]
    mov [r15+Entry.flags], eax
    mov rax, [rbp+.nchunks]
    mov [r15+Entry.nchunks], eax
    imul rsi, rax, Chunk_size
    ccall arena_zalloc, rbx, rsi
    mov [r15+Entry.chunks], rax
    mov qword [rbp+.filled], 0
.chunk:
    ccall pb_next_, &rbp+.map_cursor, [rbp+.map_end], &rbp+.field
    test rax, rax
    jnz .fail
    mov rax, [rbp+.field+PbField.number]
    test rax, rax
    jz .chunks_read
    cmp rax, 6
    jne .chunk
    ccall pb_scan_, [rbp+.field+PbField.ptr], [rbp+.field+PbField.len], &rbp+.slots, 4, 0
    test rax, rax
    jnz .fail
    mov rdi, [rbp+.filled]
    imul rdi, rdi, Chunk_size
    add rdi, [r15+Entry.chunks]
    inc qword [rbp+.filled]
    ; A SHA-1 of any other length stays all zero, which no chunk may have.
    cmp qword [rbp+.slots+1*PbSlot_size+PbSlot.len], 20
    jne .sha_done
    mov rsi, [rbp+.slots+1*PbSlot_size+PbSlot.ptr]
    movdqu xmm0, [rsi]
    movdqu [rdi+Chunk.sha], xmm0
    mov eax, [rsi+16]
    mov [rdi+Chunk.sha+16], eax
.sha_done:
    mov rax, [rbp+.slots+2*PbSlot_size+PbSlot.value]
    mov [rdi+Chunk.sum], eax
    mov rax, [rbp+.slots+3*PbSlot_size+PbSlot.value]
    mov [rdi+Chunk.offset], rax
    mov rax, [rbp+.slots+4*PbSlot_size+PbSlot.value]
    mov rcx, rax
    shr rcx, 32
    jz .size_fits
    xor eax, eax
.size_fits:
    mov [rdi+Chunk.size], eax
    jmp .chunk
.chunks_read:
    ; The manifest lists chunks by SHA-1 rather than offset.
    ccall qsort, [r15+Entry.chunks], [rbp+.nchunks], Chunk_size, &chunk_by_offset_
    test dword [r15+Entry.flags], FLAG_DIRECTORY
    jz .layout
    inc qword [rbp+.folders]
    jmp .entry_done
.layout:
    ; The chunks of a file cover it exactly, one after another.
    xor edx, edx
    mov rsi, [r15+Entry.chunks]
    mov ecx, [r15+Entry.nchunks]
.layout_next:
    test ecx, ecx
    jz .covered
    cmp [rsi+Chunk.offset], rdx
    jne .bad_layout
    mov eax, [rsi+Chunk.size]
    test eax, eax
    jz .bad_layout
    cmp eax, MAX_CHUNK
    ja .bad_layout
    mov r8, [rsi+Chunk.sha]
    or r8, [rsi+Chunk.sha+8]
    mov r9d, [rsi+Chunk.sha+16]
    or r8, r9
    jz .bad_layout
    add rdx, rax
    add rsi, Chunk_size
    dec ecx
    jmp .layout_next
.covered:
    cmp rdx, [r15+Entry.size]
    jne .bad_cover
    inc qword [r14+Depot.files]
.entry_done:
    mov rax, [r15+Entry.size]
    add [r14+Depot.size], rax
    mov rax, [rbp+.nchunks]
    add [rbp+.chunks], rax
    inc qword [r14+Depot.nentries]
    jmp .mapping

.mapped:
    mov eax, [r14+Depot.id]
    ccall log_fmt, "manifest: depot %u: %u entries (%u folders), %u chunks, %u bytes", rax, [r14+Depot.nentries], [rbp+.folders], [rbp+.chunks], [r14+Depot.size]
    mov rax, [rbp+.result]
    mov [rax], r14
    jmp .out

.truncated:
    ccall err_make, 0, "truncated manifest"
    jmp .fail
.incomplete:
    ccall err_make, 0, "manifest is missing its payload or metadata"
    jmp .fail
.no_id:
    ccall err_make, 0, "manifest has no valid depot ID"
    jmp .fail
.not_base64:
    ccall err_make, 0, "invalid utf-8 sequence"
    ccall err_make, rax, "encrypted file name is not base64"
    jmp .fail
.not_utf8:
    ccall err_make, 0, "invalid utf-8 sequence"
    ccall err_make, rax, "file name is not UTF-8"
    jmp .fail
.unsafe:
    ccall err_make, 0, "unsafe path in manifest: %Q", [rbp+.name+Buf.ptr], [rbp+.name+Buf.len]
    jmp .fail
.bad_layout:
    ccall err_make, 0, "invalid chunk layout for %q", [r15+Entry.name]
    jmp .fail
.bad_cover:
    ccall err_make, 0, "chunks do not cover %q", [r15+Entry.name]
.fail:
    mov [rbp+.err], rax
.out:
    ccall buf_free, &rbp+.unzipped
    ccall buf_free, &rbp+.name
    ccall buf_free, &rbp+.base64
    mov rax, [rbp+.err]
    done
endproc

; ---------------------------------------------------------------------------
; Packages

; package_ref(package) -> package, with one more owner.
public package_ref
package_ref:
    lock inc qword [rdi+Package.refs]
    mov rax, rdi
    ret

; package_release(package): one owner fewer; the last frees it, and lets
; go of the package it shares depots with, if it is a selection of one.
proc package_release
    frame rbx, r12
    mov rbx, rdi
.next:
    test rbx, rbx
    jz .end
    lock dec qword [rbx+Package.refs]
    jnz .end
    mov r12, [rbx+Package.parent]
    ccall arena_free, &rbx+Package.arena
    ccall free, rbx
    mov rbx, r12
    jmp .next
.end:
    done
endproc

; package_select(package, ids, count, keep) -> a new Package holding only
; the depots whose IDs are in `ids`, an array of 32-bit numbers (keep = 1),
; or only those whose IDs are not (keep = 0). It shares the depots and
; everything else with `package`, which it keeps alive.
proc package_select
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    xor r15d, r15d
    test rcx, rcx
    setnz r15b
    ccall calloc, 1, Package_size
    test rax, rax
    jz oom
    mov rbx, rax
    mov qword [rbx+Package.refs], 1
    lock inc qword [r12+Package.refs]
    mov [rbx+Package.parent], r12
    mov rax, [r12+Package.has_app]  ; and the app, beside it
    mov [rbx+Package.has_app], rax
    mov rax, [r12+Package.app_name]
    mov [rbx+Package.app_name], rax
    mov rax, [r12+Package.build]
    mov [rbx+Package.build], rax
    mov rax, [r12+Package.records]
    mov [rbx+Package.records], rax
    mov rax, [r12+Package.nrecords]
    mov [rbx+Package.nrecords], rax
    mov rax, [r12+Package.warnings]
    mov [rbx+Package.warnings], rax
    mov rax, [r12+Package.nwarnings]
    mov [rbx+Package.nwarnings], rax
    mov rsi, [r12+Package.ndepots]
    shl rsi, 3
    ccall arena_alloc, &rbx+Package.arena, rsi
    mov [rbx+Package.depots], rax
    mov rsi, [r12+Package.depots]
    mov rdi, [r12+Package.ndepots]
    xor ecx, ecx                    ; how many are kept
.depot:
    test rdi, rdi
    jz .end
    dec rdi
    mov r8, [rsi]
    add rsi, 8
    mov r9d, [r8+Depot.id]
    xor edx, edx                    ; whether it is listed
    xor r10d, r10d
.listed:
    cmp r10, r14
    jae .decide
    cmp [r13+r10*4], r9d
    lea r10, [r10+1]
    jne .listed
    mov edx, 1
.decide:
    cmp edx, r15d
    jne .depot
    mov [rax+rcx*8], r8
    inc rcx
    jmp .depot
.end:
    mov [rbx+Package.ndepots], rcx
    mov rax, rbx
    done
endproc

; package_build_id(package, &id) -> 1 if the package has a build ID: the
; digits that start the .lua file's build comment, as in
; "26326013 (public branch)".
public package_build_id
package_build_id:
    mov rax, [rdi+Package.build]
    test rax, rax
    jz .none
    xor ecx, ecx
.digit:
    movzx edx, byte [rax+rcx]
    sub edx, '0'
    cmp edx, 9
    ja .counted
    inc rcx
    jmp .digit
.counted:
    test rcx, rcx
    jz .none
    mov rdx, rsi
    mov rsi, rcx
    mov rdi, rax
    jmp parse_u64
.none:
    xor eax, eax
    ret

; read_package(path, &package) -> Err. Read a package zip holding a .lua
; file with depot keys and the depots' .manifest files.
proc read_package
    lvar .out
    lvar .err
    lvar .depot
    lvar .app
    lvar .app_name
    lvar .mark
    lvar .zip, Zip_size
    lvar .entry, ZipEntry_size
    lvar .lua, Lua_size
    lvar .data, Buf_size            ; the package
    lvar .lua_text, Buf_size        ; its .lua files, one after another
    lvar .manifests, Buf_size       ; PackManifest
    lvar .records, Buf_size         ; PackRecord
    lvar .depots, Buf_size          ; pointers to Depot
    lvar .warnings, Buf_size        ; C strings
    lvar .name, Buf_size            ; an entry's name; a line
    lvar .tmp, Buf_size             ; an entry's content; a line for the log
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    ; Every local starts as 0: the lowest is the last declared.
    lea rdi, [rbp+.tmp]
    mov ecx, (-.tmp) / 8
    xor eax, eax
    rep stosq
    mov [rbp+.out], r13
    mov [r13], rax
    xor ebx, ebx
    ccall log_fmt, "package: reading %q", r12
    ccall calloc, 1, Package_size
    test rax, rax
    jz oom
    mov rbx, rax
    mov qword [rbx+Package.refs], 1
    ccall file_read_all, r12, &rbp+.data
    test rax, rax
    jz .have_data
    ccall err_make, rax, "could not read the package"
    jmp .fail
.have_data:
    ccall log_fmt, "package: %u bytes", [rbp+.data+Buf.len]
    ccall zip_open, [rbp+.data+Buf.ptr], [rbp+.data+Buf.len], &rbp+.zip
    test rax, rax
    jz .next_entry
    ccall err_make, rax, "the package is not a zip file"
    jmp .fail

.next_entry:
    ccall zip_next, &rbp+.zip, &rbp+.entry
    test rax, rax
    jnz .damaged
    test rdx, rdx
    jz .entries_done
    ; Its name, in small letters. Only how it ends matters.
    ccall buf_clear, &rbp+.name
    ccall buf_put, &rbp+.name, [rbp+.entry+ZipEntry.name], [rbp+.entry+ZipEntry.namelen]
    ccall lower_ascii, [rbp+.name+Buf.ptr]
    ccall log_fmt, "package: entry %q, %u bytes", [rbp+.name+Buf.ptr], [rbp+.entry+ZipEntry.usize]
    mov r13, [rbp+.name+Buf.ptr]
    mov r14, [rbp+.name+Buf.len]
    ccall buf_clear, &rbp+.tmp

    ccall ends_with_, r13, r14, ".lua", 4
    test eax, eax
    jz .not_lua
    mov rax, [rbp+.lua_text+Buf.len]
    mov [rbp+.mark], rax
    ccall zip_read, &rbp+.zip, &rbp+.entry, -1, &rbp+.lua_text
    test rax, rax
    jnz .unreadable
    mov rdi, [rbp+.lua_text+Buf.ptr]
    add rdi, [rbp+.mark]
    mov rsi, [rbp+.lua_text+Buf.len]
    sub rsi, [rbp+.mark]
    call utf8_valid_
    test eax, eax
    jz .not_text
    ccall buf_putc, &rbp+.lua_text, 10
    jmp .next_entry

.not_lua:
    ccall ends_with_, r13, r14, ".manifest", 9
    test eax, eax
    jz .not_manifest
    ccall zip_read, &rbp+.zip, &rbp+.entry, -1, &rbp+.tmp
    test rax, rax
    jnz .unreadable
    ccall arena_dup, &rbx+Package.arena, r13, r14
    mov r15, rax
    ccall buf_alloc, &rbp+.manifests, PackManifest_size
    mov [rax+PackManifest.name], r15
    mov rcx, [rbp+.tmp+Buf.ptr]
    mov [rax+PackManifest.data], rcx
    mov rcx, [rbp+.tmp+Buf.len]
    mov [rax+PackManifest.len], rcx
    empty_buf rbp+.tmp              ; the list has its memory now
    jmp .next_entry

.not_manifest:
    ; appinfo/<appid>.json: Steam's record of an app, as the mirror answers.
    cmp r14, 13
    jbe .next_entry
    cmp dword [r13], 'appi'
    jne .next_entry
    cmp dword [r13+4], 'nfo/'
    jne .next_entry
    ccall ends_with_, r13, r14, ".json", 5
    test eax, eax
    jz .next_entry
    lea rsi, [r14-13]
    ccall parse_u32, &r13+8, rsi, &rbp+.app
    test eax, eax
    jz .next_entry
    ccall zip_read, &rbp+.zip, &rbp+.entry, -1, &rbp+.tmp
    test rax, rax
    jnz .unreadable
    ccall utf8_valid_, [rbp+.tmp+Buf.ptr], [rbp+.tmp+Buf.len]
    test eax, eax
    jz .not_text
    ccall arena_dup, &rbx+Package.arena, [rbp+.tmp+Buf.ptr], [rbp+.tmp+Buf.len]
    mov r15, rax
    ; A later record of the same app replaces an earlier one.
    mov rax, [rbp+.records+Buf.ptr]
    mov rcx, [rbp+.records+Buf.len]
    add rcx, rax
    mov rdx, [rbp+.app]
.record:
    cmp rax, rcx
    jae .record_new
    cmp [rax+PackRecord.app], rdx
    je .record_set
    add rax, PackRecord_size
    jmp .record
.record_new:
    ccall buf_alloc, &rbp+.records, PackRecord_size
    mov rcx, [rbp+.app]
    mov [rax+PackRecord.app], rcx
.record_set:
    mov [rax+PackRecord.json], r15
    jmp .next_entry

.entries_done:
    ; The .lua file goes into the log, without its keys.
    mov r13, [rbp+.lua_text+Buf.ptr]
    mov r14, r13
    add r14, [rbp+.lua_text+Buf.len]
.lua_line:
    cmp r13, r14
    jae .lua_logged
    ccall buf_clear, &rbp+.name
    ccall buf_clear, &rbp+.tmp
    mov rdx, r14
    sub rdx, r13
    ccall memchr, r13, 10, rdx
    test rax, rax
    cmovz rax, r14
    mov r15, rax
    mov rdx, r15
    sub rdx, r13
    jz .lua_put
    cmp byte [r15-1], 13
    jne .lua_put
    dec rdx
.lua_put:
    ccall buf_put, &rbp+.name, r13, rdx
    ccall buf_puts, &rbp+.tmp, "lua| "
    ccall log_redact_keys, &rbp+.tmp, [rbp+.name+Buf.ptr]
    ccall log_write, [rbp+.tmp+Buf.ptr]
    lea r13, [r15+1]
    jmp .lua_line
.lua_logged:
    ccall parse_lua, [rbp+.lua_text+Buf.ptr], [rbp+.lua_text+Buf.len], &rbp+.lua, &rbx+Package.arena
    ; What it gave: the build, and which depots have keys.
    ccall buf_clear, &rbp+.tmp
    cmp qword [rbp+.lua+Lua.build], 0
    je .no_build
    ccall buf_fmt, &rbp+.tmp, "lua: build Some(%q), keys for depots [", [rbp+.lua+Lua.build]
    jmp .keyed
.no_build:
    ccall buf_puts, &rbp+.tmp, "lua: build None, keys for depots ["
.keyed:
    ccall buf_clear, &rbp+.name
    mov r13, [rbp+.lua+Lua.keys+Buf.ptr]
    mov r14, r13
    add r14, [rbp+.lua+Lua.keys+Buf.len]
.keyed_id:
    cmp r13, r14
    jae .keyed_sort
    ccall buf_push8, &rbp+.name, [r13+LuaKey.id]
    add r13, LuaKey_size
    jmp .keyed_id
.keyed_sort:
    mov r14, [rbp+.name+Buf.len]
    shr r14, 3
    ccall sort_u64, [rbp+.name+Buf.ptr], r14
    xor r13d, r13d
.keyed_put:
    cmp r13, r14
    jae .keyed_done
    test r13, r13
    jz .keyed_first
    ccall buf_puts, &rbp+.tmp, ", "
.keyed_first:
    mov rax, [rbp+.name+Buf.ptr]
    ccall buf_fmt, &rbp+.tmp, "%u", [rax+r13*8]
    inc r13
    jmp .keyed_put
.keyed_done:
    ccall buf_putc, &rbp+.tmp, ']'
    ccall log_write, [rbp+.tmp+Buf.ptr]
    mov rax, [rbp+.lua+Lua.build]
    mov [rbx+Package.build], rax

    ; Each manifest whose depot has a key is a depot of the package.
    xor r13d, r13d
.manifest:
    cmp r13, [rbp+.manifests+Buf.len]
    jae .manifests_done
    mov r14, [rbp+.manifests+Buf.ptr]
    add r14, r13
    add r13, PackManifest_size
    ccall log_fmt, "package: parsing %s", [r14+PackManifest.name]
    ccall parse_manifest, [r14+PackManifest.data], [r14+PackManifest.len], &rbp+.lua, &rbp+.warnings, &rbx+Package.arena, &rbp+.depot
    test rax, rax
    jz .parsed
    ccall err_make, rax, "%s in the package is not a valid manifest", [r14+PackManifest.name]
    jmp .fail
.parsed:
    mov r15, [rbp+.depot]
    test r15, r15
    jz .no_key
    mov rax, [rbp+.depots+Buf.ptr]
    mov rcx, [rbp+.depots+Buf.len]
    add rcx, rax
    mov edx, [r15+Depot.id]
.twice:
    cmp rax, rcx
    jae .once
    mov rsi, [rax]
    add rax, 8
    cmp [rsi+Depot.id], edx
    jne .twice
    ccall err_make, 0, "the package has more than one manifest for depot %u", rdx
    jmp .fail
.once:
    ccall lua_name_, &rbp+.lua, rdx
    mov [r15+Depot.name], rax
    ccall buf_push8, &rbp+.depots, r15
    jmp .manifest
.no_key:
    ccall arena_fmt_, &rbx+Package.arena, "Skipping %s: no key for its depot", [r14+PackManifest.name]
    ccall buf_push8, &rbp+.warnings, rax
    jmp .manifest

.manifests_done:
    ; The app: the first ID the .lua file adds that is not a depot here.
    mov rax, [rbp+.depots+Buf.len]
    shr rax, 3
    ccall lua_app, &rbp+.lua, [rbp+.depots+Buf.ptr], rax, &rbp+.app, &rbp+.app_name
    test eax, eax
    jz .warnings_log
    mov dword [rbx+Package.has_app], 1
    mov rax, [rbp+.app]
    mov [rbx+Package.app], eax
    mov rcx, [rbp+.app_name]
    mov [rbx+Package.app_name], rcx
    test rcx, rcx
    jz .app_unnamed
    ccall log_fmt, "package: app %u, name Some(%q)", rax, rcx
    jmp .warnings_log
.app_unnamed:
    ccall log_fmt, "package: app %u, name None", rax
.warnings_log:
    xor r13d, r13d
.warning:
    cmp r13, [rbp+.warnings+Buf.len]
    jae .warned
    mov rax, [rbp+.warnings+Buf.ptr]
    ccall log_fmt, "package: warning: %s", [rax+r13]
    add r13, 8
    jmp .warning
.warned:
    cmp qword [rbp+.depots+Buf.len], 0
    je .no_depots

    ; The lists move into the package's arena.
    ccall arena_dup, &rbx+Package.arena, [rbp+.depots+Buf.ptr], [rbp+.depots+Buf.len]
    mov [rbx+Package.depots], rax
    mov rax, [rbp+.depots+Buf.len]
    shr rax, 3
    mov [rbx+Package.ndepots], rax
    ccall arena_dup, &rbx+Package.arena, [rbp+.warnings+Buf.ptr], [rbp+.warnings+Buf.len]
    mov [rbx+Package.warnings], rax
    mov rax, [rbp+.warnings+Buf.len]
    shr rax, 3
    mov [rbx+Package.nwarnings], rax
    mov r13, [rbp+.records+Buf.len]
    shr r13, 4
    ccall qsort, [rbp+.records+Buf.ptr], r13, PackRecord_size, &record_by_app_
    ccall arena_dup, &rbx+Package.arena, [rbp+.records+Buf.ptr], [rbp+.records+Buf.len]
    mov [rbx+Package.records], rax
    mov [rbx+Package.nrecords], r13
    mov rax, [rbp+.out]
    mov [rax], rbx
    jmp .cleanup

.damaged:
    ccall err_make, rax, "the package zip is damaged"
    jmp .fail
.not_text:
    ccall err_make, 0, "stream did not contain valid UTF-8"
.unreadable:
    ccall err_make, rax, "could not read %s in the package", [rbp+.name+Buf.ptr]
    jmp .fail
.no_depots:
    ccall err_make, 0, "the package has no manifests with a matching depot key"
.fail:
    mov [rbp+.err], rax
    ccall package_release, rbx
.cleanup:
    xor r13d, r13d
.free_manifest:
    cmp r13, [rbp+.manifests+Buf.len]
    jae .freed
    mov rax, [rbp+.manifests+Buf.ptr]
    ccall free, [rax+r13+PackManifest.data]
    add r13, PackManifest_size
    jmp .free_manifest
.freed:
    ccall buf_free, &rbp+.manifests
    ccall buf_free, &rbp+.data
    ccall buf_free, &rbp+.lua_text
    ccall buf_free, &rbp+.records
    ccall buf_free, &rbp+.depots
    ccall buf_free, &rbp+.warnings
    ccall buf_free, &rbp+.name
    ccall buf_free, &rbp+.tmp
    ccall lua_free, &rbp+.lua
    mov rax, [rbp+.err]
    done
endproc
