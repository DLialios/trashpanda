; installed.asm - the list, kept in the output folder, of the files each
; depot put there. When a newer version of a depot is downloaded into the
; same folder, the files on its list that the new manifest leaves out are
; removed, once the content the new version still uses has been copied out
; of them. Files not on the list, such as saves, mods and anything else,
; are never touched.

%define MODULE_INSTALLED
%include "defs.inc"

; For each depot, the files it put in the folder, as paths with `/`, and
; the manifest last downloaded in full. A depot has no manifest while its
; first download is unfinished, or if the list was made before manifests
; were recorded.
struc Inst
    .arena:     resb Arena_size     ; the names read from the list live here
    .depots:    resb Buf_size       ; InstDepot each
    .manifests: resb Buf_size       ; a depot ID and a manifest ID each, 8 bytes apiece
endstruc

struc InstDepot
    .id:        resq 1
    .names:     resb Buf_size       ; C strings; a set once inst_names_normalize_ has run
endstruc

; A file an earlier version listed and the package's manifests no longer
; have, as inst_dropped_ gives them.
struc Dropped
    .id:        resq 1              ; the depot
    .name:      resq 1
    .in_way:    resq 1              ; whether it is in the way of the new version's files and folders
endstruc

%macro zero3 1
    xor eax, eax
    mov [%1], rax
    mov [%1+8], rax
    mov [%1+16], rax
%endmacro

%macro zero4 1
    zero3 %1
    mov [%1+24], rax
%endmacro

section .rodata
; The list's file name in the output folder.
inst_file:  db ".trashpanda-installed.json", 0
inst_about: db "The files Trash Panda put in this folder, by depot. When a new version of a depot is "
            db "downloaded here, the files listed for it that the new version does not have are removed. "
            db "Nothing else is ever removed.", 0

section .text

; ---------------------------------------------------------------------------
; The list in memory

; inst_free_(list): free everything; the list is empty and usable again.
proc inst_free_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, [rbx+Inst.depots+Buf.ptr]
    mov r13, [rbx+Inst.depots+Buf.len]
    add r13, r12
.next:
    cmp r12, r13
    jae .freed
    ccall buf_free, &r12+InstDepot.names
    add r12, InstDepot_size
    jmp .next
.freed:
    ccall buf_free, &rbx+Inst.depots
    ccall buf_free, &rbx+Inst.manifests
    ccall arena_free, rbx
    done
endproc

; inst_depot_(list, id) -> the depot's InstDepot, or 0. It stays where it
; is only until a depot is added.
inst_depot_:
    mov rax, [rdi+Inst.depots+Buf.ptr]
    mov rcx, [rdi+Inst.depots+Buf.len]
    add rcx, rax
.next:
    cmp rax, rcx
    jae .none
    cmp [rax+InstDepot.id], rsi
    je .end
    add rax, InstDepot_size
    jmp .next
.none:
    xor eax, eax
.end:
    ret

; inst_depot_entry_(list, id) -> the depot's InstDepot, added with no names
; if the list had none.
proc inst_depot_entry_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call inst_depot_
    test rax, rax
    jnz .end
    ccall buf_alloc, &rbx+Inst.depots, InstDepot_size
    mov [rax+InstDepot.id], r12
.end:
    done
endproc

; inst_manifest_(list, id) -> where the depot's ID and manifest are, or 0.
inst_manifest_:
    mov rax, [rdi+Inst.manifests+Buf.ptr]
    mov rcx, [rdi+Inst.manifests+Buf.len]
    add rcx, rax
.next:
    cmp rax, rcx
    jae .none
    cmp [rax], rsi
    je .end
    add rax, 16
    jmp .next
.none:
    xor eax, eax
.end:
    ret

; inst_set_manifest_(list, id, manifest)
proc inst_set_manifest_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    call inst_manifest_
    test rax, rax
    jnz .set
    ccall buf_alloc, &rbx+Inst.manifests, 16
    mov [rax], r12
.set:
    mov [rax+8], r13
    done
endproc

; inst_names_normalize_(names): put a Buf of C strings into byte order and keep
; one of each, which makes it the set the Rust program keeps.
proc inst_names_normalize_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r14, [rbx+Buf.len]
    shr r14, 3
    cmp r14, 2
    jb .end
    mov r12, [rbx+Buf.ptr]
    ccall sort_strs, r12, r14
    mov r13d, 1                     ; the next to look at
    mov r15d, 1                     ; how many are kept
.next:
    cmp r13, r14
    jae .cut
    ccall strcmp, [r12+r15*8-8], [r12+r13*8]
    test eax, eax
    jz .same
    mov rax, [r12+r13*8]
    mov [r12+r15*8], rax
    inc r15
.same:
    inc r13
    jmp .next
.cut:
    shl r15, 3
    mov [rbx+Buf.len], r15
.end:
    done
endproc

; inst_join_(path, folder, name): the path of `name` in `folder`, as
; PathBuf::join makes it, in the Buf `path`.
proc inst_join_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall buf_clear, rbx
    ccall buf_puts, rbx, r12
    mov rcx, [rbx+Buf.len]
    test rcx, rcx
    jz .name
    mov rax, [rbx+Buf.ptr]
    cmp byte [rax+rcx-1], '/'
    je .name
    ccall buf_putc, rbx, '/'
