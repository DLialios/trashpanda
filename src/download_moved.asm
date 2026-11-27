; download_moved.asm - the part of a download that uses the disk and not
; the network: finding the chunks an older version left somewhere other
; than where the new one has them, and copying them into place.

%define MODULE_DOWNLOAD_MOVED
%include "download.inc"

section .text

; each_chunk_(targets, count, on_disk, function, context): call
; function(context, target, chunk, in place, target index, chunk index) for
; every chunk of every target, "in place" being whether the OnDisk has that
; chunk where it belongs.
proc each_chunk_
    lvar .count
    lvar .on_disk
    lvar .function
    lvar .context
    lvar .found
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov [rbp+.count], rsi
    mov [rbp+.on_disk], rdx
    mov [rbp+.function], rcx
    mov [rbp+.context], r8
    xor r13d, r13d
.target:
    cmp r13, [rbp+.count]
    jae .end
    mov rbx, r13
    shl rbx, TARGET_SHIFT
    add rbx, r12
    ccall ondisk_found_, [rbp+.on_disk], [rbx+Target.path], [rbx+Target.pathlen]
    mov [rbp+.found], rax
    mov rax, [rbx+Target.entry]
    mov r14, [rax+Entry.chunks]
    xor r15d, r15d
.chunk:
    mov rax, [rbx+Target.entry]
    cmp r15d, [rax+Entry.nchunks]
    jae .next
    ccall ondisk_good_, [rbp+.found], r15
    mov r10, [rbp+.function]
    ccall r10, [rbp+.context], rbx, r14, rax, r13, r15
    add r14, Chunk_size
    inc r15
    jmp .chunk
.next:
    inc r13
    jmp .target
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Finding it

struc Find
    .on_disk:   resq 1
    .missing:   resb Map_size       ; the chunks not in place: SHA-1 -> Chunk
    .total:     resq 1
endstruc

; A chunk not in place is missing.
proc find_missing_
    frame rbx
    test rcx, rcx
    jnz .end
    mov rbx, rdx
    ccall map_entry, &rdi+Find.missing, rbx, 20
    mov [rax+MAP_VAL], rbx
.end:
    done
endproc

; A chunk the package has twice may be in place at one of the two.
proc find_twin_
    frame rbx, r12, r13
    test rcx, rcx
    jz .end
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall map_get, &rbx+Find.missing, r13, 20
    test rax, rax
    jz .end
    ccall ondisk_set_else_, [rbx+Find.on_disk], r13, [r12+Target.path], [r13+Chunk.offset]
.end:
    done
endproc

; Add up the chunks that are not in place but are somewhere on disk.
proc find_total_
    frame rbx, r12
    test rcx, rcx
    jnz .end
    mov rbx, rdi
    mov r12, rdx
    ccall ondisk_else_, [rbx+Find.on_disk], r12
    test rax, rax
    jz .end
    mov eax, [r12+Chunk.size]
    add [rbx+Find.total], rax
.end:
    done
endproc

; find_elsewhere_(targets, count, stale, nstale, on_disk, progress) -> 1, or
; 0 if progress.stop cut it short. Find the chunks that are not in place but
; are somewhere else on disk: in what an older version left in the files of
; `targets`, or in `stale`, the files of that version which the new one no
; longer has (an array of paths). Records where in `on_disk` and their size
; in progress.elsewhere, and writes nothing.
proc find_elsewhere_
    lvar .find, Find_size
    lvar .wanted, Buf_size
    lvar .files, Buf_size
    lvar .regions, Buf_size
    lvar .stat, STAT_SIZE
    lvar .ntargets
    lvar .stale
    lvar .nstale
    lvar .started
    lvar .searching
    lvar .at
    lvar .places
    lvar .known
    lvar .size
    lvar .threads
    lvar .run
    lvar .has_run
    lvar .found
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov [rbp+.ntargets], rsi
    mov [rbp+.stale], rdx
    mov [rbp+.nstale], rcx
    mov rbx, r8
    mov r14, r9
    call now_ns
    mov [rbp+.started], rax
    lea rdi, [rbp+.find]
    ccall memset, rdi, 0, Find_size
    mov [rbp+.find+Find.on_disk], rbx
    zero3 rbp+.wanted
    zero3 rbp+.files
    zero3 rbp+.regions
    mov [rbp+.places], rax

    ccall each_chunk_, r12, [rbp+.ntargets], rbx, &find_missing_, &rbp+.find
    ; What is known of chunks the depots ticked now do not want is kept, as
    ; they may be ticked again; each is checked again before it is copied.
    cmp qword [rbp+.find+Find.missing+Map.count], 0
    je .wanted_first
    ccall each_chunk_, r12, [rbp+.ntargets], rbx, &find_twin_, &rbp+.find

    ; The chunks to look for: a whole window long, and not known elsewhere.
