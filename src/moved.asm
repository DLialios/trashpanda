; moved.asm - content an update moved. A new version of a file often holds
; much of the old one's content at other offsets, or in another file, and
; Steam's own client copies such chunks instead of downloading them. This
; finds them in what an older version left on disk, and plans the copying.

%define MODULE_MOVED
%include "defs.inc"

; The chunks looked for are MOVED_WINDOW bytes: Steam cuts files into chunks
; of 1 MiB; only the last chunk of a file, or one beside a change, is
; smaller, and those few are downloaded.
ADLER_MOD   equ 65521
; What a byte leaving the window takes off the upper sum, for each 1 in it.
; Small enough that 255 of it is still below the modulus.
ADLER_OUT   equ MOVED_WINDOW % ADLER_MOD
%if 255 * ADLER_OUT >= ADLER_MOD
    %error the window is a size the rolling checksum was not written for
%endif
SLOT_MUL    equ 0x9E3779B1

; What the threads of one search share.
struc Search
    .paths:      resq 1
    .wanted:     resq 1
    .nwanted:    resq 1
    .stop:       resq 1             ; -> a dword; nonzero ends the search
    .places:     resq 1
    .table:      resq 1             ; a bit for each checksum wanted
    .shift:      resq 1             ; what turns a hashed checksum into its bit
    .sums:       resq 1             ; checksum -> the first chunk with it: {sum dd, index + 1 dd}
    .sums_shift: resq 1
    .sums_mask:  resq 1
    .chain:      resq 1             ; for each chunk, the next with the same checksum, plus 1
    .found:      resq 1             ; a byte for each chunk, set once it is found
    .left:       resq 1             ; how many are not found yet
    .segments:   resq 1             ; {file, start, end}, 24 bytes each
    .nsegments:  resq 1
    .next:       resq 1             ; the next segment nobody has taken
endstruc

section .data
    align 8
; How much of a file a thread reads and looks through at a time.
global moved_segment:data hidden
moved_segment:  dq 16 << 20

section .text

; Move the checksum one byte along: `out` leaves the window, `new` enters.
; a is in %1 and b in %2, both below the modulus before and after; eax holds
; out and edx new, and esi is used up.
;
; The lower sum changes by less than 256, so it rarely leaves its range, and
; the two jumps that catch it when it does, to the labels %3 (under) and %4
; (over), are almost never taken: the processor guesses them right, and the
; sum is ready one addition after the one before. `adler_fix` is where they
; go, and it comes back to the label %5. The upper sum changes by any
; amount, so it is put right without a jump.
%macro adler_roll 5
    sub edx, eax
    add %1, edx                     ; a + new - out: within 255 of its range
    js %3
    cmp %1, ADLER_MOD
    jae %4
%5:
    imul eax, eax, ADLER_OUT
    mov edx, %1
    sub edx, eax                    ; a - out * (window mod modulus): above minus one modulus
    lea esi, [rdx+ADLER_MOD]
    cmovs edx, esi
    add %2, edx                     ; b + that: below two moduli
    lea esi, [%2-ADLER_MOD]
    cmp %2, ADLER_MOD
    cmovae %2, esi
%endmacro

; adler_fix a, under, over, back: where adler_roll jumps to put a right.
%macro adler_fix 4
%2:
    add %1, ADLER_MOD
    jmp %4
%3:
    sub %1, ADLER_MOD
    jmp %4
%endmacro

; moved_roll(sum, out, new) -> the checksum of a window one byte further
; along than the one `sum` is of. The search does this in its own loop; this
; is the same step on its own, for tests.
public moved_roll
moved_roll:
    mov r8d, edi
    and r8d, 0xffff
    mov r9d, edi
    shr r9d, 16
    mov eax, esi
    adler_roll r8d, r9d, .under, .over, .rolled
    mov eax, r9d
    shl eax, 16
    or eax, r8d
    ret
    adler_fix r8d, .under, .over, .rolled

