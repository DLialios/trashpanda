; download_fetch.asm - the download itself: what a run does from start to
; finish, and the threads that fetch the chunks which are not on disk.

%define MODULE_DOWNLOAD_FETCH
%include "download.inc"


; The open handle of a file being written, shared by the workers writing it
; and closed after its last queued chunk.
struc Slot
    .mutex:     resb MUTEX_SIZE
    .file:      resq 1              ; the file descriptor plus 1; 0 while it is not open
    .remaining: resq 1              ; how many chunks are still to be written to it
endstruc

; A chunk to fetch: one place it goes, and the other places of a chunk the
; package has in several, which is fetched once and written to each.
struc Item
    .t:         resq 1
    .c:         resq 1
    .twins:     resq 1              ; the first Twin's number plus 1, or 0
    .last:      resq 1              ; the last one's
endstruc
ITEM_SHIFT equ 5

struc Twin
    .t:         resq 1
    .c:         resq 1
    .next:      resq 1              ; the next Twin's number plus 1, or 0
endstruc

; What the workers share.
struc Work
    .targets:   resq 1
    .slots:     resq 1              ; a Slot for each target
    .queue:     resq 1              ; Items, in file and offset order
    .nqueue:    resq 1
    .twins:     resq 1
    .next:      resq 1              ; the next Item nobody has taken
    .failed:    resq 1
    .fatal:     resq 1              ; the error that ended the run, if one did
    .reported:  resq 1              ; when the progress was last logged
    .report_mutex: resb MUTEX_SIZE
    .servers:   resq 1
    .nservers:  resq 1
    .progress:  resq 1
    .written_mutex: resb MUTEX_SIZE
    .written:   resb Buf_size       ; the (target, chunk) pairs written, 16 bytes each
endstruc

; What one worker keeps to itself.
struc Worker
    .work:      resq 1
    .http:      resq 1
    .server:    resq 1              ; counts up; which server it asks next
    .body:      resb Buf_size       ; a chunk as a server sent it
    .plain:     resb Buf_size       ; and as it goes into the file
    .written:   resb Buf_size
endstruc

section .text

; ---------------------------------------------------------------------------
; Slots

; slot_write_(slot, path, data, length, offset) -> 0 or the errno. Write to
; the slot's file, opening it first if no worker has yet.
proc slot_write_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    ccall pthread_mutex_lock, rbx
    mov rax, [rbx+Slot.file]
    test rax, rax
    jnz .have
    vcall open, r12, O_WRONLY | O_CREAT | O_CLOEXEC, 0o666
    test eax, eax
    js .failed
    inc eax
    mov [rbx+Slot.file], rax
.have:
    lea r12, [rax-1]
    ccall pthread_mutex_unlock, rbx
    ccall pwrite_all, r12, r13, r14, r15
    done
.failed:
    call __errno_location wrt ..plt
    mov r12d, [rax]
    ccall pthread_mutex_unlock, rbx
    mov eax, r12d
    done
endproc

; slot_finish_(slot): one chunk fewer to write to the file; after the last,
; close it.
proc slot_finish_
    frame rbx, r12
    mov rbx, rdi
    lock dec qword [rbx+Slot.remaining]
    jnz .end
    ccall pthread_mutex_lock, rbx
    xor r12d, r12d
    xchg r12, [rbx+Slot.file]
    ccall pthread_mutex_unlock, rbx
    test r12, r12
    jz .end
    dec r12
    ccall close, r12
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Workers

; work_abort_(work, err): end the run because of `err`, unless another error
; already has.
proc work_abort_
    frame rbx
    mov rbx, rdi
    xor eax, eax
    lock cmpxchg [rbx+Work.fatal], rsi
    jz .stop
    ccall err_free, rsi
.stop:
    mov rax, [rbx+Work.progress]
    mov dword [rax+Progress.stop], 1
    done
endproc

; work_wait_(work, ms): sleep that long, but wake as soon as the run is stopped.
proc work_wait_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call now_ms
    add r12, rax
.next:
    mov rax, [rbx+Work.progress]
    cmp dword [rax+Progress.stop], 0
    jne .end
    call now_ms
    mov rdi, r12
    sub rdi, rax
    jbe .end
    mov eax, 100
    cmp rdi, rax
    cmova rdi, rax
    call sleep_ms
    jmp .next
.end:
    done
endproc