.wanted_first:
    mov qword [rbp+.at], 0
    mov qword [rbp+.searching], 0
.missing:
    ccall map_iter, &rbp+.find+Find.missing, &rbp+.at
    test rax, rax
    jz .sought
    mov r15, [rax+MAP_VAL]
    cmp dword [r15+Chunk.size], MOVED_WINDOW
    jne .missing
    ccall ondisk_else_, rbx, r15
    test rax, rax
    jnz .missing
    ccall buf_alloc, &rbp+.wanted, Wanted_size
    movdqu xmm0, [r15]
    movdqu [rax], xmm0
    mov rcx, [r15+16]               ; the rest of the SHA-1, and the checksum
    mov [rax+16], rcx
    jmp .missing
.sought:
    ; A file searched before was not searched for chunks not wanted then.
    xor r15d, r15d
.new:
    cmp r15, [rbp+.wanted+Buf.len]
    jae .extend
    mov rax, [rbp+.wanted+Buf.ptr]
    add rax, r15
    add r15, Wanted_size
    ccall map_get, &rbx+OnDisk.sought, rax, 20
    test rax, rax
    jnz .new
    ccall map_free, &rbx+OnDisk.searched
    ; Files not searched yet are searched for everything the others were,
    ; so that all of them stay searched for the same chunks.
.extend:
    xor r15d, r15d
.extend_next:
    cmp r15, [rbp+.wanted+Buf.len]
    jae .wanted_all
    mov qword [rbp+.searching], 1
    mov rax, [rbp+.wanted+Buf.ptr]
    add rax, r15
    add r15, Wanted_size
    mov edx, [rax+Wanted.sum]
    ccall ondisk_sought_add_, rbx, rax, rdx
    jmp .extend_next
.wanted_all:
    mov qword [rbp+.wanted+Buf.len], 0
    mov qword [rbp+.at], 0
.sought_next:
    ccall map_iter, &rbx+OnDisk.sought, &rbp+.at
    test rax, rax
    jz .where
    mov r15, rax
    ccall ondisk_else_, rbx, [r15+MAP_KEY]
    test rax, rax
    jnz .sought_next
    ccall buf_alloc, &rbp+.wanted, Wanted_size
    mov rsi, [r15+MAP_KEY]
    movdqu xmm0, [rsi]
    movdqu [rax], xmm0
    mov ecx, [rsi+16]
    mov [rax+16], ecx
    mov rcx, [r15+MAP_VAL]
    mov [rax+Wanted.sum], ecx
    jmp .sought_next

    ; Where an older version's content may be: wherever a file does not
    ; hold the new version's, past the new version's end, and in the stale
    ; files.
.where:
    xor r15d, r15d
.path:
    cmp r15, [rbp+.ntargets]
    jae .paths_done
    mov rax, r15
    shl rax, TARGET_SHIFT
    ccall buf_push8, &rbp+.files, [r12+rax+Target.path]
    inc r15
    jmp .path
.paths_done:
    xor r15d, r15d
