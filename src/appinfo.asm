; appinfo.asm - Steam's record of an app: its name, and the tags on each
; depot that say who the depot is for. The package does not hold the
; record, and Steam serves it only over its own client protocol, so it
; comes from a third-party mirror that serves it as JSON to anyone.
;
; Layouts and the rules of ownership are in model.inc.

%define MODULE_APPINFO
%include "defs.inc"
%include "model.inc"

cextern strndup, pthread_detach

; Largest answer accepted. Train Simulator's record, with 1,320 DLC, is 280 KiB.
APPINFO_LIMIT equ 16 << 20

; The mirror at a base URL.
struc Mirror
    .base:      resq 1              ; malloc'd, without a slash at the end
    .http:      resq 1
endstruc

; Looking up an app and its DLC's names on a thread of its own. The window
; and the thread each hold it; the last to let go frees it.
struc Lookup
    .refs:      resq 1
    .stop:      resq 1              ; set when the window lets go
    .done:      resq 1              ; set once the window has taken everything
    .finished:  resq 1              ; set when the thread ends
    .mutex:     resb MUTEX_SIZE
    .queue:     resb Buf_size       ; the Founds, in the order they were found
    .taken:     resq 1              ; how many of them the window has taken
    .mirror:    resq 1
    .app:       resq 1
    .depots:    resq 1              ; malloc'd u32 array
    .ndepots:   resq 1
endstruc

section .text

; ---------------------------------------------------------------------------
; Reading the mirror's answer

; trim_(text, length) -> rax: the text without the white space at either
; end; rdx: its length.
trim_:
    mov rax, rdi
    mov rdx, rsi
.lead:
    test rdx, rdx
    jz .end
    movzx ecx, byte [rax]
    cmp cl, ' '
    je .lead_skip
    sub cl, 9
    cmp cl, 4
    ja .trail
.lead_skip:
    inc rax
    dec rdx
    jmp .lead
.trail:
    movzx ecx, byte [rax+rdx-1]
    cmp cl, ' '
    je .trail_skip
    sub cl, 9
    cmp cl, 4
    ja .end
.trail_skip:
    dec rdx
    jmp .trail
.end:
    ret

; json_text_(value) -> rax: the text of a JSON string without the space
; round it, or 0 if the value is not a string or nothing is left; rdx: its
; length. Every value in a record is a string, and any may be missing.
proc json_text_
    frame
    call json_str
    test rax, rax
    jz .none
    mov rdi, rax
    mov rsi, rdx
    call trim_
    test rdx, rdx
    jnz .end
.none:
    xor eax, eax
    xor edx, edx
.end:
    done
endproc

; json_number_(value, &number) -> 1 if the value is text that is a number.
proc json_number_
    frame rbx
    mov rbx, rsi
    call json_text_
    test rax, rax
    jz .end
    ccall parse_u64, rax, rdx, rbx
.end:
    done
endproc

; known_(kind) -> 1 if it is one of the tags under a depot's `config` that
; this program knows.
proc known_
    frame rbx, r12
    mov rbx, rdi
    lea r12, [.known]
.next:
    cmp byte [r12], 0
    je .no
    ccall strcmp, rbx, r12
    test eax, eax
    jz .yes
.skip:
    cmp byte [r12], 0
    lea r12, [r12+1]
    jne .skip
    jmp .next
.yes:
    mov eax, 1
    done
.no:
    xor eax, eax
    done
    rodata
.known: db "oslist", 0, "osarch", 0, "language", 0, "lowviolence", 0, "optionaldlc", 0, 0
endproc

; oslist_(&tags, text, length): add the systems of an `oslist`, such as
; "windows,linux", to the tags. Names it does not know are passed over.
proc oslist_
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi+rdx]
.piece:
    mov r14, r12
.scan:
    cmp r12, r13
    jae .got
    cmp byte [r12], ','
    je .got
    inc r12
    jmp .scan
.got:
    mov rdi, r14
    mov rsi, r12
    sub rsi, r14
    call trim_
    ccall platform_from_steam, rax, rdx
    cmp eax, PLATFORM_NONE
    je .next
    mov esi, eax
    mov rdi, rbx
    call tags_add_system