; work_report_(work): log how far the download has got, if it has not been
; logged lately.
proc work_report_
    frame rbx, r12
    mov rbx, rdi
    ccall pthread_mutex_trylock, &rbx+Work.report_mutex
    test eax, eax
    jnz .end
    call now_ns
    mov rcx, rax
    sub rcx, [rbx+Work.reported]
    mov rdx, REPORT_EVERY
    cmp rcx, rdx
    jb .unlock
    mov [rbx+Work.reported], rax
    mov r12, [rbx+Work.progress]
    mov rax, [rbx+Work.next]
    mov rcx, [rbx+Work.nqueue]
    cmp rax, rcx
    cmova rax, rcx
    ccall log_fmt, "download: %u of %u bytes done, %u fetched, %u received; %u of %u chunks started, %u failed", [r12+Progress.done], [r12+Progress.total], [r12+Progress.fetched], [r12+Progress.received], rax, [rbx+Work.nqueue], [rbx+Work.failed]
.unlock:
    ccall pthread_mutex_unlock, &rbx+Work.report_mutex
.end:
    done
endproc

; fetch_(worker, target, chunk) -> Err. Fetch a chunk into the worker's
; `plain`: try each server in turn, three rounds, backing off between rounds.
proc fetch_
    lvar .url, Buf_size
    lvar .hex, 48
    lvar .round
    lvar .tries
    lvar .error
    lvar .attempt
    lvar .e
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, [rbx+Worker.work]
    mov r15, [r14+Work.progress]
    zero3 rbp+.url
    ; The chunk's name on the servers is its SHA-1 in hex.
    xor ecx, ecx
    lea rsi, [.digits]
.hex_next:
    movzx eax, byte [r13+rcx]
    mov edx, eax
    shr eax, 4
    and edx, 15
    movzx eax, byte [rsi+rax]
    movzx edx, byte [rsi+rdx]
    mov [rbp+.hex+rcx*2], al
    mov [rbp+.hex+rcx*2+1], dl
    inc ecx
    cmp ecx, 20
    jb .hex_next
    mov byte [rbp+.hex+40], 0
    ccall err_make, 0, "no servers"
    mov [rbp+.error], rax
    mov qword [rbp+.round], 0
.each_round:
    cmp qword [rbp+.round], 3
    jae .give_up
    mov rsi, [download_retry_delay_ms]
    imul rsi, [rbp+.round]
    test rsi, rsi
    jz .servers
    ccall work_wait_, r14, rsi
.servers:
    mov qword [rbp+.tries], 0
.server:
    mov rax, [rbp+.tries]
    cmp rax, [r14+Work.nservers]
    jae .next_round
    cmp dword [r15+Progress.stop], 0
    jne .stopped
    mov rax, [rbx+Worker.server]
    xor edx, edx
    div qword [r14+Work.nservers]
    mov rax, [r14+Work.servers]
    mov rdx, [rax+rdx*8]
    mov rax, [r12+Target.depot]
    mov ecx, [rax+Depot.id]
    mov qword [rbp+.url+Buf.len], 0
    ccall buf_fmt, &rbp+.url, "%s/depot/%u/chunk/%s", rdx, rcx, &rbp+.hex
    call now_ns
    mov [rbp+.attempt], rax
    mov qword [rbx+Worker.body+Buf.len], 0
    ccall http_get, [rbx+Worker.http], [rbp+.url+Buf.ptr], CHUNK_LIMIT, &rbx+Worker.body
    test rax, rax
    jnz .failed
    mov rax, [rbx+Worker.body+Buf.len]
    lock add [r15+Progress.received], rax
    mov rdx, [r12+Target.depot]
    add rdx, Depot.key
    ccall decode_chunk, [rbx+Worker.body+Buf.ptr], [rbx+Worker.body+Buf.len], rdx, r13, &rbx+Worker.plain
    test rax, rax
    jnz .failed
    ccall err_free, [rbp+.error]
    xor eax, eax
    jmp .out
.failed:
    mov [rbp+.e], rax
    call now_ns
    sub rax, [rbp+.attempt]
    xor edx, edx
    mov ecx, 1000000
    div rcx
    mov r9, rax
    mov rcx, [r12+Target.entry]
    mov rdx, [rcx+Entry.name]
    mov r8d, [r13+Chunk.size]
    mov rcx, [r13+Chunk.offset]
    ccall log_fmt, "chunk failed: %s (%q at %u, %u bytes), round %u, after %u ms: %e", [rbp+.url+Buf.ptr], rdx, rcx, r8, [rbp+.round], r9, [rbp+.e]
    ccall err_free, [rbp+.error]
    mov rax, [rbp+.e]
    mov [rbp+.error], rax
    inc qword [rbx+Worker.server]
    inc qword [rbp+.tries]
    jmp .server