.target:
    cmp r15, [rbp+.ntargets]
    jae .stale_files
    mov r13, r15
    shl r13, TARGET_SHIFT
    add r13, r12
    inc r15
    ccall ondisk_found_, rbx, [r13+Target.path], [r13+Target.pathlen]
    test rax, rax
    jz .target
    mov [rbp+.found], rax
    ccall ondisk_searched_, rbx, [r13+Target.path], [r13+Target.pathlen]
    test eax, eax
    jnz .target
    mov qword [rbp+.has_run], 0     ; whether chunks not in place have begun, and where
    mov r13, [r13+Target.entry]
    mov qword [rbp+.at], 0
.chunk:
    mov rcx, [rbp+.at]
    mov eax, [r13+Entry.nchunks]
    cmp rcx, rax
    jae .tail
    mov rdx, [rbp+.found]
    cmp rcx, [rdx+Found.ngood]
    jae .tail
    inc qword [rbp+.at]
    imul rax, rcx, Chunk_size
    add rax, [r13+Entry.chunks]
    cmp byte [rdx+Found.good+rcx], 0
    jne .good
    cmp qword [rbp+.has_run], 0
    jne .chunk
    mov qword [rbp+.has_run], 1
    mov rax, [rax+Chunk.offset]
    mov [rbp+.run], rax
    jmp .chunk
.good:
    cmp qword [rbp+.has_run], 0
    je .chunk
    mov qword [rbp+.has_run], 0
    mov rdx, [rax+Chunk.offset]
    mov rcx, [rbp+.found]
    mov rcx, [rcx+Found.len]
    cmp rdx, rcx
    cmova rdx, rcx
    lea rdi, [r15-1]
    mov rsi, [rbp+.run]
    call .add
    jmp .chunk
.tail:
    mov rsi, [r13+Entry.size]
    cmp qword [rbp+.has_run], 0
    je .tail_add
    mov rsi, [rbp+.run]
.tail_add:
    mov rdx, [rbp+.found]
    mov rdx, [rdx+Found.len]
    lea rdi, [r15-1]
    call .add
    jmp .target
.stale_files:
    xor r15d, r15d
.stale_file:
    cmp r15, [rbp+.nstale]
    jae .regions_done
    mov rax, [rbp+.stale]
    mov r13, [rax+r15*8]
    inc r15
    ccall strlen, r13
    ccall ondisk_searched_, rbx, r13, rax
    test eax, eax
    jnz .stale_file
    ccall stat, r13, &rbp+.stat
    test eax, eax
    jnz .stale_file
    mov rdi, [rbp+.files+Buf.len]
    shr rdi, 3
    xor esi, esi
    mov rdx, [rbp+.stat+ST_SIZE]
    call .add
    ccall buf_push8, &rbp+.files, r13
    jmp .stale_file

.regions_done:
    ; How much there is to look through, and how many of the missing
    ; chunks need no looking for.
    xor eax, eax
    xor ecx, ecx
    mov rdx, [rbp+.regions+Buf.ptr]
.region_size:
    cmp rcx, [rbp+.regions+Buf.len]
    jae .region_sized
    add rax, [rdx+rcx+Region.end]
    sub rax, [rdx+rcx+Region.start]
    add rcx, Region_size
    jmp .region_size
.region_sized:
    mov [rbp+.size], rax
    mov qword [rbp+.known], 0
    mov qword [rbp+.at], 0
.known_next:
    ccall map_iter, &rbp+.find+Find.missing, &rbp+.at
    test rax, rax
    jz .known_done
    ccall ondisk_else_, rbx, [rax+MAP_KEY]
    test rax, rax
    jz .known_next
    inc qword [rbp+.known]
    jmp .known_next