.name:
    ccall buf_puts, rbx, r13
    ccall buf_cstr, rbx
    done
endproc

; ---------------------------------------------------------------------------
; Reading the list

; inst_id_error_(key) -> Err: the key is not a depot ID, and why, in the words
; Rust has for a number that does not parse.
proc inst_id_error_
    frame rbx, r12
    mov rbx, rdi
    lea r12, [.empty]
    cmp byte [rbx], 0
    je .make
    mov rsi, rbx
    cmp byte [rsi], '+'
    jne .digit
    inc rsi
    cmp byte [rsi], 0
    je .invalid
.digit:
    movzx eax, byte [rsi]
    test al, al
    jz .large                       ; nothing but digits: it was too big
    sub eax, '0'
    cmp eax, 9
    ja .invalid
    inc rsi
    jmp .digit
.large:
    lea r12, [.too_large]
    jmp .make
.invalid:
    lea r12, [.bad_digit]
.make:
    ccall err_make, 0, "%s", r12
    ccall err_make, rax, "%q is not a depot ID", rbx
    done
    rodata
.empty:     db "cannot parse integer from empty string", 0
.bad_digit: db "invalid digit found in string", 0
.too_large: db "number too large to fit in target type", 0
endproc

; inst_keys_(object, keys): the keys of a JSON object in byte order, each
; once, appended to the Buf `keys`: the order serde_json's map has them in.
; json_get then gives the value that counts for each, the last.
proc inst_keys_
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    ccall json_len, rbx
    mov r14, rax
    xor r13d, r13d
.next:
    cmp r13, r14
    jae .sort
    ccall json_key, rbx, r13
    ccall buf_push8, r12, rax
    inc r13
    jmp .next
.sort:
    ccall inst_names_normalize_, r12
    done
endproc

; inst_parse_(text, length, list) -> Err. Fill an empty list from the text
; of the file. The JSON goes into the list's arena, and the names stay there.
proc inst_parse_
    lvar .keys, Buf_size
    lvar .value
    lvar .id
    lvar .files
    lvar .index
    lvar .count
    lvar .number
    lvar .has
    frame rbx, r12, r13, r14, r15
    mov rbx, rdx
    zero3 rbp+.keys
    ccall json_parse, rdi, rsi, rbx
    test rax, rax
    jnz .parsed
    ccall err_make, 0, "invalid JSON at byte %u", rdx
    jmp .end
.parsed:
    mov [rbp+.value], rax
    ccall json_get, rax, "depots"
    mov r12, rax
    ccall json_type, r12
    cmp eax, JSON_OBJECT
    je .depots
    ccall err_make, 0, "it lists no depots"
    jmp .end
.depots:
    ccall inst_keys_, r12, &rbp+.keys
    xor r13d, r13d
.depot:
    mov rax, [rbp+.keys+Buf.len]
    shr rax, 3
    cmp r13, rax
    jae .manifests
    mov rax, [rbp+.keys+Buf.ptr]
    mov r14, [rax+r13*8]
    inc r13
    ccall strlen, r14
    ccall parse_u32, r14, rax, &rbp+.id
    test eax, eax
    jnz .depot_files
    ccall inst_id_error_, r14
    jmp .end
.depot_files:
    ccall json_get, r12, r14
    mov [rbp+.files], rax
    ccall json_type, rax
    cmp eax, JSON_ARRAY
    je .list
    ccall err_make, 0, "depot %u has no list of files", [rbp+.id]
    jmp .end
.list:
    ; Two keys can be the same number, as "7" and "+7" are; the later
    ; one's files then replace the earlier one's.
    ccall inst_depot_entry_, rbx, [rbp+.id]
    lea r15, [rax+InstDepot.names]
    mov qword [r15+Buf.len], 0
    ccall json_len, [rbp+.files]
    mov [rbp+.count], rax
    mov qword [rbp+.index], 0
.file:
    mov rsi, [rbp+.index]
    cmp rsi, [rbp+.count]
    jae .files_done
    inc qword [rbp+.index]
    ccall json_at, [rbp+.files], rsi
    ccall json_str, rax
    test rax, rax
    jnz .name
    ccall err_make, 0, "a file name is not text"
    jmp .end
.name:
    ; A name here ends at its first 0, so one with a 0 written into it
    ; would turn into another name. A backslash in its place keeps the
    ; whole of it, and it is refused as unsafe just the same.
    mov rdi, rax
    mov rcx, rdx
.nul:
    test rcx, rcx
    jz .name_done
    dec rcx
    cmp byte [rdi+rcx], 0
    jne .nul
    mov byte [rdi+rcx], '\'
    jmp .nul
.name_done:
    ccall buf_push8, r15, rax
    jmp .file
.files_done:
    ccall inst_names_normalize_, r15
    jmp .depot

    ; Manifest IDs are text, as JSON numbers cannot hold every one. Older
    ; lists have none.
.manifests:
    mov qword [rbp+.keys+Buf.len], 0
    ccall json_get, [rbp+.value], "manifests"
    mov r12, rax
    ccall json_type, r12
    cmp eax, JSON_OBJECT
    jne .ok
    ccall inst_keys_, r12, &rbp+.keys
    xor r13d, r13d
