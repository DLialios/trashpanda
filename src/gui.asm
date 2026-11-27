; gui.asm - the window: choose a package and an output folder, then press
; Download. This file holds what is chosen and what runs: the package read
; for display, the picker of depots, the check and the download on their
; thread, the file dialogs and the update. What is drawn is in gui_view.asm
; and gui_package.asm.

%define MODULE_GUI
%define GUI_PART_APP
%include "gui.inc"

section .bss
    align 16
global app:data hidden
global fst:data hidden
app:    resb App_size
fst:    resb FrameState_size

section .rodata
    align 8
; The banner's colours from left to right, and how far across each one is:
; the blues of the icon's disc.
global banner_stops:data hidden
banner_stops:
    dq 0.0
    dd 0x0b1830ff, 0
    dq 0.28
    dd 0x0d2550ff, 0
    dq 0.68
    dd 0x144b7eff, 0
    dq 1.0
    dd 0x1387b8ff, 0
empty_text:     db 0

section .text

; ---------------------------------------------------------------------------
; Text

; gui_trimmed(text) -> rax: where the text starts once the white space
; before it is passed, rdx: its length without the white space after it.
; A null pointer is an empty text.
section .text
public gui_trimmed
gui_trimmed:
    test rdi, rdi
    jnz .skip
    lea rdi, [empty_text]
.skip:
    movzx eax, byte [rdi]
    cmp al, ' '
    je .next
    lea ecx, [rax-9]
    cmp ecx, 4
    ja .found
.next:
    inc rdi
    jmp .skip
.found:
    mov rax, rdi
    mov rdx, rdi
.end:
    cmp byte [rdx], 0
    je .back
    inc rdx
    jmp .end
.back:
    cmp rdx, rax
    je .done
    movzx ecx, byte [rdx-1]
    cmp cl, ' '
    je .trim
    sub ecx, 9
    cmp ecx, 4
    ja .done
.trim:
    dec rdx
    jmp .back
.done:
    sub rdx, rax
    ret

; trim_dup_(text) -> a copy of the text without the white space round it, to free().
proc trim_dup_
    frame rbx, r12
    call gui_trimmed
    mov rbx, rax
    mov r12, rdx
    lea rdi, [rdx+1]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov byte [rax+r12], 0
    ccall memcpy, rax, rbx, r12
    done
endproc

; set_text_(buf, text): the Buf holds that text and nothing else.
proc set_text_
    frame rbx, r12
    mov rbx, rdi
    ccall strdup, rsi               ; the text may be the Buf's own
    test rax, rax
    jz oom
    mov r12, rax
    ccall buf_clear, rbx
    ccall buf_puts, rbx, r12
    ccall free, r12
    done
endproc

; set_error_(err): say in a few words what went wrong, at the foot of the
; window. The log has the details.
proc set_error_
    lvar .text, Buf_size
    frame rbx
    mov rbx, rdi
    ccall free, [app+App.error]
    bufzero rbp+.text
    ccall log_brief, &rbp+.text, rbx
    ccall buf_take, &rbp+.text
    mov [app+App.error], rax
    done
endproc

; ---------------------------------------------------------------------------
; Choice

; choice_of_(&choice): what is chosen now. The Choice is overwritten.
proc choice_of_
    frame rbx, r12
    mov rbx, rdi
    ccall trim_dup_, [app+App.package+Buf.ptr]
    mov [rbx+Choice.package], rax
    ccall trim_dup_, [app+App.output+Buf.ptr]
    mov [rbx+Choice.output], rax
    mov rax, [app+App.reads]
    mov [rbx+Choice.read], rax
    xor eax, eax
    mov [rbx+Choice.skip], rax
    mov r12, [app+App.skip+Buf.len]
    mov rax, r12
    shr rax, 2
    mov [rbx+Choice.nskip], rax
    test r12, r12
    jz .end
    ccall malloc, r12
    test rax, rax
    jz oom
    mov [rbx+Choice.skip], rax
    ccall memcpy, rax, [app+App.skip+Buf.ptr], r12
.end:
    done
endproc

; choice_free_(&choice): free what it holds; it is empty afterwards.
proc choice_free_
    frame rbx
    mov rbx, rdi
    ccall free, [rbx+Choice.package]
    ccall free, [rbx+Choice.output]
    ccall free, [rbx+Choice.skip]
    xor eax, eax
    mov [rbx+Choice.package], rax
    mov [rbx+Choice.output], rax
    mov [rbx+Choice.read], rax
    mov [rbx+Choice.skip], rax
    mov [rbx+Choice.nskip], rax
    done
endproc

; choice_same_place_(&a, &b) -> 1 if they are the same package, read the
; same time, and the same folder. An empty Choice has no text at all and is
; the same as one whose texts are empty.
proc choice_same_place_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    mov rax, [rbx+Choice.read]
    cmp rax, [r12+Choice.read]
    jne .no
    mov rdi, [rbx+Choice.package]
    mov rsi, [r12+Choice.package]
    call .same
    jne .no
    mov rdi, [rbx+Choice.output]
    mov rsi, [r12+Choice.output]
    call .same
    jne .no
    mov eax, 1
    done
.no:
    xor eax, eax
    done
; Sets the zero flag if two texts are the same, a null pointer being "".
.same:
    lea rax, [empty_text]
    test rdi, rdi
    cmovz rdi, rax
    test rsi, rsi
    cmovz rsi, rax
    sub rsp, 8
    call strcmp wrt ..plt
    add rsp, 8
    test eax, eax
    ret
endproc

; choice_equal_(&a, &b) -> 1 if they choose the same, depots and all.
proc choice_equal_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call choice_same_place_
    test eax, eax
    jz .end
    xor eax, eax
    mov rdx, [rbx+Choice.nskip]
    cmp rdx, [r12+Choice.nskip]
    jne .end
    mov eax, 1
    test rdx, rdx
    jz .end
    shl rdx, 2
    ccall memcmp, [rbx+Choice.skip], [r12+Choice.skip], rdx
    test eax, eax
    sete al
    movzx eax, al
.end:
    done
endproc

; ---------------------------------------------------------------------------
; The depots left out

; gui_take_skip(): the depots the picker's choices leave out become the
; depots not to download.
proc gui_take_skip
    frame
    ccall buf_clear, &app+App.skip
    ccall select_skip, &app+App.picker+Picker.tags, &app+App.picker+Picker.choices, &app+App.skip
    done
endproc

; gui_skip_has(depot) -> 1 if the depot is not to be downloaded.
section .text
public gui_skip_has
gui_skip_has:
    mov rsi, [app+App.skip+Buf.ptr]
    mov rcx, [app+App.skip+Buf.len]
    shr rcx, 2
    xor eax, eax
.next:
    test rcx, rcx
    jz .end
    dec rcx
    cmp [rsi+rcx*4], edi
    jne .next
    mov eax, 1
.end:
    ret

; gui_skip_toggle(depot): leave the depot out, or take it in again.
proc gui_skip_toggle
    lvar .id
    frame rbx, r12
    mov [rbp+.id], rdi
    mov rsi, [app+App.skip+Buf.ptr]
    mov r12, [app+App.skip+Buf.len]
    shr r12, 2
    xor ebx, ebx                    ; where it is, or goes
.find:
    cmp rbx, r12
    jae .insert
    mov eax, [rsi+rbx*4]
    cmp eax, edi
    je .remove
    ja .insert
    inc rbx
    jmp .find
