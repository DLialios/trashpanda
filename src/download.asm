; download.asm - the download engine. Every chunk is written straight into
; its file at its offset, so resuming needs no state: a run first checks
; which chunks are already on disk with the right SHA-1, then copies into
; place the chunks that an older version has somewhere else, then fetches
; the rest.
;
; This file has what a run starts with: the servers, where each file goes,
; what is on disk already. download_moved.asm finds and copies what an older
; version has elsewhere, and download_fetch.asm fetches the rest.

%define MODULE_DOWNLOAD
%include "download.inc"

section .data
    align 8
; Pause before the second round of retries; it doubles for the third.
global download_retry_delay_ms:data hidden
download_retry_delay_ms:    dq 4000
; A server that takes longer than this to connect, or then goes this long
; without sending a byte, is given up on and the next one tried. Without it
; a hung connection held up the run, and a pause, for two minutes.
global download_stall_ms:data hidden
download_stall_ms:          dq 10000

section .rodata
server_list:    db "https://api.steampowered.com/IContentServerDirectoryService/"
                db "GetServersForSteamPipe/v1/?cell_id=0&max_servers=20", 0
servers_failed: db "could not get the list of download servers from Steam", 0
    align 8
billion:        dq 1000000000.0

section .text

; seconds_since_(ns) -> the time since now_ns() gave `ns`, in seconds, as
; the bits of a double: what %f takes.
proc seconds_since_
    frame rbx
    mov rbx, rdi
    call now_ns
    sub rax, rbx
    cvtsi2sd xmm0, rax
    divsd xmm0, [billion]
    movq rax, xmm0
    done
endproc

; depot_ids_fmt(buf, package): append the depots' IDs as "[1, 2, 3]".
proc depot_ids_fmt
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    ccall buf_putc, rbx, '['
    xor r13d, r13d
.next:
    cmp r13, [r12+Package.ndepots]
    jae .end
    test r13, r13
    jz .first
    ccall buf_puts, rbx, ", "
.first:
    mov rax, [r12+Package.depots]
    mov rax, [rax+r13*8]
    mov eax, [rax+Depot.id]
    ccall buf_fmt, rbx, "%u", rax
    inc r13
    jmp .next
.end:
    ccall buf_putc, rbx, ']'
    done
endproc

; ---------------------------------------------------------------------------
; What a package holds, and the servers that have it

; describe(package, lines): a line for the app, if the package names it, and
; one per depot, appended to the Buf `lines` as C strings to free().
proc describe
    lvar .line, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    zero3 rbp+.line
    cmp dword [rbx+Package.has_app], 0
    je .depots
    mov eax, [rbx+Package.app]
    ccall buf_fmt, &rbp+.line, "App %u", rax
    mov rax, [rbx+Package.app_name]
    test rax, rax
    jz .build
    ccall buf_fmt, &rbp+.line, ": %s", rax
.build:
    mov rax, [rbx+Package.build]
    test rax, rax
    jz .app_done
    ccall buf_fmt, &rbp+.line, ", build %s", rax
.app_done:
    ccall buf_take, &rbp+.line
    ccall buf_push8, r12, rax
.depots:
    xor r13d, r13d
.depot:
    cmp r13, [rbx+Package.ndepots]
    jae .end
    mov rax, [rbx+Package.depots]
    mov r14, [rax+r13*8]
    inc r13
    mov eax, [r14+Depot.id]
    ccall buf_fmt, &rbp+.line, "Depot %u (manifest %u", rax, [r14+Depot.manifest]
    cmp dword [r14+Depot.has_created], 0
    je .files
    ccall buf_fmt, &rbp+.line, ", %D", [r14+Depot.created]
.files:
    ccall buf_fmt, &rbp+.line, "): %u files, %H", [r14+Depot.files], [r14+Depot.size]
    mov rax, [r14+Depot.name]
    test rax, rax
    jz .push
    ccall buf_fmt, &rbp+.line, " - %s", rax
.push:
    ccall buf_take, &rbp+.line
    ccall buf_push8, r12, rax
    jmp .depot
.end:
    done
endproc

; download_agent() -> an Http that gives up on a server which takes longer
; than the stall time to connect or then sends nothing for that long, and on
; any request after two minutes.
proc download_agent
    frame
    mov rdi, [download_stall_ms]
    lea rax, [rdi+999]
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov rsi, rax
    mov edx, 120
    call http_new
    done
endproc

; parse_servers(json, length, urls) -> Err. Append to the Buf `urls` the
; servers of Steam's answer that anyone may use over HTTPS, as "https://host"
; strings to free(): at most eight, each once.
proc parse_servers
    lvar .arena, Arena_size
    lvar .url, Buf_size
    lvar .start
    lvar .value
    frame rbx, r12, r13, r14, r15
    mov rbx, rdx
    zero3 rbp+.arena
    zero3 rbp+.url
    mov rax, [rbx+Buf.len]
    mov [rbp+.start], rax
    ccall json_parse, rdi, rsi, &rbp+.arena
    test rax, rax
    jnz .parsed
    ccall err_make, 0, "invalid JSON at byte %u", rdx
    jmp .out
.parsed:
    ccall json_get, rax, "response"
    ccall json_get, rax, "servers"
    mov r12, rax
    ccall json_type, r12
    cmp eax, JSON_ARRAY
    je .array
    ccall err_make, 0, "unexpected server list"
    jmp .out
.array:
    ccall json_len, r12
    mov r13, rax
    xor r14d, r14d
.server:
    cmp r14, r13
    jae .truncate
    ccall json_at, r12, r14
    mov r15, rax
    inc r14
    ; A server kept for certain apps is not for everyone.
    ccall json_get, r15, "allowed_app_ids"
    mov [rbp+.value], rax
    ccall json_type, rax
    cmp eax, JSON_ARRAY
    jne .type
    ccall json_len, [rbp+.value]
    test rax, rax
    jnz .server