.manifest:
    mov rax, [rbp+.keys+Buf.len]
    shr rax, 3
    cmp r13, rax
    jae .ok
    mov rax, [rbp+.keys+Buf.ptr]
    mov r14, [rax+r13*8]
    inc r13
    mov qword [rbp+.has], 0
    ccall json_get, r12, r14
    ccall json_str, rax
    test rax, rax
    jz .manifest_id
    ccall parse_u64, rax, rdx, &rbp+.number
    mov [rbp+.has], rax
.manifest_id:
    ccall strlen, r14
    ccall parse_u32, r14, rax, &rbp+.id
    test eax, eax
    jnz .manifest_set
    ccall inst_id_error_, r14
    jmp .end
.manifest_set:
    cmp qword [rbp+.has], 0
    jne .manifest_ok
    ccall err_make, 0, "depot %u has no valid manifest ID", [rbp+.id]
    jmp .end
.manifest_ok:
    ccall inst_set_manifest_, rbx, [rbp+.id], [rbp+.number]
    jmp .manifest
.ok:
    xor eax, eax
.end:
    mov r15, rax
    ccall buf_free, &rbp+.keys
    mov rax, r15
    done
endproc

; inst_load_(output, list) -> Err. Read the list in the folder `output`; a
; folder without one has an empty list. After an error the list is empty
; too, and needs no freeing.
proc inst_load_
    lvar .path, Buf_size
    lvar .text, Buf_size
    frame rbx, r12, r13
    mov r12, rdi
    mov rbx, rsi
    ccall memset, rbx, 0, Inst_size
    zero3 rbp+.path
    zero3 rbp+.text
    ccall inst_join_, &rbp+.path, r12, &inst_file
    ccall file_read_all, [rbp+.path+Buf.ptr], &rbp+.text
    test rax, rax
    jz .parse
    mov r13, rax
    cmp dword [r13+Err.kind], ERR_IO
    jne .unreadable
    cmp dword [r13+Err.code], ENOENT
    jne .unreadable
    ccall err_free, r13
    xor r13d, r13d
    jmp .end
.unreadable:
    ccall err_make, r13, "could not read %s", [rbp+.path+Buf.ptr]
    mov r13, rax
    jmp .end
.parse:
    ccall inst_parse_, [rbp+.text+Buf.ptr], [rbp+.text+Buf.len], rbx
    mov r13, rax
    test rax, rax
    jz .end
    ccall inst_free_, rbx
    ccall err_make, r13, "%s is damaged", [rbp+.path+Buf.ptr]
    mov r13, rax
.end:
    ccall buf_free, &rbp+.path
    ccall buf_free, &rbp+.text
    mov rax, r13
    done
endproc

; ---------------------------------------------------------------------------
; Writing the list

; inst_save_(list, output) -> Err. Write the list into the folder `output`,
; replacing the old one in a single step. The text is what serde_json
; writes for it: keys in the byte order of their text, two spaces a level.
proc inst_save_
    lvar .text, Buf_size
    lvar .path, Buf_size
    lvar .temp, Buf_size
    lvar .order, Buf_size
    lvar .count
    lvar .index
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    zero3 rbp+.text
    zero3 rbp+.path
    zero3 rbp+.temp
    zero3 rbp+.order
    ccall buf_puts, &rbp+.text, `{\n  "about": `
    ccall json_put_string, &rbp+.text, &inst_about
    ccall buf_puts, &rbp+.text, `,\n  "depots": `

    ; The depots by the text of their IDs: for each, that text and after
    ; it, 16 bytes on, where the depot is.
    mov r13, [rbx+Inst.depots+Buf.ptr]
    mov r14, [rbx+Inst.depots+Buf.len]
    add r14, r13
.order_depot:
    cmp r13, r14
    jae .depots_ordered
    ccall arena_alloc, rbx, 24
    mov r15, rax
    mov [r15+16], r13
    vcall snprintf, r15, 16, "%lu", [r13+InstDepot.id]
    ccall buf_push8, &rbp+.order, r15
    add r13, InstDepot_size
    jmp .order_depot
.depots_ordered:
    mov r14, [rbp+.order+Buf.len]
    shr r14, 3
    test r14, r14
    jnz .depots
    ccall buf_puts, &rbp+.text, "{}"
    jmp .depots_done
.depots:
    ccall sort_strs, [rbp+.order+Buf.ptr], r14
    ccall buf_puts, &rbp+.text, `{\n`
    xor r13d, r13d
.depot:
    cmp r13, r14
    jae .depots_close
    test r13, r13
    jz .depot_key
    ccall buf_puts, &rbp+.text, `,\n`
.depot_key:
    mov rax, [rbp+.order+Buf.ptr]
    mov r15, [rax+r13*8]
    inc r13
    ccall buf_fmt, &rbp+.text, `    "%s": `, r15
    mov r15, [r15+16]
    lea r15, [r15+InstDepot.names]
    ccall inst_names_normalize_, r15
    mov rax, [r15+Buf.len]
    shr rax, 3
    mov [rbp+.count], rax
    test rax, rax
    jnz .names
    ccall buf_puts, &rbp+.text, "[]"
    jmp .depot
.names:
    ccall buf_puts, &rbp+.text, `[\n`
    mov qword [rbp+.index], 0