.next_round:
    inc qword [rbp+.round]
    jmp .each_round
.stopped:
    ccall err_free, [rbp+.error]
    ccall err_make, 0, "stopped"
    jmp .out
.give_up:
    mov rax, [rbp+.error]
.out:
    mov r12, rax
    ccall buf_free, &rbp+.url
    mov rax, r12
    done
    rodata
.digits: db "0123456789abcdef"
endproc

; worker_(work, number): fetch queued chunks until none are left or the run
; stops, and hand over the (target, chunk) pairs written.
proc worker_
    lvar .wk, Worker_size
    lvar .t
    lvar .c
    lvar .twin
    lvar .nfailed
    lvar .e
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    lea r15, [rbp+.wk]
    ccall memset, r15, 0, Worker_size
    mov [r15+Worker.work], rbx
    mov [r15+Worker.server], r12    ; spread the workers over the servers
    call download_agent
    mov [r15+Worker.http], rax
.next:
    mov rax, [rbx+Work.progress]
    cmp dword [rax+Progress.stop], 0
    jne .end
    mov eax, 1
    lock xadd [rbx+Work.next], rax
    cmp rax, [rbx+Work.nqueue]
    jae .end
    shl rax, ITEM_SHIFT
    add rax, [rbx+Work.queue]
    mov r12, rax                    ; the item
    mov r13, [r12+Item.t]
    shl r13, TARGET_SHIFT
    add r13, [rbx+Work.targets]     ; its target
    mov r14, [r13+Target.entry]
    imul rax, [r12+Item.c], Chunk_size
    mov r14, [r14+Entry.chunks]
    add r14, rax                    ; its chunk
    ccall fetch_, r15, r13, r14
    test rax, rax
    jnz .failed
    ; Write it to every place the chunk goes.
    mov rax, [r12+Item.t]
    mov [rbp+.t], rax
    mov rax, [r12+Item.c]
    mov [rbp+.c], rax
    mov rax, [r12+Item.twins]
    mov [rbp+.twin], rax
.place:
    mov rcx, [rbp+.t]
    imul rdi, rcx, Slot_size
    add rdi, [rbx+Work.slots]
    shl rcx, TARGET_SHIFT
    add rcx, [rbx+Work.targets]
    mov rsi, [rcx+Target.path]
    mov rax, [rcx+Target.entry]
    mov rax, [rax+Entry.chunks]
    imul rdx, [rbp+.c], Chunk_size
    mov r8, [rax+rdx+Chunk.offset]
    mov rdx, [r15+Worker.plain+Buf.ptr]
    mov rcx, [r15+Worker.plain+Buf.len]
    call slot_write_
    test eax, eax
    jnz .write_failed
    mov eax, [r14+Chunk.size]
    mov rcx, [rbx+Work.progress]
    lock add [rcx+Progress.done], rax
    lock add [rcx+Progress.fetched], rax
    ccall buf_alloc, &r15+Worker.written, 16
    mov rcx, [rbp+.t]
    mov [rax], rcx
    mov rcx, [rbp+.c]
    mov [rax+8], rcx
    mov rax, [rbp+.twin]
    test rax, rax
    jz .finish
    dec rax
    imul rax, rax, Twin_size
    add rax, [rbx+Work.twins]
    mov rcx, [rax+Twin.t]
    mov [rbp+.t], rcx
    mov rcx, [rax+Twin.c]
    mov [rbp+.c], rcx
    mov rcx, [rax+Twin.next]
    mov [rbp+.twin], rcx
    jmp .place
.write_failed:
    ccall err_io, rax
    mov rcx, [rbp+.t]
    shl rcx, TARGET_SHIFT
    add rcx, [rbx+Work.targets]
    ccall err_make, rax, "could not write %s", [rcx+Target.path]
    ccall work_abort_, rbx, rax
    jmp .finish
.failed:
    ; A chunk cut off by the run stopping has not failed.
    mov rcx, [rbx+Work.progress]
    cmp dword [rcx+Progress.stop], 0
    jne .drop
    mov [rbp+.e], rax
    mov eax, 1
    lock xadd [rbx+Work.failed], rax
    inc rax
    mov [rbp+.nfailed], rax
    mov rcx, [r13+Target.entry]
    ccall progress_log, [rbx+Work.progress], "Chunk of %q failed: %e", [rcx+Entry.name], [rbp+.e]
    mov rax, [rbp+.e]
    cmp qword [rbp+.nfailed], MAX_FAILURES
    jb .drop
    ccall err_make, rax, "giving up after %u chunks failed to download", [rbp+.nfailed]
    ccall work_abort_, rbx, rax
    jmp .finish