.type:
    ccall json_get, r15, "type"
    ccall json_str, rax
    test rax, rax
    jz .server
    mov [rbp+.value], rax
    ccall strcmp, rax, "SteamCache"
    test eax, eax
    jz .https
    ccall strcmp, [rbp+.value], "CDN"
    test eax, eax
    jnz .server
.https:
    ccall json_get, r15, "https_support"
    ccall json_str, rax
    test rax, rax
    jz .server
    mov [rbp+.value], rax
    ccall strcmp, rax, "mandatory"
    test eax, eax
    jz .proxy
    ccall strcmp, [rbp+.value], "optional"
    test eax, eax
    jnz .server
.proxy:
    ccall json_get, r15, "use_as_proxy"
    ccall json_type, rax
    cmp eax, JSON_TRUE
    je .server
    ccall json_get, r15, "vhost"
    ccall json_str, rax
    test rax, rax
    jz .host
    cmp byte [rax], 0
    jne .have_host
.host:
    ccall json_get, r15, "host"
    ccall json_str, rax
    test rax, rax
    jz .server
.have_host:
    mov qword [rbp+.url+Buf.len], 0
    ccall buf_fmt, &rbp+.url, "https://%s", rax
    ; Each server once.
    mov r15, [rbp+.start]
.seen:
    cmp r15, [rbx+Buf.len]
    jae .new
    mov rax, [rbx+Buf.ptr]
    ccall strcmp, [rax+r15], [rbp+.url+Buf.ptr]
    add r15, 8
    test eax, eax
    jnz .seen
    jmp .server
.new:
    ccall buf_take, &rbp+.url
    ccall buf_push8, rbx, rax
    jmp .server
.truncate:
    mov rax, [rbx+Buf.len]
    sub rax, [rbp+.start]
    cmp rax, 8 * 8
    jbe .ok
    sub qword [rbx+Buf.len], 8
    mov rax, [rbx+Buf.ptr]
    add rax, [rbx+Buf.len]
    ccall free, [rax]
    jmp .truncate
.ok:
    xor eax, eax
.out:
    mov r12, rax
    ccall arena_free, &rbp+.arena
    ccall buf_free, &rbp+.url
    mov rax, r12
    done
endproc

; content_servers_(http, urls) -> Err. Ask Steam's public directory for
; content servers; no login is needed.
proc content_servers_
    lvar .body, Buf_size
    lvar .text, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    zero3 rbp+.body
    zero3 rbp+.text
    call now_ns
    mov r13, rax
    ccall log_fmt, "servers: GET %s", &server_list
    ccall http_get, rbx, &server_list, 10 << 20, &rbp+.body
    test rax, rax
    jnz .failed
    ccall buf_cstr, &rbp+.body
    call now_ns
    sub rax, r13
    xor edx, edx
    mov ecx, 1000000
    div rcx
    mov r13, rax
    ccall log_clip, [rbp+.body+Buf.ptr], [rbp+.body+Buf.len], 16 << 10
    mov r14, rax
    ccall http_status, rbx
    lea rsi, [.ok]
    lea rcx, [.other]
    cmp rax, 200
    cmovne rsi, rcx
    mov r8, rsi
    ccall log_fmt, "servers: %u%s after %u ms: %S", rax, r8, r13, [rbp+.body+Buf.ptr], r14
    ccall parse_servers, [rbp+.body+Buf.ptr], [rbp+.body+Buf.len], r12
    test rax, rax
    jnz .failed
    ccall buf_puts, &rbp+.text, "servers: usable ["
    xor r13d, r13d
.url:
    cmp r13, [r12+Buf.len]
    jae .logged
    test r13, r13
    jz .first
    ccall buf_puts, &rbp+.text, ", "
.first:
    mov rax, [r12+Buf.ptr]
    ccall buf_fmt, &rbp+.text, "%q", [rax+r13]
    add r13, 8
    jmp .url
.logged:
    ccall buf_putc, &rbp+.text, ']'
    ccall log_write, [rbp+.text+Buf.ptr]
    xor eax, eax
    cmp qword [r12+Buf.len], 0
    jne .out
    ccall err_make, 0, "Steam offered no usable download servers"
    jmp .out
.failed:
    ccall err_make, rax, "%s", &servers_failed
.out:
    mov rbx, rax
    ccall buf_free, &rbp+.body
    ccall buf_free, &rbp+.text
    mov rax, rbx
    done
    rodata
.ok:    db " OK", 0
.other: db 0
endproc

; ---------------------------------------------------------------------------
; Where each file goes

; same_content_(entry, entry) -> whether two files hold the same bytes: the
; same size, and the same chunks at the same offsets.
section .text
same_content_:
    mov rax, [rdi+Entry.size]
    cmp rax, [rsi+Entry.size]
    jne .no
    mov ecx, [rdi+Entry.nchunks]
    cmp ecx, [rsi+Entry.nchunks]
    jne .no
    mov rdi, [rdi+Entry.chunks]
    mov rsi, [rsi+Entry.chunks]
.next:
    test ecx, ecx
    jz .yes
    movdqu xmm0, [rdi]
    movdqu xmm1, [rsi]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .no
    mov eax, [rdi+16]
    cmp eax, [rsi+16]
    jne .no
    mov rax, [rdi+Chunk.offset]
    cmp rax, [rsi+Chunk.offset]
    jne .no
    mov eax, [rdi+Chunk.size]
    cmp eax, [rsi+Chunk.size]
    jne .no
    add rdi, Chunk_size
    add rsi, Chunk_size
    dec ecx
    jmp .next
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; plan_(package, output, plan) -> Err. Where every entry of `package` goes:
; the folders, then the files. Refuses unsafe paths and two different files
; at one path, and touches nothing on disk. The Plan is to be freed with
; plan_free_ whether or not this fails.
proc plan_
    lvar .path, Buf_size
    lvar .seen, Map_size
    lvar .depot
    lvar .entry
    lvar .copy
    lvar .slot
    lvar .other
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
    ccall memset, rbx, 0, Plan_size
    zero3 rbp+.path
    zero4 rbp+.seen
    xor r14d, r14d