; moved_search(paths, regions, nregions, wanted, nwanted, threads, &stop, places):
; look through `regions` of the files `paths` for the chunks in `wanted`,
; each given by its SHA-1 and checksum and MOVED_WINDOW bytes long, at every
; offset. Fills in `places`, one for each chunk wanted: the file and offset
; where it was found, or -1. Setting the dword at `stop` ends it early.
proc moved_search
    lvar .ctx, Search_size
    lvar .segments, Buf_size
    lvar .threads
    lvar .regions
    lvar .nregions
    lvar .file
    frame rbx, r12, r13, r14, r15
    lea rbx, [rbp+.ctx]
    mov [rbx+Search.paths], rdi
    mov [rbp+.regions], rsi
    mov [rbp+.nregions], rdx
    mov [rbx+Search.wanted], rcx
    mov [rbx+Search.nwanted], r8
    mov [rbp+.threads], r9
    mov rax, [rbp+16]
    mov [rbx+Search.stop], rax
    mov rax, [rbp+24]
    mov [rbx+Search.places], rax
    mov r12, r8
    xor ecx, ecx
.blank:
    cmp rcx, r12
    jae .blanked
    mov rdx, rcx
    shl rdx, 4
    mov qword [rax+rdx+Place.file], -1
    mov qword [rax+rdx+Place.offset], 0
    inc rcx
    jmp .blank
.blanked:
    test r12, r12
    jz .return

    ; Almost every offset is ruled out by one bit of a table small enough to
    ; stay in the processor's cache, without a look at the chunks: 32 bits
    ; for each chunk wanted, to a power of two, and at least 1024.
    mov rax, r12
    shl rax, 5
    mov ecx, 10
    cmp rax, 1024
    jbe .bits
    dec rax
    bsr rcx, rax
    inc ecx
    cmp ecx, 32
    jbe .bits
    mov ecx, 32
.bits:
    mov eax, 32
    sub eax, ecx
    mov [rbx+Search.shift], rax
    sub ecx, 6
    mov edi, 1
    shl rdi, cl
    ccall calloc, rdi, 8
    test rax, rax
    jz oom
    mov [rbx+Search.table], rax
    ; The chunks by checksum: a table with four slots or more for each, so
    ; that a checksum nobody wants mostly finds an empty slot at once.
    lea rax, [r12*4]
    mov ecx, 4
    cmp rax, 16
    jbe .slots
    dec rax
    bsr rcx, rax
    inc ecx
.slots:
    mov eax, 32
    sub eax, ecx
    mov [rbx+Search.sums_shift], rax
    mov edi, 1
    shl rdi, cl
    lea rax, [rdi-1]
    mov [rbx+Search.sums_mask], rax
    ccall calloc, rdi, 8
    test rax, rax
    jz oom
    mov [rbx+Search.sums], rax
    ccall calloc, r12, 4
    test rax, rax
    jz oom
    mov [rbx+Search.chain], rax
    ccall calloc, r12, 1
    test rax, rax
    jz oom
    mov [rbx+Search.found], rax
    mov [rbx+Search.left], r12
    ; Last to first, so that chunks with one checksum are chained in order.
    mov r13, r12
.fill:
    test r13, r13
    jz .filled
    dec r13
    imul rax, r13, Wanted_size
    add rax, [rbx+Search.wanted]
    mov r8d, [rax+Wanted.sum]
    imul r9d, r8d, SLOT_MUL
    mov eax, r9d
    mov ecx, [rbx+Search.shift]
    shr eax, cl
    mov rdx, [rbx+Search.table]
    bts qword [rdx], rax
    mov eax, r9d
    mov ecx, [rbx+Search.sums_shift]
    shr eax, cl
    mov rdx, [rbx+Search.sums]
.fill_probe:
    mov ecx, [rdx+rax*8+4]
    test ecx, ecx
    jz .fill_new
    cmp [rdx+rax*8], r8d
    je .fill_chain
    inc rax
    and rax, [rbx+Search.sums_mask]
    jmp .fill_probe
.fill_new:
    mov [rdx+rax*8], r8d
.fill_chain:
    mov rsi, [rbx+Search.chain]
    mov [rsi+r13*4], ecx
    lea ecx, [r13+1]
    mov [rdx+rax*8+4], ecx
    jmp .fill
.filled:

    ; Each segment covers the chunks starting in its first moved_segment bytes.
    xor eax, eax
    mov [rbp+.segments+Buf.ptr], rax
    mov [rbp+.segments+Buf.len], rax
    mov [rbp+.segments+Buf.cap], rax
    xor r13d, r13d