.remove:
    lea rdi, [rsi+rbx*4]
    lea rsi, [rdi+4]
    mov rdx, r12
    sub rdx, rbx
    dec rdx
    shl rdx, 2
    call memmove wrt ..plt
    sub qword [app+App.skip+Buf.len], 4
    done
.insert:
    ccall buf_alloc, &app+App.skip, 4
    mov rsi, [app+App.skip+Buf.ptr]
    lea rsi, [rsi+rbx*4]
    lea rdi, [rsi+4]
    mov rdx, r12
    sub rdx, rbx
    shl rdx, 2
    call memmove wrt ..plt
    mov rsi, [app+App.skip+Buf.ptr]
    mov eax, [rbp+.id]
    mov [rsi+rbx*4], eax
    done
endproc

; skip_debug_(buf): append the depots left out, as Rust shows a set: {1, 2}.
proc skip_debug_
    frame rbx, r12, r13
    mov rbx, rdi
    ccall buf_putc, rbx, '{'
    xor r12d, r12d
    mov r13, [app+App.skip+Buf.len]
    shr r13, 2
.next:
    cmp r12, r13
    jae .end
    test r12, r12
    jz .first
    ccall buf_puts, rbx, ", "
.first:
    mov rax, [app+App.skip+Buf.ptr]
    mov eax, [rax+r12*4]
    ccall buf_fmt, rbx, "%u", rax
    inc r12
    jmp .next
.end:
    ccall buf_putc, rbx, '}'
    done
endproc

; ---------------------------------------------------------------------------
; The picker

; picker_free_(&picker): let go of all it holds; it is empty afterwards. The
; lookup it drops can then no longer change anything.
proc picker_free_
    frame rbx, r12, r13
    mov rbx, rdi
    mov rdi, [rbx+Picker.lookup]
    test rdi, rdi
    jz .no_lookup
    call lookup_drop
.no_lookup:
    ccall record_free, [rbx+Picker.record]
    ccall names_free, &rbx+Picker.names
    ccall free, [rbx+Picker.sizes]
    ccall tagmap_free, &rbx+Picker.tags
    ccall offer_free, &rbx+Picker.offer
    ccall choices_free, &rbx+Picker.choices
    mov r12, [rbx+Picker.search+Buf.ptr]
    mov r13, [rbx+Picker.search+Buf.len]
    shr r13, 3
.search:
    test r13, r13
    jz .searched
    dec r13
    mov rdi, [r12+r13*8]
    add rdi, Search.text
    call buf_free
    ccall free, [r12+r13*8]
    jmp .search
.searched:
    ccall buf_free, &rbx+Picker.search
    ccall memset, rbx, 0, Picker_size
    done
endproc

; picker_new_(&picker, package, mirror or 0): the picker for a package,
; looking up its app on the mirror if one is given. The Picker is
; overwritten.
proc picker_new_
    lvar .record
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall memset, rbx, 0, Picker_size
    ; How big each depot is, in ID order.
    mov r14, [r12+Package.ndepots]
    mov [rbx+Picker.nsizes], r14
    mov rdi, r14
    shl rdi, 4
    add rdi, 16
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov [rbx+Picker.sizes], rax
    xor ecx, ecx
    mov rsi, [r12+Package.depots]
.size:
    cmp rcx, r14
    jae .sized
    mov rdx, [rsi+rcx*8]
    mov edi, [rdx+Depot.id]
    mov rdx, [rdx+Depot.size]
    mov r8, rcx
    shl r8, 4
    mov [rax+r8+Sized.id], rdi
    mov [rax+r8+Sized.size], rdx
    inc rcx
    jmp .size
.sized:
    ccall qsort, rax, r14, Sized_size, &.by_id
    ; A package that carries the record needs no lookup.
    ccall appinfo_bundled, r12, &rbp+.record, &rbx+Picker.names
    test eax, eax
    jz .lookup
    ccall picker_use_record_, rbx, r12, [rbp+.record]
    done
.lookup:
    cmp dword [r12+Package.has_app], 0
    je .files
    test r13, r13
    jz .files
    mov r15d, [r12+Package.app]
    ccall log_fmt, "gui: looking up app %u", r15
    lea rdi, [r14*4+4]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    xor ecx, ecx
    mov rsi, [r12+Package.depots]
.id:
    cmp rcx, r14
    jae .ids
    mov rdx, [rsi+rcx*8]
    mov edx, [rdx+Depot.id]
    mov [rax+rcx*4], edx
    inc rcx
    jmp .id
.ids:
    mov [rbp+.record], rax
    ccall lookup_start, r13, r15, rax, r14
    mov [rbx+Picker.lookup], rax
    ccall free, [rbp+.record]
.files:
    ccall picker_use_record_, rbx, r12, 0
    done
.by_id:
    mov rax, [rdi]
    cmp rax, [rsi]
    seta al
    setb cl
    movzx eax, al
    movzx ecx, cl
    sub eax, ecx
    ret
endproc

; picker_use_record_(&picker, package, record or 0): go by the record, or
; by the depots' files without one, and start over from its first choices.
; The picker takes the record over.
proc picker_use_record_
    lvar .line, Buf_size
    lvar .kinds, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall tagmap_free, &rbx+Picker.tags
    ccall select_tags, [r12+Package.depots], [r12+Package.ndepots], r13, &rbx+Picker.tags
    ccall offer_free, &rbx+Picker.offer
    ccall offer_of, &rbx+Picker.tags, &rbx+Picker.offer
    ccall choices_free, &rbx+Picker.choices
    call platform_here
    ccall offer_start, &rbx+Picker.offer, rax, &rbx+Picker.choices
    cmp r13, [rbx+Picker.record]
    je .kept
    ccall record_free, [rbx+Picker.record]
    mov [rbx+Picker.record], r13
.kept:
    ; The log hears what there is to choose and what is chosen at first.
    bufzero rbp+.line
    bufzero rbp+.kinds
    lea rax, [.s_files]
    lea rcx, [.s_record]
    test r13, r13
    cmovnz rax, rcx
    ccall buf_fmt, &rbp+.line, "gui: tags of %u depots from %s: selectors [", [rbx+Picker.tags+TagMap.count], rax
    ccall offer_selectors, &rbx+Picker.offer, &rbp+.kinds
    xor r14d, r14d
.selector:
    mov rax, r14
    shl rax, 4
    cmp rax, [rbp+.kinds+Buf.len]
    jae .selectors
    test r14, r14
    jz .first
    ccall buf_puts, &rbp+.line, ", "
.first:
    mov rax, r14
    shl rax, 4
    add rax, [rbp+.kinds+Buf.ptr]
    mov rcx, [rax+Selector.kind]
    cmp rcx, SEL_OTHER
    jne .known
    ccall buf_fmt, &rbp+.line, "Other(%q)", [rax+Selector.name]
    jmp .next
.known:
    lea rax, [.s_kinds]
    imul rcx, rcx, 12
    add rax, rcx
    ccall buf_puts, &rbp+.line, rax
.next:
    inc r14
    jmp .selector
.selectors:
    ccall buf_fmt, &rbp+.line, "], %u DLC; choosing ", [rbx+Picker.offer+Offer.ndlc]
    cmp dword [rbx+Picker.choices+Choices.has_system], 0
    je .no_system
    mov edi, [rbx+Picker.choices+Choices.system]
    call platform_name
    ccall buf_fmt, &rbp+.line, "Some(%s)", rax
    jmp .arch