.next:
    cmp r12, r13
    jae .end
    inc r12
    jmp .piece
.end:
    done
endproc

; appinfo_parse(json, length, app, &record) -> Err. Read the mirror's
; answer for `app` into a new Record. Every value in it is a string, and
; any of them may be missing; a record with nothing in it is no record.
proc appinfo_parse
    lvar .arena, Arena_size
    lvar .out
    lvar .app
    lvar .key, 24
    lvar .tags, Tags_size
    lvar .entry
    lvar .config
    lvar .number
    lvar .id
    lvar .member
    lvar .kind
    frame rbx, r12, r13, r14, r15
    mov [rbp+.out], rcx
    mov edx, edx
    mov [rbp+.app], rdx
    xor eax, eax
    mov [rbp+.arena+Arena.head], rax
    mov [rbp+.arena+Arena.cur], rax
    mov [rbp+.arena+Arena.end], rax
    ccall json_parse, rdi, rsi, &rbp+.arena
    test rax, rax
    jnz .parsed
    ccall err_make, 0, "invalid JSON at byte %u", rdx
    ccall err_make, rax, "the answer is not JSON"
    mov r13, rax
    jmp .failed
.parsed:
    mov rbx, rax
    ccall json_get, rbx, "status"
    ccall json_str, rax
    test rax, rax
    jz .no_record
    ccall strcmp, rax, "success"
    test eax, eax
    jnz .no_record
    vcall snprintf, &rbp+.key, 24, "%lu", [rbp+.app]
    ccall json_get, rbx, "data"
    ccall json_get, rax, &rbp+.key
    mov r12, rax                    ; the app's record
    ccall json_type, r12
    cmp eax, JSON_OBJECT
    jne .no_record
    ccall json_len, r12
    test rax, rax
    jz .no_record
    ccall calloc, 1, Record_size
    test rax, rax
    jz oom
    mov r13, rax                    ; the Record

    ; `depots` also holds `branches` and other keys that are not depots.
    ccall json_get, r12, "depots"
    mov r14, rax
    xor r15d, r15d
.depot:
    ccall json_len, r14
    cmp r15, rax
    jae .name
    ccall json_key, r14, r15
    test rax, rax
    jz .name                        ; `depots` is no object
    mov rdi, rax
.digit:
    movzx ecx, byte [rdi]
    test cl, cl
    jz .digits
    sub cl, '0'
    cmp cl, 9
    ja .depot_next
    inc rdi
    jmp .digit
.digits:
    mov rsi, rdi
    sub rsi, rax
    ccall parse_u32, rax, rsi, &rbp+.id
    test eax, eax
    jz .depot_next
    ccall json_at, r14, r15
    mov [rbp+.entry], rax
    ccall json_get, rax, "config"
    mov [rbp+.config], rax
    lea rdi, [rbp+.tags]
    xor eax, eax
    mov ecx, Tags_size / 8
    rep stosq

    ; The DLC it belongs to. The app's own ID marks no DLC: whoever has
    ; the app has it.
    ccall json_get, [rbp+.entry], "dlcappid"
    ccall json_number_, rax, &rbp+.number
    test eax, eax
    jnz .dlc
    ccall json_get, [rbp+.config], "optionaldlc"
    ccall json_number_, rax, &rbp+.number
    test eax, eax
    jz .systems
.dlc:
    mov rax, [rbp+.number]
    mov rcx, rax
    shr rcx, 32
    jnz .systems
    cmp rax, [rbp+.app]
    je .systems
    mov dword [rbp+.tags+Tags.has_dlc], 1
    mov [rbp+.tags+Tags.dlc], eax
.systems:
    ccall json_get, [rbp+.config], "oslist"
    ccall json_text_, rax
    test rax, rax
    jz .arch
    ccall oslist_, &rbp+.tags, rax, rdx
.arch:
    ccall json_get, [rbp+.config], "osarch"
    ccall json_text_, rax
    test rax, rax
    jz .language
    ccall intern_n, rax, rdx
    mov [rbp+.tags+Tags.arch], rax
