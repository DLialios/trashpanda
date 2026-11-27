; crypto.asm - SHA-1, AES-256 decryption, CRC-32 and Steam's Adler-32.
;
; SHA-1 uses the processor's SHA instructions where it has them, and plain
; instructions where it does not. AES needs the processor's AES
; instructions; aes_available says whether it has them.

%define MODULE_CRYPTO
%include "rt.inc"

section .bss
    align 64
crc_table:      resd 8 * 256        ; slicing by 8
aes_ok:         resd 1
sha_ok:         resd 1

section .rodata
    align 16
sha_flip:       dq 0x08090a0b0c0d0e0f, 0x0001020304050607
sha_upper:      dq 0, 0xffffffff00000000
sha_init:       dd 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0

section .text

; crypto_init(): look at what the processor can do, and build the CRC
; table. Call it once, before any thread uses this file.
proc crypto_init
    frame rbx, r12
    mov eax, 1
    cpuid
    mov r12d, ecx
    xor eax, eax
    bt r12d, 25                     ; AES
    setc al
    mov [aes_ok], eax
    ; SHA needs SSSE3 and SSE4.1 as well, for the shuffles around it.
    xor eax, eax
    cpuid
    xor ebx, ebx
    cmp eax, 7
    jb .no_leaf
    mov eax, 7
    xor ecx, ecx
    cpuid
.no_leaf:
    xor eax, eax
    bt ebx, 29                      ; SHA
    setc al
    bt r12d, 9                      ; SSSE3
    setc cl
    and al, cl
    bt r12d, 19                     ; SSE4.1
    setc cl
    and al, cl
    mov [sha_ok], eax

    ; The table for one byte at a time...
    lea rdi, [crc_table]
    xor ecx, ecx
.entry:
    mov eax, ecx
    mov edx, 8
.bit:
    shr eax, 1
    jnc .no_poly
    xor eax, 0xedb88320
.no_poly:
    dec edx
    jnz .bit
    mov [rdi+rcx*4], eax
    inc ecx
    cmp ecx, 256
    jb .entry
    ; ...and from it, those for the seven bytes after.
    xor ecx, ecx
.slice:
    mov eax, [rdi+rcx*4]
    movzx edx, al
    shr eax, 8
    xor eax, [rdi+rdx*4]
    mov [rdi+rcx*4+1024], eax
    inc ecx
    cmp ecx, 7 * 256
    jb .slice
    done
endproc

; aes_available() -> whether this processor can decrypt.
public aes_available
aes_available:
    mov eax, [aes_ok]
    ret

; crypto_use_sha_instructions(on): for tests, to try both ways of SHA-1.
public crypto_use_sha_instructions
crypto_use_sha_instructions:
    mov [sha_ok], edi
    ret

; ---------------------------------------------------------------------------
; SHA-1

; sha1(data, length, digest): write the 20-byte SHA-1 of the data.
proc sha1
    lvar .state, 24
    lvar .last, 128
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    movdqu xmm0, [sha_init]
    movdqu [rbp+.state], xmm0
    mov eax, [sha_init+16]
    mov [rbp+.state+16], eax
    ; Whole blocks straight from the data.
    mov rdx, r12
    shr rdx, 6
    jz .tail
    ccall sha1_blocks_, &rbp+.state, rbx, rdx
.tail:
    ; What is left, the 0x80, zeros, and the length in bits.
    mov r14, r12
    and r14, 63
    mov rsi, r12
    and rsi, -64
    add rsi, rbx
    pxor xmm0, xmm0
    movdqu [rbp+.last], xmm0
    movdqu [rbp+.last+16], xmm0
    movdqu [rbp+.last+32], xmm0
    movdqu [rbp+.last+48], xmm0
    movdqu [rbp+.last+64], xmm0
    movdqu [rbp+.last+80], xmm0
    movdqu [rbp+.last+96], xmm0
    movdqu [rbp+.last+112], xmm0
    ccall memcpy, &rbp+.last, rsi, r14
    mov byte [rbp+.last+r14], 0x80
    mov edx, 1
    cmp r14, 56
    jb .length
    mov edx, 2
.length:
    mov rax, r12
    shl rax, 3
    bswap rax
    mov rcx, rdx
    shl rcx, 6
    mov [rbp+.last+rcx-8], rax
    ccall sha1_blocks_, &rbp+.state, &rbp+.last, rdx
    mov eax, [rbp+.state]
    bswap eax
    mov [r13], eax
    mov eax, [rbp+.state+4]
    bswap eax
    mov [r13+4], eax
    mov eax, [rbp+.state+8]
    bswap eax
    mov [r13+8], eax
    mov eax, [rbp+.state+12]
    bswap eax
    mov [r13+12], eax
    mov eax, [rbp+.state+16]
    bswap eax
    mov [r13+16], eax
    done