.drop:
    ccall err_free, rax
.finish:
    ; Whatever came of it, each of its places has one chunk fewer to wait for.
    mov rdi, [r12+Item.t]
    mov rax, [r12+Item.twins]
.finish_place:
    mov [rbp+.twin], rax
    imul rdi, rdi, Slot_size
    add rdi, [rbx+Work.slots]
    call slot_finish_
    mov rax, [rbp+.twin]
    test rax, rax
    jz .finished
    dec rax
    imul rax, rax, Twin_size
    add rax, [rbx+Work.twins]
    mov rdi, [rax+Twin.t]
    mov rax, [rax+Twin.next]
    jmp .finish_place
.finished:
    ccall work_report_, rbx
    jmp .next
.end:
    ccall pthread_mutex_lock, &rbx+Work.written_mutex
    ccall buf_put, &rbx+Work.written, [r15+Worker.written+Buf.ptr], [r15+Worker.written+Buf.len]
    ccall pthread_mutex_unlock, &rbx+Work.written_mutex
    ccall http_free, [r15+Worker.http]
    ccall buf_free, &r15+Worker.body
    ccall buf_free, &r15+Worker.plain
    ccall buf_free, &r15+Worker.written
    done
endproc

; ---------------------------------------------------------------------------
; A run

; tidy_(target, &cut) -> Err. Give a downloaded file its exact size and its
; permissions. `cut` is set to whether it had to be cut short. Every file is
; made executable, as the Steam client makes every file it installs: few
; depots mark their programs as such, so a game whose programs went by the
; mark would not start.
proc tidy_
    lvar .stat, STAT_SIZE
    frame rbx, r12, r13
    mov r12, rdi
    mov r13, rsi
    mov qword [r13], 0
    vcall open, [r12+Target.path], O_WRONLY | O_CREAT | O_CLOEXEC, 0o666
    test eax, eax
    js .errno
    mov ebx, eax
    ccall fstat, rbx, &rbp+.stat
    test eax, eax
    jnz .failed
    mov rax, [r12+Target.entry]
    mov rsi, [rax+Entry.size]
    cmp [rbp+.stat+ST_SIZE], rsi
    jbe .mode
    mov qword [r13], 1
    ccall ftruncate, rbx, rsi
    test eax, eax
    jnz .failed
.mode:
    ccall fchmod, rbx, 0o755
    test eax, eax
    jnz .failed
    ccall close, rbx
    xor eax, eax
    done
.failed:
    call err_errno
    mov r12, rax
    ccall close, rbx
    mov rax, r12
    done
.errno:
    call err_errno
    done
endproc

; make_folders_(plan) -> Err. Make the package's folders, and the folder of
; each of its files.
proc make_folders_
    lvar .folder, Buf_size
    lvar .last, Buf_size
    frame rbx, r12, r13
    mov rbx, rdi
    zero3 rbp+.folder
    zero3 rbp+.last
    xor r12d, r12d
.folder_next:
    cmp r12, [rbx+Plan.folders+Buf.len]
    jae .parents
    mov rax, [rbx+Plan.folders+Buf.ptr]
    ccall create_folder_, [rax+r12]
    test rax, rax
    jnz .out
    add r12, 8
    jmp .folder_next
.parents:
    xor r12d, r12d
.parent:
    cmp r12, [rbx+Plan.targets+Buf.len]
    jae .ok
    mov r13, [rbx+Plan.targets+Buf.ptr]
    mov r13, [r13+r12+Target.path]
    add r12, Target_size
    ccall path_parent, r13
    test rax, rax
    jz .parent
    mov qword [rbp+.folder+Buf.len], 0
    ccall buf_put, &rbp+.folder, r13, rax
    ; Files come folder by folder, so most have the folder of the one before.
    mov rdx, [rbp+.folder+Buf.len]
    cmp rdx, [rbp+.last+Buf.len]
    jne .create
    ccall memcmp, [rbp+.folder+Buf.ptr], [rbp+.last+Buf.ptr], rdx
    test eax, eax
    jz .parent