.each_depot:
    cmp r14, [r12+Package.ndepots]
    jae .ok
    mov rax, [r12+Package.depots]
    mov rax, [rax+r14*8]
    mov [rbp+.depot], rax
    inc r14
    xor r15d, r15d
.each_entry:
    mov rax, [rbp+.depot]
    cmp r15, [rax+Depot.nentries]
    jae .each_depot
    imul rcx, r15, Entry_size
    add rcx, [rax+Depot.entries]
    mov [rbp+.entry], rcx
    inc r15
    ccall destination, r13, [rcx+Entry.name], &rbp+.path
    test rax, rax
    jnz .out
    ccall arena_dup, &rbx+Plan.arena, [rbp+.path+Buf.ptr], [rbp+.path+Buf.len]
    mov [rbp+.copy], rax
    mov rcx, [rbp+.entry]
    test dword [rcx+Entry.flags], FLAG_DIRECTORY
    jz .file
    ccall buf_push8, &rbx+Plan.folders, rax
    jmp .each_entry
.file:
    ; Depots may share folders, and files that are the same in each, as
    ; Team Fortress 2's do; but two different files at one path would
    ; corrupt each other.
    ccall map_entry, &rbp+.seen, [rcx+Entry.name], [rcx+Entry.namelen]
    test rdx, rdx
    jz .seen_before
    mov [rbp+.slot], rax
    ccall arena_alloc, &rbx+Plan.arena, 16
    mov rcx, [rbp+.slot]
    mov [rcx+MAP_VAL], rax
    mov rdx, [rbp+.depot]
    mov edx, [rdx+Depot.id]
    mov [rax], rdx
    mov rdx, [rbp+.entry]
    mov [rax+8], rdx
    ccall buf_alloc, &rbx+Plan.targets, Target_size
    mov rcx, [rbp+.copy]
    mov [rax+Target.path], rcx
    mov rcx, [rbp+.path+Buf.len]
    mov [rax+Target.pathlen], rcx
    mov rcx, [rbp+.entry]
    mov [rax+Target.entry], rcx
    mov rcx, [rbp+.depot]
    mov [rax+Target.depot], rcx
    jmp .each_entry
.seen_before:
    ; The path now counts as this depot's, whatever comes of it.
    mov rax, [rax+MAP_VAL]
    mov r8, [rax]
    mov rdi, [rax+8]
    mov rdx, [rbp+.depot]
    mov edx, [rdx+Depot.id]
    mov [rax], rdx
    mov rsi, [rbp+.entry]
    mov [rax+8], rsi
    mov [rbp+.other], r8
    cmp r8, rdx
    je .twice
    call same_content_
    test eax, eax
    jnz .each_entry                      ; the first depot's target writes it
    mov rax, [rbp+.depot]
    mov eax, [rax+Depot.id]
    mov rcx, [rbp+.entry]
    mov r8, [rcx+Entry.name]
    ccall err_make, 0, "depots %u and %u both contain %q; choose only one of them", [rbp+.other], rax, r8
    jmp .out
.twice:
    mov rcx, [rbp+.entry]
    ccall err_make, 0, "depot %u lists %q twice", [rbp+.other], [rcx+Entry.name]
    jmp .out
.ok:
    xor eax, eax
.out:
    mov r12, rax
    ccall buf_free, &rbp+.path
    ccall map_free, &rbp+.seen
    mov rax, r12
    done
endproc

; plan_free_(plan)
proc plan_free_
    frame rbx
    mov rbx, rdi
    ccall arena_free, &rbx+Plan.arena
    ccall buf_free, &rbx+Plan.folders
    ccall buf_free, &rbx+Plan.targets
    done
endproc

; create_folder_(path) -> Err. Make the folder and those above it.
proc create_folder_
    lvar .stat, STAT_SIZE
    frame rbx, r12
    mov rbx, rdi
    cmp byte [rbx], 0
    je .ok
    ; Nearly always it is there already, or only it is missing.
    ccall mkdir, rbx, 0o777
    test eax, eax
    jz .ok
    call __errno_location wrt ..plt
    mov r12d, [rax]
    cmp r12d, ENOENT
    je .parents
    cmp r12d, EEXIST
    jne .failed
    ccall stat, rbx, &rbp+.stat
    test eax, eax
    jnz .failed
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFDIR
    je .ok
.failed:
    ccall err_io, r12
    ccall err_make, rax, "could not create the folder %s", rbx
    done
.parents:
    ccall mkdir_p, rbx
    mov r12d, eax
    test eax, eax
    jnz .failed
.ok:
    xor eax, eax
    done
endproc

; ---------------------------------------------------------------------------
; OnDisk

; ondisk_new_() -> an empty OnDisk with one owner.
proc ondisk_new_
    frame
    ccall calloc, 1, OnDisk_size
    test rax, rax
    jz oom
    mov qword [rax+OnDisk.refs], 1
    done
endproc

; ondisk_ref(on_disk) -> on_disk, with one more owner.
section .text
public ondisk_ref
ondisk_ref:
    lock inc qword [rdi+OnDisk.refs]
    mov rax, rdi
    ret

; ondisk_release(on_disk): one owner fewer; the last frees it. Null is fine.
proc ondisk_release
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    lock dec qword [rbx+OnDisk.refs]
    jnz .end
    ccall map_free, &rbx+OnDisk.interned
    ccall map_free, &rbx+OnDisk.files
    ccall map_free, &rbx+OnDisk.elsewhere
    ccall map_free, &rbx+OnDisk.searched
    ccall map_free, &rbx+OnDisk.sought
    ccall arena_free, &rbx+OnDisk.arena
    ccall free, rbx
.end:
    done
endproc