.no_system:
    ccall buf_puts, &rbp+.line, "None"
.arch:
    mov rsi, [rbx+Picker.choices+Choices.arch]
    call .option
    mov rsi, [rbx+Picker.choices+Choices.language]
    call .option
    ccall log_write, [rbp+.line+Buf.ptr]
    ccall buf_free, &rbp+.line
    ccall buf_free, &rbp+.kinds
    done
; Append a text that may be missing, as Rust shows an Option.
.option:
    sub rsp, 8
    test rsi, rsi
    jz .none
    mov rax, rsi
    ccall buf_fmt, &rbp+.line, " Some(%q)", rax
    add rsp, 8
    ret
.none:
    ccall buf_puts, &rbp+.line, " None"
    add rsp, 8
    ret
    rodata
.s_files:  db "the files", 0
.s_record: db "the record", 0
.s_kinds:
    db "System", 0, 0, 0, 0, 0, 0
    db "Arch", 0, 0, 0, 0, 0, 0, 0, 0
    db "Language", 0, 0, 0, 0
    db "LowViolence", 0
    db "Other", 0, 0, 0, 0, 0, 0, 0
    db "Dlc", 0, 0, 0, 0, 0, 0, 0, 0, 0
endproc

; picker_collect_(&picker, package) -> 1 if the record came, which changes
; what is chosen. Takes what the lookup has found.
proc picker_collect_
    lvar .found, Found_size
    lvar .done
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    xor r13d, r13d
    cmp qword [rbx+Picker.lookup], 0
    je .end
.next:
    ccall lookup_found, [rbx+Picker.lookup], &rbp+.found
    test eax, eax
    jz .drained
    cmp qword [rbp+.found+Found.kind], FOUND_RECORD
    jne .name
    mov rdx, [rbp+.found+Found.record]
    test rdx, rdx
    jz .next
    ccall picker_use_record_, rbx, r12, rdx
    mov r13d, 1
    jmp .next
.name:
    ccall names_put, &rbx+Picker.names, [rbp+.found+Found.dlc], [rbp+.found+Found.name]
    ccall free, [rbp+.found+Found.name]
    jmp .next
.drained:
    ccall lookup_is_done, [rbx+Picker.lookup]
    test eax, eax
    jz .end
    ; It may have found something between the two questions.
    ccall lookup_found, [rbx+Picker.lookup], &rbp+.found
    test eax, eax
    jz .drop
    cmp qword [rbp+.found+Found.kind], FOUND_RECORD
    jne .late_name
    mov rdx, [rbp+.found+Found.record]
    test rdx, rdx
    jz .drained
    ccall picker_use_record_, rbx, r12, rdx
    mov r13d, 1
    jmp .drained
.late_name:
    ccall names_put, &rbx+Picker.names, [rbp+.found+Found.dlc], [rbp+.found+Found.name]
    ccall free, [rbp+.found+Found.name]
    jmp .drained
.drop:
    ccall lookup_drop, [rbx+Picker.lookup]
    mov qword [rbx+Picker.lookup], 0
.end:
    mov eax, r13d
    done
endproc

; ---------------------------------------------------------------------------
; The package read for display

; gui_parsed() -> the package last read, if it could be read. Not counted.
section .text
public gui_parsed
gui_parsed:
    xor eax, eax
    cmp dword [app+App.has_info], 0
    je .end
    mov rax, [app+App.info_package]
.end:
    ret

; selected_() -> the package with only the depots ticked, counted, or 0 if
; none are or there is no package.
proc selected_
    frame rbx
    call gui_parsed
    test rax, rax
    jz .end
    mov rdx, [app+App.skip+Buf.len]
    shr rdx, 2
    jnz .some
    ccall package_ref, rax
    jmp .check
.some:
    ccall package_select, rax, [app+App.skip+Buf.ptr], rdx, 0
.check:
    mov rbx, rax
    cmp qword [rbx+Package.ndepots], 0
    jne .end
    ccall package_release, rbx
    xor eax, eax
.end:
    done
endproc

; stamp_(path, &stamp): the size and modification time of the file, which
; change when another file takes its place. Four qwords: whether there is
; such a file, its size, and the seconds and nanoseconds of its time.
proc stamp_
    lvar .stat, STAT_SIZE
    frame rbx
    mov rbx, rsi
    xor eax, eax
    mov [rbx], rax
    mov [rbx+8], rax
    mov [rbx+16], rax
    mov [rbx+24], rax
    ccall stat, rdi, &rbp+.stat
    test eax, eax
    jnz .end
    mov qword [rbx], 1
    mov rax, [rbp+.stat+ST_SIZE]
    mov [rbx+8], rax
    mov rax, [rbp+.stat+ST_MTIME]
    mov [rbx+16], rax
    mov rax, [rbp+.stat+ST_MTIME+8]
    mov [rbx+24], rax
.end:
    done
endproc

; info_clear_(): no package is read.
proc info_clear_
    frame
    ccall free, [app+App.info_path]
    ccall free, [app+App.info_error]
    ccall package_release, [app+App.info_package]
    xor eax, eax
    mov [app+App.has_info], eax
    mov [app+App.info_has_stamp], eax
    mov [app+App.info_path], rax
    mov [app+App.info_error], rax
    mov [app+App.info_package], rax
    done
endproc

; read_info_(downloading) -> 1 if the package was read. Read the package
; again whenever its path changes, or `reread` or `restat` asks for it, to
; show what is in it. While a download runs, the package it is downloading
; stays, and `reread` and `restat` wait for it to end.
proc read_info_
    lvar .stamp, 32
    lvar .reread
    lvar .restat
    lvar .text, Buf_size
    frame rbx, r12, r13
    xor eax, eax
    test edi, edi
    jnz .end
    xor ecx, ecx
    xchg ecx, [app+App.reread]
    mov [rbp+.reread], rcx
    xor ecx, ecx
    xchg ecx, [app+App.restat]
    mov [rbp+.restat], rcx
    ccall trim_dup_, [app+App.package+Buf.ptr]
    mov rbx, rax                    ; the path, ours until it is the info's
    cmp byte [rbx], 0
    jne .path
    call info_clear_
    ccall picker_free_, &app+App.picker
    ccall free, rbx
    xor eax, eax
    done
.path:
    cmp dword [app+App.has_info], 0
    je .read
    ccall strcmp, [app+App.info_path], rbx
    test eax, eax
    jnz .read
    cmp qword [rbp+.reread], 0
    jne .read
    cmp qword [rbp+.restat], 0
    je .keep
    ; Has another file taken its place?
    ccall stamp_, rbx, &rbp+.stamp
    mov eax, [app+App.info_has_stamp]
    cmp rax, [rbp+.stamp]
    jne .read
    test eax, eax
    jz .keep
    mov rax, [app+App.info_size]
    cmp rax, [rbp+.stamp+8]
    jne .read
    mov rax, [app+App.info_mtime]
    cmp rax, [rbp+.stamp+16]
    jne .read
    mov rax, [app+App.info_mtime+8]
    cmp rax, [rbp+.stamp+24]
    jne .read
.keep:
    ccall free, rbx
    xor eax, eax
    done