.create:
    ccall create_folder_, [rbp+.folder+Buf.ptr]
    test rax, rax
    jnz .out
    mov qword [rbp+.last+Buf.len], 0
    ccall buf_put, &rbp+.last, [rbp+.folder+Buf.ptr], [rbp+.folder+Buf.len]
    jmp .parent
.ok:
    xor eax, eax
.out:
    mov rbx, rax
    ccall buf_free, &rbp+.folder
    ccall buf_free, &rbp+.last
    mov rax, rbx
    done
endproc

; For each_chunk_: note every chunk that is not in place.
proc missing_each_
    frame rbx, r12
    test rcx, rcx
    jnz .end
    mov rbx, r8
    mov r12, r9
    ccall buf_alloc, rdi, 16
    mov [rax], rbx
    mov [rax+8], r12
.end:
    done
endproc

; download(package, output, jobs, servers, nservers, previous, progress, &summary)
; -> Err. Download every file of every depot in `package` that is not
; already in `output`, from the servers given as an array of URLs.
; `previous` is an earlier check of the same folder, or 0.
proc download
    lvar .plan, Plan_size
    lvar .work, Work_size
    lvar .stale, Buf_size
    lvar .missing, Buf_size         ; the (target, chunk) pairs not on disk
    lvar .queue, Buf_size
    lvar .twins, Buf_size
    lvar .queued, Map_size          ; SHA-1 -> the number of its Item
    lvar .moved, Buf_size           ; the pairs copied into place
    lvar .text, Buf_size
    lvar .package
    lvar .output
    lvar .jobs
    lvar .servers
    lvar .nservers
    lvar .previous
    lvar .summary
    lvar .removed
    lvar .touched                   ; a byte for each target whose file was written to
    lvar .slots
    lvar .started
    lvar .fetching
    lvar .fetch_time
    lvar .to_fetch
    lvar .chunks
    lvar .cut
    lvar .paused
    frame rbx, r12, r13, r14, r15
    mov [rbp+.package], rdi
    mov [rbp+.output], rsi
    mov [rbp+.jobs], rdx
    mov [rbp+.servers], rcx
    mov [rbp+.nservers], r8
    mov [rbp+.previous], r9
    mov r14, [rbp+16]
    mov rax, [rbp+24]
    mov [rbp+.summary], rax
    ccall memset, rax, 0, Summary_size
    lea rdi, [rbp+.plan]
    ccall memset, rdi, 0, Plan_size
    lea rdi, [rbp+.work]
    ccall memset, rdi, 0, Work_size
    zero3 rbp+.stale
    zero3 rbp+.missing
    zero3 rbp+.queue
    zero3 rbp+.twins
    zero4 rbp+.queued
    zero3 rbp+.moved
    zero3 rbp+.text
    mov [rbp+.touched], rax
    mov [rbp+.slots], rax
    xor ebx, ebx                    ; the OnDisk, once there is one
    cmp qword [rbp+.nservers], 0
    jne .plan_it
    ccall err_make, 0, "no content servers"
    jmp .out
.plan_it:
    ccall plan_, [rbp+.package], [rbp+.output], &rbp+.plan
    test rax, rax
    jnz .out
    mov r12, [rbp+.plan+Plan.targets+Buf.ptr]
    mov r13, [rbp+.plan+Plan.targets+Buf.len]
    shr r13, TARGET_SHIFT
    mov rax, [rbp+.plan+Plan.folders+Buf.len]
    shr rax, 3
    ccall log_fmt, "download: %q, %u folders, %u files, %u workers, %u servers", [rbp+.output], rax, r13, [rbp+.jobs], [rbp+.nservers]
    ccall create_folder_, [rbp+.output]
    test rax, rax
    jnz .out
    ccall progress_log, r14, "Output: %s", [rbp+.output]
    ; Before the list of installed files is brought up to this version.
    ccall installed_updating, [rbp+.output], [rbp+.package]
    mov [r14+Progress.update], eax
    ; Before the new folders are made: one may be where an old file is.
    ccall installed_begin, [rbp+.output], [rbp+.package], r14, &rbp+.stale, &rbp+.removed
    test rax, rax
    jnz .out
    ccall make_folders_, &rbp+.plan
    test rax, rax
    jnz .out
    mov rdi, [rbp+.summary]
    mov [rdi+Summary.files], r13
    xor eax, eax
    xor ecx, ecx
    xor esi, esi