; ondisk_intern_(on_disk, path) -> the OnDisk's own copy of the path, the
; same one every time.
proc ondisk_intern_
    lvar .slot
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    ccall strlen, r12
    mov r13, rax
    ccall map_entry, &rbx+OnDisk.interned, r12, r13
    test rdx, rdx
    jz .have
    mov [rbp+.slot], rax
    ccall arena_dup, &rbx+OnDisk.arena, r12, r13
    mov rcx, [rbp+.slot]
    mov [rcx+MAP_KEY], rax
    done
.have:
    mov rax, [rax+MAP_KEY]
    done
endproc

; ondisk_found_(on_disk, path, length) -> what was found of that file, or 0.
proc ondisk_found_
    frame
    add rdi, OnDisk.files
    call map_get
    test rax, rax
    jz .end
    mov rax, [rax+MAP_VAL]
.end:
    done
endproc

; ondisk_good_(found, chunk) -> 1 if that chunk of the file is in place.
; `found` may be 0, for a file that is not there.
section .text
public ondisk_good_
ondisk_good_:
    xor eax, eax
    test rdi, rdi
    jz .end
    cmp rsi, [rdi+Found.ngood]
    jae .end
    movzx eax, byte [rdi+Found.good+rsi]
.end:
    ret

; ondisk_blank_(on_disk, target) -> a Found for the target with no length,
; no time and no chunk in place, put in the OnDisk in place of any before.
proc ondisk_blank_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov rax, [r12+Target.entry]
    mov r13d, [rax+Entry.nchunks]
    lea rsi, [r13+Found_size]
    ccall arena_zalloc, &rbx+OnDisk.arena, rsi
    mov [rax+Found.ngood], r13
    mov rcx, [r12+Target.depot]
    mov edx, [rcx+Depot.id]
    mov [rax+Found.depot], rdx
    mov rdx, [rcx+Depot.manifest]
    mov [rax+Found.manifest], rdx
    mov r13, rax
    ccall ondisk_intern_, rbx, [r12+Target.path]
    ccall map_entry, &rbx+OnDisk.files, rax, [r12+Target.pathlen]
    mov [rax+MAP_VAL], r13
    mov rax, r13
    done
endproc

; ondisk_add_(on_disk, target, chunk): mark a chunk as written and correct.
proc ondisk_add_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall ondisk_found_, rbx, [r12+Target.path], [r12+Target.pathlen]
    test rax, rax
    jnz .mark
    ccall ondisk_blank_, rbx, r12
.mark:
    cmp r13, [rax+Found.ngood]
    jae .end
    mov byte [rax+Found.good+r13], 1
.end:
    done
endproc

; ondisk_restat_(on_disk, target) -> Err. Record the file's length and
; modification time as they are now, if the OnDisk knows the file.
proc ondisk_restat_
    lvar .stat, STAT_SIZE
    frame rbx, r12
    mov r12, rsi
    ccall ondisk_found_, rdi, [r12+Target.path], [r12+Target.pathlen]
    test rax, rax
    jz .end
    mov rbx, rax
    ccall stat, [r12+Target.path], &rbp+.stat
    test eax, eax
    jnz .failed
    mov rax, [rbp+.stat+ST_SIZE]
    mov [rbx+Found.len], rax
    mov qword [rbx+Found.has_mtime], 1
    mov rax, [rbp+.stat+ST_MTIME]
    mov [rbx+Found.mtime], rax
    mov rax, [rbp+.stat+ST_MTIME+8]
    mov [rbx+Found.mtime+8], rax
    xor eax, eax
.end:
    done
.failed:
    call err_errno
    done
endproc

; ondisk_else_(on_disk, sha) -> where that chunk was seen out of place, or 0.
proc ondisk_else_
    frame
    add rdi, OnDisk.elsewhere
    mov edx, 20
    call map_get
    test rax, rax
    jz .end
    mov rax, [rax+MAP_VAL]
.end:
    done
endproc

; ondisk_set_else_(on_disk, sha, path, offset): note that the chunk is in
; that file at that offset, in place of whatever was noted before.
proc ondisk_set_else_
    lvar .slot
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    ccall map_entry, &rbx+OnDisk.elsewhere, r12, 20
    mov r15, [rax+MAP_VAL]
    test rdx, rdx
    jz .set
    mov [rbp+.slot], rax
    ccall arena_alloc, &rbx+OnDisk.arena, Else_size
    mov r15, rax
    movdqu xmm0, [r12]
    movdqu [r15], xmm0
    mov eax, [r12+16]
    mov [r15+16], eax
    mov rcx, [rbp+.slot]
    mov [rcx+MAP_KEY], r15
    mov [rcx+MAP_VAL], r15
.set:
    mov [r15+Else.offset], r14
    ccall ondisk_intern_, rbx, r13
    mov [r15+Else.path], rax
    done
endproc

; ondisk_copy_(on_disk, previous): take over what an earlier check learnt
; of content that is out of place: where it is, which files were searched,
; and for what.
proc ondisk_copy_
    lvar .at
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    mov qword [rbp+.at], 0
.elsewhere:
    ccall map_iter, &r12+OnDisk.elsewhere, &rbp+.at
    test rax, rax
    jz .elsewhere_done
    mov rax, [rax+MAP_VAL]
    ccall ondisk_set_else_, rbx, rax, [rax+Else.path], [rax+Else.offset]
    jmp .elsewhere
.elsewhere_done:
    mov qword [rbp+.at], 0
.searched:
    ccall map_iter, &r12+OnDisk.searched, &rbp+.at
    test rax, rax
    jz .searched_done
    ccall ondisk_searched_add_, rbx, [rax+MAP_KEY]
    jmp .searched
.searched_done:
    mov qword [rbp+.at], 0
.sought:
    ccall map_iter, &r12+OnDisk.sought, &rbp+.at
    test rax, rax
    jz .end
    mov rdx, [rax+MAP_VAL]
    ccall ondisk_sought_add_, rbx, [rax+MAP_KEY], rdx
    jmp .sought