.read:
    ccall log_fmt, "gui: package %q", rbx
    ; Before it is read, so that a change while it is read is seen next time.
    ccall stamp_, rbx, &rbp+.stamp
    call info_clear_
    ; A new picker drops the lookup for the package before, which then can
    ; no longer change anything.
    ccall picker_free_, &app+App.picker
    mov qword [rbp+.text], 0
    ccall read_package, rbx, &rbp+.text
    mov r12, rax
    test rax, rax
    jz .readable
    ccall log_fmt, "gui: cannot use the package: %e", r12
    bufzero rbp+.text
    ccall log_brief, &rbp+.text, r12
    ccall buf_take, &rbp+.text
    mov [app+App.info_error], rax
    ccall err_free, r12
    jmp .info
.readable:
    mov r13, [rbp+.text]
    mov [app+App.info_package], r13
    ccall picker_new_, &app+App.picker, r13, [app+App.mirror]
.info:
    call gui_take_skip
    mov dword [app+App.has_info], 1
    mov [app+App.info_path], rbx
    mov rax, [rbp+.stamp]
    mov [app+App.info_has_stamp], eax
    mov rax, [rbp+.stamp+8]
    mov [app+App.info_size], rax
    mov rax, [rbp+.stamp+16]
    mov [app+App.info_mtime], rax
    mov rax, [rbp+.stamp+24]
    mov [app+App.info_mtime+8], rax
    ; What was found on disk for the package before is not used for this one.
    inc qword [app+App.reads]
    mov eax, 1
.end:
    done
endproc

; collect_lookup_(downloading): take what the lookup of the app's record
; has found. The record changes what is chosen, so it waits while a
; download runs.
proc collect_lookup_
    frame
    test edi, edi
    jnz .end
    call gui_parsed
    test rax, rax
    jz .end
    ccall picker_collect_, &app+App.picker, rax
    test eax, eax
    jz .end
    call gui_take_skip
.end:
    done
endproc

; ---------------------------------------------------------------------------
; The check and the download

; job_run_(job) -> job. What the task's thread does.
proc job_run_
    frame rbx
    mov rbx, rdi
    mov rax, [rbx+Job.kind]
    cmp rax, JOB_CHECK
    je .check
    cmp rax, JOB_DOWNLOAD
    je .download
    ; For tests: a download that fetches nothing and runs until it is paused.
.idle:
    mov rax, [rbx+Job.progress]
    cmp dword [rax+Progress.stop], 0
    jne .end
    ccall sleep_ms, 10
    jmp .idle
.check:
    ccall download_check, [rbx+Job.package], [rbx+Job.output], [rbx+Job.previous], [rbx+Job.progress], &rbx+Job.on_disk
    mov [rbx+Job.err], rax
    jmp .end
.download:
    ccall download_run, [rbx+Job.package], [rbx+Job.output], DEFAULT_JOBS, [rbx+Job.previous], [rbx+Job.progress], &rbx+Job.summary
    mov [rbx+Job.err], rax
    mov rax, [rbx+Job.summary+Summary.on_disk]
    mov [rbx+Job.on_disk], rax
.end:
    mov rax, rbx
    done
endproc

; job_free_(job): let go of what a job holds, what it found included.
proc job_free_
    frame rbx
    mov rbx, rdi
    ccall package_release, [rbx+Job.package]
    ccall free, [rbx+Job.output]
    ccall ondisk_release, [rbx+Job.previous]
    ccall ondisk_release, [rbx+Job.on_disk]
    ccall progress_release, [rbx+Job.progress]
    ccall err_free, [rbx+Job.err]
    ccall free, rbx
    done
endproc

; job_new_(kind, package, output) -> a Job. It takes the counted package and
; the malloc'd output over.
proc job_new_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall calloc, 1, Job_size
    test rax, rax
    jz oom
    mov [rax+Job.kind], rbx
    mov [rax+Job.package], r12
    mov [rax+Job.output], r13
    done
endproc

; spawn_(job): run the job on a thread and show its progress.
proc spawn_
    frame rbx
    mov rbx, rdi
    ccall free, [app+App.error]
    mov qword [app+App.error], 0
    ccall progress_release, [app+App.progress]
    call progress_new
    mov [app+App.progress], rax
    ccall buf_free, &app+App.meter
    ccall choice_free_, &app+App.shown
    ccall choice_of_, &app+App.shown
    ccall progress_ref, [app+App.progress]
    mov [rbx+Job.progress], rax
    xor eax, eax
    cmp qword [rbx+Job.kind], JOB_CHECK
    setne al
    mov [app+App.task_download], rax
    ccall choice_free_, &app+App.task_choice
    ccall choice_of_, &app+App.task_choice
    ccall task_spawn, &job_run_, rbx
    mov [app+App.task], rax
    done
endproc

; previous_() -> what the last check or download found for this package and
; folder, counted, so that files unchanged since are not read again; or 0.
proc previous_
    lvar .now, Choice_size
    frame rbx
    xor eax, eax
    cmp qword [app+App.has_on_disk], 0
    je .end
    ccall choice_of_, &rbp+.now
    ccall choice_same_place_, &app+App.on_disk_choice, &rbp+.now
    mov ebx, eax
    ccall choice_free_, &rbp+.now
    xor eax, eax
    test ebx, ebx
    jz .end
    ccall ondisk_ref, [app+App.on_disk]
.end:
    done
endproc

; gui_start(): the main button was pressed: download.
proc gui_start
    lvar .skip, Buf_size
    frame rbx, r12, r13
    ; If another package has taken this one's place, show it instead.
    mov dword [app+App.restat], 1
    ccall read_info_, 0
    test eax, eax
    jnz .end
    call selected_
    test rax, rax
    jz .end
    mov r12, rax
    ccall trim_dup_, [app+App.output+Buf.ptr]
    ccall job_new_, JOB_DOWNLOAD, r12, rax
    mov rbx, rax
    call previous_
    mov [rbx+Job.previous], rax
    bufzero rbp+.skip
    ccall skip_debug_, &rbp+.skip
    ccall trim_dup_, [app+App.package+Buf.ptr]
    mov r13, rax
    xor eax, eax
    cmp qword [rbx+Job.previous], 0
    setne al
    ccall log_fmt, "gui: download %q into %q, skipping depots %s, %u jobs, previous check %b", r13, [rbx+Job.output], [rbp+.skip+Buf.ptr], DEFAULT_JOBS, rax
    ccall free, r13
    ccall buf_free, &rbp+.skip
    ccall spawn_, rbx
.end:
    done
endproc

; check_(): when the package, folder or depots change, find out how much is
; already downloaded there.
proc check_
    lvar .now, Choice_size
    lvar .skip, Buf_size
    lvar .stat, STAT_SIZE
    frame rbx, r12, r13
    ccall choice_of_, &rbp+.now
    ccall choice_equal_, &rbp+.now, &app+App.shown
    mov ebx, eax
    ccall choice_free_, &rbp+.now
    test ebx, ebx
    jnz .end
    cmp qword [app+App.task], 0
    je .idle
    ; Check again once it stops.
    mov rax, [app+App.progress]
    mov ecx, 1
    xchg ecx, [rax+Progress.stop]
    test ecx, ecx
    jnz .end
    ccall log_write, "gui: the choice changed; stopping the check of the earlier one"
    jmp .end
