; zip.asm - reading a ZIP archive held in memory: a package, a manifest
; fetched from the CDN, or an old chunk.
;
;   zip_open(data, length, zip) -> Err          find and check the list of entries
;   zip_next(zip, entry) -> Err; rdx            look at the next entry
;   zip_entry_is_dir(entry) -> 1 if it is a folder
;   zip_read(zip, entry, most, out buf) -> Err  append the entry's content
;
; Entries are stored as they are or deflated, which zlib undoes. Archives in
; the zip64 format, in several parts, or with encrypted entries are refused.
; Nothing outside the archive's bytes is ever read, whatever they say.

%define MODULE_ZIP
%include "defs.inc"

cextern inflateInit2_, inflate, inflateEnd, zlibVersion

; An archive: its bytes, and where its list of entries is.
struc Zip
    .data:      resq 1
    .len:       resq 1
    .base:      resq 1              ; what the archive's offsets are short by, if data was put before it
    .cdir:      resq 1              ; where the list of entries starts
    .cdend:     resq 1              ; and where it ends
    .count:     resq 1              ; how many entries it has
    .pos:       resq 1              ; where the entry zip_next gives next is in the list
    .left:      resq 1              ; and how many it has yet to give
endstruc

; One entry. The name points into the archive and has no 0 after it.
struc ZipEntry
    .name:      resq 1
    .namelen:   resq 1
    .method:    resq 1              ; 0 stored, 8 deflated
    .crc:       resq 1
    .csize:     resq 1              ; bytes in the archive
    .usize:     resq 1              ; bytes once unpacked
    .data:      resq 1              ; its bytes in the archive
endstruc

EOCD_SIG    equ 0x06054b50          ; the end of the list of entries
CDIR_SIG    equ 0x02014b50          ; an entry in the list
LOCAL_SIG   equ 0x04034b50          ; the header before an entry's bytes

; zlib's z_stream.
Z_NEXT_IN   equ 0
Z_AVAIL_IN  equ 8
Z_NEXT_OUT  equ 24
Z_AVAIL_OUT equ 32
Z_SIZE      equ 112

INFLATE_STEP equ 1 << 20            ; how much is unpacked at a time

section .text

; zip_open(data, length, zip) -> Err. Find the list of entries, by the
; record at the archive's end that says where it is.
proc zip_open
    frame rbx
    mov rbx, rdx
    mov [rbx+Zip.data], rdi
    mov [rbx+Zip.len], rsi
    cmp rsi, 22
    jb .none
    ; The record is 22 bytes and a comment of up to 65535, so it starts
    ; that near the end.
    lea rax, [rsi-22]
    xor ecx, ecx
    cmp rax, 65535
    jbe .scan
    lea rcx, [rax-65535]
.scan:
    cmp dword [rdi+rax], EOCD_SIG
    jne .before
    movzx edx, word [rdi+rax+20]
    lea rdx, [rax+rdx+22]
    cmp rdx, rsi
    jbe .found
.before:
    cmp rax, rcx
    je .none
    dec rax
    jmp .scan
.found:
    cmp dword [rdi+rax+4], 0        ; the part this is, and the part the list is in
    jne .parts
    movzx r8d, word [rdi+rax+10]    ; entries
    mov r9d, [rdi+rax+12]           ; the size of the list
    mov r10d, [rdi+rax+16]          ; where it starts
    cmp r8d, 0xffff
    je .zip64
    cmp r9d, -1
    je .zip64
    cmp r10d, -1
    je .zip64
    ; The list ends where the record starts. If it does not start where the
    ; record says, the archive has other data before it, and every offset
    ; in it is short by that much.
    mov rdx, rax
    sub rdx, r9
    jb .damaged
    mov [rbx+Zip.cdir], rdx
    sub rdx, r10
    jb .damaged
    mov [rbx+Zip.base], rdx
    mov [rbx+Zip.cdend], rax
    mov [rbx+Zip.count], r8
    mov [rbx+Zip.left], r8
    mov r9, [rbx+Zip.cdir]
    mov [rbx+Zip.pos], r9
    ; Walk the list once, so that zip_next finds every entry where the
    ; one before says it is: each says how long it is.