.end:
    done
endproc

; ondisk_searched_add_(on_disk, path): note that the file has been searched.
proc ondisk_searched_add_
    frame rbx, r12
    mov rbx, rdi
    ccall ondisk_intern_, rbx, rsi
    mov r12, rax
    ccall strlen, r12
    ccall map_entry, &rbx+OnDisk.searched, r12, rax
    done
endproc

; ondisk_searched_(on_disk, path, length) -> 1 if the file has been searched.
proc ondisk_searched_
    frame
    add rdi, OnDisk.searched
    call map_get
    test rax, rax
    setnz al
    movzx eax, al
    done
endproc

; ondisk_sought_add_(on_disk, sha, sum): note that the searched files were
; searched for this chunk.
proc ondisk_sought_add_
    lvar .slot
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall map_entry, &rbx+OnDisk.sought, r12, 20
    mov [rax+MAP_VAL], r13
    test rdx, rdx
    jz .end
    mov [rbp+.slot], rax
    ccall arena_dup, &rbx+OnDisk.arena, r12, 20
    mov rcx, [rbp+.slot]
    mov [rcx+MAP_KEY], rax
.end:
    done
endproc

; ---------------------------------------------------------------------------
; What is already downloaded

; What the threads of one check share.
struc Check
    .targets:   resq 1
    .queue:     resq 1              ; the (target, chunk) pairs to read, 16 bytes each
    .nqueue:    resq 1
    .next:      resq 1              ; the next pair nobody has taken
    .progress:  resq 1
    .err:       resq 1              ; the first error, which ends the check
    .mutex:     resb MUTEX_SIZE
    .matched:   resb Buf_size       ; the pairs whose content was right
endstruc

; check_files_(targets, count, previous, progress, &on_disk) -> Err. Read
; every chunk that the files on disk are long enough to hold, and note those
; with the right SHA-1, adding their size to progress.done. Files unchanged
; since `previous` was made (which may be 0) are not read again. `on_disk`
; is set to the new OnDisk, or to 0 if progress.stop cut the check short.
proc check_files_
    lvar .ctx, Check_size
    lvar .queue, Buf_size
    lvar .stat, STAT_SIZE
    lvar .started
    lvar .present
    lvar .reused
    lvar .ntargets
    lvar .out
    lvar .threads
    lvar .target
    lvar .old
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov [rbp+.ntargets], rsi
    mov r13, rdx
    mov r14, rcx
    mov [rbp+.out], r8
    mov qword [r8], 0
    call now_ns
    mov [rbp+.started], rax
    lea rdi, [rbp+.ctx]
    ccall memset, rdi, 0, Check_size
    zero3 rbp+.queue
    mov [rbp+.present], rax
    mov [rbp+.reused], rax
    call ondisk_new_
    mov rbx, rax
    test r13, r13
    jz .scan
    ccall ondisk_copy_, rbx, r13
.scan:
    xor r15d, r15d
.each_target:
    cmp r15, [rbp+.ntargets]
    jae .read
    mov rax, r15
    shl rax, TARGET_SHIFT
    add rax, r12
    mov [rbp+.target], rax
    ccall stat, [rax+Target.path], &rbp+.stat
    test eax, eax
    jz .stat_ok
    call __errno_location wrt ..plt
    mov edi, [rax]
    cmp edi, ENOENT
    je .next_target                 ; not downloaded yet
    call err_io
    mov rcx, [rbp+.target]
    ccall err_make, rax, "could not read %s", [rcx+Target.path]
    jmp .fail
.stat_ok:
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    jne .next_target
    inc qword [rbp+.present]
    test r13, r13
    jz .changed
    mov rcx, [rbp+.target]
    ccall ondisk_found_, r13, [rcx+Target.path], [rcx+Target.pathlen]
    test rax, rax
    jz .changed
    mov rcx, [rbp+.target]
    mov rdx, [rcx+Target.depot]
    mov esi, [rdx+Depot.id]
    cmp rsi, [rax+Found.depot]
    jne .changed
    mov rsi, [rdx+Depot.manifest]
    cmp rsi, [rax+Found.manifest]
    jne .changed
    mov rsi, [rbp+.stat+ST_SIZE]
    cmp rsi, [rax+Found.len]
    jne .changed
    cmp qword [rax+Found.has_mtime], 0
    je .changed
    mov rsi, [rbp+.stat+ST_MTIME]
    cmp rsi, [rax+Found.mtime]
    jne .changed
    mov rsi, [rbp+.stat+ST_MTIME+8]
    cmp rsi, [rax+Found.mtime+8]
    jne .changed
    ; Unchanged since the last check: what that found still holds.
    inc qword [rbp+.reused]
    mov [rbp+.old], rax
    mov rdx, [rcx+Target.entry]
    mov rsi, [rdx+Entry.chunks]
    mov ecx, [rdx+Entry.nchunks]
    mov rdx, [rax+Found.ngood]
    cmp rcx, rdx
    cmova rcx, rdx
    xor edx, edx
    xor edi, edi
.sum:
    cmp rdx, rcx
    jae .summed
    cmp byte [rax+Found.good+rdx], 0
    je .sum_next
    mov r8d, [rsi+Chunk.size]
    add rdi, r8
.sum_next:
    add rsi, Chunk_size
    inc rdx
    jmp .sum
.summed:
    lock add [r14+Progress.done], rdi
    ccall ondisk_blank_, rbx, [rbp+.target]
    mov rsi, [rbp+.old]
    mov rcx, [rsi+Found.len]
    mov [rax+Found.len], rcx
    mov rcx, [rsi+Found.has_mtime]
    mov [rax+Found.has_mtime], rcx
    mov rcx, [rsi+Found.mtime]
    mov [rax+Found.mtime], rcx
    mov rcx, [rsi+Found.mtime+8]
    mov [rax+Found.mtime+8], rcx
    mov rdx, [rax+Found.ngood]
    mov rcx, [rsi+Found.ngood]
    cmp rdx, rcx
    cmova rdx, rcx
    lea rdi, [rax+Found.good]
    add rsi, Found.good
    call memcpy wrt ..plt
    jmp .next_target
