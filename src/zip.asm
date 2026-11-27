%define MODULE_ZIP
%include "defs.inc"

cextern inflateInit2_, inflate, inflateEnd, zlibVersion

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

EOCD_SIG    equ 0x06054b50
CDIR_SIG    equ 0x02014b50
LOCAL_SIG   equ 0x04034b50

Z_NEXT_IN   equ 0
Z_AVAIL_IN  equ 8
Z_NEXT_OUT  equ 24
Z_AVAIL_OUT equ 32
Z_SIZE      equ 112

INFLATE_STEP equ 1 << 20

section .text

proc zip_open
    frame rbx
    mov rbx, rdx
    mov [rbx+Zip.data], rdi
    mov [rbx+Zip.len], rsi
    cmp rsi, 22
    jb .none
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
    cmp dword [rdi+rax+4], 0
    jne .parts
    movzx r8d, word [rdi+rax+10]
    mov r9d, [rdi+rax+12]
    mov r10d, [rdi+rax+16]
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
.walk:
    test r8, r8
    jz .walked
    lea rdx, [r9+46]
    cmp rdx, rax
    ja .damaged
    cmp dword [rdi+r9], CDIR_SIG
    jne .damaged
    movzx edx, word [rdi+r9+28]
    movzx ecx, word [rdi+r9+30]
    add rdx, rcx
    movzx ecx, word [rdi+r9+32]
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
    mov edx, [r9+42]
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

proc zip_read
    lvar .stream, Z_SIZE
    lvar .start
    lvar .want
    frame rbx, r12, r13, r14, r15
    mov rbx, rsi
    mov r12, rcx
    mov r13, [rbx+ZipEntry.usize]
    cmp r13, rdx
    cmovae r13, rdx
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
    xor r14d, r14d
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
    cmp r15d, 1
    je .inflated
    test r15d, r15d
    jz .more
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
    jne .ok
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