.known_done:
    mov rax, [rbp+.wanted+Buf.len]
    xor edx, edx
    mov ecx, Wanted_size
    div rcx
    mov r13, rax                    ; how many chunks to look for
    mov rax, [rbp+.regions+Buf.len]
    xor edx, edx
    mov ecx, Region_size
    div rcx
    mov r15, rax                    ; in how many regions
    ccall log_fmt, "search: %u chunks missing, %u of them known elsewhere, %u to look for in %u bytes of %u files", [rbp+.find+Find.missing+Map.count], [rbp+.known], r13, [rbp+.size], r15
    cmp qword [rbp+.searching], 0
    je .searched
    test r15, r15
    jz .searched
    ccall progress_log, r14, "Looking through %H that an older version left for content this one still has.", [rbp+.size]
    call cpu_count
    mov ecx, 16
    cmp rax, rcx
    cmova rax, rcx
    mov [rbp+.threads], rax
    mov edi, 1
    cmp r13, rdi
    cmova rdi, r13
    ccall calloc, rdi, Place_size
    test rax, rax
    jz oom
    mov [rbp+.places], rax
    ccall moved_search, [rbp+.files+Buf.ptr], [rbp+.regions+Buf.ptr], r15, [rbp+.wanted+Buf.ptr], r13, [rbp+.threads], &r14+Progress.stop, [rbp+.places]
    ; Note where each one found is.
    xor r15d, r15d                  ; the chunk
    mov qword [rbp+.known], 0       ; how many were found
.place:
    cmp r15, r13
    jae .placed
    mov rax, r15
    shl rax, 4
    add rax, [rbp+.places]
    inc r15
    mov rdx, [rax+Place.file]
    cmp rdx, -1
    je .place
    inc qword [rbp+.known]
    mov rcx, [rbp+.files+Buf.ptr]
    mov rdx, [rcx+rdx*8]
    imul rsi, r15, Wanted_size
    add rsi, [rbp+.wanted+Buf.ptr]
    sub rsi, Wanted_size
    ccall ondisk_set_else_, rbx, rsi, rdx, [rax+Place.offset]
    jmp .place
.placed:
    ccall seconds_since_, [rbp+.started]
    ccall log_fmt, "search: found %u of %u chunks with %u threads in %.3fs", [rbp+.known], r13, [rbp+.threads], rax
.searched:
    xor r13d, r13d                  ; the answer
    cmp dword [r14+Progress.stop], 0
    jne .out
    ; Files not searched, as nothing was wanted, may still hold what is
    ; wanted later.
    cmp qword [rbp+.searching], 0
    je .total
    xor r15d, r15d
.mark:
    cmp r15, [rbp+.files+Buf.len]
    jae .mark_stale
    mov rax, [rbp+.files+Buf.ptr]
    ccall ondisk_searched_add_, rbx, [rax+r15]
    add r15, 8
    jmp .mark
.mark_stale:
    xor r15d, r15d
.mark_stale_next:
    cmp r15, [rbp+.nstale]
    jae .total
    mov rax, [rbp+.stale]
    ccall ondisk_searched_add_, rbx, [rax+r15*8]
    inc r15
    jmp .mark_stale_next
.total:
    ccall each_chunk_, r12, [rbp+.ntargets], rbx, &find_total_, &rbp+.find
    mov rax, [rbp+.find+Find.total]
    mov [r14+Progress.elsewhere], rax
    mov r13d, 1
.out:
    ccall map_free, &rbp+.find+Find.missing
    ccall buf_free, &rbp+.wanted
    ccall buf_free, &rbp+.files
    ccall buf_free, &rbp+.regions
    ccall free, [rbp+.places]
    mov eax, r13d
    done

; Note bytes rsi..rdx of file rdi as a place to look, if a chunk fits there.
.add:
    mov rax, rdx
    sub rax, rsi
    jb .add_end
    cmp rax, MOVED_WINDOW
    jb .add_end
    push rdi
    push rsi
    push rdx
    ccall buf_alloc, &rbp+.regions, Region_size
    pop rdx
    pop rsi
    pop rdi
    mov [rax+Region.file], rdi
    mov [rax+Region.start], rsi
    mov [rax+Region.end], rdx
.add_end:
    ret
endproc

; ---------------------------------------------------------------------------
; Copying it