.changed:
    ccall ondisk_blank_, rbx, [rbp+.target]
    mov rcx, [rbp+.stat+ST_SIZE]
    mov [rax+Found.len], rcx
    mov qword [rax+Found.has_mtime], 1
    mov rcx, [rbp+.stat+ST_MTIME]
    mov [rax+Found.mtime], rcx
    mov rcx, [rbp+.stat+ST_MTIME+8]
    mov [rax+Found.mtime+8], rcx
    ; It changed, so it may hold other content now.
    mov rcx, [rbp+.target]
    ccall map_del, &rbx+OnDisk.searched, [rcx+Target.path], [rcx+Target.pathlen]
    ; Read the chunks the file is long enough to hold.
    mov qword [rbp+.old], 0
.queue_chunk:
    mov rcx, [rbp+.target]
    mov rcx, [rcx+Target.entry]
    mov rdx, [rbp+.old]
    mov eax, [rcx+Entry.nchunks]
    cmp rdx, rax
    jae .next_target
    inc qword [rbp+.old]
    imul rax, rdx, Chunk_size
    add rax, [rcx+Entry.chunks]
    mov ecx, [rax+Chunk.size]
    add rcx, [rax+Chunk.offset]
    cmp rcx, [rbp+.stat+ST_SIZE]
    ja .queue_chunk
    ccall buf_alloc, &rbp+.queue, 16
    mov [rax], r15
    mov rdx, [rbp+.old]
    dec rdx
    mov [rax+8], rdx
    jmp .queue_chunk
.next_target:
    inc r15
    jmp .each_target

.read:
    ; Disks are slow with many readers at once, so use a few threads.
    call cpu_count
    mov ecx, 8
    cmp rax, rcx
    cmova rax, rcx
    mov [rbp+.threads], rax
    xor r8d, r8d
    test r13, r13
    jz .log
    mov r8, [r13+OnDisk.files+Map.count]
.log:
    mov rax, [rbp+.queue+Buf.len]
    shr rax, 4
    mov [rbp+.ctx+Check.nqueue], rax
    ccall log_fmt, "check: %u files, %u on disk, %u of those unchanged since the last check (%u files known from it); reading %u chunks with %u threads", [rbp+.ntargets], [rbp+.present], [rbp+.reused], r8, rax, [rbp+.threads]
    mov [rbp+.ctx+Check.targets], r12
    mov rax, [rbp+.queue+Buf.ptr]
    mov [rbp+.ctx+Check.queue], rax
    mov [rbp+.ctx+Check.progress], r14
    cmp qword [rbp+.ctx+Check.nqueue], 0
    je .threads_done
    ccall threads_run, [rbp+.threads], &check_worker_, &rbp+.ctx
.threads_done:
    mov rax, [rbp+.ctx+Check.err]
    test rax, rax
    jnz .fail
    ccall seconds_since_, [rbp+.started]
    mov r15, rax
    cmp dword [r14+Progress.stop], 0
    je .matched
    ccall log_fmt, "check: stopped after %.3fs", r15
    ccall ondisk_release, rbx
    xor eax, eax
    jmp .finish
.matched:
    mov rax, [rbp+.ctx+Check.matched+Buf.len]
    shr rax, 4
    ccall log_fmt, "check: %u of %u chunks read match; %u bytes already there; %.3fs", rax, [rbp+.ctx+Check.nqueue], [r14+Progress.done], r15
    xor r15d, r15d
.add:
    cmp r15, [rbp+.ctx+Check.matched+Buf.len]
    jae .added
    mov rax, [rbp+.ctx+Check.matched+Buf.ptr]
    mov rsi, [rax+r15]
    shl rsi, TARGET_SHIFT
    add rsi, r12
    ccall ondisk_add_, rbx, rsi, [rax+r15+8]
    add r15, 16
    jmp .add
.added:
    mov rax, [rbp+.out]
    mov [rax], rbx
    xor eax, eax
    jmp .finish
.fail:
    mov r15, rax
    ccall ondisk_release, rbx
    mov rax, r15
.finish:
    mov r15, rax
    ccall buf_free, &rbp+.queue
    ccall buf_free, &rbp+.ctx+Check.matched
    mov rax, r15
    done
endproc

; One thread of a check: take pairs from the queue until none are left.
proc check_worker_
    lvar .data, Buf_size
    lvar .digest, 24
    lvar .t
    lvar .c
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    zero3 rbp+.data
    mov r14, -1                     ; the target whose file is open
    mov r15d, -1                    ; and the file
.next:
    mov rax, [rbx+Check.progress]
    cmp dword [rax+Progress.stop], 0
    jne .end
    cmp qword [rbx+Check.err], 0
    jne .end
    mov eax, 1
    lock xadd [rbx+Check.next], rax
    cmp rax, [rbx+Check.nqueue]
    jae .end
    shl rax, 4
    add rax, [rbx+Check.queue]
    mov rcx, [rax]
    mov [rbp+.t], rcx
    mov rdx, [rax+8]
    mov [rbp+.c], rdx
    mov r12, rcx
    shl r12, TARGET_SHIFT
    add r12, [rbx+Check.targets]    ; the target
    mov r13, [r12+Target.entry]
    imul rdx, rdx, Chunk_size
    mov r13, [r13+Entry.chunks]
    add r13, rdx                    ; the chunk
    cmp rcx, r14
    je .opened
    test r15d, r15d
    js .open
    ccall close, r15
.open:
    mov r14, -1
    vcall open, [r12+Target.path], O_RDONLY | O_CLOEXEC
    mov r15d, eax
    test eax, eax
    js .errno
    mov r14, [rbp+.t]