.language:
    ccall json_get, [rbp+.config], "language"
    ccall json_text_, rax
    test rax, rax
    jz .low_violence
    ccall intern_n, rax, rdx
    mov [rbp+.tags+Tags.language], rax
.low_violence:
    ccall json_get, [rbp+.config], "lowviolence"
    ccall json_text_, rax
    test rax, rax
    jz .other
    cmp rdx, 1
    jne .other
    cmp byte [rax], '1'
    jne .other
    mov dword [rbp+.tags+Tags.low_violence], 1
.other:
    ; The tags of kinds this program does not know, as Steam wrote them.
    mov qword [rbp+.member], 0
.other_next:
    ccall json_key, [rbp+.config], [rbp+.member]
    test rax, rax
    jz .put
    mov [rbp+.kind], rax
    ccall known_, rax
    test eax, eax
    jnz .other_step
    ccall json_at, [rbp+.config], [rbp+.member]
    ccall json_text_, rax
    test rax, rax
    jz .other_step
    ccall intern_n, rax, rdx
    ccall tags_set_other, &rbp+.tags, [rbp+.kind], rax
.other_step:
    inc qword [rbp+.member]
    jmp .other_next
.put:
    lea rdi, [r13+Record.depots]
    ccall tagmap_put, rdi, [rbp+.id], &rbp+.tags
.depot_next:
    inc r15
    jmp .depot

.name:
    ccall json_get, r12, "common"
    ccall json_get, rax, "name"
    ccall json_text_, rax
    test rax, rax
    jz .ok
    ccall strndup, rax, rdx
    test rax, rax
    jz oom
    mov [r13+Record.name], rax
.ok:
    mov rax, [rbp+.out]
    mov [rax], r13
    ccall arena_free, &rbp+.arena
    xor eax, eax
    done
.no_record:
    ccall err_make, 0, "the mirror has no record of app %u", [rbp+.app]
    mov r13, rax
.failed:
    ccall arena_free, &rbp+.arena
    mov rax, r13
    done
endproc

; record_free(record): null is fine.
proc record_free
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    ccall free, [rbx+Record.name]
    lea rdi, [rbx+Record.depots]
    call tagmap_free
    ccall free, rbx
.end:
    done
endproc

; record_clone(record) -> a new Record saying the same.
proc record_clone
    frame rbx, r12
    mov rbx, rdi
    ccall calloc, 1, Record_size
    test rax, rax
    jz oom
    mov r12, rax
    mov rdi, [rbx+Record.name]
    test rdi, rdi
    jz .depots
    call strdup wrt ..plt
    test rax, rax
    jz oom
    mov [r12+Record.name], rax
.depots:
    lea rdi, [rbx+Record.depots]
    lea rsi, [r12+Record.depots]
    call tagmap_clone
    mov rax, r12
    done
endproc

; record_dlc(record, depot ids, count, ids): append to the Buf `ids` the
; DLC that the depots belong to, 4 bytes each, in ID order, each once.
proc record_dlc
    lvar .start
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rax, [r14+Buf.len]
    mov [rbp+.start], rax
.next:
    test r13, r13
    jz .end
    mov esi, [r12]
    add r12, 4
    dec r13
    lea rdi, [rbx+Record.depots]
    call tagmap_get
    test rax, rax
    jz .next
    cmp dword [rax+Tags.has_dlc], 0
    je .next
    mov r15d, [rax+Tags.dlc]
    ; Where it belongs among those found so far.
    mov rdi, [r14+Buf.ptr]
    add rdi, [rbp+.start]
    mov rcx, [r14+Buf.len]
    sub rcx, [rbp+.start]
    shr rcx, 2
    xor eax, eax
.place:
    cmp rax, rcx
    jae .insert
    cmp [rdi+rax*4], r15d
    je .next
    ja .insert
    inc rax
    jmp .place
.insert:
    push rax
    push rcx
    ccall buf_alloc, r14, 4
    pop rcx
    pop rax
    mov rdi, [r14+Buf.ptr]
    add rdi, [rbp+.start]
    lea rsi, [rdi+rax*4]
    mov rdx, rcx
    sub rdx, rax
    shl rdx, 2
    lea rdi, [rsi+4]
    push rsi
    push rsi
    call memmove wrt ..plt
    pop rsi
    pop rsi
    mov [rsi], r15d
    jmp .next