.name:
    mov rax, [rbp+.index]
    cmp rax, [rbp+.count]
    jae .names_close
    test rax, rax
    jz .name_text
    ccall buf_puts, &rbp+.text, `,\n`
.name_text:
    ccall buf_puts, &rbp+.text, "      "
    mov rax, [r15+Buf.ptr]
    mov rcx, [rbp+.index]
    ccall json_put_string, &rbp+.text, [rax+rcx*8]
    inc qword [rbp+.index]
    jmp .name
.names_close:
    ccall buf_puts, &rbp+.text, `\n    ]`
    jmp .depot
.depots_close:
    ccall buf_puts, &rbp+.text, `\n  }`
.depots_done:
    ccall buf_puts, &rbp+.text, `,\n  "manifests": `

    ; The manifests the same way: the text of the depot's ID, and 16 bytes
    ; on, the manifest.
    mov qword [rbp+.order+Buf.len], 0
    mov r13, [rbx+Inst.manifests+Buf.ptr]
    mov r14, [rbx+Inst.manifests+Buf.len]
    add r14, r13
.order_manifest:
    cmp r13, r14
    jae .manifests_ordered
    ccall arena_alloc, rbx, 24
    mov r15, rax
    mov rax, [r13+8]
    mov [r15+16], rax
    vcall snprintf, r15, 16, "%lu", [r13]
    ccall buf_push8, &rbp+.order, r15
    add r13, 16
    jmp .order_manifest
.manifests_ordered:
    mov r14, [rbp+.order+Buf.len]
    shr r14, 3
    test r14, r14
    jnz .manifests
    ccall buf_puts, &rbp+.text, "{}"
    jmp .manifests_done
.manifests:
    ccall sort_strs, [rbp+.order+Buf.ptr], r14
    ccall buf_puts, &rbp+.text, `{\n`
    xor r13d, r13d
.manifest:
    cmp r13, r14
    jae .manifests_close
    test r13, r13
    jz .manifest_text
    ccall buf_puts, &rbp+.text, `,\n`
.manifest_text:
    mov rax, [rbp+.order+Buf.ptr]
    mov r15, [rax+r13*8]
    inc r13
    ccall buf_fmt, &rbp+.text, `    "%s": "%u"`, r15, [r15+16]
    jmp .manifest
.manifests_close:
    ccall buf_puts, &rbp+.text, `\n  }`
.manifests_done:
    ccall buf_puts, &rbp+.text, `\n}\n`

    ; Into a new file beside the list, then over it. The new file is
    ; removed first: one may be left by a crash, and a link put there must
    ; never be written through.
    ccall inst_join_, &rbp+.path, r12, &inst_file
    ccall buf_fmt, &rbp+.temp, "%s.new", [rbp+.path+Buf.ptr]
    ccall unlink, [rbp+.temp+Buf.ptr]
    vcall open, [rbp+.temp+Buf.ptr], O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666
    test eax, eax
    js .failed
    mov r13d, eax
    ccall fd_write_all, r13, [rbp+.text+Buf.ptr], [rbp+.text+Buf.len]
    mov r14d, eax
    test eax, eax
    jnz .close
    ccall fsync, r13
    test eax, eax
    jz .close
    call __errno_location wrt ..plt
    mov r14d, [rax]
.close:
    ccall close, r13
    test r14d, r14d
    jz .rename
    ccall err_io, r14
    jmp .wrap
.rename:
    ccall rename, [rbp+.temp+Buf.ptr], [rbp+.path+Buf.ptr]
    xor r15d, r15d
    test eax, eax
    jz .end
.failed:
    call err_errno
.wrap:
    ccall err_make, rax, "could not save the list of installed files, %s", [rbp+.path+Buf.ptr]
    mov r15, rax
.end:
    ccall buf_free, &rbp+.text
    ccall buf_free, &rbp+.path
    ccall buf_free, &rbp+.temp
    ccall buf_free, &rbp+.order
    mov rax, r15
    done
endproc

; ---------------------------------------------------------------------------
; What a new version drops

; inst_files_(depot, names): append the names of a depot's files to the
; Buf `names`. They are the manifest's own strings, not copies.
proc inst_files_
    frame rbx, r12, r13
    mov r12, [rdi+Depot.entries]
    mov r13, [rdi+Depot.nentries]
    mov rbx, rsi
.next:
    test r13, r13
    jz .end
    test dword [r12+Entry.flags], FLAG_DIRECTORY
    jnz .step
    ccall buf_push8, rbx, [r12+Entry.name]
.step:
    add r12, Entry_size
    dec r13
    jmp .next
.end:
    done
endproc

; inst_fold_(arena, name, length) -> a copy of the name without case, for
; comparing names as a disk that ignores case does. Only A to Z are
; folded, where Rust's to_lowercase folds every letter there is: names
; that differ only in the case of other letters count as different here.
proc inst_fold_
    frame rbx
    call arena_dup
    mov rbx, rax
    ccall lower_ascii, rax
    mov rax, rbx
    done
endproc

; inst_package_has_(package, id) -> whether the package has a depot with that ID.
inst_package_has_:
    mov rax, [rdi+Package.depots]
    mov rcx, [rdi+Package.ndepots]