endproc

; sha1_blocks_(state, data, blocks)
sha1_blocks_:
    cmp dword [sha_ok], 0
    je sha1_blocks_plain_

; With the SHA instructions, four rounds at a time.
%define ABCD xmm0
%define E0   xmm1
%define E1   xmm2
%define MSG0 xmm3
%define MSG1 xmm4
%define MSG2 xmm5
%define MSG3 xmm6
%define FLIP xmm7

; Rounds 4g to 4g+3, for g from 4 to 16.
%macro sha_quad 1
    %assign %%g %1
    %if %%g % 2 == 0
        %define %%ea E0
        %define %%eb E1
    %else
        %define %%ea E1
        %define %%eb E0
    %endif
    %xdefine %%m0 MSG %+ %eval(%%g % 4)
    %xdefine %%m1 MSG %+ %eval((%%g + 1) % 4)
    %xdefine %%m2 MSG %+ %eval((%%g + 2) % 4)
    %xdefine %%m3 MSG %+ %eval((%%g + 3) % 4)
    sha1nexte %%ea, %%m0
    movdqa %%eb, ABCD
    sha1msg2 %%m1, %%m0
    sha1rnds4 ABCD, %%ea, %%g / 5
    sha1msg1 %%m3, %%m0
    pxor %%m2, %%m0
%endmacro

    sub rsp, 40
    movdqu ABCD, [rdi]
    pinsrd E0, [rdi+16], 3
    pshufd ABCD, ABCD, 0x1b
    pand E0, [sha_upper]
    movdqa FLIP, [sha_flip]
.block:
    movdqu [rsp], E0
    movdqu [rsp+16], ABCD
    ; Rounds 0 to 15 take the message in.
    movdqu MSG0, [rsi]
    pshufb MSG0, FLIP
    paddd E0, MSG0
    movdqa E1, ABCD
    sha1rnds4 ABCD, E0, 0
    movdqu MSG1, [rsi+16]
    pshufb MSG1, FLIP
    sha1nexte E1, MSG1
    movdqa E0, ABCD
    sha1rnds4 ABCD, E1, 0
    sha1msg1 MSG0, MSG1
    movdqu MSG2, [rsi+32]
    pshufb MSG2, FLIP
    sha1nexte E0, MSG2
    movdqa E1, ABCD
    sha1rnds4 ABCD, E0, 0
    sha1msg1 MSG1, MSG2
    pxor MSG0, MSG2
    movdqu MSG3, [rsi+48]
    pshufb MSG3, FLIP
    sha1nexte E1, MSG3
    movdqa E0, ABCD
    sha1msg2 MSG0, MSG3
    sha1rnds4 ABCD, E1, 0
    sha1msg1 MSG2, MSG3
    pxor MSG1, MSG3
    ; Rounds 16 to 67 each make the message for those after.
%assign g 4
%rep 13
    sha_quad g
    %assign g g + 1
%endrep
    ; Rounds 68 to 79 need less and less of it.
    sha1nexte E1, MSG1
    movdqa E0, ABCD
    sha1msg2 MSG2, MSG1
    sha1rnds4 ABCD, E1, 3
    pxor MSG3, MSG1
    sha1nexte E0, MSG2
    movdqa E1, ABCD
    sha1msg2 MSG3, MSG2
    sha1rnds4 ABCD, E0, 3
    sha1nexte E1, MSG3
    movdqa E0, ABCD
    sha1rnds4 ABCD, E1, 3
    movdqu MSG0, [rsp]
    movdqu MSG1, [rsp+16]
    sha1nexte E0, MSG0
    paddd ABCD, MSG1
    add rsi, 64
    dec rdx
    jnz .block
    pshufd ABCD, ABCD, 0x1b
    movdqu [rdi], ABCD
    pextrd [rdi+16], E0, 3
    add rsp, 40
    ret

; Without them: the 80 words of the message, then 80 rounds.
sha1_blocks_plain_:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 320
    mov r15, rdx
.block:
    xor ecx, ecx
.load:
    mov eax, [rsi+rcx*4]
    bswap eax
    mov [rsp+rcx*4], eax
    inc ecx
    cmp ecx, 16
    jb .load
.expand:
    mov eax, [rsp+rcx*4-12]
    xor eax, [rsp+rcx*4-32]
    xor eax, [rsp+rcx*4-56]
    xor eax, [rsp+rcx*4-64]
    rol eax, 1
    mov [rsp+rcx*4], eax
    inc ecx
    cmp ecx, 80
    jb .expand
    mov r8d, [rdi]                  ; a
    mov r9d, [rdi+4]                ; b
    mov r10d, [rdi+8]               ; c
    mov r11d, [rdi+12]              ; d
    mov r12d, [rdi+16]              ; e
    xor ecx, ecx