.size:
    cmp rcx, r13
    jae .sized
    mov rdx, rcx
    shl rdx, TARGET_SHIFT
    mov rdx, [r12+rdx+Target.entry]
    add rax, [rdx+Entry.size]
    mov edx, [rdx+Entry.nchunks]
    add rsi, rdx
    inc rcx
    jmp .size
.sized:
    mov [rdi+Summary.bytes], rax
    mov [r14+Progress.total], rax
    mov [rbp+.chunks], rsi
    call now_ns
    mov [rbp+.started], rax

    ccall check_files_, r12, r13, [rbp+.previous], r14, &rbp+.cut
    test rax, rax
    jnz .out
    mov rbx, [rbp+.cut]
    test rbx, rbx
    jnz .checked
    ccall progress_log, r14, "Paused while checking what is already downloaded."
    mov rax, [rbp+.summary]
    mov qword [rax+Summary.paused], 1
    xor eax, eax
    jmp .out
.checked:
    mov rax, [r14+Progress.done]
    test rax, rax
    jz .local
    mov rcx, [rbp+.summary]
    ccall progress_log, r14, "Already downloaded: %H of %H.", rax, [rcx+Summary.bytes]
.local:
    ; What an older version has elsewhere is copied before anything is
    ; downloaded, as a download may overwrite it.
    mov dword [r14+Progress.local], 1
    lea rdi, [r13+1]
    ccall calloc, rdi, 1
    test rax, rax
    jz oom
    mov [rbp+.touched], rax
    mov rcx, [rbp+.stale+Buf.len]
    shr rcx, 3
    ccall find_elsewhere_, r12, r13, [rbp+.stale+Buf.ptr], rcx, rbx, r14
    test eax, eax
    jz .moved_done
    mov rax, [r14+Progress.elsewhere]
    test rax, rax
    jz .relocate
    ccall progress_log, r14, "Another %H is in the folder, but not where this version has it. Copying it into place instead of downloading it.", rax
.relocate:
    ccall relocate_, r12, r13, rbx, r14, &rbp+.moved
    test rax, rax
    jnz .out
    xor r15d, r15d
.moved_next:
    cmp r15, [rbp+.moved+Buf.len]
    jae .moved_done
    mov rax, [rbp+.moved+Buf.ptr]
    mov rsi, [rax+r15]
    mov rcx, [rbp+.touched]
    mov byte [rcx+rsi], 1
    shl rsi, TARGET_SHIFT
    add rsi, r12
    ccall ondisk_add_, rbx, rsi, [rax+r15+8]
    add r15, 16
    jmp .moved_next
.moved_done:
    cmp dword [r14+Progress.stop], 0
    jne .not_local
    ; What could not be copied after all is downloaded.
    mov qword [r14+Progress.elsewhere], 0
    ; Nothing more is wanted from the files this version no longer has.
    ; Removing the last file of a folder removes the folder too, so make
    ; the new version's folders again.
    ccall installed_finish, [rbp+.output], [rbp+.package], [rbp+.removed], r14
    test rax, rax
    jnz .out
    ccall make_folders_, &rbp+.plan
    test rax, rax
    jnz .out
.not_local:
    mov dword [r14+Progress.local], 0

    ; What is left to fetch. A chunk missing in several places is fetched
    ; once and written to each.
    ccall each_chunk_, r12, r13, rbx, &missing_each_, &rbp+.missing
    mov rax, [rbp+.missing+Buf.len]
    shr rax, 4
    mov rcx, [rbp+.chunks]
    sub rcx, rax
    mov rdx, [rbp+.summary]
    mov [rdx+Summary.reused], rcx
    lea rdi, [r13+1]
    ccall calloc, rdi, Slot_size
    test rax, rax
    jz oom
    mov [rbp+.slots], rax
    mov qword [rbp+.to_fetch], 0
    xor r15d, r15d
.queue_next:
    cmp r15, [rbp+.missing+Buf.len]
    jae .queued_all
    mov rax, [rbp+.missing+Buf.ptr]
    mov rcx, [rax+r15]              ; the target's number
    imul rdx, rcx, Slot_size
    add rdx, [rbp+.slots]
    inc qword [rdx+Slot.remaining]
    shl rcx, TARGET_SHIFT
    mov rcx, [r12+rcx+Target.entry]
    imul rdx, [rax+r15+8], Chunk_size
    add rdx, [rcx+Entry.chunks]
    mov [rbp+.cut], rdx             ; the chunk
    ccall map_entry, &rbp+.queued, rdx, 20
    test rdx, rdx
    jz .twin
    mov rcx, [rbp+.queue+Buf.len]
    shr rcx, ITEM_SHIFT
    mov [rax+MAP_VAL], rcx
    mov rcx, [rbp+.cut]
    mov ecx, [rcx+Chunk.size]
    add [rbp+.to_fetch], rcx
    ccall buf_alloc, &rbp+.queue, Item_size
    jmp .place