.region:
    cmp r13, [rbp+.nregions]
    jae .regions_done
    imul rax, r13, Region_size
    add rax, [rbp+.regions]
    inc r13
    mov r14, [rax+Region.start]
    mov r15, [rax+Region.end]
    mov rax, [rax+Region.file]
    mov [rbp+.file], rax
.segment:
    lea rax, [r14+MOVED_WINDOW]
    cmp rax, r15
    ja .region
    ccall buf_push8, &rbp+.segments, [rbp+.file]
    ccall buf_push8, &rbp+.segments, r14
    mov rax, r14
    add rax, [moved_segment]
    add rax, MOVED_WINDOW - 1
    cmp rax, r15
    cmova rax, r15
    ccall buf_push8, &rbp+.segments, rax
    add r14, [moved_segment]
    jmp .segment
.regions_done:
    mov rax, [rbp+.segments+Buf.ptr]
    mov [rbx+Search.segments], rax
    mov rax, [rbp+.segments+Buf.len]
    xor edx, edx
    mov ecx, 24
    div rcx
    mov [rbx+Search.nsegments], rax
    mov qword [rbx+Search.next], 0
    test rax, rax
    jz .searched
    ; A thread with no segment to take would only start and end.
    mov rdi, [rbp+.threads]
    cmp rdi, rax
    cmova rdi, rax
    mov eax, 1
    test rdi, rdi
    cmovz rdi, rax
    ccall threads_run, rdi, &search_worker_, rbx
.searched:
    ccall buf_free, &rbp+.segments
    ccall free, [rbx+Search.table]
    ccall free, [rbx+Search.sums]
    ccall free, [rbx+Search.chain]
    ccall free, [rbx+Search.found]
.return:
    done
endproc

; One thread of a search: take segments until none are left, the search is
; stopped, or everything is found.
;   rbx  the Search             r12  the window's first byte
;   r13  where the last window of the segment starts
;   r14d, r15d  the two halves of the window's checksum
proc search_worker_
    lvar .data
    lvar .cap
    lvar .file
    lvar .start
    lvar .len
    lvar .head
    lvar .digest, 24
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.data], rax
    mov [rbp+.cap], rax
.next_segment:
    mov rax, [rbx+Search.stop]
    cmp dword [rax], 0
    jne .end
    cmp qword [rbx+Search.left], 0
    jle .end
    mov eax, 1
    lock xadd [rbx+Search.next], rax
    cmp rax, [rbx+Search.nsegments]
    jae .end
    lea rax, [rax+rax*2]
    shl rax, 3
    add rax, [rbx+Search.segments]
    mov rcx, [rax]
    mov [rbp+.file], rcx
    mov rcx, [rax+8]
    mov [rbp+.start], rcx
    mov rdx, [rax+16]
    sub rdx, rcx
    mov [rbp+.len], rdx
    cmp rdx, [rbp+.cap]
    jbe .read
    ccall free, [rbp+.data]
    ccall malloc, [rbp+.len]
    test rax, rax
    jz oom
    mov [rbp+.data], rax
    mov rax, [rbp+.len]
    mov [rbp+.cap], rax
.read:
    mov rax, [rbx+Search.paths]
    mov rcx, [rbp+.file]
    vcall open, [rax+rcx*8], O_RDONLY | O_CLOEXEC
    test eax, eax
    js .open_failed
    mov r12d, eax
    ccall pread_exact, r12, [rbp+.data], [rbp+.len], [rbp+.start]
    mov r13d, eax
    ccall close, r12
    test r13d, r13d
    jz .scan
    ccall err_rw, r13
    jmp .unreadable
.open_failed:
    call err_errno
.unreadable:
    mov r12, rax
    mov rax, [rbx+Search.paths]
    mov rcx, [rbp+.file]
    mov rax, [rax+rcx*8]
    ccall log_fmt, "search: could not read %q at %u: %s", rax, [rbp+.start], [r12+Err.msg]
    ccall err_free, r12
    jmp .next_segment

.scan:
    mov r12, [rbp+.data]
    mov r13, r12
    add r13, [rbp+.len]
    sub r13, MOVED_WINDOW