.next:
    test rcx, rcx
    jz .no
    mov rdx, [rax]
    cmp [rdx+Depot.id], esi
    je .yes
    add rax, 8
    dec rcx
    jmp .next
.no:
    xor eax, eax
    ret
.yes:
    mov eax, 1
    ret

; inst_dropped_(list, package, out, scratch): the files the list has for the
; depots of the package that its manifests no longer have, appended to the
; Buf `out` as Dropped: the depot, the name, and whether the file is in the
; way of the new version's own files and folders. `scratch` is an arena
; for the names without case.
proc inst_dropped_
    lvar .wanted, Map_size          ; every file of the package, as named
    lvar .others, Map_size          ; the files of depots not in the package, without case
    lvar .files, Map_size           ; the new version's files, without case
    lvar .folders, Map_size         ; and its folders, named or implied
    lvar .list
    lvar .package
    lvar .out
    lvar .scratch
    lvar .id
    lvar .name
    lvar .length
    lvar .in_way
    frame rbx, r12, r13, r14, r15
    mov [rbp+.list], rdi
    mov [rbp+.package], rsi
    mov [rbp+.out], rdx
    mov [rbp+.scratch], rcx
    zero4 rbp+.wanted
    zero4 rbp+.others
    zero4 rbp+.files
    zero4 rbp+.folders

    ; A file another depot in the package has, which may have moved there,
    ; is kept: so every file of the package is wanted. On a disk that
    ; ignores case, an old "Foo.dat" is the new "foo.dat", so what is in
    ; the way is told without case: taking a file for one in the way only
    ; means downloading what it might have held.
    xor r12d, r12d
.depot:
    mov rax, [rbp+.package]
    cmp r12, [rax+Package.ndepots]
    jae .listed
    mov rax, [rax+Package.depots]
    mov rax, [rax+r12*8]
    inc r12
    mov r13, [rax+Depot.entries]
    mov r14, [rax+Depot.nentries]
.entry:
    test r14, r14
    jz .depot
    test dword [r13+Entry.flags], FLAG_DIRECTORY
    jnz .entry_fold
    ccall map_entry, &rbp+.wanted, [r13+Entry.name], [r13+Entry.namelen]
.entry_fold:
    ccall inst_fold_, [rbp+.scratch], [r13+Entry.name], [r13+Entry.namelen]
    mov r15, rax
    xor ebx, ebx
.entry_slash:
    cmp rbx, [r13+Entry.namelen]
    jae .entry_whole
    cmp byte [r15+rbx], '/'
    jne .entry_step
    ccall map_entry, &rbp+.folders, r15, rbx
.entry_step:
    inc rbx
    jmp .entry_slash
.entry_whole:
    lea rdi, [rbp+.folders]
    lea rax, [rbp+.files]
    test dword [r13+Entry.flags], FLAG_DIRECTORY
    cmovz rdi, rax
    ccall map_entry, rdi, r15, rbx
    add r13, Entry_size
    dec r14
    jmp .entry

    ; The files of depots not being downloaded now must stay, whatever
    ; case they are written in, as nothing would bring them back.
.listed:
    mov rax, [rbp+.list]
    mov r12, [rax+Inst.depots+Buf.ptr]
    mov r13, [rax+Inst.depots+Buf.len]
    add r13, r12
.other:
    cmp r12, r13
    jae .drop
    ccall inst_package_has_, [rbp+.package], [r12+InstDepot.id]
    test eax, eax
    jnz .other_next
    mov r14, [r12+InstDepot.names+Buf.ptr]
    mov r15, [r12+InstDepot.names+Buf.len]
    add r15, r14
.other_name:
    cmp r14, r15
    jae .other_next
    ccall strlen, [r14]
    mov rbx, rax
    ccall inst_fold_, [rbp+.scratch], [r14], rbx
    ccall map_entry, &rbp+.others, rax, rbx
    add r14, 8
    jmp .other_name
.other_next:
    add r12, InstDepot_size
    jmp .other

.drop:
    xor r12d, r12d
.drop_depot:
    mov rax, [rbp+.package]
    cmp r12, [rax+Package.ndepots]
    jae .end
    mov rax, [rax+Package.depots]
    mov rax, [rax+r12*8]
    inc r12
    mov esi, [rax+Depot.id]
    mov [rbp+.id], rsi
    ccall inst_depot_, [rbp+.list], rsi
    test rax, rax
    jz .drop_depot
    mov r13, [rax+InstDepot.names+Buf.ptr]
    mov r14, [rax+InstDepot.names+Buf.len]
    add r14, r13
.drop_name:
    cmp r13, r14
    jae .drop_depot
    mov rax, [r13]
    add r13, 8
    mov [rbp+.name], rax
    ccall strlen, rax
    mov rbx, rax
    mov [rbp+.length], rax
    ccall map_get, &rbp+.wanted, [rbp+.name], rbx
    test rax, rax
    jnz .drop_name
    ccall inst_fold_, [rbp+.scratch], [rbp+.name], rbx
    mov r15, rax
    ccall map_get, &rbp+.others, r15, rbx
    test rax, rax
    jnz .drop_name
    ; In the way: where the new version has a file or a folder, or under
    ; what is now a file.
    mov qword [rbp+.in_way], 1
    ccall map_get, &rbp+.files, r15, rbx
    test rax, rax
    jnz .drop_push
    ccall map_get, &rbp+.folders, r15, rbx
    test rax, rax
    jnz .drop_push
    xor ebx, ebx