struc Reloc
    .on_disk:   resq 1
    .paths:     resb Buf_size       ; the files read from and written to: the targets', then any others
    .files:     resb Map_size       ; path -> its index in .paths
    .by_sha:    resb Map_size       ; SHA-1 -> the index of the move for that chunk
    .moves:     resb Buf_size       ; Move each
    .chunks:    resb Buf_size       ; for each move, a Chunk that says what it holds
    .pairs:     resb Buf_size       ; (move, target, chunk index, offset) for every place a move goes to
endstruc

; One move for each chunk, however many places it goes to.
proc reloc_each_
    lvar .t
    lvar .c
    lvar .slot
    lvar .file
    frame rbx, r12, r13, r14, r15
    test rcx, rcx
    jnz .end
    mov rbx, rdi
    mov r12, rdx                    ; the chunk
    mov [rbp+.t], r8
    mov [rbp+.c], r9
    ccall ondisk_else_, [rbx+Reloc.on_disk], r12
    test rax, rax
    jz .end
    mov r13, rax                    ; where it is
    ccall map_entry, &rbx+Reloc.by_sha, r12, 20
    mov r14, rax
    test rdx, rdx
    jz .place
    ; The first place for this chunk: a new move, from the file it is in.
    mov r15, [r13+Else.path]
    ccall strlen, r15
    ccall map_entry, &rbx+Reloc.files, r15, rax
    test rdx, rdx
    jz .have_file
    mov rcx, [rbx+Reloc.paths+Buf.len]
    shr rcx, 3
    mov [rax+MAP_VAL], rcx
    mov [rbp+.slot], rax
    ccall buf_push8, &rbx+Reloc.paths, r15
    mov rax, [rbp+.slot]
.have_file:
    mov rax, [rax+MAP_VAL]
    mov [rbp+.file], rax
    mov rax, [rbx+Reloc.moves+Buf.len]
    xor edx, edx
    mov ecx, Move_size
    div rcx
    mov [r14+MAP_VAL], rax
    ccall buf_alloc, &rbx+Reloc.moves, Move_size
    mov rcx, [rbp+.file]
    mov [rax+Move.from_file], rcx
    mov rcx, [r13+Else.offset]
    mov [rax+Move.from_off], rcx
    mov ecx, [r12+Chunk.size]
    mov [rax+Move.size], rcx
    ccall buf_push8, &rbx+Reloc.chunks, r12
.place:
    ccall buf_alloc, &rbx+Reloc.pairs, 32
    mov rcx, [r14+MAP_VAL]
    mov [rax], rcx
    mov rcx, [rbp+.t]
    mov [rax+8], rcx
    mov rcx, [rbp+.c]
    mov [rax+16], rcx
    mov rcx, [r12+Chunk.offset]
    mov [rax+24], rcx
.end:
    done
endproc

; reloc_read_(reloc, move index) -> the move's content, to free(), or 0 if
; the file no longer holds the chunk seen there; it is then left to be
; downloaded.
proc reloc_read_
    lvar .digest, 24
    lvar .code
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    imul r12, rsi, Move_size
    add r12, [rbx+Reloc.moves+Buf.ptr]      ; the move
    mov rax, [rbx+Reloc.chunks+Buf.ptr]
    mov r13, [rax+rsi*8]                    ; its chunk
    mov edi, 1
    mov rax, [r12+Move.size]
    cmp rax, rdi
    cmova rdi, rax
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov r14, rax
    mov rax, [rbx+Reloc.paths+Buf.ptr]
    mov rcx, [r12+Move.from_file]
    mov r15, [rax+rcx*8]                    ; the path
    vcall open, r15, O_RDONLY | O_CLOEXEC
    test eax, eax
    js .errno
    mov ebx, eax
    ccall pread_exact, rbx, r14, [r12+Move.size], [r12+Move.from_off]
    mov [rbp+.code], rax
    ccall close, rbx
    mov rax, [rbp+.code]
    test eax, eax
    jnz .failed
    ccall sha1, r14, [r12+Move.size], &rbp+.digest
    movdqu xmm0, [rbp+.digest]
    movdqu xmm1, [r13]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .other
    mov eax, [rbp+.digest+16]
    cmp eax, [r13+16]
    jne .other
    mov rax, r14
    done