.idle:
    ccall trim_dup_, [app+App.output+Buf.ptr]
    mov r12, rax
    call selected_
    mov r13, rax
    test rax, rax
    jz .nothing
    ccall stat, r12, &rbp+.stat
    test eax, eax
    jnz .nothing
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFDIR
    jne .nothing
    ccall job_new_, JOB_CHECK, r13, r12
    mov rbx, rax
    call previous_
    mov [rbx+Job.previous], rax
    bufzero rbp+.skip
    ccall skip_debug_, &rbp+.skip
    ccall trim_dup_, [app+App.package+Buf.ptr]
    mov r13, rax
    xor eax, eax
    cmp qword [rbx+Job.previous], 0
    setne al
    ccall log_fmt, "gui: check %q in %q, skipping depots %s, previous check %b", r13, [rbx+Job.output], [rbp+.skip+Buf.ptr], rax
    ccall free, r13
    ccall buf_free, &rbp+.skip
    ccall spawn_, rbx
    jmp .end
.nothing:
    ; No depot is ticked, or there is no such folder: nothing is there.
    ccall package_release, r13
    ccall free, r12
    ccall progress_release, [app+App.progress]
    call progress_new
    mov [app+App.progress], rax
    ccall choice_free_, &app+App.shown
    ccall choice_of_, &app+App.shown
.end:
    done
endproc

; collect_(): keep what a finished task found on disk, or say what went
; wrong. (The Rust program also has words for a task that crashed; a thread
; here does not end that way.)
proc collect_
    frame rbx, r12
    mov rdi, [app+App.task]
    test rdi, rdi
    jz .end
    call task_finished
    test rax, rax
    jz .end
    ccall task_join, [app+App.task]
    mov rbx, rax
    mov qword [app+App.task], 0
    lea r12, [.s_check]
    lea rax, [.s_download]
    cmp qword [app+App.task_download], 0
    cmovne r12, rax
    mov qword [app+App.task_download], 0
    cmp qword [rbx+Job.err], 0
    jne .failed
    lea rax, [.s_early]
    lea rcx, [empty_text]
    cmp qword [rbx+Job.on_disk], 0
    cmovne rax, rcx
    ccall log_fmt, "gui: %s ended%s", r12, rax
    cmp qword [rbx+Job.on_disk], 0
    je .free
    ccall ondisk_release, [app+App.on_disk]
    ccall choice_free_, &app+App.on_disk_choice
    movdqu xmm0, [app+App.task_choice]
    movdqu xmm1, [app+App.task_choice+16]
    mov rax, [app+App.task_choice+32]
    movdqu [app+App.on_disk_choice], xmm0
    movdqu [app+App.on_disk_choice+16], xmm1
    mov [app+App.on_disk_choice+32], rax
    ccall memset, &app+App.task_choice, 0, Choice_size
    mov rax, [rbx+Job.on_disk]
    mov [app+App.on_disk], rax
    mov qword [rbx+Job.on_disk], 0
    mov qword [app+App.has_on_disk], 1
    jmp .free
.failed:
    ccall log_fmt, "gui: %s failed: %e", r12, [rbx+Job.err]
    ccall set_error_, [rbx+Job.err]
.free:
    ccall choice_free_, &app+App.task_choice
    ccall job_free_, rbx
.end:
    done
    rodata
.s_check:    db "check", 0
.s_download: db "download", 0
.s_early:    db " early", 0
endproc

; ---------------------------------------------------------------------------
; File dialogs

; gui_pick(PICK_*): open a file dialog for that, unless one is open. It
; does not hold the window up: collect_pick_ takes its answer.
proc gui_pick
    lvar .start
    frame rbx
    mov ebx, edi
    cmp dword [app+App.picking], PICK_NONE
    jne .end
    mov qword [rbp+.start], 0
    cmp ebx, PICK_PACKAGE
    jne .output
    ccall ui_dialog_open, UI_DIALOG_OPEN_ZIP, 0
    jmp .opened
.output:
    cmp ebx, PICK_OUTPUT
    jne .log
    ; Start in the folder chosen so far, if there is one.
    ccall trim_dup_, [app+App.output+Buf.ptr]
    mov [rbp+.start], rax
    xor esi, esi
    cmp byte [rax], 0
    cmovne rsi, rax
    mov edi, UI_DIALOG_FOLDER
    call ui_dialog_open
    jmp .opened
.log:
    ccall ui_dialog_open, UI_DIALOG_SAVE, "trashpanda-log.txt"
.opened:
    test eax, eax
    jz .free
    mov [app+App.picking], ebx
.free:
    ccall free, [rbp+.start]
.end:
    done
endproc

; collect_pick_(): take the answer of a file dialog that has closed.
proc collect_pick_
    lvar .path, Buf_size
    frame rbx, r12
    cmp dword [app+App.picking], PICK_NONE
    je .end
    bufzero rbp+.path
    ccall ui_dialog_poll, &rbp+.path
    cmp eax, UI_DIALOG_WAITING
    je .free
    mov ebx, PICK_NONE
    xchg ebx, [app+App.picking]
    cmp eax, UI_DIALOG_CHOSEN
    jne .free                       ; cancelled
    cmp ebx, PICK_PACKAGE
    jne .output
    ccall set_text_, &app+App.package, [rbp+.path+Buf.ptr]
    mov dword [app+App.reread], 1
    jmp .free
.output:
    cmp ebx, PICK_OUTPUT
    jne .log
    ccall set_text_, &app+App.output, [rbp+.path+Buf.ptr]
    jmp .free
.log:
    ccall log_fmt, "gui: saving the log to %q", [rbp+.path+Buf.ptr]
    ccall log_save, [rbp+.path+Buf.ptr]
    test rax, rax
    jz .free
    ccall err_make, rax, "could not save the log"
    mov r12, rax
    ccall log_fmt, "gui: %e", r12
    ccall set_error_, r12
    ccall err_free, r12
.free:
    ccall buf_free, &rbp+.path
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Updates. The check is made once, when the window opens, and shows only a
; newer version.

; What the thread that checks for a newer version does.
proc update_check_run_
    frame rbx, r12
    mov rbx, rdi
    call updater_new
    mov r12, rax
    ccall updater_check, r12, &rbx+UpdateJob.release, &rbx+UpdateJob.newer
    mov [rbx+UpdateJob.err], rax
    ccall updater_free, r12
    mov rax, rbx
    done
endproc

; What the thread that installs one does.
proc update_install_run_
    frame rbx, r12
    mov rbx, rdi
    call updater_new
    mov r12, rax
    ccall updater_install, r12, &rbx+UpdateJob.release, &rbx+UpdateJob.exe
    mov [rbx+UpdateJob.err], rax
    ccall updater_free, r12
    mov rax, rbx
    done
endproc

proc update_job_free_
    frame rbx
    mov rbx, rdi
    ccall release_free, &rbx+UpdateJob.release
    ccall buf_free, &rbx+UpdateJob.exe
    ccall err_free, [rbx+UpdateJob.err]
    ccall free, rbx
    done
endproc

proc check_for_update_
    frame
    ccall log_write, "gui: checking for updates"
    ccall calloc, 1, UpdateJob_size
    test rax, rax
    jz oom
    ccall task_spawn, &update_check_run_, rax
    mov [app+App.update_task], rax
    mov qword [app+App.update], UPDATE_CHECKING
    done
endproc