.window:
    cmp r12, r13
    ja .next_segment
    ccall adler0, r12, MOVED_WINDOW
    mov r14d, eax
    and r14d, 0xffff
    mov r15d, eax
    shr r15d, 16
    mov r10, [rbx+Search.table]
    mov ecx, [rbx+Search.shift]
    jmp .roll
    align 64
.advance:
    cmp r12, r13
    jae .next_segment
    movzx eax, byte [r12]
    movzx edx, byte [r12+MOVED_WINDOW]
    inc r12
    adler_roll r14d, r15d, .a_under, .a_over, .a_done
.roll:
    mov r8d, r15d
    shl r8d, 16
    or r8d, r14d                    ; the checksum of the window at r12
    imul r9d, r8d, SLOT_MUL
    shr r9d, cl
    mov edx, r9d
    shr edx, 6
    mov rdx, [r10+rdx*8]
    bt rdx, r9
    jnc .advance

    ; The bit says maybe. Is a chunk with this checksum wanted and not found yet?
    mov rdi, [rbx+Search.sums]
    imul eax, r8d, SLOT_MUL
    mov r11d, ecx
    mov ecx, [rbx+Search.sums_shift]
    shr eax, cl
    mov ecx, r11d
.probe:
    mov esi, [rdi+rax*8+4]
    test esi, esi
    jz .advance
    cmp [rdi+rax*8], r8d
    je .same
    inc eax
    and eax, [rbx+Search.sums_mask]
    jmp .probe
    adler_fix r14d, .a_under, .a_over, .a_done
.same:
    mov [rbp+.head], rsi
    mov rdi, [rbx+Search.found]
    mov rdx, [rbx+Search.chain]
.any:
    cmp byte [rdi+rsi-1], 0
    je .candidate
    mov esi, [rdx+rsi*4-4]
    test esi, esi
    jnz .any
    jmp .advance
; The checksum says maybe; only the SHA-1 says yes.
.candidate:
    ccall sha1, r12, MOVED_WINDOW, &rbp+.digest
    mov rsi, [rbp+.head]
    mov rdi, [rbx+Search.wanted]
    mov rdx, [rbx+Search.chain]
    movdqu xmm1, [rbp+.digest]
.match:
    lea rax, [rsi-1]
    imul rax, rax, Wanted_size
    movdqu xmm0, [rdi+rax+Wanted.sha]
    pcmpeqb xmm0, xmm1
    pmovmskb ecx, xmm0
    cmp ecx, 0xffff
    jne .differs
    mov ecx, [rdi+rax+Wanted.sha+16]
    cmp ecx, [rbp+.digest+16]
    je .hit
.differs:
    mov esi, [rdx+rsi*4-4]
    test esi, esi
    jnz .match
    mov r10, [rbx+Search.table]
    mov ecx, [rbx+Search.shift]
    jmp .advance
.hit:
    dec rsi
    mov rdi, [rbx+Search.found]
    mov al, 1
    xchg [rdi+rsi], al
    test al, al
    jnz .skip
    shl rsi, 4
    add rsi, [rbx+Search.places]
    mov rax, [rbp+.file]
    mov [rsi+Place.file], rax
    mov rax, r12
    sub rax, [rbp+.data]
    add rax, [rbp+.start]
    mov [rsi+Place.offset], rax
    lock dec qword [rbx+Search.left]
.skip:
    ; An old file's chunks do not overlap: the next starts after this one.
    add r12, MOVED_WINDOW
    jmp .window
.end:
    ccall free, [rbp+.data]
    done
endproc

; ---------------------------------------------------------------------------
; The order to copy in

; What becomes of a move while the order is worked out.
UNREAD      equ 0
HELD        equ 1
FINISHED    equ 2
GIVEN_UP    equ 3

; What is read from a file, to find what a write there overwrites.
struc Source
    .file:      resq 1
    .start:     resq 1
    .end:       resq 1
    .index:     resq 1
endstruc