.other:
    ccall log_fmt, "move: %q at %u no longer holds the chunk seen there (Ok(())); it will be downloaded", r15, [r12+Move.from_off]
    jmp .none
.errno:
    call __errno_location wrt ..plt
    mov eax, [rax]
.failed:
    ccall err_rw, rax
    mov rbx, rax
    ccall log_fmt, "move: %q at %u no longer holds the chunk seen there (Err(%e)); it will be downloaded", r15, [r12+Move.from_off], rbx
    ccall err_free, rbx
.none:
    ccall free, r14
    xor eax, eax
    done
endproc

; relocate_(targets, count, on_disk, progress, written) -> Err. Copy into
; place the chunks that `on_disk` has seen elsewhere, checking each one's
; SHA-1 first. Appends the (target, chunk) pairs written to the Buf
; `written`, 16 bytes each; a chunk that is no longer where it was seen is
; left to be downloaded.
proc relocate_
    lvar .reloc, Reloc_size
    lvar .steps, Buf_size
    lvar .ntargets
    lvar .written
    lvar .started
    lvar .nmoves
    lvar .npairs
    lvar .starts                    ; for each move, where its places begin in .to and .places
    lvar .to                        ; MoveTo for every place, by move
    lvar .places                    ; (target, chunk index) for every place, by move
    lvar .held                      ; for each move, its content while it is held
    lvar .open_t
    lvar .fd
    lvar .data
    lvar .index
    lvar .count
    lvar .err
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov [rbp+.ntargets], rsi
    mov rbx, rdx
    mov r14, rcx
    mov [rbp+.written], r8
    call now_ns
    mov [rbp+.started], rax
    lea rdi, [rbp+.reloc]
    ccall memset, rdi, 0, Reloc_size
    mov [rbp+.reloc+Reloc.on_disk], rbx
    zero3 rbp+.steps
    mov [rbp+.starts], rax
    mov [rbp+.to], rax
    mov [rbp+.places], rax
    mov [rbp+.held], rax
    mov [rbp+.err], rax
    mov qword [rbp+.open_t], -1
    mov qword [rbp+.fd], -1
    ; The targets' files have the targets' numbers.
    xor r15d, r15d
.path:
    cmp r15, [rbp+.ntargets]
    jae .paths_done
    mov r13, r15
    shl r13, TARGET_SHIFT
    add r13, r12
    ccall map_entry, &rbp+.reloc+Reloc.files, [r13+Target.path], [r13+Target.pathlen]
    mov [rax+MAP_VAL], r15
    ccall buf_push8, &rbp+.reloc+Reloc.paths, [r13+Target.path]
    inc r15
    jmp .path
.paths_done:
    ccall each_chunk_, r12, [rbp+.ntargets], rbx, &reloc_each_, &rbp+.reloc
    mov rax, [rbp+.reloc+Reloc.moves+Buf.len]
    xor edx, edx
    mov ecx, Move_size
    div rcx
    mov [rbp+.nmoves], rax
    mov rax, [rbp+.reloc+Reloc.pairs+Buf.len]
    shr rax, 5
    mov [rbp+.npairs], rax

    ; Sort the places by move, keeping their order.
    mov rdi, [rbp+.nmoves]
    add rdi, 2
    ccall calloc, rdi, 8
    test rax, rax
    jz oom
    mov [rbp+.starts], rax
    mov rdi, [rbp+.npairs]
    inc rdi
    ccall calloc, rdi, 16
    test rax, rax
    jz oom
    mov [rbp+.to], rax
    mov rdi, [rbp+.npairs]
    inc rdi
    ccall calloc, rdi, 16
    test rax, rax
    jz oom
    mov [rbp+.places], rax
    mov rdi, [rbp+.nmoves]
    inc rdi
    ccall calloc, rdi, 8
    test rax, rax
    jz oom
    mov [rbp+.held], rax
    mov rsi, [rbp+.reloc+Reloc.pairs+Buf.ptr]
    mov rdi, [rbp+.starts]
    mov rcx, [rbp+.npairs]
    xor edx, edx