.end:
    done
endproc

; pack_record_(package, app) -> the record of the app that the package
; carries, as the mirror's answer, or 0.
pack_record_:
    mov rax, [rdi+Package.records]
    mov rcx, [rdi+Package.nrecords]
    mov esi, esi
.next:
    test rcx, rcx
    jz .none
    cmp [rax+PackRecord.app], rsi
    je .found
    add rax, PackRecord_size
    dec rcx
    jmp .next
.found:
    mov rax, [rax+PackRecord.json]
    ret
.none:
    xor eax, eax
    ret

; option_text_(buf, text): append a name that may be missing, as Rust's
; {:?} writes one: Some("name") or None.
proc option_text_
    frame
    test rsi, rsi
    jz .none
    mov rax, rsi
    ccall buf_fmt, rdi, "Some(%q)", rax
    done
.none:
    ccall buf_puts, rdi, "None"
    done
endproc

; appinfo_bundled(package, &record, &names) -> 1 with the app's record and
; its DLC's names from the package itself, if it carries them: such a
; package needs no mirror.
proc appinfo_bundled
    lvar .record
    lvar .other
    lvar .ids, Buf_size
    lvar .dlc, Buf_size
    lvar .text, Buf_size
    lvar .out
    lvar .names
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov [rbp+.out], rsi
    mov [rbp+.names], rdx
    cmp dword [rbx+Package.has_app], 0
    je .none
    mov r12d, [rbx+Package.app]
    ccall pack_record_, rbx, r12
    test rax, rax
    jz .none
    mov r13, rax
    ccall strlen, r13
    ccall appinfo_parse, r13, rax, r12, &rbp+.record
    test rax, rax
    jz .parsed
    mov r13, rax
    ccall log_fmt, "appinfo: the package's own record of app %u is no use: %e", r12, r13
    ccall err_free, r13
.none:
    xor eax, eax
    done
.parsed:
    xor eax, eax
    mov [rbp+.ids+Buf.ptr], rax
    mov [rbp+.ids+Buf.len], rax
    mov [rbp+.ids+Buf.cap], rax
    mov [rbp+.dlc+Buf.ptr], rax
    mov [rbp+.dlc+Buf.len], rax
    mov [rbp+.dlc+Buf.cap], rax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    mov rcx, [rbp+.names]
    mov [rcx+Names.items], rax
    mov [rcx+Names.count], rax
    ; The DLC of the package's depots.
    xor r14d, r14d
.depot:
    cmp r14, [rbx+Package.ndepots]
    jae .depots_done
    mov rax, [rbx+Package.depots]
    mov rax, [rax+r14*8]
    ccall buf_put, &rbp+.ids, rax, 4        ; Depot.id is its first 4 bytes
    inc r14
    jmp .depot
.depots_done:
    mov rdx, [rbp+.ids+Buf.len]
    shr rdx, 2
    ccall record_dlc, [rbp+.record], [rbp+.ids+Buf.ptr], rdx, &rbp+.dlc
    ; The names of those the package has a record of.
    xor r14d, r14d
.name:
    mov rax, [rbp+.dlc+Buf.len]
    shr rax, 2
    cmp r14, rax
    jae .names_done
    mov rax, [rbp+.dlc+Buf.ptr]
    mov r15d, [rax+r14*4]
    inc r14
    ccall pack_record_, rbx, r15
    test rax, rax
    jz .name
    mov r13, rax
    ccall strlen, r13
    ccall appinfo_parse, r13, rax, r15, &rbp+.other
    test rax, rax
    jz .named
    ccall err_free, rax
    jmp .name
.named:
    mov rax, [rbp+.other]
    mov rdx, [rax+Record.name]
    test rdx, rdx
    jz .unnamed
    ccall names_put, [rbp+.names], r15, rdx
.unnamed:
    ccall record_free, [rbp+.other]
    jmp .name