.walk:
    test r8, r8
    jz .walked
    lea rdx, [r9+46]
    cmp rdx, rax
    ja .damaged
    cmp dword [rdi+r9], CDIR_SIG
    jne .damaged
    movzx edx, word [rdi+r9+28]     ; the name
    movzx ecx, word [rdi+r9+30]     ; extra fields
    add rdx, rcx
    movzx ecx, word [rdi+r9+32]     ; a comment
    add rdx, rcx
    lea r9, [r9+rdx+46]
    cmp r9, rax
    ja .damaged
    dec r8
    jmp .walk
.walked:
    xor eax, eax
    done
.none:
    ccall err_make, 0, "invalid Zip archive: Could not find EOCD"
    done
.parts:
    ccall err_make, 0, "unsupported zip archive: it is in several parts"
    done
.zip64:
    ccall err_make, 0, "unsupported zip archive: it is in the zip64 format"
    done
.damaged:
    ccall err_make, 0, "invalid zip archive: its list of entries is damaged"
    done
endproc

; zip_next(zip, entry) -> rax: Err; rdx: 1 if there was another entry, 0
; after the last. Fill in `entry` for the next entry, having checked that
; its bytes are inside the archive and that it is packed in a way zip_read
; can undo. An entry that fails is passed over: the next call gives the
; one after it.
proc zip_next
    frame rbx
    mov rbx, rsi
    xor eax, eax
    xor edx, edx
    cmp qword [rdi+Zip.left], 0
    je .end
    dec qword [rdi+Zip.left]
    mov r8, [rdi+Zip.data]
    mov r9, [rdi+Zip.pos]
    add r9, r8
    movzx eax, word [r9+28]
    mov [rbx+ZipEntry.namelen], rax
    movzx ecx, word [r9+30]
    add rcx, rax
    movzx eax, word [r9+32]
    add rcx, rax
    add rcx, 46
    add [rdi+Zip.pos], rcx
    lea rax, [r9+46]
    mov [rbx+ZipEntry.name], rax
    test byte [r9+8], 1
    jnz .encrypted
    movzx eax, word [r9+10]
    mov [rbx+ZipEntry.method], rax
    test eax, eax
    jz .method_ok
    cmp eax, 8
    jne .method
.method_ok:
    mov eax, [r9+16]
    mov [rbx+ZipEntry.crc], rax
    mov eax, [r9+20]
    mov [rbx+ZipEntry.csize], rax
    mov ecx, [r9+24]
    mov [rbx+ZipEntry.usize], rcx
    mov edx, [r9+42]                ; where its header is
    cmp eax, -1
    je .zip64
    cmp ecx, -1
    je .zip64
    cmp edx, -1
    je .zip64
    ; The header before its bytes has the name and extra fields again,
    ; and they need not be as long as in the list.
    add rdx, [rdi+Zip.base]
    mov rsi, [rdi+Zip.len]
    lea rax, [rdx+30]
    cmp rax, rsi
    ja .damaged
    cmp dword [r8+rdx], LOCAL_SIG
    jne .damaged
    movzx eax, word [r8+rdx+26]
    movzx ecx, word [r8+rdx+28]
    add rax, rcx
    lea rdx, [rdx+rax+30]
    mov rax, rdx
    add rax, [rbx+ZipEntry.csize]
    cmp rax, rsi
    ja .damaged
    add rdx, r8
    mov [rbx+ZipEntry.data], rdx
    xor eax, eax
    mov edx, 1
.end:
    done
.damaged:
    ccall err_make, 0, "invalid zip archive: an entry is not where the archive says"
    mov edx, 1
    done
.encrypted:
    ccall err_make, 0, "unsupported zip archive: an entry is encrypted"
    mov edx, 1
    done
.method:
    ccall err_make, 0, "unsupported zip archive: an entry is packed by method %u", rax
    mov edx, 1
    done
.zip64:
    ccall err_make, 0, "unsupported zip archive: it is in the zip64 format"
    mov edx, 1
    done