.count_next:
    cmp rdx, rcx
    jae .counted
    mov rax, rdx
    shl rax, 5
    mov rax, [rsi+rax]
    inc qword [rdi+rax*8+16]        ; two along, so that the fill below leaves starts in place
    inc rdx
    jmp .count_next
.counted:
    xor edx, edx
    xor eax, eax
.prefix:
    cmp rdx, [rbp+.nmoves]
    jae .prefixed
    add rax, [rdi+rdx*8+16]
    mov [rdi+rdx*8+16], rax
    inc rdx
    jmp .prefix
.prefixed:
    ; Now starts[m + 1] is where move m's places begin; filling moves it on
    ; to where they end, which is where move m + 1's begin.
    xor edx, edx
.fill:
    cmp rdx, rcx
    jae .filled
    mov r8, rdx
    shl r8, 5
    add r8, rsi                     ; the pair
    mov rax, [r8]
    mov r9, [rdi+rax*8+8]
    inc qword [rdi+rax*8+8]
    shl r9, 4
    mov r10, [rbp+.to]
    mov rax, [r8+8]
    mov [r10+r9+MoveTo.file], rax
    mov rax, [r8+24]
    mov [r10+r9+MoveTo.offset], rax
    mov r10, [rbp+.places]
    mov rax, [r8+8]
    mov [r10+r9], rax
    mov rax, [r8+16]
    mov [r10+r9+8], rax
    inc rdx
    jmp .fill
.filled:
    mov rsi, [rbp+.reloc+Reloc.moves+Buf.ptr]
    xor edx, edx
.link:
    cmp rdx, [rbp+.nmoves]
    jae .linked
    mov rax, [rdi+rdx*8]
    mov rcx, [rdi+rdx*8+8]
    sub rcx, rax
    mov [rsi+Move.nto], rcx
    shl rax, 4
    add rax, [rbp+.to]
    mov [rsi+Move.to], rax
    add rsi, Move_size
    inc rdx
    jmp .link
.linked:
    ccall moved_schedule, [rbp+.reloc+Reloc.moves+Buf.ptr], [rbp+.nmoves], HOLD, &rbp+.steps
    ; How many are held first, and how many are not copied at all.
    xor ecx, ecx
    xor edx, edx
    xor esi, esi
    mov rdi, [rbp+.steps+Buf.ptr]
.tally:
    cmp rcx, [rbp+.steps+Buf.len]
    jae .tallied
    mov rax, [rdi+rcx]
    and eax, STEP_HOLD
    add rdx, rax
    xor eax, 1
    add rsi, rax
    add rcx, 8
    jmp .tally
.tallied:
    mov rcx, [rbp+.nmoves]
    sub rcx, rsi
    ccall log_fmt, "move: %u chunks to copy, %u of them held in memory first, %u given up", [rbp+.nmoves], rdx, rcx

    xor r15d, r15d
    mov qword [rbp+.count], 0
.step:
    cmp r15, [rbp+.steps+Buf.len]
    jae .steps_done
    cmp dword [r14+Progress.stop], 0
    jne .steps_done
    mov rax, [rbp+.steps+Buf.ptr]
    mov r13, [rax+r15]
    add r15, 8
    mov rax, r13
    shr rax, 1
    mov [rbp+.index], rax
    mov rcx, [rbp+.held]
    mov rdx, [rcx+rax*8]
    mov qword [rcx+rax*8], 0
    test rdx, rdx
    jnz .have
    ccall reloc_read_, &rbp+.reloc, rax
    test rax, rax
    jz .step
    mov rdx, rax