.opened:
    mov qword [rbp+.data+Buf.len], 0
    mov esi, [r13+Chunk.size]
    ccall buf_reserve, &rbp+.data, rsi
    mov edx, [r13+Chunk.size]
    ccall pread_exact, r15, rax, rdx, [r13+Chunk.offset]
    test eax, eax
    jnz .unreadable
    mov esi, [r13+Chunk.size]
    ccall sha1, [rbp+.data+Buf.ptr], rsi, &rbp+.digest
    movdqu xmm0, [rbp+.digest]
    movdqu xmm1, [r13]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .next
    mov eax, [rbp+.digest+16]
    cmp eax, [r13+16]
    jne .next
    mov eax, [r13+Chunk.size]
    mov rcx, [rbx+Check.progress]
    lock add [rcx+Progress.done], rax
    ccall pthread_mutex_lock, &rbx+Check.mutex
    ccall buf_alloc, &rbx+Check.matched, 16
    mov rcx, [rbp+.t]
    mov [rax], rcx
    mov rcx, [rbp+.c]
    mov [rax+8], rcx
    ccall pthread_mutex_unlock, &rbx+Check.mutex
    jmp .next
.errno:
    call err_errno
    jmp .error
.unreadable:
    ccall err_rw, rax
.error:
    ccall err_make, rax, "could not read %s", [r12+Target.path]
    mov rdx, rax
    xor eax, eax
    lock cmpxchg [rbx+Check.err], rdx
    jz .end
    ccall err_free, rdx
.end:
    test r15d, r15d
    js .closed
    ccall close, r15
.closed:
    ccall buf_free, &rbp+.data
    done
endproc

; download_check(package, output, previous, progress, &on_disk) -> Err. Find
; which chunks of `package` are already in `output` and add their size to
; progress.done, and the size of those that are there but out of place to
; progress.elsewhere, without writing anything. Files unchanged since
; `previous` was made are not read again. `on_disk` is set to 0 if
; progress.stop cut the check short.
proc download_check
    lvar .plan, Plan_size
    lvar .stale, Buf_size
    lvar .text, Buf_size
    lvar .on_disk
    lvar .out
    lvar .previous
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov [rbp+.previous], rdx
    mov r14, rcx
    mov [rbp+.out], r8
    mov qword [r8], 0
    zero3 rbp+.stale
    zero3 rbp+.text
    ccall plan_, r12, r13, &rbp+.plan
    test rax, rax
    jnz .out_err
    mov r15, [rbp+.plan+Plan.targets+Buf.ptr]
    mov rbx, [rbp+.plan+Plan.targets+Buf.len]
    shr rbx, TARGET_SHIFT           ; how many targets
    ; The size of it all.
    xor eax, eax
    xor ecx, ecx
.size:
    cmp rcx, rbx
    jae .sized
    mov rdx, rcx
    shl rdx, TARGET_SHIFT
    mov rdx, [r15+rdx+Target.entry]
    add rax, [rdx+Entry.size]
    inc rcx
    jmp .size
.sized:
    mov [r14+Progress.total], rax
    ccall installed_updating, r13, r12
    mov [r14+Progress.update], eax
    ccall buf_fmt, &rbp+.text, "check: %q, depots ", r13
    ccall depot_ids_fmt, &rbp+.text, r12
    mov eax, [r14+Progress.update]
    ccall buf_fmt, &rbp+.text, ", %u bytes, update %b", [r14+Progress.total], rax
    ccall log_write, [rbp+.text+Buf.ptr]
    ccall check_files_, r15, rbx, [rbp+.previous], r14, &rbp+.on_disk
    test rax, rax
    jnz .out_err
    cmp qword [rbp+.on_disk], 0
    je .out_err                     ; stopped; rax is 0
    ccall installed_leftovers, r13, r12, &rbp+.stale
    mov rcx, [rbp+.stale+Buf.len]
    shr rcx, 3
    ccall find_elsewhere_, r15, rbx, [rbp+.stale+Buf.ptr], rcx, [rbp+.on_disk], r14
    test eax, eax
    jz .cut_short
    mov rax, [rbp+.on_disk]
    mov rcx, [rbp+.out]
    mov [rcx], rax
    xor eax, eax
    jmp .out_err
.cut_short:
    ccall ondisk_release, [rbp+.on_disk]
    xor eax, eax
.out_err:
    mov r12, rax
    ccall plan_free_, &rbp+.plan
    ccall strings_free, &rbp+.stale
    ccall buf_free, &rbp+.text
    mov rax, r12
    done
endproc

; strings_free(buf): free the C strings a Buf holds, and the Buf.
proc strings_free
    frame rbx, r12
    mov rbx, rdi
    xor r12d, r12d
.next:
    cmp r12, [rbx+Buf.len]
    jae .end
    mov rax, [rbx+Buf.ptr]
    ccall free, [rax+r12]
    add r12, 8
    jmp .next
.end:
    ccall buf_free, rbx
    done
endproc

; download_run(package, output, jobs, previous, progress, &summary) -> Err.
; Download all depots of `package` into `output`. `previous` is an earlier
; check of the same folder, or 0, which spares reading unchanged files again.
proc download_run
    lvar .lines, Buf_size
    lvar .servers, Buf_size
    lvar .hosts, Buf_size
    lvar .jobs
    lvar .previous
    lvar .summary
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov [rbp+.jobs], rdx
    mov [rbp+.previous], rcx
    mov r14, r8
    mov [rbp+.summary], r9
    ccall memset, r9, 0, Summary_size
    zero3 rbp+.lines
    zero3 rbp+.servers
    zero3 rbp+.hosts
    ccall describe, r12, &rbp+.lines
    xor r15d, r15d
.line:
    cmp r15, [rbp+.lines+Buf.len]
    jae .warnings
    mov rax, [rbp+.lines+Buf.ptr]
    ccall progress_log, r14, "%s", [rax+r15]
    add r15, 8
    jmp .line