endproc

; zip_entry_is_dir(entry) -> 1 if the entry is a folder: its name ends in
; a slash.
public zip_entry_is_dir
zip_entry_is_dir:
    xor eax, eax
    mov rcx, [rdi+ZipEntry.namelen]
    test rcx, rcx
    jz .end
    mov rdx, [rdi+ZipEntry.name]
    movzx edx, byte [rdx+rcx-1]
    cmp dl, '/'
    sete al
    cmp dl, '\'
    sete dl
    or al, dl
.end:
    ret

; zip_read(zip, entry, most, out) -> Err. Append the entry's content to the
; Buf `out`, but at most `most` bytes of it (-1 for all). Content cut short
; by `most` is not checked; all of it has to have the length and the
; checksum the archive gives.
proc zip_read
    lvar .stream, Z_SIZE
    lvar .start
    lvar .want
    frame rbx, r12, r13, r14, r15
    mov rbx, rsi                    ; the entry
    mov r12, rcx                    ; out
    mov r13, [rbx+ZipEntry.usize]
    cmp r13, rdx
    cmovae r13, rdx                 ; how much to unpack
    mov rax, [r12+Buf.len]
    mov [rbp+.start], rax
    cmp qword [rbx+ZipEntry.method], 0
    jne .deflated
    mov rax, [rbx+ZipEntry.csize]
    cmp rax, [rbx+ZipEntry.usize]
    jne .size
    ccall buf_put, r12, [rbx+ZipEntry.data], r13
    jmp .check

.deflated:
    ccall memset, &rbp+.stream, 0, Z_SIZE
    mov rax, [rbx+ZipEntry.data]
    mov [rbp+.stream+Z_NEXT_IN], rax
    mov rax, [rbx+ZipEntry.csize]
    mov [rbp+.stream+Z_AVAIL_IN], eax
    call zlibVersion wrt ..plt
    ccall inflateInit2_, &rbp+.stream, -15, rax, Z_SIZE
    test eax, eax
    jnz .zlib
    xor r14d, r14d                  ; how much is unpacked
.more:
    mov rax, r13
    sub rax, r14
    jz .inflated
    mov ecx, INFLATE_STEP
    cmp rax, rcx
    cmova rax, rcx
    mov [rbp+.want], rax
    ccall buf_reserve, r12, rax
    add rax, [r12+Buf.len]
    mov [rbp+.stream+Z_NEXT_OUT], rax
    mov rax, [rbp+.want]
    mov [rbp+.stream+Z_AVAIL_OUT], eax
    ccall inflate, &rbp+.stream, 0
    mov r15d, eax
    mov rax, [rbp+.want]
    mov ecx, [rbp+.stream+Z_AVAIL_OUT]
    sub rax, rcx
    add [r12+Buf.len], rax
    add r14, rax
    cmp r15d, 1                     ; the end of the deflated stream
    je .inflated
    test r15d, r15d
    jz .more
    ; Bad data, or it ends before the stream does.
    ccall inflateEnd, &rbp+.stream
    ccall buf_cstr, r12
    ccall err_make, 0, "invalid zip archive: an entry's deflated data is damaged"
    done
.inflated:
    ccall inflateEnd, &rbp+.stream
    ccall buf_cstr, r12
    cmp r14, r13
    jne .size

.check:
    cmp r13, [rbx+ZipEntry.usize]
    jne .ok                         ; cut short, as asked
    mov rdi, [r12+Buf.ptr]
    add rdi, [rbp+.start]
    ccall crc32_ieee, rdi, r13
    cmp rax, [rbx+ZipEntry.crc]
    jne .checksum
.ok:
    xor eax, eax
    done
.size:
    ccall err_make, 0, "invalid zip archive: an entry is not as long as the archive says"
    done
.checksum:
    ccall err_make, 0, "invalid zip archive: an entry's checksum is wrong"
    done
.zlib:
    movsxd rax, eax
    ccall err_make, 0, "zlib would not start (%d)", rax
    done
endproc