.have:
    mov [rbp+.data], rdx
    test r13, STEP_HOLD
    jz .copy
    mov rax, [rbp+.index]
    mov rcx, [rbp+.held]
    mov [rcx+rax*8], rdx
    jmp .step
.copy:
    mov rax, [rbp+.index]
    mov rcx, [rbp+.starts]
    mov r13, [rcx+rax*8]            ; its places, from here...
.each_to:
    mov rax, [rbp+.index]
    mov rcx, [rbp+.starts]
    cmp r13, [rcx+rax*8+8]          ; ...to here
    jae .copied
    mov rax, r13
    shl rax, 4
    add rax, [rbp+.places]
    inc r13
    mov rbx, [rax]                  ; the target's number
    mov rcx, [rax+8]
    cmp rbx, [rbp+.open_t]
    je .write
    mov rdi, [rbp+.fd]
    test edi, edi
    js .open
    call close wrt ..plt
.open:
    mov qword [rbp+.open_t], -1
    mov qword [rbp+.fd], -1
    mov rax, rbx
    shl rax, TARGET_SHIFT
    vcall open, [r12+rax+Target.path], O_WRONLY | O_CREAT | O_CLOEXEC, 0o666
    test eax, eax
    js .open_failed
    mov [rbp+.fd], rax
    mov [rbp+.open_t], rbx
.write:
    mov rax, r13
    dec rax
    shl rax, 4
    add rax, [rbp+.to]
    mov rcx, [rax+MoveTo.offset]
    imul rax, [rbp+.index], Move_size
    add rax, [rbp+.reloc+Reloc.moves+Buf.ptr]
    mov rdx, [rax+Move.size]
    ccall pwrite_all, [rbp+.fd], [rbp+.data], rdx, rcx
    test eax, eax
    jnz .write_failed
    imul rax, [rbp+.index], Move_size
    add rax, [rbp+.reloc+Reloc.moves+Buf.ptr]
    mov rax, [rax+Move.size]
    lock add [r14+Progress.done], rax
    lock sub [r14+Progress.elsewhere], rax
    ccall buf_alloc, [rbp+.written], 16
    mov [rax], rbx
    mov rcx, r13
    dec rcx
    shl rcx, 4
    add rcx, [rbp+.places]
    mov rcx, [rcx+8]
    mov [rax+8], rcx
    inc qword [rbp+.count]
    jmp .each_to
.copied:
    ccall free, [rbp+.data]
    jmp .step
.open_failed:
    call err_errno
    jmp .failed
.write_failed:
    ccall err_io, rax
.failed:
    shl rbx, TARGET_SHIFT
    ccall err_make, rax, "could not write %s", [r12+rbx+Target.path]
    mov [rbp+.err], rax
    ccall free, [rbp+.data]
    jmp .out
.steps_done:
    ccall seconds_since_, [rbp+.started]
    ccall log_fmt, "move: %u chunks written in %.3fs", [rbp+.count], rax
.out:
    mov rdi, [rbp+.fd]
    test edi, edi
    js .closed
    call close wrt ..plt
.closed:
    ; What was held and never written.
    xor r15d, r15d
.unheld:
    cmp r15, [rbp+.nmoves]
    jae .free
    mov rax, [rbp+.held]
    ccall free, [rax+r15*8]
    inc r15
    jmp .unheld
.free:
    ccall free, [rbp+.held]
    ccall free, [rbp+.starts]
    ccall free, [rbp+.to]
    ccall free, [rbp+.places]
    ccall buf_free, &rbp+.steps
    ccall buf_free, &rbp+.reloc+Reloc.paths
    ccall buf_free, &rbp+.reloc+Reloc.moves
    ccall buf_free, &rbp+.reloc+Reloc.chunks
    ccall buf_free, &rbp+.reloc+Reloc.pairs
    ccall map_free, &rbp+.reloc+Reloc.files
    ccall map_free, &rbp+.reloc+Reloc.by_sha
    mov rax, [rbp+.err]
    done
endproc