.twin:
    mov rax, [rax+MAP_VAL]
    mov [rbp+.cut], rax             ; the number of its Item
    mov rax, [rbp+.twins+Buf.len]
    xor edx, edx
    mov ecx, Twin_size
    div rcx
    inc rax                         ; the new Twin's number, plus 1
    mov rcx, [rbp+.cut]
    shl rcx, ITEM_SHIFT
    add rcx, [rbp+.queue+Buf.ptr]
    mov rdx, [rcx+Item.last]
    mov [rcx+Item.last], rax
    test rdx, rdx
    jnz .after
    mov [rcx+Item.twins], rax
    jmp .twin_new
.after:
    dec rdx
    imul rdx, rdx, Twin_size
    add rdx, [rbp+.twins+Buf.ptr]
    mov [rdx+Twin.next], rax
.twin_new:
    ccall buf_alloc, &rbp+.twins, Twin_size
.place:
    mov rdx, [rbp+.missing+Buf.ptr]
    mov rcx, [rdx+r15]
    mov [rax], rcx
    mov rcx, [rdx+r15+8]
    mov [rax+8], rcx
    add r15, 16
    jmp .queue_next
.queued_all:
    mov rax, [rbp+.queue+Buf.len]
    shr rax, ITEM_SHIFT
    mov [rbp+.work+Work.nqueue], rax
    mov rcx, [rbp+.missing+Buf.len]
    shr rcx, 4
    mov rdx, [rbp+.summary]
    mov r8, [rdx+Summary.reused]
    ccall log_fmt, "download: %u chunks to fetch (%u bytes) for %u places, %u already on disk", rax, [rbp+.to_fetch], rcx, r8
    mov [rbp+.work+Work.targets], r12
    mov rax, [rbp+.slots]
    mov [rbp+.work+Work.slots], rax
    mov rax, [rbp+.queue+Buf.ptr]
    mov [rbp+.work+Work.queue], rax
    mov rax, [rbp+.twins+Buf.ptr]
    mov [rbp+.work+Work.twins], rax
    mov rax, [rbp+.servers]
    mov [rbp+.work+Work.servers], rax
    mov rax, [rbp+.nservers]
    mov [rbp+.work+Work.nservers], rax
    mov [rbp+.work+Work.progress], r14
    call now_ns
    mov [rbp+.work+Work.reported], rax
    mov [rbp+.fetching], rax
    mov rdi, [rbp+.jobs]
    mov eax, 1
    test rdi, rdi
    cmovz rdi, rax
    ccall threads_run, rdi, &worker_, &rbp+.work
    ccall seconds_since_, [rbp+.fetching]
    mov [rbp+.fetch_time], rax
    call .close_slots               ; close the files of chunks left unfinished
    mov rax, [rbp+.work+Work.written+Buf.len]
    shr rax, 4
    mov r9d, [r14+Progress.stop]
    ccall log_fmt, "download: workers done after %.3fs; %u chunks written, %u failed, %u bytes received, stop %b", [rbp+.fetch_time], rax, [rbp+.work+Work.failed], [r14+Progress.received], r9

    mov rax, [rbp+.work+Work.fatal]
    test rax, rax
    jnz .out
    mov rax, [rbp+.work+Work.failed]
    test rax, rax
    jz .written
    ccall err_make, 0, "%u chunks could not be downloaded; try again to fetch them", rax
    jmp .out
.written:
    mov rax, [rbp+.work+Work.written+Buf.len]
    shr rax, 4
    mov rcx, [rbp+.summary]
    mov [rcx+Summary.fetched], rax
    xor r15d, r15d
.written_next:
    cmp r15, [rbp+.work+Work.written+Buf.len]
    jae .tidy
    mov rax, [rbp+.work+Work.written+Buf.ptr]
    mov rsi, [rax+r15]
    mov rcx, [rbp+.touched]
    mov byte [rcx+rsi], 1
    shl rsi, TARGET_SHIFT
    add rsi, r12
    ccall ondisk_add_, rbx, rsi, [rax+r15+8]
    add r15, 16
    jmp .written_next
.tidy:
    mov eax, [r14+Progress.stop]
    mov [rbp+.paused], rax
    test eax, eax
    jnz .restat
    xor r15d, r15d