; gui_install_update(): install the release on offer, on a thread.
proc gui_install_update
    frame rbx
    cmp qword [app+App.update], UPDATE_AVAILABLE
    jne .end
    ccall log_fmt, "gui: updating to %u.%u.%u", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch]
    ccall calloc, 1, UpdateJob_size
    test rax, rax
    jz oom
    mov rbx, rax
    ; The thread gets a release of its own; the window keeps its copy for
    ; the version it shows and the page it may have to send people to.
    movdqu xmm0, [app+App.release]
    movdqu [rbx+UpdateJob.release], xmm0
    mov rax, [app+App.release+Version.patch]
    mov [rbx+UpdateJob.release+Version.patch], rax
    ccall strdup, [app+App.release+Release.page]
    mov [rbx+UpdateJob.release+Release.page], rax
    ccall strdup, [app+App.release+Release.asset]
    mov [rbx+UpdateJob.release+Release.asset], rax
    ccall task_spawn, &update_install_run_, rbx
    mov [app+App.update_task], rax
    mov qword [app+App.update], UPDATE_INSTALLING
.end:
    done
endproc

; update_failed_(message, page or 0): the update went wrong. Takes both
; malloc'd texts over.
proc update_failed_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall free, [app+App.update_message]
    ccall free, [app+App.update_page]
    mov [app+App.update_message], rbx
    mov [app+App.update_page], r12
    mov qword [app+App.update], UPDATE_FAILED
    done
endproc

; collect_update_(): take the result of a finished update check or
; install. After an install, start the new version and close this window.
proc collect_update_
    lvar .text, Buf_size
    lvar .path, 4096
    frame rbx, r12, r13
    mov rdi, [app+App.update_task]
    test rdi, rdi
    jz .end
    call task_finished
    test rax, rax
    jz .end
    ccall task_join, [app+App.update_task]
    mov rbx, rax
    mov qword [app+App.update_task], 0
    bufzero rbp+.text
    cmp qword [app+App.update], UPDATE_INSTALLING
    je .installed
    ; Nobody asked for the check, so only the log hears that it failed.
    mov qword [app+App.update], UPDATE_IDLE
    mov rax, [rbx+UpdateJob.err]
    test rax, rax
    jz .checked
    ccall log_fmt, "gui: update check failed: %e", rax
    jmp .free
.checked:
    cmp qword [rbx+UpdateJob.newer], 0
    je .free
    ccall release_free, &app+App.release
    ccall memcpy, &app+App.release, &rbx+UpdateJob.release, Release_size
    ccall memset, &rbx+UpdateJob.release, 0, Release_size
    mov qword [app+App.update], UPDATE_AVAILABLE
    jmp .free

.installed:
    mov r12, [rbx+UpdateJob.err]
    test r12, r12
    jnz .install_failed
    ccall buf_cstr, &rbx+UpdateJob.exe
    mov r13, rax
    ccall update_restart, r13
    test rax, rax
    jnz .not_started
    ccall log_fmt, "gui: started %q; closing this window", r13
    call ui_close
    mov qword [app+App.update], UPDATE_RESTARTING
    jmp .free
.not_started:
    mov r12, rax
    ccall log_fmt, "gui: updated to %u.%u.%u, but could not start %q: %e", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch], r13, r12
    ccall err_free, r12
    ccall buf_fmt, &rbp+.text, "Updated to %u.%u.%u. Close this window and start Trash Panda again.", [app+App.release+Version.major], [app+App.release+Version.minor], [app+App.release+Version.patch]
    ccall buf_take, &rbp+.text
    ccall update_failed_, rax, 0
    jmp .free
.install_failed:
    ccall log_fmt, "gui: update failed: %e", r12
    cmp dword [r12+Err.kind], ERR_UNWRITABLE
    jne .brief
    ; The program's folder cannot be written to: say which, and where the
    ; new version can be had by hand.
    ccall readlink, "/proc/self/exe", &rbp+.path, 4095
    xor ecx, ecx
    test rax, rax
    cmovs rax, rcx
    mov byte [rbp+.path+rax], 0
    ccall path_parent, &rbp+.path
    mov byte [rbp+.path+rax], 0
    ccall buf_fmt, &rbp+.text, "Cannot update: %s cannot be written to. Download the new version by hand.", &rbp+.path
    ccall buf_take, &rbp+.text
    mov r13, rax
    xor eax, eax
    mov rdi, [app+App.release+Release.page]
    test rdi, rdi
    jz .no_page
    call strdup wrt ..plt
.no_page:
    ccall update_failed_, r13, rax
    jmp .free
.brief:
    ccall log_brief, &rbp+.text, r12
    ccall buf_take, &rbp+.text
    ccall update_failed_, rax, 0
.free:
    ccall buf_free, &rbp+.text
    ccall update_job_free_, rbx
.end:
    done
endproc

; ---------------------------------------------------------------------------
; What the main button does

; gui_next_of(checking, update, done, total) -> NEXT_*. `update` is whether
; the folder holds another version; `done` and `total` are what the last
; check or download found.
section .text
public gui_next_of
gui_next_of:
    mov eax, NEXT_CHECKING
    test edi, edi
    jnz .end
    test esi, esi
    jz .resume
    mov eax, NEXT_PATCH
    cmp rdx, rcx
    jb .end
.resume:
    mov eax, NEXT_RESUME
    test rdx, rdx
    jz .done
    cmp rdx, rcx
    jb .end
.done:
    mov eax, NEXT_DONE
    test rcx, rcx
    jz .download
    cmp rdx, rcx
    jae .end
.download:
    mov eax, NEXT_DOWNLOAD
.end:
    ret

; gui_next_label(NEXT_*) -> the main button's label.
section .text
public gui_next_label
gui_next_label:
    lea rax, [.checking]
    cmp edi, NEXT_CHECKING
    je .end
    lea rax, [.patch]
    cmp edi, NEXT_PATCH
    je .end
    lea rax, [.resume]
    cmp edi, NEXT_RESUME
    je .end
    lea rax, [.download]
.end:
    ret
    rodata
.checking: db "Checking…", 0
.download: db "Download", 0
.patch:    db "Patch", 0
.resume:   db "Resume", 0
    section .text

; gui_what_to_press(NEXT_*, folder, downloading) -> what a package with
; nothing to choose says: what to do next, given the main button and
; whether a folder is chosen. 0 while a check or a download runs, or when
; everything is downloaded already.
section .text
public gui_what_to_press
gui_what_to_press:
    xor eax, eax
    test edx, edx
    jnz .end
    cmp edi, NEXT_CHECKING
    je .end
    cmp edi, NEXT_DONE
    je .end
    lea rax, [.folder]
    test esi, esi
    jz .end
    lea rax, [.download]
    cmp edi, NEXT_DOWNLOAD
    je .end
    lea rax, [.patch]
    cmp edi, NEXT_PATCH
    je .end
    lea rax, [.resume]
.end:
    ret
    rodata
.folder:   db "Choose a folder, then press Download.", 0
.download: db "Press Download to begin.", 0
.patch:    db "Press Patch to begin.", 0
.resume:   db "Press Resume to continue.", 0
    section .text

; gui_blue_at(xmm0: across) -> eax: the banner's colour `across` it, from 0
; at its left to 1 at its right.
proc gui_blue_at
    frame
    ccall ui_gradient_at, &banner_stops, 4
    done
endproc

; ---------------------------------------------------------------------------
; A frame

; before_drawing_(): what a frame does before it draws anything.
proc before_drawing_
    frame rbx
    call collect_
    call collect_update_
    call collect_pick_
    xor eax, eax
    cmp qword [app+App.task], 0
    je .downloading
    mov rax, [app+App.task_download]