.names_done:
    mov rax, [rbp+.record]
    ccall option_text_, &rbp+.text, [rax+Record.name]
    ccall buf_cstr, &rbp+.text
    mov rcx, [rbp+.record]
    mov r9, [rbp+.names]
    mov r9, [r9+Names.count]
    ccall log_fmt, "appinfo: app %u is %s by the package's own record: %u depots, %u DLC names", r12, rax, [rcx+Record.depots+TagMap.count], r9
    ccall buf_free, &rbp+.text
    ccall buf_free, &rbp+.ids
    ccall buf_free, &rbp+.dlc
    mov rax, [rbp+.out]
    mov rcx, [rbp+.record]
    mov [rax], rcx
    mov eax, 1
    done
endproc

; ---------------------------------------------------------------------------
; The mirror

; mirror_new(base) -> the mirror at that URL.
proc mirror_new
    frame rbx, r12
    mov r12, rdi
    ccall calloc, 1, Mirror_size
    test rax, rax
    jz oom
    mov rbx, rax
    ccall strdup, r12
    test rax, rax
    jz oom
    mov [rbx+Mirror.base], rax
    mov r12, rax
    ccall strlen, r12
.slash:
    test rax, rax
    jz .http
    cmp byte [r12+rax-1], '/'
    jne .http
    dec rax
    mov byte [r12+rax], 0
    jmp .slash
.http:
    ; As the download's own requests: give up on a server that takes 10
    ; seconds to connect or sends nothing for 10, and after 2 minutes in all.
    ccall http_new, 10000, 10, 120
    mov [rbx+Mirror.http], rax
    mov rax, rbx
    done
endproc

; mirror_free(mirror): null is fine.
proc mirror_free
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    ccall http_free, [rbx+Mirror.http]
    ccall free, [rbx+Mirror.base]
    ccall free, rbx
.end:
    done
endproc

; elapsed_text_(buf, since): append the time since now_ns() gave `since`, to
; one decimal place in the unit that suits it, as Rust's {:.1?} does.
proc elapsed_text_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call now_ns
    sub rax, r12
    cvtsi2sd xmm0, rax
    lea rsi, [.ns]
    cmp rax, 1000
    jb .print
    lea rsi, [.us]
    movsd xmm1, [.thousand]
    divsd xmm0, xmm1
    cmp rax, 1000000
    jb .print
    lea rsi, [.ms]
    divsd xmm0, xmm1
    cmp rax, 1000000000
    jb .print
    lea rsi, [.s]
    divsd xmm0, xmm1
.print:
    movq rax, xmm0
    ccall buf_fmt, rbx, rsi, rax
    done
    rodata
    align 8
.thousand: dq 1000.0
.ns: db "%.1fns", 0
.us: db "%.1fµs", 0
.ms: db "%.1fms", 0
.s:  db "%.1fs", 0
endproc

; mirror_record(mirror, app, &record) -> Err. Ask the mirror for the app's
; record.
proc mirror_record
    lvar .url, Buf_size
    lvar .body, Buf_size
    lvar .text, Buf_size
    lvar .time, Buf_size
    lvar .started
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    xor eax, eax
    mov [rbp+.url+Buf.ptr], rax
    mov [rbp+.url+Buf.len], rax
    mov [rbp+.url+Buf.cap], rax
    mov [rbp+.body+Buf.ptr], rax
    mov [rbp+.body+Buf.len], rax
    mov [rbp+.body+Buf.cap], rax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    mov [rbp+.time+Buf.ptr], rax
    mov [rbp+.time+Buf.len], rax
    mov [rbp+.time+Buf.cap], rax
    ccall buf_fmt, &rbp+.url, "%s/%u", [rbx+Mirror.base], r12
    call now_ns
    mov [rbp+.started], rax
    ccall log_fmt, "appinfo: GET %s", [rbp+.url+Buf.ptr]
    ccall http_get, [rbx+Mirror.http], [rbp+.url+Buf.ptr], APPINFO_LIMIT, &rbp+.body
    test rax, rax
    jnz .failed
    ccall appinfo_parse, [rbp+.body+Buf.ptr], [rbp+.body+Buf.len], r12, r13
    test rax, rax
    jnz .failed
    mov r14, [r13]
    ccall option_text_, &rbp+.text, [r14+Record.name]
    ccall elapsed_text_, &rbp+.time, [rbp+.started]
    ccall buf_cstr, &rbp+.text
    ccall log_fmt, "appinfo: app %u is %s: %u depots, in %s", r12, rax, [r14+Record.depots+TagMap.count], [rbp+.time+Buf.ptr]
    xor r14d, r14d
    jmp .end