.round:
    cmp ecx, 20
    jae .f2
    mov eax, r10d                   ; (b & c) | (~b & d)
    xor eax, r11d
    and eax, r9d
    xor eax, r11d
    mov ebx, 0x5a827999
    jmp .mix
.f2:
    cmp ecx, 40
    jae .f3
    mov eax, r9d                    ; b ^ c ^ d
    xor eax, r10d
    xor eax, r11d
    mov ebx, 0x6ed9eba1
    jmp .mix
.f3:
    cmp ecx, 60
    jae .f4
    mov eax, r9d                    ; (b & c) | (b & d) | (c & d)
    or eax, r10d
    and eax, r11d
    mov r13d, r9d
    and r13d, r10d
    or eax, r13d
    mov ebx, 0x8f1bbcdc
    jmp .mix
.f4:
    mov eax, r9d
    xor eax, r10d
    xor eax, r11d
    mov ebx, 0xca62c1d6
.mix:
    add eax, ebx
    add eax, r12d
    add eax, [rsp+rcx*4]
    mov r13d, r8d
    rol r13d, 5
    add eax, r13d
    mov r12d, r11d
    mov r11d, r10d
    mov r10d, r9d
    rol r10d, 30
    mov r9d, r8d
    mov r8d, eax
    inc ecx
    cmp ecx, 80
    jb .round
    add [rdi], r8d
    add [rdi+4], r9d
    add [rdi+8], r10d
    add [rdi+12], r11d
    add [rdi+16], r12d
    add rsi, 64
    dec r15
    jnz .block
    add rsp, 320
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------------
; AES-256

AES_CTX equ 240                     ; 15 round keys, in the order decryption uses them

; aes256_decrypt_init(context, key): make the round keys for decrypting
; with a 32-byte key. The context is AES_CTX bytes.
public aes256_decrypt_init
aes256_decrypt_init:
    sub rsp, 248
    ; The keys for encrypting, at rsp.
    movdqu xmm1, [rsi]
    movdqu xmm3, [rsi+16]
    movdqu [rsp], xmm1
    movdqu [rsp+16], xmm3
%assign round 2
%assign rcon 1
%rep 7
    aeskeygenassist xmm2, xmm3, rcon
    pshufd xmm2, xmm2, 0xff
    movdqa xmm4, xmm1
    pslldq xmm4, 4
    pxor xmm1, xmm4
    pslldq xmm4, 4
    pxor xmm1, xmm4
    pslldq xmm4, 4
    pxor xmm1, xmm4
    pxor xmm1, xmm2
    movdqu [rsp+round*16], xmm1
    %if round < 14
        aeskeygenassist xmm2, xmm1, 0
        pshufd xmm2, xmm2, 0xaa
        movdqa xmm4, xmm3
        pslldq xmm4, 4
        pxor xmm3, xmm4
        pslldq xmm4, 4
        pxor xmm3, xmm4
        pslldq xmm4, 4
        pxor xmm3, xmm4
        pxor xmm3, xmm2
        movdqu [rsp+round*16+16], xmm3
    %endif
    %assign round round + 2
    %assign rcon rcon * 2
%endrep
    ; Decrypting uses them last to first, the middle ones transformed.
    movdqu xmm0, [rsp+14*16]
    movdqu [rdi], xmm0
%assign round 1
%rep 13
    movdqu xmm0, [rsp+(14-round)*16]
    aesimc xmm0, xmm0
    movdqu [rdi+round*16], xmm0
    %assign round round + 1
%endrep
    movdqu xmm0, [rsp]
    movdqu [rdi+14*16], xmm0
    ; Leave no key on the stack.
    pxor xmm0, xmm0
%assign round 0
%rep 15
    movdqu [rsp+round*16], xmm0
    %assign round round + 1
%endrep
    add rsp, 248
    ret

; aes256_decrypt_block(context, block): decrypt 16 bytes in place.
public aes256_decrypt_block
aes256_decrypt_block:
    movdqu xmm8, [rdi]
    movdqu xmm0, [rsi]
    pxor xmm0, xmm8
%assign round 1
%rep 13
    movdqu xmm8, [rdi+round*16]
    aesdec xmm0, xmm8
    %assign round round + 1
%endrep
    movdqu xmm8, [rdi+14*16]
    aesdeclast xmm0, xmm8
    movdqu [rsi], xmm0
    ret