.downloading:
    mov [fst+FrameState.downloading], eax
    mov rax, [app+App.update]
    xor ecx, ecx
    cmp rax, UPDATE_INSTALLING
    sete cl
    cmp rax, UPDATE_RESTARTING
    sete al
    or cl, al
    mov [fst+FrameState.updating], ecx
    ; A file dropped on the window is the package, unless one is being downloaded.
    mov rbx, [ui_in+UiInput.dropped]
    test rbx, rbx
    jz .focus
    cmp dword [fst+FrameState.downloading], 0
    jne .focus
    ccall log_fmt, "gui: file dropped: %q", rbx
    ccall set_text_, &app+App.package, rbx
    mov dword [app+App.reread], 1
.focus:
    ; The package may have been replaced while the window was behind others.
    mov eax, [ui_in+UiInput.focused]
    test eax, eax
    jz .focused
    cmp dword [app+App.focused], 0
    jne .focused
    mov dword [app+App.restat], 1
.focused:
    mov [app+App.focused], eax
    mov edi, [fst+FrameState.downloading]
    call read_info_
    mov edi, [fst+FrameState.downloading]
    call collect_lookup_
    call check_
    done
endproc

; gui_frame(): the window, once. The toolkit calls it for every repaint.
proc gui_frame
    frame rbx
    mov rax, ACCENT_AT_BITS
    movq xmm0, rax
    call gui_blue_at
    ccall ui_set_accent, rax
    call before_drawing_
    xor eax, eax
    cmp qword [app+App.task], 0
    je .checking
    cmp qword [app+App.task_download], 0
    sete al
.checking:
    mov [fst+FrameState.checking], eax
    mov rbx, [app+App.progress]
    mov rdx, [rbx+Progress.done]
    mov rcx, [rbx+Progress.total]
    mov [fst+FrameState.done], rdx
    mov [fst+FrameState.total], rcx
    mov edi, eax
    mov esi, [rbx+Progress.update]
    call gui_next_of
    mov [fst+FrameState.next], eax
    ccall gui_trimmed, [app+App.output+Buf.ptr]
    xor esi, esi
    test rdx, rdx
    setnz sil
    mov edi, [fst+FrameState.next]
    mov edx, [fst+FrameState.downloading]
    call gui_what_to_press
    mov [fst+FrameState.press], rax

    call gui_readout
    call gui_banner
    call gui_central
    call gui_show_log
    call gui_show_depots
    ; While something runs elsewhere, look in on it four times a second.
    cmp qword [app+App.task], 0
    jne .again
    cmp qword [app+App.picker+Picker.lookup], 0
    jne .again
    cmp qword [app+App.update_task], 0
    je .edges
.again:
    ccall ui_request_repaint_after, 250
.edges:
    call gui_resize_edges           ; last, so that the pointer it shows over an edge stays
    done
endproc

; app_init_(mirror or 0): the window as it opens.
proc app_init_
    frame rbx
    mov rbx, rdi
    ccall memset, &app, 0, App_size
    call progress_new
    mov [app+App.progress], rax
    test rbx, rbx
    jz .end
    ccall strdup, rbx
    mov [app+App.mirror], rax
.end:
    done
endproc

; gui_run() -> Err if the window could not be opened; 0 once it has closed.
proc gui_run
    frame
    ccall app_init_, MIRROR
    call check_for_update_
    ccall ui_run, &gui_frame
    done
endproc

; ---------------------------------------------------------------------------
; For tests: what the Rust program's own tests do to its window.

; gui_test_reset(mirror or 0): a window that looks things up on that mirror,
; or nowhere. Whatever the window before held is let go of.
proc gui_test_reset
    frame rbx, r12
    mov rbx, rdi
    cmp qword [app+App.progress], 0
    je .fresh
    ; Stop and wait for what runs.
    mov rax, [app+App.progress]
    mov dword [rax+Progress.stop], 1
    mov rdi, [app+App.task]
    test rdi, rdi
    jz .no_task
    call task_join
    ccall job_free_, rax
.no_task:
    mov rdi, [app+App.update_task]
    test rdi, rdi
    jz .no_update
    call task_join
    ccall update_job_free_, rax
.no_update:
    call info_clear_
    ccall picker_free_, &app+App.picker
    ccall buf_free, &app+App.package
    ccall buf_free, &app+App.output
    ccall buf_free, &app+App.skip
    ccall free, [app+App.mirror]
    ccall choice_free_, &app+App.shown
    ccall choice_free_, &app+App.on_disk_choice
    ccall choice_free_, &app+App.task_choice
    ccall ondisk_release, [app+App.on_disk]
    ccall progress_release, [app+App.progress]
    ccall buf_free, &app+App.meter
    ccall release_free, &app+App.release
    ccall free, [app+App.update_message]
    ccall free, [app+App.update_page]
    ccall free, [app+App.error]
    ccall buf_free, &app+App.log_text
    ccall buf_free, &app+App.log_rows
.fresh:
    mov r12, [app+App.mark]         ; the picture is loaded once
    ccall app_init_, rbx
    mov [app+App.mark], r12
    done
endproc

; gui_test_open(path): open the package, as typing its path would.
proc gui_test_open
    frame
    mov rsi, rdi
    ccall set_text_, &app+App.package, rsi
    ccall read_info_, 0
    done
endproc

; gui_test_choose(path): choose the package in the file dialog, or drop it
; on the window, as the next frame takes it.
proc gui_test_choose
    frame
    mov rsi, rdi
    ccall set_text_, &app+App.package, rsi
    mov dword [app+App.reread], 1
    done
endproc

; gui_test_come_back(): bring the window back to the front, as the next
; frame sees it.
section .text
public gui_test_come_back
gui_test_come_back:
    mov dword [app+App.restat], 1
    ret

; gui_test_set_output(path)
proc gui_test_set_output
    frame
    mov rsi, rdi
    ccall set_text_, &app+App.output, rsi
    done
endproc

; gui_test_settle() -> 1 once no check runs, nor a download that was
; paused; 0 if that took more than ten seconds. Does what a frame does
; before it draws anything. A download not paused keeps running.
proc gui_test_settle
    frame rbx, r12
    call now_ms
    mov r12, rax
.again:
    call collect_
    xor ebx, ebx
    cmp qword [app+App.task], 0
    je .info
    mov rbx, [app+App.task_download]
.info:
    ccall read_info_, rbx
    ccall collect_lookup_, rbx
    call check_
    cmp qword [app+App.task], 0
    je .settled
    cmp qword [app+App.task_download], 0
    je .wait
    mov rax, [app+App.progress]
    cmp dword [rax+Progress.stop], 0
    je .settled
.wait:
    call now_ms
    sub rax, r12
    cmp rax, 10000
    ja .stuck
    ccall sleep_ms, 10
    jmp .again
.settled:
    mov eax, 1
    done
.stuck:
    xor eax, eax
    done
endproc

; gui_test_idle_download(): start a download that fetches nothing and runs
; until it is paused.
proc gui_test_idle_download
    frame
    ccall job_new_, JOB_IDLE, 0, 0
    ccall spawn_, rax
    done
endproc

; gui_test_pause()
section .text
public gui_test_pause
gui_test_pause:
    mov rax, [app+App.progress]
    mov dword [rax+Progress.stop], 1
    ret

; gui_test_chosen_files(buf): append "<depot> <name>\n" for each file that
; Download would download.
proc gui_test_chosen_files
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    call selected_
    test rax, rax
    jz .end
    mov r12, rax
    xor r13d, r13d
.depot:
    cmp r13, [r12+Package.ndepots]
    jae .release
    mov rax, [r12+Package.depots]
    mov r14, [rax+r13*8]
    xor r15d, r15d