.failed:
    mov r14, rax
    ccall log_fmt, "appinfo: app %u: %e", r12, r14
    ccall err_make, r14, "could not look up app %u", r12
    mov r14, rax
.end:
    ccall buf_free, &rbp+.url
    ccall buf_free, &rbp+.body
    ccall buf_free, &rbp+.text
    ccall buf_free, &rbp+.time
    mov rax, r14
    done
endproc

; ---------------------------------------------------------------------------
; Lookup

; lookup_start(base, app, depot ids, count) -> a Lookup. Look up `app` on
; the mirror at `base`, then the names of the DLC that the depots belong
; to, one at a time.
proc lookup_start
    lvar .thread
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13d, esi
    mov r14, rdx
    mov r15, rcx
    ccall calloc, 1, Lookup_size
    test rax, rax
    jz oom
    mov rbx, rax
    mov qword [rbx+Lookup.refs], 2
    mov [rbx+Lookup.app], r13
    mov [rbx+Lookup.ndepots], r15
    ccall mirror_new, r12
    mov [rbx+Lookup.mirror], rax
    lea rdi, [r15*4+4]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov [rbx+Lookup.depots], rax
    lea rdx, [r15*4]
    ccall memcpy, rax, r14, rdx
    ccall pthread_create, &rbp+.thread, 0, &lookup_run_, rbx
    test eax, eax
    jnz .no_thread
    ccall pthread_detach, [rbp+.thread]
    mov rax, rbx
    done
.no_thread:
    ; Nothing will be found: the lookup has ended before it began.
    mov qword [rbx+Lookup.refs], 1
    mov qword [rbx+Lookup.finished], 1
    mov rax, rbx
    done
endproc

; lookup_push_(lookup, &found) -> 1 if the Found was handed to the window;
; 0 if the window has let go, and then what was found is freed.
proc lookup_push_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_lock wrt ..plt
    xor r13d, r13d
    cmp qword [rbx+Lookup.stop], 0
    jne .unlock
    lea rdi, [rbx+Lookup.queue]
    ccall buf_put, rdi, r12, Found_size
    mov r13d, 1
.unlock:
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_unlock wrt ..plt
    test r13d, r13d
    jnz .end
    ccall record_free, [r12+Found.record]
    ccall free, [r12+Found.name]
.end:
    mov eax, r13d
    done
endproc

; The thread: the app's record, then its DLC's names.
proc lookup_run_
    lvar .record
    lvar .dlc, Buf_size
    lvar .found, Found_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.record], rax
    mov [rbp+.dlc+Buf.ptr], rax
    mov [rbp+.dlc+Buf.len], rax
    mov [rbp+.dlc+Buf.cap], rax
    ccall mirror_record, [rbx+Lookup.mirror], [rbx+Lookup.app], &rbp+.record
    test rax, rax
    jz .have_record
    ccall err_free, rax
    mov qword [rbp+.record], 0
    jmp .hand_over
.have_record:
    ccall record_dlc, [rbp+.record], [rbx+Lookup.depots], [rbx+Lookup.ndepots], &rbp+.dlc
.hand_over:
    mov qword [rbp+.found+Found.kind], FOUND_RECORD
    mov rax, [rbp+.record]
    mov [rbp+.found+Found.record], rax
    mov qword [rbp+.found+Found.dlc], 0
    mov qword [rbp+.found+Found.name], 0
    ccall lookup_push_, rbx, &rbp+.found
    test eax, eax
    jz .end
    mov r13, [rbp+.dlc+Buf.len]
    shr r13, 2
    cmp r13, LOOKUP_NAMES
    jbe .names
    ccall log_fmt, "appinfo: looking up the names of only %u of %u DLC", LOOKUP_NAMES, r13
    mov r13d, LOOKUP_NAMES