; moved_schedule(moves, nmoves, budget, steps): put `moves` in an order in
; which none overwrites what a later one still has to read, since they copy
; within the same files, and append the steps to the Buf `steps`. Where
; moves wait on each other in a ring (two chunks swapping places), one is
; held in memory, up to `budget` bytes in all; past that it is left out, to
; be downloaded.
proc moved_schedule
    lvar .steps
    lvar .budget
    lvar .src                       ; every move's Source, by file, start, end, index
    lvar .longest
    lvar .arrays                    ; the memory of the arrays below
    lvar .waits, Buf_size           ; for each move in turn, the moves that must be read before it is written
    lvar .woff                      ; where each move's are in .waits
    lvar .wlen                      ; and how many
    lvar .waiting                   ; how many of them are not read yet
    lvar .boff                      ; where each move's are in .blocks
    lvar .blocks                    ; for each move in turn, the moves waiting for it
    lvar .state
    lvar .ready                     ; a queue of the moves that wait for nothing
    lvar .rhead
    lvar .rtail
    lvar .visited
    lvar .round
    lvar .cursor
    lvar .held
    lvar .left
    lvar .file
    lvar .offset
    lvar .end
    lvar .j
    lvar .base
    lvar .count
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov [rbp+.budget], rdx
    mov [rbp+.steps], rcx
    test r13, r13
    jz .return
    xor eax, eax
    mov [rbp+.waits+Buf.ptr], rax
    mov [rbp+.waits+Buf.len], rax
    mov [rbp+.waits+Buf.cap], rax
    ccall calloc, r13, Source_size
    test rax, rax
    jz oom
    mov [rbp+.src], rax
    lea rdi, [r13+1]
    ccall calloc, rdi, 7 * 8
    test rax, rax
    jz oom
    mov [rbp+.arrays], rax
    lea rcx, [r13*8+8]
    mov [rbp+.woff], rax
    add rax, rcx
    mov [rbp+.wlen], rax
    add rax, rcx
    mov [rbp+.waiting], rax
    add rax, rcx
    mov [rbp+.boff], rax
    add rax, rcx
    mov [rbp+.ready], rax
    add rax, rcx
    mov [rbp+.visited], rax
    add rax, rcx
    mov [rbp+.state], rax

    ; What is read from each file, in order of where.
    xor ecx, ecx
    mov rdi, [rbp+.src]
    mov rsi, r12
    xor r8d, r8d
.source:
    mov rax, [rsi+Move.from_file]
    mov [rdi+Source.file], rax
    mov rax, [rsi+Move.from_off]
    mov [rdi+Source.start], rax
    mov rdx, [rsi+Move.size]
    add rax, rdx
    mov [rdi+Source.end], rax
    mov [rdi+Source.index], rcx
    cmp rdx, r8
    cmova r8, rdx
    add rdi, Source_size
    add rsi, Move_size
    inc rcx
    cmp rcx, r13
    jb .source
    mov [rbp+.longest], r8
    ccall qsort, [rbp+.src], r13, Source_size, &.compare

    ; For each move, the moves whose source one of its writes runs over.
    xor r14d, r14d
.wait_move:
    cmp r14, r13
    jae .waits_done
    imul rbx, r14, Move_size
    add rbx, r12
    mov rax, [rbp+.waits+Buf.len]
    shr rax, 3
    mov rcx, [rbp+.woff]
    mov [rcx+r14*8], rax
    xor r15d, r15d
.wait_to:
    cmp r15, [rbx+Move.nto]
    jae .wait_sort
    mov rax, r15
    shl rax, 4
    add rax, [rbx+Move.to]
    inc r15
    mov r9, [rax+MoveTo.file]
    mov [rbp+.file], r9
    mov r10, [rax+MoveTo.offset]
    mov [rbp+.offset], r10
    mov rdx, r10
    add rdx, [rbx+Move.size]
    mov [rbp+.end], rdx
    ; No source that starts a longest move or more before the write can
    ; reach it; the first that might is found by halving.
    xor esi, esi
    mov rdi, r13
    mov r8, [rbp+.src]
    mov r11, [rbp+.longest]
.halve:
    cmp rsi, rdi
    jae .halved
    lea rax, [rsi+rdi]
    shr rax, 1
    mov rdx, rax
    shl rdx, 5
    cmp [r8+rdx+Source.file], r9
    jb .go_right
    ja .go_left
    mov rcx, [r8+rdx+Source.start]
    add rcx, r11
    cmp rcx, r10
    jbe .go_right
.go_left:
    mov rdi, rax
    jmp .halve
.go_right:
    lea rsi, [rax+1]
    jmp .halve
.halved:
    mov [rbp+.j], rsi