.drop_slash:
    cmp rbx, [rbp+.length]
    jae .drop_clear
    cmp byte [r15+rbx], '/'
    jne .drop_step
    ccall map_get, &rbp+.files, r15, rbx
    test rax, rax
    jnz .drop_push
.drop_step:
    inc rbx
    jmp .drop_slash
.drop_clear:
    mov qword [rbp+.in_way], 0
.drop_push:
    ccall buf_push8, [rbp+.out], [rbp+.id]
    ccall buf_push8, [rbp+.out], [rbp+.name]
    ccall buf_push8, [rbp+.out], [rbp+.in_way]
    jmp .drop_name
.end:
    ccall map_free, &rbp+.wanted
    ccall map_free, &rbp+.others
    ccall map_free, &rbp+.files
    ccall map_free, &rbp+.folders
    done
endproc

; inst_existing_(output, name) -> the path of the file `name` in `output`, to
; free(), if it is safe and there is one; else 0.
proc inst_existing_
    lvar .path, Buf_size
    lvar .stat, STAT_SIZE
    frame
    zero3 rbp+.path
    ccall destination, rdi, rsi, &rbp+.path
    test rax, rax
    jz .look
    ccall err_free, rax
    jmp .none
.look:
    ccall lstat, [rbp+.path+Buf.ptr], &rbp+.stat
    test eax, eax
    jnz .none
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    jne .none
    ccall buf_take, &rbp+.path
    done
.none:
    ccall buf_free, &rbp+.path
    xor eax, eax
    done
endproc

; inst_remove_(output, name, progress, &removed) -> 0 or the errno. Remove the
; file `name` from `output`, then the folders that leaves empty; `removed`
; is set to whether a file was removed. An error means the file is still
; there and worth trying again; a name that is unsafe, or no longer a
; file, is not.
proc inst_remove_
    lvar .path, Buf_size
    lvar .stat, STAT_SIZE
    lvar .removed
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov [rbp+.removed], rcx
    mov qword [rcx], 0
    xor r15d, r15d
    zero3 rbp+.path
    ccall destination, r12, r13, &rbp+.path
    test rax, rax
    jz .look
    mov rbx, rax
    ccall progress_log, r14, "Not removing %q: %e", r13, rbx
    ccall err_free, rbx
    jmp .end
.look:
    ccall lstat, [rbp+.path+Buf.ptr], &rbp+.stat
    test eax, eax
    jz .found
    call __errno_location wrt ..plt
    mov eax, [rax]
    cmp eax, ENOENT
    je .end
    mov r15d, eax
    jmp .end
