%define MODULE_MOVED
%include "defs.inc"

ADLER_MOD   equ 65521
ADLER_OUT   equ MOVED_WINDOW % ADLER_MOD
%if 255 * ADLER_OUT >= ADLER_MOD
    %error the window is a size the rolling checksum was not written for
%endif
SLOT_MUL    equ 0x9E3779B1

struc Search
    .paths:      resq 1
    .wanted:     resq 1
    .nwanted:    resq 1
    .stop:       resq 1
    .places:     resq 1
    .table:      resq 1
    .shift:      resq 1
    .sums:       resq 1
    .sums_shift: resq 1
    .sums_mask:  resq 1
    .chain:      resq 1
    .found:      resq 1
    .left:       resq 1
    .segments:   resq 1
    .nsegments:  resq 1
    .next:       resq 1
endstruc

section .data
    align 8
global moved_segment:data hidden
moved_segment:  dq 16 << 20

section .text

%macro adler_roll 5
    sub edx, eax
    add %1, edx
    js %3
    cmp %1, ADLER_MOD
    jae %4
%5:
    imul eax, eax, ADLER_OUT
    mov edx, %1
    sub edx, eax
    lea esi, [rdx+ADLER_MOD]
    cmovs edx, esi
    add %2, edx
    lea esi, [%2-ADLER_MOD]
    cmp %2, ADLER_MOD
    cmovae %2, esi
%endmacro

%macro adler_fix 4
%2:
    add %1, ADLER_MOD
    jmp %4
%3:
    sub %1, ADLER_MOD
    jmp %4
%endmacro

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
    or r8d, r14d
    imul r9d, r8d, SLOT_MUL
    shr r9d, cl
    mov edx, r9d
    shr edx, 6
    mov rdx, [r10+rdx*8]
    bt rdx, r9
    jnc .advance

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
    add r12, MOVED_WINDOW
    jmp .window
.end:
    ccall free, [rbp+.data]
    done
endproc

UNREAD      equ 0
HELD        equ 1
FINISHED    equ 2
GIVEN_UP    equ 3

struc Source
    .file:      resq 1
    .start:     resq 1
    .end:       resq 1
    .index:     resq 1
endstruc

proc moved_schedule
    lvar .steps
    lvar .budget
    lvar .src
    lvar .longest
    lvar .arrays
    lvar .waits, Buf_size
    lvar .woff
    lvar .wlen
    lvar .waiting
    lvar .boff
    lvar .blocks
    lvar .state
    lvar .ready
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
    mov r9, [rbp+.ready]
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
    xor ecx, ecx
    xor edx, edx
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
    jne .unblock
    imul rax, rbx, Move_size
    mov rax, [r12+rax+Move.size]
    sub [rbp+.held], rax
    jmp .loop
.none_ready:
    cmp qword [rbp+.left], 0
    je .finish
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
    jz .waits_on_nothing
    mov rax, [rdi]
    add rdi, 8
    dec rcx
    cmp byte [r14+rax], UNREAD
    jne .walk_find
    mov rbx, rax
    jmp .walk
.waits_on_nothing:
    ccall die, `trashpanda: a move waits on no move that is still to be read\n`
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
    mov byte [r14+rbx], GIVEN_UP
    dec qword [rbp+.left]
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