.entry:
    cmp r15, [r14+Depot.nentries]
    jae .next
    imul rax, r15, Entry_size
    add rax, [r14+Depot.entries]
    mov ecx, [r14+Depot.id]
    ccall buf_fmt, rbx, `%u %s\n`, rcx, [rax+Entry.name]
    inc r15
    jmp .entry
.next:
    inc r13
    jmp .depot
.release:
    ccall package_release, r12
.end:
    done
endproc

; gui_test_progress() -> the Progress the readout shows.
section .text
public gui_test_progress
gui_test_progress:
    mov rax, [app+App.progress]
    ret

; gui_test_has_previous() -> 1 if a check would start from what was found
; on disk before.
proc gui_test_has_previous
    frame rbx
    call previous_
    mov rbx, rax
    ccall ondisk_release, rbx
    xor eax, eax
    test rbx, rbx
    setnz al
    done
endproc

; gui_test_collect_found() -> 1 if the lookup is still running. Takes what
; it found.
proc gui_test_collect_found
    frame
    ccall collect_lookup_, 0
    xor eax, eax
    cmp qword [app+App.picker+Picker.lookup], 0
    setne al
    done
endproc

; gui_test_record_name() -> the name in the app's record, or 0.
section .text
public gui_test_record_name
gui_test_record_name:
    xor eax, eax
    mov rcx, [app+App.picker+Picker.record]
    test rcx, rcx
    jz .end
    mov rax, [rcx+Record.name]
.end:
    ret

; gui_test_skip(&count) -> the depots left out, u32 each.
section .text
public gui_test_skip
gui_test_skip:
    mov rax, [app+App.skip+Buf.len]
    shr rax, 2
    mov [rdi], rax
    mov rax, [app+App.skip+Buf.ptr]
    ret

; gui_test_choices() -> the picker's Choices.
section .text
public gui_test_choices
gui_test_choices:
    lea rax, [app+App.picker+Picker.choices]
    ret

; gui_test_show(package, record or 0): show a package that is in memory,
; with the record given or by its files, looking nothing up. The window
; counts the package and takes the record over.
proc gui_test_show
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call info_clear_
    ccall picker_free_, &app+App.picker
    ccall package_ref, rbx
    mov [app+App.info_package], rax
    ccall strdup, "(in memory)"
    mov [app+App.info_path], rax
    mov dword [app+App.has_info], 1
    ccall set_text_, &app+App.package, "(in memory)"
    ccall picker_new_, &app+App.picker, rbx, 0
    test r12, r12
    jz .skip
    ccall picker_use_record_, &app+App.picker, rbx, r12
.skip:
    call gui_take_skip
    inc qword [app+App.reads]
    done
endproc

; gui_test_name(dlc, name): the name of a DLC, as a lookup would bring it.
proc gui_test_name
    frame
    mov rdx, rsi
    mov rsi, rdi
    ccall names_put, &app+App.picker+Picker.names, rsi, rdx
    done
endproc

; gui_test_package_frame(): a frame that shows only the package and its
; choices, as the Rust tests draw them, with no folder chosen.
proc gui_test_package_frame
    lvar .area, 32
    frame
    mov rax, ACCENT_AT_BITS
    movq xmm0, rax
    call gui_blue_at
    ccall ui_set_accent, rax
    call gui_parsed
    test rax, rax
    jz .end
    fcalc [rbp+.area], PANEL_MARGIN
    fcalc [rbp+.area+8], PANEL_MARGIN
    fcalc [rbp+.area+16], [ui_in+UiInput.w], sub, PANEL_MARGIN, sub, PANEL_MARGIN
    fcalc [rbp+.area+24], [ui_in+UiInput.h], sub, PANEL_MARGIN
    ccall gui_what_to_press, NEXT_DOWNLOAD, 0, 0
    ccall gui_show_package, &rbp+.area, 1, rax
.end:
    done
endproc

; gui_test_update(UPDATE_*, &version or 0, message or 0, page or 0): put the
; update in a state, as its threads would.
proc gui_test_update
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    ccall release_free, &app+App.release
    test r12, r12
    jz .state
    movdqu xmm0, [r12]
    movdqu [app+App.release], xmm0
    mov rax, [r12+16]
    mov [app+App.release+Version.patch], rax
    ccall strdup, "https://github.com/DLialios/trashpanda/releases/tag/v9.9.9"
    mov [app+App.release+Release.page], rax
.state:
    mov [app+App.update], rbx
    cmp rbx, UPDATE_FAILED
    jne .end
    ccall strdup, r13
    mov r13, rax
    xor eax, eax
    test r14, r14
    jz .failed
    ccall strdup, r14
.failed:
    ccall update_failed_, r13, rax
.end:
    done
endproc

; gui_test_update_job(installing, err or 0, newer, &version, exe or 0): let
; a check for a newer version, or an install, end as given: the next frame
; takes its result as it would a real one's. The window takes the Err over.
proc gui_test_update_job
    lvar .exe
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov [rbp+.exe], r8
    ccall calloc, 1, UpdateJob_size
    test rax, rax
    jz oom
    mov rbx, rax
    mov [rbx+UpdateJob.err], r13
    mov [rbx+UpdateJob.newer], r14
    movdqu xmm0, [r15]
    movdqu [rbx+UpdateJob.release], xmm0
    mov rax, [r15+16]
    mov [rbx+UpdateJob.release+Version.patch], rax
    ccall strdup, "https://github.com/DLialios/trashpanda/releases/tag/v9.9.9"
    mov [rbx+UpdateJob.release+Release.page], rax
    ccall strdup, "trashpanda-linux-x86_64"
    mov [rbx+UpdateJob.release+Release.asset], rax
    mov rsi, [rbp+.exe]
    test rsi, rsi
    jz .state
    lea rdi, [rbx+UpdateJob.exe]
    call buf_puts
.state:
    mov qword [app+App.update], UPDATE_CHECKING
    test r12, r12
    jz .spawn
    ccall gui_test_update, UPDATE_INSTALLING, r15, 0, 0
.spawn:
    ccall task_spawn, &.later, rbx
    mov [app+App.update_task], rax
    done
; A moment passes, as it would for a real one.
.later:
    push rbx
    mov rbx, rdi
    ccall sleep_ms, 60
    mov rax, rbx
    pop rbx
    ret
endproc

; gui_test_check_for_update(): check for a newer version, as the window does
; when it opens. This asks the real releases.
proc gui_test_check_for_update
    frame
    call check_for_update_
    done
endproc

; gui_test_update_state() -> UPDATE_*
section .text
public gui_test_update_state
gui_test_update_state:
    mov rax, [app+App.update]
    ret

; gui_test_error(text or 0): what went wrong, at the foot of the window.
proc gui_test_error
    frame rbx
    mov rbx, rdi
    ccall free, [app+App.error]
    mov qword [app+App.error], 0
    test rbx, rbx
    jz .end
    ccall strdup, rbx
    mov [app+App.error], rax
.end:
    done
endproc

; gui_test_windows(log open, depots open)
section .text
public gui_test_windows
gui_test_windows:
    mov [app+App.log_open], edi
    mov [app+App.picker+Picker.list_open], esi
    ret

; gui_test_picking() -> the PICK_* whose dialog is open.
section .text
public gui_test_picking
gui_test_picking:
    mov eax, [app+App.picking]
    ret