.warnings:
    xor r15d, r15d
.warning:
    cmp r15, [r12+Package.nwarnings]
    jae .servers_get
    mov rax, [r12+Package.warnings]
    ccall progress_log, r14, "%s", [rax+r15*8]
    inc r15
    jmp .warning
.servers_get:
    call download_agent
    mov rbx, rax
    ccall content_servers_, rbx, &rbp+.servers
    mov r15, rax
    ccall http_free, rbx
    mov rax, r15
    test rax, rax
    jnz .out
    xor r15d, r15d
.host:
    cmp r15, [rbp+.servers+Buf.len]
    jae .hosts_done
    test r15, r15
    jz .host_first
    ccall buf_puts, &rbp+.hosts, ", "
.host_first:
    mov rax, [rbp+.servers+Buf.ptr]
    mov rbx, [rax+r15]
.strip:
    ccall strncmp, rbx, "https://", 8
    test eax, eax
    jnz .stripped
    add rbx, 8
    jmp .strip
.stripped:
    ccall buf_puts, &rbp+.hosts, rbx
    add r15, 8
    jmp .host
.hosts_done:
    ccall buf_cstr, &rbp+.hosts
    ccall progress_log, r14, "Servers (Steam picks them by your location): %s", rax
    mov rax, [rbp+.servers+Buf.len]
    shr rax, 3
    ccall download, r12, r13, [rbp+.jobs], [rbp+.servers+Buf.ptr], rax, [rbp+.previous], r14, [rbp+.summary]
.out:
    mov rbx, rax
    ccall strings_free, &rbp+.lines
    ccall strings_free, &rbp+.servers
    ccall buf_free, &rbp+.hosts
    mov rax, rbx
    done
endproc

; ---------------------------------------------------------------------------
; Download speed and time left, averaged over the last few seconds

; How far back the speed and time-left estimates look.
METER_WINDOW equ 10 * 1000000000

; meter_update(meter, progress, now, &rates): record the counters at `now`
; (as now_ns gives it) and estimate from the last few seconds. Time left is
; the content still to go at the rate content is being downloaded, so chunks
; found on disk do not distort it. A Meter starts as zeros, and its Buf is
; the caller's to free.
proc meter_update
    lvar .received
    lvar .fetched
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rax, [r12+Progress.received]
    mov [rbp+.received], rax
    mov rax, [r12+Progress.fetched]
    mov [rbp+.fetched], rax
    ccall buf_alloc, &rbx+Meter.samples, 24
    mov [rax], r13
    mov rcx, [rbp+.received]
    mov [rax+8], rcx
    mov rcx, [rbp+.fetched]
    mov [rax+16], rcx
.trim:
    mov rdx, [rbx+Meter.samples+Buf.len]
    cmp rdx, 2 * 24
    jbe .estimate
    mov rdi, [rbx+Meter.samples+Buf.ptr]
    mov rax, r13
    sub rax, [rdi+24]
    jb .estimate
    mov rcx, METER_WINDOW
    cmp rax, rcx
    jb .estimate
    sub rdx, 24
    mov [rbx+Meter.samples+Buf.len], rdx
    lea rsi, [rdi+24]
    call memmove wrt ..plt
    jmp .trim
.estimate:
    mov rdi, [rbx+Meter.samples+Buf.ptr]
    xor eax, eax
    mov [r14+Rates.has_speed], eax
    mov [r14+Rates.has_left], eax
    mov [r14+Rates.speed], rax
    mov [r14+Rates.left], rax
    mov rax, r13
    sub rax, [rdi]
    jae .seconds
    xor eax, eax
.seconds:
    cvtsi2sd xmm2, rax
    divsd xmm2, [billion]           ; the seconds the samples span
    ucomisd xmm2, [.one]
    jb .end
    ; The network's speed.
    xor ecx, ecx
    mov rax, [rbp+.received]
    sub rax, [rdi+8]
    cmovb rax, rcx
    cvtsi2sd xmm0, rax
    divsd xmm0, xmm2
    movsd [r14+Rates.speed], xmm0
    mov dword [r14+Rates.has_speed], 1
    ; What is left, at the rate content is fetched.
    mov rax, [rbp+.fetched]
    sub rax, [rdi+16]
    cmovb rax, rcx
    cvtsi2sd xmm1, rax
    divsd xmm1, xmm2
    mov rax, [r12+Progress.total]
    sub rax, [r12+Progress.done]
    cmovb rax, rcx
    test rax, rax
    jz .none_left
    pxor xmm3, xmm3
    ucomisd xmm1, xmm3
    jbe .end
    cvtsi2sd xmm0, rax
    divsd xmm0, xmm1
    movsd [r14+Rates.left], xmm0
.none_left:
    mov dword [r14+Rates.has_left], 1
.end:
    done
    rodata
    align 8
.one:   dq 1.0
endproc

; rates_speed_text(rates, text): "48.2 MiB/s", or "--" for the first second.
proc rates_speed_text
    frame rbx
    mov rbx, rsi
    cmp dword [rdi+Rates.has_speed], 0
    jne .known
    mov dword [rbx], '--'
    done
.known:
    cvttsd2si rsi, [rdi+Rates.speed]
    ccall human_into, rbx, rsi
    cdqe
    mov dword [rbx+rax], '/s'
    done
endproc

; rates_left_text(rates, text): "6m 15s", or "--" while nothing is being
; downloaded.
proc rates_left_text
    frame rbx
    mov rbx, rsi
    cmp dword [rdi+Rates.has_left], 0
    jne .known
    mov dword [rbx], '--'
    done
.known:
    movsd xmm0, [rdi+Rates.left]
    addsd xmm0, [.half]
    cvttsd2si rsi, xmm0
    ccall duration_into, rbx, rsi
    done
    rodata
    align 8
.half:  dq 0.5
endproc