.names:
    xor r12d, r12d
.name:
    cmp r12, r13
    jae .end
    cmp qword [rbx+Lookup.stop], 0
    je .ask
    ccall log_fmt, "appinfo: the package changed; no more lookups for app %u", [rbx+Lookup.app]
    jmp .end
.ask:
    mov rax, [rbp+.dlc+Buf.ptr]
    mov r14d, [rax+r12*4]
    inc r12
    ccall mirror_record, [rbx+Lookup.mirror], r14, &rbp+.record
    test rax, rax
    jz .answered
    ccall err_free, rax
    jmp .name
.answered:
    mov rax, [rbp+.record]
    mov rcx, [rax+Record.name]
    mov qword [rax+Record.name], 0
    mov qword [rbp+.found+Found.kind], FOUND_NAME
    mov qword [rbp+.found+Found.record], 0
    mov [rbp+.found+Found.dlc], r14
    mov [rbp+.found+Found.name], rcx
    ccall record_free, rax
    cmp qword [rbp+.found+Found.name], 0
    je .name
    ccall lookup_push_, rbx, &rbp+.found
    test eax, eax
    jnz .name
.end:
    ccall buf_free, &rbp+.dlc
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_lock wrt ..plt
    mov qword [rbx+Lookup.finished], 1
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_unlock wrt ..plt
    ccall lookup_release_, rbx
    xor eax, eax
    done
endproc

; lookup_release_(lookup): one holder fewer; the last frees it, with
; whatever was found and never taken.
proc lookup_release_
    frame rbx, r12, r13
    mov rbx, rdi
    lock dec qword [rbx+Lookup.refs]
    jnz .end
    mov r12, [rbx+Lookup.taken]
    shl r12, 5
    mov r13, [rbx+Lookup.queue+Buf.len]
.next:
    cmp r12, r13
    jae .freed
    mov rax, [rbx+Lookup.queue+Buf.ptr]
    add rax, r12
    add r12, Found_size
    push rax
    push rax
    ccall record_free, [rax+Found.record]
    pop rax
    pop rax
    ccall free, [rax+Found.name]
    jmp .next
.freed:
    lea rdi, [rbx+Lookup.queue]
    call buf_free
    ccall mirror_free, [rbx+Lookup.mirror]
    ccall free, [rbx+Lookup.depots]
    ccall free, rbx
.end:
    done
endproc

; lookup_found(lookup, &found) -> 1 with the next thing found since the
; last call, which is then the caller's; 0 when there is nothing more yet.
proc lookup_found
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_lock wrt ..plt
    xor r13d, r13d
    mov rax, [rbx+Lookup.taken]
    shl rax, 5
    cmp rax, [rbx+Lookup.queue+Buf.len]
    jae .empty
    add rax, [rbx+Lookup.queue+Buf.ptr]
    movdqu xmm0, [rax]
    movdqu xmm1, [rax+16]
    movdqu [r12], xmm0
    movdqu [r12+16], xmm1
    inc qword [rbx+Lookup.taken]
    mov r13d, 1
    jmp .unlock
.empty:
    ; Nothing more will come once the thread has ended.
    mov rax, [rbx+Lookup.finished]
    or [rbx+Lookup.done], rax
.unlock:
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_unlock wrt ..plt
    mov eax, r13d
    done
endproc

; lookup_is_done(lookup) -> whether the lookup has ended and everything it
; found has been taken.
public lookup_is_done
lookup_is_done:
    mov rax, [rdi+Lookup.done]
    ret

; lookup_drop(lookup): let go of it, which stops the thread after the
; request in flight; nothing that request finds can reach anyone.
proc lookup_drop
    frame rbx
    mov rbx, rdi
    test rbx, rbx
    jz .end
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_lock wrt ..plt
    mov qword [rbx+Lookup.stop], 1
    lea rdi, [rbx+Lookup.mutex]
    call pthread_mutex_unlock wrt ..plt
    ccall lookup_release_, rbx
.end:
    done
endproc