.over:
    mov rsi, [rbp+.j]
    cmp rsi, r13
    jae .wait_to
    shl rsi, 5
    add rsi, [rbp+.src]
    mov rax, [rbp+.file]
    cmp [rsi+Source.file], rax
    jne .wait_to
    mov rax, [rsi+Source.start]
    cmp rax, [rbp+.end]
    jae .wait_to
    inc qword [rbp+.j]
    mov rax, [rbp+.offset]
    cmp [rsi+Source.end], rax
    jbe .over
    mov rax, [rsi+Source.index]
    cmp rax, r14
    je .over
    ccall buf_push8, &rbp+.waits, rax
    jmp .over
.wait_sort:
    ; In order, and each only once.
    mov rcx, [rbp+.woff]
    mov rax, [rcx+r14*8]
    mov rsi, [rbp+.waits+Buf.len]
    shr rsi, 3
    sub rsi, rax
    jz .wait_store
    mov rdi, [rbp+.waits+Buf.ptr]
    lea rdi, [rdi+rax*8]
    mov [rbp+.base], rdi
    mov [rbp+.count], rsi
    call sort_u64
    mov rdi, [rbp+.base]
    mov rcx, [rbp+.count]
    mov esi, 1
    mov edx, 1
.dedup:
    cmp rdx, rcx
    jae .deduped
    mov rax, [rdi+rdx*8]
    inc rdx
    cmp rax, [rdi+rsi*8-8]
    je .dedup
    mov [rdi+rsi*8], rax
    inc rsi
    jmp .dedup
.deduped:
.wait_store:
    mov rax, [rbp+.wlen]
    mov [rax+r14*8], rsi
    mov rax, [rbp+.waiting]
    mov [rax+r14*8], rsi
    mov rcx, [rbp+.woff]
    add rsi, [rcx+r14*8]
    shl rsi, 3
    mov [rbp+.waits+Buf.len], rsi
    inc r14
    jmp .wait_move
.waits_done:

    ; The other way round: for each move, the moves that wait for it, in
    ; the order they were found. First how many each has, then where each
    ; one's start, then the moves themselves.
    mov r8, [rbp+.waits+Buf.ptr]
    mov r9, [rbp+.waits+Buf.len]
    shr r9, 3
    mov r10, [rbp+.boff]
    xor ecx, ecx
.block_count:
    cmp rcx, r9
    jae .block_counted
    mov rax, [r8+rcx*8]
    inc qword [r10+rax*8+8]
    inc rcx
    jmp .block_count
.block_counted:
    mov ecx, 1
.block_sum:
    cmp rcx, r13
    ja .block_summed
    mov rax, [r10+rcx*8-8]
    add [r10+rcx*8], rax
    inc rcx
    jmp .block_sum
.block_summed:
    lea rdi, [r9*8+8]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov [rbp+.blocks], rax
    mov r11, rax
    mov r8, [rbp+.waits+Buf.ptr]
    mov r10, [rbp+.boff]
    mov r9, [rbp+.ready]            ; for now: where each move's next goes
    xor ecx, ecx
.block_start:
    cmp rcx, r13
    jae .block_fill
    mov rax, [r10+rcx*8]
    mov [r9+rcx*8], rax
    inc rcx
    jmp .block_start
.block_fill:
    mov rsi, [rbp+.wlen]
    xor ecx, ecx                    ; the move
    xor edx, edx                    ; where in .waits
.block_move:
    cmp rcx, r13
    jae .blocks_done
    mov rdi, [rsi+rcx*8]
.block_wait:
    test rdi, rdi
    jz .block_next
    mov rax, [r8+rdx*8]
    inc rdx
    dec rdi
    mov rbx, [r9+rax*8]
    mov [r11+rbx*8], rcx
    inc qword [r9+rax*8]
    jmp .block_wait
.block_next:
    inc rcx
    jmp .block_move
.blocks_done:

    ; The moves that wait for nothing can go at once.
    mov r14, [rbp+.state]
    mov r15, [rbp+.waiting]
    mov r9, [rbp+.ready]
    xor ecx, ecx
    xor edx, edx
.ready_first:
    cmp rcx, r13
    jae .ready_filled
    cmp qword [r15+rcx*8], 0
    jne .ready_skip
    mov [r9+rdx*8], rcx
    inc rdx
.ready_skip:
    inc rcx
    jmp .ready_first