.tidy_next:
    cmp r15, r13
    jae .restat
    mov rdi, r15
    shl rdi, TARGET_SHIFT
    add rdi, r12
    ccall tidy_, rdi, &rbp+.cut
    test rax, rax
    jnz .tidy_failed
    cmp qword [rbp+.cut], 0
    je .tidied
    mov rax, r15
    shl rax, TARGET_SHIFT
    mov rcx, [r12+rax+Target.entry]
    ccall log_fmt, "download: cut %q to %u bytes", [r12+rax+Target.path], [rcx+Entry.size]
    mov rcx, [rbp+.touched]
    mov byte [rcx+r15], 1
.tidied:
    inc r15
    jmp .tidy_next
.tidy_failed:
    shl r15, TARGET_SHIFT
    ccall err_make, rax, "could not finish %s", [r12+r15+Target.path]
    jmp .out
.restat:
    xor r15d, r15d
.restat_next:
    cmp r15, r13
    jae .restated
    mov rcx, [rbp+.touched]
    inc r15
    cmp byte [rcx+r15-1], 0
    je .restat_next
    lea rsi, [r15-1]
    shl rsi, TARGET_SHIFT
    add rsi, r12
    ccall ondisk_restat_, rbx, rsi
    test rax, rax
    jz .restat_next
    dec r15
    shl r15, TARGET_SHIFT
    ccall err_make, rax, "could not read %s", [r12+r15+Target.path]
    jmp .out
.restated:
    cmp qword [rbp+.paused], 0
    je .complete
    ccall progress_log, r14, "Paused. What is on disk is kept; resuming downloads the rest."
    mov rax, [rbp+.summary]
    mov qword [rax+Summary.paused], 1
    jmp .hand_over
.complete:
    ccall installed_complete, [rbp+.output], [rbp+.package]
    test rax, rax
    jnz .out
    ccall seconds_since_, [rbp+.started]
    movq xmm0, rax
    cvttsd2si r8, xmm0
    mov r15, [rbp+.summary]
    ccall buf_fmt, &rbp+.text, "Complete: %u files, %H in %T.", [r15+Summary.files], [r15+Summary.bytes], r8
    mov rax, [r15+Summary.fetched]
    add rax, [r15+Summary.reused]
    cmp qword [r15+Summary.fetched], 0
    jne .fetched
    ccall progress_log, r14, "%s Nothing to download; all %u chunks were already on disk.", [rbp+.text+Buf.ptr], rax
    jmp .hand_over
.fetched:
    mov [rbp+.cut], rax             ; how many chunks in all
    mov rax, [r14+Progress.received]
    cvtsi2sd xmm0, rax
    movq xmm1, [rbp+.fetch_time]
    maxsd xmm1, [.least]
    divsd xmm0, xmm1
    cvttsd2si r8, xmm0
    ccall progress_log, r14, "%s Downloaded %H at %H/s on average; %u of %u chunks were already on disk.", [rbp+.text+Buf.ptr], rax, r8, [r15+Summary.reused], [rbp+.cut]
.hand_over:
    mov rax, [rbp+.summary]
    mov [rax+Summary.on_disk], rbx
    xor ebx, ebx
    xor eax, eax
.out:
    mov r15, rax
    ccall ondisk_release, rbx
    call .close_slots
    ccall free, [rbp+.slots]
    ccall free, [rbp+.touched]
    ccall plan_free_, &rbp+.plan
    ccall strings_free, &rbp+.stale
    ccall buf_free, &rbp+.missing
    ccall buf_free, &rbp+.queue
    ccall buf_free, &rbp+.twins
    ccall buf_free, &rbp+.moved
    ccall buf_free, &rbp+.text
    ccall buf_free, &rbp+.work+Work.written
    ccall map_free, &rbp+.queued
    mov rax, r15
    done

; Close the files the workers left open: those of chunks left unfinished.
.close_slots:
    push r15
    xor r15d, r15d
.close_next:
    mov rax, [rbp+.slots]
    test rax, rax
    jz .closed
    cmp r15, r13
    jae .closed
    imul rcx, r15, Slot_size
    inc r15
    xor edi, edi
    xchg rdi, [rax+rcx+Slot.file]
    test rdi, rdi
    jz .close_next
    dec rdi
    call close wrt ..plt
    jmp .close_next
.closed:
    pop r15
    ret
    rodata
    align 8
.least: dq 0.001
endproc