.found:
    mov eax, [rbp+.stat+ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    je .unlink
    ccall progress_log, r14, "Not removing %q: it is no longer a file", r13
    jmp .end
.unlink:
    ccall unlink, [rbp+.path+Buf.ptr]
    test eax, eax
    jz .unlinked
    call __errno_location wrt ..plt
    mov r15d, [rax]
    jmp .end
.unlinked:
    mov rax, [rbp+.removed]
    mov qword [rax], 1
    ccall log_fmt, "installed: removed %q", [rbp+.path+Buf.ptr]
    ; The download makes the new version's folders after this, so removing
    ; one here is harmless. The output folder itself always stays: rbx is
    ; the length of its path without the slashes that may end it.
    ccall strlen, r12
    mov rbx, rax
.output_slash:
    cmp rbx, 1
    jbe .parents
    cmp byte [r12+rbx-1], '/'
    jne .parents
    dec rbx
    jmp .output_slash
.parents:
    mov r13, [rbp+.path+Buf.ptr]
.parent:
    ccall path_parent, r13
    test rax, rax
    jz .end
.parent_slash:
    cmp rax, 1
    jbe .parent_cut
    cmp byte [r13+rax-1], '/'
    jne .parent_cut
    dec rax
    jmp .parent_slash
.parent_cut:
    mov byte [r13+rax], 0
    cmp rax, rbx
    jne .rmdir
    ccall memcmp, r13, r12, rbx
    test eax, eax
    jz .end
.rmdir:
    ccall rmdir, r13
    test eax, eax
    jnz .end                        ; not empty
    ccall log_fmt, "installed: removed the empty folder %q", r13
    jmp .parent
.end:
    ccall buf_free, &rbp+.path
    mov eax, r15d
    done
endproc

; ---------------------------------------------------------------------------
; Before and after a download

; inst_sweep_(output, package, progress, all, kept, &removed) -> Err. List the
; package's files, and remove the files that an earlier download of its
; depots put in `output` and the new version no longer has: all of them if
; `all`, else only those in the way of the new version's, and then the
; paths of the others that are there are appended to the Buf `kept`, to
; free(). `removed` is added to for each file removed. Depots not in the
; package keep their files.
proc inst_sweep_
    lvar .list, Inst_size
    lvar .dropped, Buf_size
    lvar .scratch, Arena_size
    lvar .line, Buf_size
    lvar .path, Buf_size
    lvar .output
    lvar .package
    lvar .progress
    lvar .all
    lvar .kept
    lvar .removed
    lvar .was_removed
    lvar .id
    frame rbx, r12, r13, r14, r15
    mov [rbp+.output], rdi
    mov [rbp+.package], rsi
    mov [rbp+.progress], rdx
    mov [rbp+.all], rcx
    mov [rbp+.kept], r8
    mov [rbp+.removed], r9
    zero3 rbp+.dropped
    zero3 rbp+.scratch
    zero3 rbp+.line
    zero3 rbp+.path
    ccall inst_load_, [rbp+.output], &rbp+.list
    test rax, rax
    jz .loaded
    mov rbx, rax
    ccall progress_log, [rbp+.progress], "%e. Starting a new list, so files an older version left behind stay.", rbx
    ccall err_free, rbx
.loaded:
    ; For the session log: the depots the list has, in the order of their IDs.
    mov r12, [rbp+.list+Inst.depots+Buf.ptr]
    mov r13, [rbp+.list+Inst.depots+Buf.len]
    add r13, r12
.id_next:
    cmp r12, r13
    jae .ids
    ccall buf_push8, &rbp+.dropped, [r12+InstDepot.id]
    add r12, InstDepot_size
    jmp .id_next
.ids:
    mov r13, [rbp+.dropped+Buf.len]
    shr r13, 3
    ccall sort_u64, [rbp+.dropped+Buf.ptr], r13
    ccall inst_join_, &rbp+.path, [rbp+.output], &inst_file
    ccall buf_fmt, &rbp+.line, "installed: %q lists depots [", [rbp+.path+Buf.ptr]
    xor r12d, r12d
.id_text:
    cmp r12, r13
    jae .ids_done
    test r12, r12
    jz .id_number
    ccall buf_puts, &rbp+.line, ", "
.id_number:
    mov rax, [rbp+.dropped+Buf.ptr]
    ccall buf_fmt, &rbp+.line, "%u", [rax+r12*8]
    inc r12
    jmp .id_text
.ids_done:
    ccall buf_putc, &rbp+.line, ']'
    ccall log_write, [rbp+.line+Buf.ptr]
    mov qword [rbp+.dropped+Buf.len], 0

    ccall inst_dropped_, &rbp+.list, [rbp+.package], &rbp+.dropped, &rbp+.scratch
    ; From here the list has, for each depot of the package, its files in
    ; this version.
    xor r12d, r12d
.depot:
    mov rax, [rbp+.package]
    cmp r12, [rax+Package.ndepots]
    jae .sweep
    mov rax, [rax+Package.depots]
    mov r14, [rax+r12*8]
    inc r12
    mov esi, [r14+Depot.id]
    ccall inst_depot_entry_, &rbp+.list, rsi
    lea r13, [rax+InstDepot.names]
    mov qword [r13+Buf.len], 0
    ccall inst_files_, r14, r13
    jmp .depot

.sweep:
    mov r12, [rbp+.dropped+Buf.ptr]
    mov r13, [rbp+.dropped+Buf.len]
    add r13, r12
.each:
    cmp r12, r13
    jae .report
    mov rax, [r12+Dropped.id]
    mov [rbp+.id], rax
    mov r14, [r12+Dropped.name]
    mov r15, [r12+Dropped.in_way]
    add r12, Dropped_size
    cmp qword [rbp+.all], 0
    jne .remove
    test r15, r15
    jnz .remove
    ; Not in the way: it stays for now, as the download may copy content
    ; out of it.
    ccall inst_existing_, [rbp+.output], r14
    test rax, rax
    jz .relist
    mov rdi, [rbp+.kept]
    test rdi, rdi
    jz .unkept
    ccall buf_push8, rdi, rax
    jmp .relist
.unkept:
    ccall free, rax
    ; Whatever stays on disk stays on the list, for a later run to remove.
.relist:
    ccall inst_depot_entry_, &rbp+.list, [rbp+.id]
    lea rdi, [rax+InstDepot.names]
    ccall buf_push8, rdi, r14
    jmp .each
.remove:
    ccall inst_remove_, [rbp+.output], r14, [rbp+.progress], &rbp+.was_removed
    test eax, eax
    jz .gone
    ccall err_io, rax
    mov rbx, rax
    ccall progress_log, [rbp+.progress], "Could not remove %q, which this version no longer has: %s. The next download tries again.", r14, [rbx+Err.msg]
    ccall err_free, rbx
    jmp .relist
.gone:
    mov rax, [rbp+.was_removed]
    mov rcx, [rbp+.removed]
    add [rcx], rax
    jmp .each
.report:
    cmp qword [rbp+.all], 0
    je .save
    mov rax, [rbp+.removed]
    mov rax, [rax]
    test rax, rax
    jz .save
    ccall progress_log, [rbp+.progress], "Removed %u files that an earlier version had and this one does not.", rax
.save:
    ccall inst_save_, &rbp+.list, [rbp+.output]
    mov rbx, rax
    ccall inst_free_, &rbp+.list
    ccall buf_free, &rbp+.dropped
    ccall arena_free, &rbp+.scratch
    ccall buf_free, &rbp+.line
    ccall buf_free, &rbp+.path
    mov rax, rbx
    done
endproc

; installed_begin(output, package, progress, stale, &removed) -> Err. Get
; `output` ready for `package`: list its files, and remove the files that
; an earlier download of its depots put there and that are in the way of
; the new version's. The paths of the other files of the earlier version
; that the new one no longer has are appended to the Buf `stale`, to
; free(): installed_finish removes them, and until then the download may
; copy content out of them. `removed` is set to how many files were removed.
; After an error `stale` may hold paths all the same.
proc installed_begin
    frame
    mov qword [r8], 0
    mov r9, r8
    mov r8, rcx
    xor ecx, ecx
    call inst_sweep_
    done
endproc

; installed_finish(output, package, before, progress) -> Err. Remove the
; files installed_begin left, and say how many were removed, counting the
; `before` that installed_begin removed.
proc installed_finish
    lvar .removed
    frame
    mov [rbp+.removed], rdx
    mov rdx, rcx
    mov ecx, 1
    xor r8d, r8d
    lea r9, [rbp+.removed]
    call inst_sweep_
    done
endproc

; installed_complete(output, package) -> Err. Record that the depots of
; `package` are now in `output` in full.
proc installed_complete
    lvar .list, Inst_size
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov r13, rsi
    ccall inst_load_, r12, &rbp+.list
    test rax, rax
    jnz .end
    xor r14d, r14d
.next:
    cmp r14, [r13+Package.ndepots]
    jae .save
    mov rax, [r13+Package.depots]
    mov rax, [rax+r14*8]
    inc r14
    mov esi, [rax+Depot.id]
    ccall inst_set_manifest_, &rbp+.list, rsi, [rax+Depot.manifest]
    jmp .next
.save:
    ccall inst_save_, &rbp+.list, r12
    mov rbx, rax
    ccall inst_free_, &rbp+.list
    mov rax, rbx
.end:
    done
endproc

; installed_leftovers(output, package, paths): the files in `output` that a
; download of `package` will remove, except those it removes before
; anything else, appended to the Buf `paths`, to free(). Changes nothing.
proc installed_leftovers
    lvar .list, Inst_size
    lvar .dropped, Buf_size
    lvar .scratch, Arena_size
    frame rbx, r12, r13, r14
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    zero3 rbp+.dropped
    zero3 rbp+.scratch
    ccall inst_load_, r12, &rbp+.list
    test rax, rax
    jz .loaded
    ccall err_free, rax
.loaded:
    ccall inst_dropped_, &rbp+.list, r13, &rbp+.dropped, &rbp+.scratch
    mov rbx, [rbp+.dropped+Buf.ptr]
    mov r13, [rbp+.dropped+Buf.len]
    add r13, rbx
.each:
    cmp rbx, r13
    jae .end
    add rbx, Dropped_size
    cmp qword [rbx-Dropped_size+Dropped.in_way], 0
    jne .each
    ccall inst_existing_, r12, [rbx-Dropped_size+Dropped.name]
    test rax, rax
    jz .each
    ccall buf_push8, r14, rax
    jmp .each
.end:
    ccall inst_free_, &rbp+.list
    ccall buf_free, &rbp+.dropped
    ccall arena_free, &rbp+.scratch
    done
endproc

; installed_updating(output, package) -> whether `output` holds another
; version of a depot in `package`, so that downloading the package there
; updates it. Changes nothing.
proc installed_updating
    lvar .list, Inst_size
    lvar .files, Buf_size
    frame rbx, r12, r13, r14, r15
    mov r13, rsi
    zero3 rbp+.files
    ccall inst_load_, rdi, &rbp+.list
    test rax, rax
    jz .loaded
    ccall err_free, rax
.loaded:
    xor r15d, r15d
    xor r14d, r14d
.next:
    cmp r14, [r13+Package.ndepots]
    jae .end
    mov rax, [r13+Package.depots]
    mov r12, [rax+r14*8]
    inc r14
    mov esi, [r12+Depot.id]
    ccall inst_manifest_, &rbp+.list, rsi
    test rax, rax
    jz .by_files
    mov rax, [rax+8]
    cmp rax, [r12+Depot.manifest]
    jne .yes
    jmp .next
    ; A list from before manifests were recorded, or of a first download
    ; not yet finished: another version shows only in the files it lists.
.by_files:
    mov esi, [r12+Depot.id]
    ccall inst_depot_, &rbp+.list, rsi
    test rax, rax
    jz .next
    mov rbx, rax
    mov qword [rbp+.files+Buf.len], 0
    ccall inst_files_, r12, &rbp+.files
    ccall inst_names_normalize_, &rbp+.files
    ccall inst_names_normalize_, &rbx+InstDepot.names
    mov r12, [rbx+InstDepot.names+Buf.len]
    cmp r12, [rbp+.files+Buf.len]
    jne .yes
    mov rbx, [rbx+InstDepot.names+Buf.ptr]
    shr r12, 3
.compare:
    test r12, r12
    jz .next
    dec r12
    mov rax, [rbp+.files+Buf.ptr]
    ccall strcmp, [rbx+r12*8], [rax+r12*8]
    test eax, eax
    jz .compare
.yes:
    mov r15d, 1
.end:
    ccall inst_free_, &rbp+.list
    ccall buf_free, &rbp+.files
    mov eax, r15d
    done
endproc