.ready_filled:
    mov [rbp+.rtail], rdx
    xor eax, eax
    mov [rbp+.rhead], rax
    mov [rbp+.held], rax
    mov [rbp+.round], rax
    mov [rbp+.cursor], rax
    mov [rbp+.left], r13

.loop:
    mov rax, [rbp+.rhead]
    cmp rax, [rbp+.rtail]
    jae .none_ready
    mov rcx, [rbp+.ready]
    mov rbx, [rcx+rax*8]
    inc qword [rbp+.rhead]
    lea rsi, [rbx+rbx]
    ccall buf_push8, [rbp+.steps], rsi
    dec qword [rbp+.left]
    cmp byte [r14+rbx], HELD
    mov byte [r14+rbx], FINISHED
    jne .unblock                    ; its content has just been read
    imul rax, rbx, Move_size
    mov rax, [r12+rax+Move.size]
    sub [rbp+.held], rax
    jmp .loop
.none_ready:
    cmp qword [rbp+.left], 0
    je .finish
    ; Every move left waits on another, so some wait in a ring. Walk from
    ; one to a move it waits on until a move comes round again: that one is
    ; on a ring, and reading it now lets the others go.
    mov rcx, [rbp+.cursor]
.cursor_next:
    cmp rcx, r13
    jae .finish
    cmp byte [r14+rcx], UNREAD
    je .cursor_found
    inc rcx
    jmp .cursor_next
.cursor_found:
    mov [rbp+.cursor], rcx
    inc qword [rbp+.round]
    mov rdx, [rbp+.round]
    mov rbx, rcx
    mov r8, [rbp+.visited]
.walk:
    cmp [r8+rbx*8], rdx
    je .on_ring
    mov [r8+rbx*8], rdx
    mov rax, [rbp+.woff]
    mov rsi, [rax+rbx*8]
    mov rax, [rbp+.wlen]
    mov rcx, [rax+rbx*8]
    mov rdi, [rbp+.waits+Buf.ptr]
    lea rdi, [rdi+rsi*8]
.walk_find:
    test rcx, rcx
    jz .finish                      ; cannot be: it waits on a move not read
    mov rax, [rdi]
    add rdi, 8
    dec rcx
    cmp byte [r14+rax], UNREAD
    jne .walk_find
    mov rbx, rax
    jmp .walk
.on_ring:
    imul rax, rbx, Move_size
    mov rax, [r12+rax+Move.size]
    add rax, [rbp+.held]
    cmp rax, [rbp+.budget]
    ja .give_up
    mov [rbp+.held], rax
    mov byte [r14+rbx], HELD
    lea rsi, [rbx+rbx+STEP_HOLD]
    ccall buf_push8, [rbp+.steps], rsi
    jmp .unblock
.give_up:
    mov byte [r14+rbx], GIVEN_UP    ; it is downloaded instead
    dec qword [rbp+.left]
; The move rbx has just been read, or never will be: those waiting for it
; wait for one fewer.
.unblock:
    mov rax, [rbp+.boff]
    mov rsi, [rax+rbx*8]
    mov rdi, [rax+rbx*8+8]
    mov r8, [rbp+.blocks]
    mov r9, [rbp+.ready]
.unblock_next:
    cmp rsi, rdi
    jae .loop
    mov rax, [r8+rsi*8]
    inc rsi
    dec qword [r15+rax*8]
    jnz .unblock_next
    cmp byte [r14+rax], GIVEN_UP
    je .unblock_next
    mov rcx, [rbp+.rtail]
    mov [r9+rcx*8], rax
    inc qword [rbp+.rtail]
    jmp .unblock_next

.finish:
    ccall free, [rbp+.blocks]
    ccall free, [rbp+.arrays]
    ccall free, [rbp+.src]
    ccall buf_free, &rbp+.waits
.return:
    done

; Orders two Sources by file, then start, then end, then index.
.compare:
    xor ecx, ecx
.compare_field:
    mov rax, [rdi+rcx*8]
    cmp rax, [rsi+rcx*8]
    jne .compare_differ
    inc ecx
    cmp ecx, 4
    jb .compare_field
    xor eax, eax
    ret
.compare_differ:
    seta al
    movzx eax, al
    lea eax, [rax+rax-1]
    ret
endproc