; aes256_cbc_decrypt(context, iv, source, destination, length): decrypt
; whole 16-byte blocks in CBC mode. Source and destination may be the same.
; Four blocks go through the rounds together where there are four.
public aes256_cbc_decrypt
aes256_cbc_decrypt:
    movdqu xmm15, [rsi]             ; the block before, encrypted
    ; The round keys, in registers.
    movdqu xmm8, [rdi]
    movdqu xmm9, [rdi+14*16]
.four:
    cmp r8, 64
    jb .one
    movdqu xmm0, [rdx]
    movdqu xmm1, [rdx+16]
    movdqu xmm2, [rdx+32]
    movdqu xmm3, [rdx+48]
    movdqa xmm4, xmm0
    movdqa xmm5, xmm1
    movdqa xmm6, xmm2
    movdqa xmm7, xmm3
    pxor xmm0, xmm8
    pxor xmm1, xmm8
    pxor xmm2, xmm8
    pxor xmm3, xmm8
%assign round 1
%rep 13
    movdqu xmm10, [rdi+round*16]
    aesdec xmm0, xmm10
    aesdec xmm1, xmm10
    aesdec xmm2, xmm10
    aesdec xmm3, xmm10
    %assign round round + 1
%endrep
    aesdeclast xmm0, xmm9
    aesdeclast xmm1, xmm9
    aesdeclast xmm2, xmm9
    aesdeclast xmm3, xmm9
    pxor xmm0, xmm15
    pxor xmm1, xmm4
    pxor xmm2, xmm5
    pxor xmm3, xmm6
    movdqa xmm15, xmm7
    movdqu [rcx], xmm0
    movdqu [rcx+16], xmm1
    movdqu [rcx+32], xmm2
    movdqu [rcx+48], xmm3
    add rdx, 64
    add rcx, 64
    sub r8, 64
    jmp .four
.one:
    cmp r8, 16
    jb .end
    movdqu xmm0, [rdx]
    movdqa xmm4, xmm0
    pxor xmm0, xmm8
%assign round 1
%rep 13
    movdqu xmm10, [rdi+round*16]
    aesdec xmm0, xmm10
    %assign round round + 1
%endrep
    aesdeclast xmm0, xmm9
    pxor xmm0, xmm15
    movdqa xmm15, xmm4
    movdqu [rcx], xmm0
    add rdx, 16
    add rcx, 16
    sub r8, 16
    jmp .one
.end:
    ret

; ---------------------------------------------------------------------------
; Checksums

; crc32_ieee(data, length) -> the CRC-32 that zip and Steam's containers use.
public crc32_ieee
crc32_ieee:
    push rbx
    lea r8, [crc_table]
    mov eax, 0xffffffff
.eight:
    cmp rsi, 8
    jb .bytes
    mov rdx, [rdi]
    xor rdx, rax                    ; the CRC goes into the first four bytes
    movzx ecx, dl
    mov eax, [r8+rcx*4+7*1024]
    movzx ecx, dh
    xor eax, [r8+rcx*4+6*1024]
    shr rdx, 16
    movzx ecx, dl
    xor eax, [r8+rcx*4+5*1024]
    movzx ecx, dh
    xor eax, [r8+rcx*4+4*1024]
    shr rdx, 16
    movzx ecx, dl
    xor eax, [r8+rcx*4+3*1024]
    movzx ecx, dh
    xor eax, [r8+rcx*4+2*1024]
    shr rdx, 16
    movzx ecx, dl
    xor eax, [r8+rcx*4+1*1024]
    movzx ecx, dh
    xor eax, [r8+rcx*4]
    add rdi, 8
    sub rsi, 8
    jmp .eight
.bytes:
    test rsi, rsi
    jz .end
    movzx ecx, byte [rdi]
    xor cl, al
    shr eax, 8
    xor eax, [r8+rcx*4]
    inc rdi
    dec rsi
    jmp .bytes
.end:
    not eax
    pop rbx
    ret

ADLER_MOD   equ 65521
ADLER_BLOCK equ 5552                ; the most bytes whose sums cannot overflow

; adler0(data, length) -> the checksum a manifest gives for each chunk:
; Adler-32, but starting from 0 rather than 1.
public adler0
adler0:
    xor eax, eax                    ; a
    xor ecx, ecx                    ; b
    mov r9d, ADLER_MOD
.block:
    test rsi, rsi
    jz .end
    mov r8d, ADLER_BLOCK
    cmp rsi, r8
    cmovb r8, rsi
    sub rsi, r8
.byte:
    movzx edx, byte [rdi]
    add eax, edx
    add ecx, eax
    inc rdi
    dec r8
    jnz .byte
    xor edx, edx
    div r9d
    mov r10d, edx
    mov eax, ecx
    xor edx, edx
    div r9d
    mov ecx, edx
    mov eax, r10d
    jmp .block
.end:
    shl ecx, 16
    or eax, ecx
    ret
