; select.asm - which depots to download, by Steam's own rule. The developer
; tags each depot in the app's record with who it is for, and Steam
; downloads every depot whose tags all fit the install: its system,
; architecture and language, whether it wants low violence, and which DLC
; it has. A depot without tags is for everyone. A kind of tag this program
; does not know is offered too, under the name Steam gives it, so that
; nothing a record says about a depot is passed over.
;
; Layouts and the rules of ownership are in model.inc.

%define MODULE_SELECT
%include "defs.inc"
%include "model.inc"

section .bss
    align 8
intern_mutex:   resb MUTEX_SIZE
intern_map:     resb Map_size

section .text

; ---------------------------------------------------------------------------
; Interned text

; intern_n(text, length) -> the one lasting copy of those bytes, as a C string.
proc intern_n
    frame rbx, r12, r13
    mov r12, rdi
    mov r13, rsi
    ccall pthread_mutex_lock, &intern_mutex
    ccall map_get, &intern_map, r12, r13
    test rax, rax
    jz .new
    mov rbx, [rax+MAP_KEY]
    jmp .unlock
.new:
    lea rdi, [r13+1]
    call malloc wrt ..plt
    test rax, rax
    jz oom
    mov rbx, rax
    mov byte [rbx+r13], 0
    ccall memcpy, rbx, r12, r13
    ccall map_entry, &intern_map, rbx, r13
.unlock:
    ccall pthread_mutex_unlock, &intern_mutex
    mov rax, rbx
    done
endproc

; intern(text) -> the one lasting copy of a C string.
proc intern
    frame rbx
    mov rbx, rdi
    ccall strlen, rbx
    ccall intern_n, rbx, rax
    done
endproc

; ---------------------------------------------------------------------------
; Lists: a pointer to malloc'd items, then how many there are.

; list_insert_(&list, index, item size, &item) -> the new item's place.
; Put a copy of the item at `index`, moving those from there on along.
proc list_insert_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rsi, [rbx+8]
    inc rsi
    imul rsi, r13
    ccall realloc, [rbx], rsi
    test rax, rax
    jz oom
    mov [rbx], rax
    mov r15, r12
    imul r15, r13
    add r15, rax
    mov rdx, [rbx+8]
    sub rdx, r12
    imul rdx, r13
    lea rdi, [r15+r13]
    ccall memmove, rdi, r15, rdx
    ccall memcpy, r15, r14, r13
    inc qword [rbx+8]
    mov rax, r15
    done
endproc

; list_remove_(&list, index, item size): take the item at `index` out.
proc list_remove_
    frame rbx
    mov rbx, rdi
    mov rax, rsi
    imul rax, rdx
    mov rdi, [rbx]
    add rdi, rax                    ; the item
    mov rcx, [rbx+8]
    dec rcx
    mov [rbx+8], rcx
    jz .empty
    sub rcx, rsi
    imul rcx, rdx
    lea rsi, [rdi+rdx]
    ccall memmove, rdi, rsi, rcx
    done
.empty:
    ccall free, [rbx]
    mov qword [rbx], 0
    done
endproc

; list_copy_(&from, &to, item size): make `to` a copy of the list `from`.
proc list_copy_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    imul r13, [rbx+8]
    mov rax, [rbx+8]
    mov [r12+8], rax
    mov qword [r12], 0
    test r13, r13
    jz .end
    ccall malloc, r13
    test rax, rax
    jz oom
    mov [r12], rax
    ccall memcpy, rax, [rbx], r13
.end:
    done
endproc

; list_free_(&list)
proc list_free_
    frame rbx
    mov rbx, rdi
    ccall free, [rbx]
    xor eax, eax
    mov [rbx], rax
    mov [rbx+8], rax
    done
endproc

; id_search_(items, count, item size, id) -> rax: where in a list in ID
; order the item with that ID is, or belongs; rdx: 1 if it is there. Each
; item starts with its ID, 8 bytes.
id_search_:
    mov r11, rdx
    xor r8d, r8d
    mov r9, rsi
.next:
    cmp r8, r9
    jae .none
    lea r10, [r8+r9]
    shr r10, 1
    mov rax, r10
    imul rax, r11
    mov rax, [rdi+rax]
    cmp rax, rcx
    je .found
    jb .above
    mov r9, r10
    jmp .next
.above:
    lea r8, [r10+1]
    jmp .next
.found:
    mov rax, r10
    mov edx, 1
    ret
.none:
    mov rax, r8
    xor edx, edx
    ret

; text_search_(items, count, item size, text) -> rax: where in a list in
; byte order of text the item with that text is, or belongs; rdx: 1 if it
; is there. Each item starts with a pointer to its text.
proc text_search_
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor r15d, r15d
.next:
    cmp r15, r12
    jae .none
    ccall strcmp, [rbx], r14
    test eax, eax
    jz .found
    jg .none
    add rbx, r13
    inc r15
    jmp .next
.found:
    mov rax, r15
    mov edx, 1
    done
.none:
    mov rax, r15
    xor edx, edx
    done
endproc

; text_equal_(a, b) -> 1 if both are null, or both the same text.
proc text_equal_
    frame
    cmp rdi, rsi
    je .yes
    test rdi, rdi
    jz .no
    test rsi, rsi
    jz .no
    call strcmp wrt ..plt
    test eax, eax
    jnz .no
.yes:
    mov eax, 1
    done
.no:
    xor eax, eax
    done
endproc

; pairs_set_(&list of Pair, kind, value): set the value of a kind.
proc pairs_set_
    lvar .pair, Pair_size
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall text_search_, [rbx], [rbx+8], Pair_size, r12
    test edx, edx
    jz .new
    shl rax, 4
    add rax, [rbx]
    mov [rax+Pair.value], r13
    done
.new:
    mov [rbp+.pair+Pair.kind], r12
    mov [rbp+.pair+Pair.value], r13
    ccall list_insert_, rbx, rax, Pair_size, &rbp+.pair
    done
endproc

; pairs_remove_(&list of Pair, kind): forget a kind, if it is there.
proc pairs_remove_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall text_search_, [rbx], [rbx+8], Pair_size, r12
    test edx, edx
    jz .end
    ccall list_remove_, rbx, rax, Pair_size
.end:
    done
endproc

; pairs_get_(&list of Pair, kind) -> its value, or 0.
proc pairs_get_
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall text_search_, [rbx], [rbx+8], Pair_size, r12
    mov rcx, rax
    xor eax, eax
    test edx, edx
    jz .end
    shl rcx, 4
    add rcx, [rbx]
    mov rax, [rcx+Pair.value]
.end:
    done
endproc

; pairs_equal_(&list a, &list b) -> 1 if they hold the same kinds and values.
proc pairs_equal_
    frame rbx, r12, r13
    mov rax, [rdi+8]
    cmp rax, [rsi+8]
    jne .no
    mov r13, rax
    mov rbx, [rdi]
    mov r12, [rsi]
.next:
    test r13, r13
    jz .yes
    ccall text_equal_, [rbx+Pair.kind], [r12+Pair.kind]
    test eax, eax
    jz .no
    ccall text_equal_, [rbx+Pair.value], [r12+Pair.value]
    test eax, eax
    jz .no
    add rbx, Pair_size
    add r12, Pair_size
    dec r13
    jmp .next
.yes:
    mov eax, 1
    done
.no:
    xor eax, eax
    done
endproc

; u32_search_(items, count, value) -> rax: where in an ascending list of
; u32 the value is, or belongs; rdx: 1 if it is there.
u32_search_:
    xor eax, eax
.next:
    cmp rax, rsi
    jae .none
    cmp [rdi+rax*4], edx
    je .found
    ja .none
    inc rax
    jmp .next
.found:
    mov edx, 1
    ret
.none:
    xor edx, edx
    ret

; u32_insert_(&list of u32, value): add a value to an ascending list,
; unless it is there.
proc u32_insert_
    lvar .value
    frame rbx
    mov rbx, rdi
    mov [rbp+.value], rsi
    mov edx, esi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call u32_search_
    test edx, edx
    jnz .end
    ccall list_insert_, rbx, rax, 4, &rbp+.value
.end:
    done
endproc

; texts_add_(&list of text, text, sorted): add text to a list, unless it
; is there: where it belongs in byte order if `sorted`, else at the end.
proc texts_add_
    lvar .text
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov [rbp+.text], rsi
    mov r14, rdx
    mov r12, [rbx]
    xor r13d, r13d
.next:
    cmp r13, [rbx+8]
    jae .add
    ccall strcmp, [r12+r13*8], [rbp+.text]
    test eax, eax
    jz .end
    jl .step
    test r14, r14
    jnz .add
.step:
    inc r13
    jmp .next
.add:
    ccall list_insert_, rbx, r13, 8, &rbp+.text
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Tags

; tags_add_system(&tags, platform): add a system, unless it is there.
public tags_add_system
tags_add_system:
    mov ecx, esi
    mov eax, 1
    shl eax, cl
    test [rdi+Tags.systems], eax
    jnz .end
    or [rdi+Tags.systems], eax
    mov edx, [rdi+Tags.nsys]
    mov [rdi+Tags.sys+rdx], sil
    inc dword [rdi+Tags.nsys]
.end:
    ret

; tags_set_other(&tags, kind, value): set the value of a kind this program
; does not know.
proc tags_set_other
    frame rbx, r12, r13
    mov rbx, rdi
    mov r13, rdx
    ccall intern, rsi
    mov r12, rax
    ccall intern, r13
    lea rdi, [rbx+Tags.other]
    ccall pairs_set_, rdi, r12, rax
    done
endproc

; tags_clone(&from, &to)
proc tags_clone
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall memcpy, r12, rbx, Tags_size
    lea rdi, [rbx+Tags.other]
    lea rsi, [r12+Tags.other]
    ccall list_copy_, rdi, rsi, Pair_size
    done
endproc

; tags_free(&tags)
proc tags_free
    frame
    add rdi, Tags.other
    call list_free_
    done
endproc

; tags_equal(&a, &b) -> 1 if they say the same.
proc tags_equal
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ; The systems, in their order.
    mov eax, [rbx+Tags.nsys]
    cmp eax, [r12+Tags.nsys]
    jne .no
    mov eax, [rbx+Tags.sys]
    cmp eax, [r12+Tags.sys]
    jne .no
    mov eax, [rbx+Tags.low_violence]
    cmp eax, [r12+Tags.low_violence]
    jne .no
    mov eax, [rbx+Tags.has_dlc]
    cmp eax, [r12+Tags.has_dlc]
    jne .no
    test eax, eax
    jz .text
    mov eax, [rbx+Tags.dlc]
    cmp eax, [r12+Tags.dlc]
    jne .no
.text:
    ccall text_equal_, [rbx+Tags.arch], [r12+Tags.arch]
    test eax, eax
    jz .no
    ccall text_equal_, [rbx+Tags.language], [r12+Tags.language]
    test eax, eax
    jz .no
    lea rdi, [rbx+Tags.other]
    lea rsi, [r12+Tags.other]
    call pairs_equal_
    done
.no:
    xor eax, eax
    done
endproc

; dup_push_(words buf, text): add a copy of the text to a list of words.
proc dup_push_
    frame rbx
    mov rbx, rdi
    ccall strdup, rsi
    test rax, rax
    jz oom
    ccall buf_push8, rbx, rax
    done
endproc

; tags_words(&tags, &names, words): the tags in the words the selectors
; use, each a malloc'd C string added to the Buf `words`. `names` names the
; DLC, as far as it can.
proc tags_words
    lvar .text, Buf_size
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d
.system:
    cmp r14d, [rbx+Tags.nsys]
    jae .arch
    movzx edi, byte [rbx+Tags.sys+r14]
    call platform_name
    ccall dup_push_, r13, rax
    inc r14d
    jmp .system
.arch:
    mov rdi, [rbx+Tags.arch]
    test rdi, rdi
    jz .language
    call arch_name
    ccall dup_push_, r13, rax
.language:
    mov rdi, [rbx+Tags.language]
    test rdi, rdi
    jz .low_violence
    call language_name
    ccall dup_push_, r13, rax
.low_violence:
    cmp dword [rbx+Tags.low_violence], 0
    je .other
    ccall dup_push_, r13, "Low violence"
.other:
    xor eax, eax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    xor r14d, r14d
.pair:
    cmp r14, [rbx+Tags.nother]
    jae .dlc
    mov rax, r14
    shl rax, 4
    add rax, [rbx+Tags.other]
    ccall buf_fmt, &rbp+.text, "%s: %s", [rax+Pair.kind], [rax+Pair.value]
    ccall buf_take, &rbp+.text
    ccall buf_push8, r13, rax
    inc r14
    jmp .pair
.dlc:
    cmp dword [rbx+Tags.has_dlc], 0
    je .end
    mov edx, [rbx+Tags.dlc]
    ccall dlc_name, r12, rdx, &rbp+.text
    ccall buf_take, &rbp+.text
    ccall buf_push8, r13, rax
.end:
    done
endproc

; words_free(words): free the strings tags_words added, and the Buf's memory.
proc words_free
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, [rbx+Buf.ptr]
    mov r13, [rbx+Buf.len]
    shr r13, 3
.next:
    test r13, r13
    jz .end
    dec r13
    ccall free, [r12+r13*8]
    jmp .next
.end:
    ccall buf_free, rbx
    done
endproc

; ---------------------------------------------------------------------------
; TagMap

; tagmap_put(&tagmap, id, &tags): set a depot's tags. The map takes the
; tags over.
proc tagmap_put
    lvar .item, Tagged_size
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    ccall id_search_, [rbx+TagMap.items], [rbx+TagMap.count], Tagged_size, r12
    test edx, edx
    jz .new
    shl rax, 6
    add rax, [rbx+TagMap.items]
    lea r12, [rax+Tagged.tags]
    ccall tags_free, r12
    ccall memcpy, r12, r13, Tags_size
    done
.new:
    mov [rbp+.item+Tagged.id], r12
    mov r12, rax
    lea rdi, [rbp+.item+Tagged.tags]
    ccall memcpy, rdi, r13, Tags_size
    ccall list_insert_, rbx, r12, Tagged_size, &rbp+.item
    done
endproc

; tagmap_get(&tagmap, id) -> the depot's Tags, or 0.
proc tagmap_get
    frame rbx
    mov rbx, rdi
    mov ecx, esi
    ccall id_search_, [rbx+TagMap.items], [rbx+TagMap.count], Tagged_size, rcx
    mov rcx, rax
    xor eax, eax
    test edx, edx
    jz .end
    shl rcx, 6
    add rcx, [rbx+TagMap.items]
    lea rax, [rcx+Tagged.tags]
.end:
    done
endproc

; tagmap_clone(&from, &to)
proc tagmap_clone
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    ccall list_copy_, rbx, r12, Tagged_size
    xor r13d, r13d
.next:
    cmp r13, [rbx+TagMap.count]
    jae .end
    mov rax, r13
    shl rax, 6
    mov rdi, [rbx+TagMap.items]
    lea rdi, [rdi+rax+Tagged.tags+Tags.other]
    mov rsi, [r12+TagMap.items]
    lea rsi, [rsi+rax+Tagged.tags+Tags.other]
    ccall list_copy_, rdi, rsi, Pair_size
    inc r13
    jmp .next
.end:
    done
endproc

; tagmap_free(&tagmap)
proc tagmap_free
    frame rbx, r12
    mov rbx, rdi
    xor r12d, r12d
.next:
    cmp r12, [rbx+TagMap.count]
    jae .end
    mov rax, r12
    shl rax, 6
    mov rdi, [rbx+TagMap.items]
    lea rdi, [rdi+rax+Tagged.tags]
    call tags_free
    inc r12
    jmp .next
.end:
    ccall list_free_, rbx
    done
endproc

; select_tags(depots, count, record, &tagmap): the tags of each depot: from
; the app's record if there is one, where a depot it does not list has
; none. Without a record, just the systems a depot has programs or
; libraries for, worked out from its files.
proc select_tags
    lvar .tags, Tags_size
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor eax, eax
    mov [r14+TagMap.items], rax
    mov [r14+TagMap.count], rax
.next:
    test r12, r12
    jz .end
    mov r15, [rbx]                  ; the depot
    lea rdi, [rbp+.tags]
    xor eax, eax
    mov ecx, Tags_size / 8
    rep stosq
    test r13, r13
    jz .glimpse
    mov esi, [r15+Depot.id]
    lea rdi, [r13+Record.depots]
    call tagmap_get
    test rax, rax
    jz .put
    ccall tags_clone, rax, &rbp+.tags
    jmp .put
.glimpse:
    ccall glimpse_systems, r15
    mov r15d, eax
    xor ecx, ecx
.system:
    bt r15d, ecx
    jnc .system_next
    push rcx
    push rcx
    lea rdi, [rbp+.tags]
    mov esi, ecx
    call tags_add_system
    pop rcx
    pop rcx
.system_next:
    inc ecx
    cmp ecx, 3
    jb .system
    mov r15, [rbx]
.put:
    mov esi, [r15+Depot.id]
    ccall tagmap_put, r14, rsi, &rbp+.tags
    add rbx, 8
    dec r12
    jmp .next
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Names

; names_put(&names, id, text): remember a DLC's name.
proc names_put
    lvar .item, Named_size
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12d, esi
    ccall strdup, rdx
    test rax, rax
    jz oom
    mov r13, rax
    ccall id_search_, [rbx+Names.items], [rbx+Names.count], Named_size, r12
    test edx, edx
    jz .new
    shl rax, 4
    add rax, [rbx+Names.items]
    mov rdi, [rax+Named.name]
    mov [rax+Named.name], r13
    call free wrt ..plt
    done
.new:
    mov [rbp+.item+Named.id], r12
    mov [rbp+.item+Named.name], r13
    ccall list_insert_, rbx, rax, Named_size, &rbp+.item
    done
endproc

; names_get(&names, id) -> the DLC's name, or 0.
proc names_get
    frame rbx
    mov rbx, rdi
    mov ecx, esi
    ccall id_search_, [rbx+Names.items], [rbx+Names.count], Named_size, rcx
    mov rcx, rax
    xor eax, eax
    test edx, edx
    jz .end
    shl rcx, 4
    add rcx, [rbx+Names.items]
    mov rax, [rcx+Named.name]
.end:
    done
endproc

; names_free(&names)
proc names_free
    frame rbx, r12
    mov rbx, rdi
    xor r12d, r12d
.next:
    cmp r12, [rbx+Names.count]
    jae .end
    mov rax, r12
    shl rax, 4
    add rax, [rbx+Names.items]
    ccall free, [rax+Named.name]
    inc r12
    jmp .next
.end:
    ccall list_free_, rbx
    done
endproc

; dlc_name(&names, id, buf): append the DLC's name if `names` has it (it
; may be null), else "DLC <id>".
proc dlc_name
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    test rbx, rbx
    jz .number
    ccall names_get, rbx, r12
    test rax, rax
    jz .number
    ccall buf_puts, r13, rax
    done
.number:
    ccall buf_fmt, r13, "DLC %u", r12
    done
endproc

; ---------------------------------------------------------------------------
; Selector

; selector_label(&selector) -> what the kind is called.
public selector_label
selector_label:
    mov rax, [rdi+Selector.kind]
    cmp rax, SEL_OTHER
    je .other
    lea rcx, [.system]
    cmp rax, SEL_SYSTEM
    je .known
    lea rcx, [.arch]
    cmp rax, SEL_ARCH
    je .known
    lea rcx, [.language]
    cmp rax, SEL_LANGUAGE
    je .known
    lea rcx, [.low_violence]
    cmp rax, SEL_LOW_VIOLENCE
    je .known
    lea rcx, [.dlc]
.known:
    mov rax, rcx
    ret
.other:
    mov rax, [rdi+Selector.name]
    ret
    rodata
.system:        db "System", 0
.arch:          db "Architecture", 0
.language:      db "Language", 0
.low_violence:  db "Low violence", 0
.dlc:           db "DLC", 0
    section .text

; selector_equal(&a, &b) -> 1 if they are the same kind.
proc selector_equal
    frame
    mov rax, [rdi+Selector.kind]
    cmp rax, [rsi+Selector.kind]
    jne .no
    cmp rax, SEL_OTHER
    jne .yes
    ccall text_equal_, [rdi+Selector.name], [rsi+Selector.name]
    done
.yes:
    mov eax, 1
    done
.no:
    xor eax, eax
    done
endproc

; ---------------------------------------------------------------------------
; Offer

; offer_of(&tagmap, &offer): the values the depots' tags take.
proc offer_of
    lvar .kind, OfferKind_size
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov rdi, r12
    xor eax, eax
    mov ecx, Offer_size / 8
    rep stosq
    xor r13d, r13d
.next:
    cmp r13, [rbx+TagMap.count]
    jae .end
    mov r14, r13
    shl r14, 6
    add r14, [rbx+TagMap.items]
    add r14, Tagged.tags            ; the depot's tags
    mov eax, [r14+Tags.systems]
    or [r12+Offer.systems], eax
    mov eax, [r14+Tags.low_violence]
    or [r12+Offer.low_violence], eax
    mov rsi, [r14+Tags.arch]
    test rsi, rsi
    jz .language
    lea rdi, [r12+Offer.archs]
    ccall texts_add_, rdi, rsi, 1
.language:
    mov rsi, [r14+Tags.language]
    test rsi, rsi
    jz .dlc
    lea rdi, [r12+Offer.languages]
    ccall texts_add_, rdi, rsi, 0
.dlc:
    cmp dword [r14+Tags.has_dlc], 0
    je .other
    mov esi, [r14+Tags.dlc]
    lea rdi, [r12+Offer.dlc]
    call u32_insert_
.other:
    xor r15d, r15d
.pair:
    cmp r15, [r14+Tags.nother]
    jae .step
    mov rax, r15
    shl rax, 4
    add rax, [r14+Tags.other]
    mov rcx, [rax+Pair.kind]
    mov [rbp+.kind+OfferKind.kind], rcx
    ccall text_search_, [r12+Offer.other], [r12+Offer.nother], OfferKind_size, rcx
    test edx, edx
    jnz .have_kind
    mov qword [rbp+.kind+OfferKind.values], 0
    mov qword [rbp+.kind+OfferKind.nvalues], 0
    lea rdi, [r12+Offer.other]
    ccall list_insert_, rdi, rax, OfferKind_size, &rbp+.kind
    jmp .value
.have_kind:
    imul rax, rax, OfferKind_size
    add rax, [r12+Offer.other]
.value:
    lea rdi, [rax+OfferKind.values]
    mov rax, r15
    shl rax, 4
    add rax, [r14+Tags.other]
    ccall texts_add_, rdi, [rax+Pair.value], 1
    inc r15
    jmp .pair
.step:
    inc r13
    jmp .next
.end:
    done
endproc

; offer_free(&offer)
proc offer_free
    frame rbx, r12
    mov rbx, rdi
    lea rdi, [rbx+Offer.archs]
    call list_free_
    lea rdi, [rbx+Offer.languages]
    call list_free_
    lea rdi, [rbx+Offer.dlc]
    call list_free_
    xor r12d, r12d
.next:
    cmp r12, [rbx+Offer.nother]
    jae .end
    imul rdi, r12, OfferKind_size
    add rdi, [rbx+Offer.other]
    add rdi, OfferKind.values
    call list_free_
    inc r12
    jmp .next
.end:
    lea rdi, [rbx+Offer.other]
    call list_free_
    mov dword [rbx+Offer.systems], 0
    mov dword [rbx+Offer.low_violence], 0
    done
endproc

; offer_count(&offer, &selector) -> how many values a kind offers to choose
; from, counting "No extra" or "None" where it has one; for DLC, how many
; DLC there are.
proc offer_count
    frame rbx
    mov rbx, rdi
    mov rax, [rsi+Selector.kind]
    cmp rax, SEL_SYSTEM
    je .system
    cmp rax, SEL_ARCH
    je .arch
    cmp rax, SEL_LANGUAGE
    je .language
    cmp rax, SEL_LOW_VIOLENCE
    je .low_violence
    cmp rax, SEL_OTHER
    je .other
    mov rax, [rbx+Offer.ndlc]
    done
.system:
    mov eax, [rbx+Offer.systems]
    and eax, 7
    popcnt eax, eax
    done
.arch:
    mov rax, [rbx+Offer.narchs]
    done
.language:
    mov rax, [rbx+Offer.nlanguages]
    inc rax
    done
.low_violence:
    mov eax, [rbx+Offer.low_violence]
    and eax, 1
    inc eax
    done
.other:
    mov rax, [rsi+Selector.name]
    ccall text_search_, [rbx+Offer.other], [rbx+Offer.nother], OfferKind_size, rax
    mov rcx, rax
    mov eax, 1
    test edx, edx
    jz .end
    imul rcx, rcx, OfferKind_size
    add rcx, [rbx+Offer.other]
    add rax, [rcx+OfferKind.nvalues]
.end:
    done
endproc

; offer_selectors(&offer, buf): append the kinds of tag there is a choice
; in, in the order they are shown. A kind with a single value and no "none"
; to choose instead, such as the one system a package is for, is not shown,
; though it still applies.
proc offer_selectors
    lvar .selector, Selector_size
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    xor r13d, r13d
.known:
    mov [rbp+.selector+Selector.kind], r13
    mov qword [rbp+.selector+Selector.name], 0
    call .offer
    inc r13
    cmp r13, SEL_OTHER
    jb .known
    xor r13d, r13d
.other:
    cmp r13, [rbx+Offer.nother]
    jae .dlc
    imul rax, r13, OfferKind_size
    add rax, [rbx+Offer.other]
    mov rax, [rax+OfferKind.kind]
    mov qword [rbp+.selector+Selector.kind], SEL_OTHER
    mov [rbp+.selector+Selector.name], rax
    call .offer
    inc r13
    jmp .other
.dlc:
    cmp qword [rbx+Offer.ndlc], 0
    je .end
    mov qword [rbp+.selector+Selector.kind], SEL_DLC
    mov qword [rbp+.selector+Selector.name], 0
    ccall buf_put, r12, &rbp+.selector, Selector_size
.end:
    done

; Add the selector, if it offers more than one value.
.offer:
    sub rsp, 8
    ccall offer_count, rbx, &rbp+.selector
    cmp rax, 1
    jbe .offered
    ccall buf_put, r12, &rbp+.selector, Selector_size
.offered:
    add rsp, 8
    ret
endproc

; value_new_(values, name, none, &choices) -> a new Value at the end of the
; Buf `values`, with a copy of the choices, to change.
proc value_new_
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    ccall buf_alloc, rbx, Value_size
    mov rbx, rax
    mov [rbx+Value.name], r12
    mov [rbx+Value.none], r13d
    lea rsi, [rbx+Value.choices]
    ccall choices_clone, r14, rsi
    mov rax, rbx
    done
endproc

; value_done_(&value, &choices): mark the Value chosen if its choices, now
; changed, are still the ones there were.
proc value_done_
    frame rbx
    mov rbx, rdi
    add rdi, Value.choices
    call choices_equal
    mov [rbx+Value.chosen], eax
    done
endproc

; offer_values(&offer, &selector, &choices, values): append to the Buf
; `values` the values a kind other than DLC can be set to, in the order
; they are offered, each with the choices changed to it. Where "No extra"
; or "None" can be chosen, it comes first.
proc offer_values
    lvar .kind
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor r15d, r15d
    mov rax, [r12+Selector.kind]
    cmp rax, SEL_SYSTEM
    je .system
    cmp rax, SEL_ARCH
    je .arch
    cmp rax, SEL_LANGUAGE
    je .language
    cmp rax, SEL_LOW_VIOLENCE
    je .low_violence
    cmp rax, SEL_OTHER
    je .other
.end:
    done

.system:
    cmp r15d, 3
    jae .end
    bt dword [rbx+Offer.systems], r15d
    jnc .system_next
    mov edi, r15d
    call platform_name
    ccall value_new_, r14, rax, 0, r13
    mov dword [rax+Value.choices+Choices.has_system], 1
    mov [rax+Value.choices+Choices.system], r15d
    ccall value_done_, rax, r13
.system_next:
    inc r15d
    jmp .system

.arch:
    cmp r15, [rbx+Offer.narchs]
    jae .end
    mov rax, [rbx+Offer.archs]
    ccall arch_name, [rax+r15*8]
    ccall value_new_, r14, rax, 0, r13
    mov rcx, [rbx+Offer.archs]
    mov rcx, [rcx+r15*8]
    mov [rax+Value.choices+Choices.arch], rcx
    ccall value_done_, rax, r13
    inc r15
    jmp .arch

.language:
    ccall value_new_, r14, "No extra", 1, r13
    mov qword [rax+Value.choices+Choices.language], 0
    ccall value_done_, rax, r13
.language_next:
    cmp r15, [rbx+Offer.nlanguages]
    jae .end
    mov rax, [rbx+Offer.languages]
    ccall language_name, [rax+r15*8]
    ccall value_new_, r14, rax, 0, r13
    mov rcx, [rbx+Offer.languages]
    mov rcx, [rcx+r15*8]
    mov [rax+Value.choices+Choices.language], rcx
    ccall value_done_, rax, r13
    inc r15
    jmp .language_next

.low_violence:
    ccall value_new_, r14, "Off", 0, r13
    mov qword [rax+Value.choices+Choices.low_violence], 0
    ccall value_done_, rax, r13
    cmp dword [rbx+Offer.low_violence], 0
    je .end
    ccall value_new_, r14, "On", 0, r13
    mov qword [rax+Value.choices+Choices.low_violence], 1
    ccall value_done_, rax, r13
    done

; The values of a kind this program does not know, as Steam wrote them.
.other:
    ccall value_new_, r14, "None", 1, r13
    mov r15, rax
    lea rdi, [r15+Value.choices+Choices.other]
    ccall pairs_remove_, rdi, [r12+Selector.name]
    ccall value_done_, r15, r13
    ccall text_search_, [rbx+Offer.other], [rbx+Offer.nother], OfferKind_size, [r12+Selector.name]
    test edx, edx
    jz .end
    imul rax, rax, OfferKind_size
    add rax, [rbx+Offer.other]
    mov [rbp+.kind], rax
    xor r15d, r15d
.other_next:
    mov rbx, [rbp+.kind]
    cmp r15, [rbx+OfferKind.nvalues]
    jae .end
    mov rax, [rbx+OfferKind.values]
    ccall value_new_, r14, [rax+r15*8], 0, r13
    mov r12, rax
    mov rax, [rbx+OfferKind.values]
    lea rdi, [r12+Value.choices+Choices.other]
    ccall pairs_set_, rdi, [rbx+OfferKind.kind], [rax+r15*8]
    ccall value_done_, r12, r13
    inc r15
    jmp .other_next
endproc

; values_free(values): free what offer_values added, and the Buf's memory.
proc values_free
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, [rbx+Buf.ptr]
    mov r13, [rbx+Buf.len]
    add r13, r12
.next:
    cmp r12, r13
    jae .end
    lea rdi, [r12+Value.choices]
    call choices_free
    add r12, Value_size
    jmp .next
.end:
    ccall buf_free, rbx
    done
endproc

; offer_start(&offer, here, &choices): what is chosen at first: the system
; `here` if it is offered, else the first; 64-bit; English if there is one,
; else no extra language; no low violence; and every DLC. What a kind this
; program does not know means can only be guessed from its values: with
; one, it is taken for a switch like low violence and starts off; with
; several, for a choice like the system, and starts on the first.
proc offer_start
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12d, esi
    mov r13, rdx
    mov rdi, r13
    xor eax, eax
    mov ecx, Choices_size / 8
    rep stosq
    mov eax, [rbx+Offer.systems]
    and eax, 7
    jz .arch
    mov dword [r13+Choices.has_system], 1
    bsf ecx, eax
    mov [r13+Choices.system], ecx
    cmp r12d, PLATFORM_NONE
    je .arch
    bt eax, r12d
    jnc .arch
    mov [r13+Choices.system], r12d
.arch:
    mov r14, [rbx+Offer.narchs]
    test r14, r14
    jz .language
    mov rax, [rbx+Offer.archs]
    mov rax, [rax]
    mov [r13+Choices.arch], rax
.arch_next:
    dec r14
    mov rax, [rbx+Offer.archs]
    ccall strcmp, [rax+r14*8], "64"
    test eax, eax
    jnz .arch_step
    mov rax, [rbx+Offer.archs]
    mov rax, [rax+r14*8]
    mov [r13+Choices.arch], rax
    jmp .language
.arch_step:
    test r14, r14
    jnz .arch_next
.language:
    mov r14, [rbx+Offer.nlanguages]
.language_next:
    test r14, r14
    jz .other
    dec r14
    mov rax, [rbx+Offer.languages]
    ccall strcmp, [rax+r14*8], "english"
    test eax, eax
    jnz .language_next
    mov rax, [rbx+Offer.languages]
    mov rax, [rax+r14*8]
    mov [r13+Choices.language], rax
.other:
    xor r14d, r14d
.other_next:
    cmp r14, [rbx+Offer.nother]
    jae .end
    imul rax, r14, OfferKind_size
    add rax, [rbx+Offer.other]
    inc r14
    cmp qword [rax+OfferKind.nvalues], 1
    jbe .other_next
    mov rcx, [rax+OfferKind.values]
    lea rdi, [r13+Choices.other]
    ccall pairs_set_, rdi, [rax+OfferKind.kind], [rcx]
    jmp .other_next
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Choices

; choices_clone(&from, &to)
proc choices_clone
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    movdqu xmm0, [rbx]
    movdqu xmm1, [rbx+16]
    movdqu [r12], xmm0
    movdqu [r12+16], xmm1
    lea rdi, [rbx+Choices.other]
    lea rsi, [r12+Choices.other]
    ccall list_copy_, rdi, rsi, Pair_size
    lea rdi, [rbx+Choices.without]
    lea rsi, [r12+Choices.without]
    ccall list_copy_, rdi, rsi, 4
    done
endproc

; choices_free(&choices)
proc choices_free
    frame rbx
    mov rbx, rdi
    lea rdi, [rbx+Choices.other]
    call list_free_
    lea rdi, [rbx+Choices.without]
    call list_free_
    done
endproc

; choices_equal(&a, &b) -> 1 if they choose the same.
proc choices_equal
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    mov eax, [rbx+Choices.has_system]
    cmp eax, [r12+Choices.has_system]
    jne .no
    test eax, eax
    jz .low_violence
    mov eax, [rbx+Choices.system]
    cmp eax, [r12+Choices.system]
    jne .no
.low_violence:
    mov rax, [rbx+Choices.low_violence]
    cmp rax, [r12+Choices.low_violence]
    jne .no
    mov rdx, [rbx+Choices.nwithout]
    cmp rdx, [r12+Choices.nwithout]
    jne .no
    shl rdx, 2
    jz .text
    ccall memcmp, [rbx+Choices.without], [r12+Choices.without], rdx
    test eax, eax
    jnz .no
.text:
    ccall text_equal_, [rbx+Choices.arch], [r12+Choices.arch]
    test eax, eax
    jz .no
    ccall text_equal_, [rbx+Choices.language], [r12+Choices.language]
    test eax, eax
    jz .no
    lea rdi, [rbx+Choices.other]
    lea rsi, [r12+Choices.other]
    call pairs_equal_
    done
.no:
    xor eax, eax
    done
endproc

; choices_set_other(&choices, kind, value): choose a value of a kind this
; program does not know.
proc choices_set_other
    frame rbx, r12, r13
    mov rbx, rdi
    mov r13, rdx
    ccall intern, rsi
    mov r12, rax
    ccall intern, r13
    lea rdi, [rbx+Choices.other]
    ccall pairs_set_, rdi, r12, rax
    done
endproc

; choices_remove_other(&choices, kind): choose none of such a kind, which
; leaves out the depots tagged with it.
proc choices_remove_other
    frame
    add rdi, Choices.other
    call pairs_remove_
    done
endproc

; choices_get_other(&choices, kind) -> the value chosen for it, or 0.
proc choices_get_other
    frame
    add rdi, Choices.other
    call pairs_get_
    done
endproc

; choices_without_insert(&choices, dlc): leave a DLC out.
proc choices_without_insert
    frame
    add rdi, Choices.without
    mov esi, esi
    call u32_insert_
    done
endproc

; choices_without_remove(&choices, dlc): take a DLC in again.
proc choices_without_remove
    frame rbx
    lea rbx, [rdi+Choices.without]
    mov edx, esi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call u32_search_
    test edx, edx
    jz .end
    ccall list_remove_, rbx, rax, 4
.end:
    done
endproc

; choices_without_has(&choices, dlc) -> 1 if the DLC is left out.
public choices_without_has
choices_without_has:
    mov edx, esi
    mov rsi, [rdi+Choices.nwithout]
    mov rdi, [rdi+Choices.without]
    call u32_search_
    mov eax, edx
    ret

; ---------------------------------------------------------------------------
; Steam's rule

; select_fits(&tags, &choices) -> 1 if a depot's tags fit the choices, its
; DLC aside.
proc select_fits
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov eax, [rbx+Tags.systems]
    test eax, eax
    jz .arch
    cmp dword [r12+Choices.has_system], 0
    je .no
    mov ecx, [r12+Choices.system]
    bt eax, ecx
    jnc .no
.arch:
    mov rdi, [rbx+Tags.arch]
    test rdi, rdi
    jz .language
    ccall text_equal_, rdi, [r12+Choices.arch]
    test eax, eax
    jz .no
.language:
    mov rdi, [rbx+Tags.language]
    test rdi, rdi
    jz .low_violence
    ccall text_equal_, rdi, [r12+Choices.language]
    test eax, eax
    jz .no
.low_violence:
    cmp dword [rbx+Tags.low_violence], 0
    je .other
    cmp qword [r12+Choices.low_violence], 0
    je .no
.other:
    xor r13d, r13d
.pair:
    cmp r13, [rbx+Tags.nother]
    jae .yes
    mov rax, r13
    shl rax, 4
    add rax, [rbx+Tags.other]
    lea rdi, [r12+Choices.other]
    ccall pairs_get_, rdi, [rax+Pair.kind]
    test rax, rax
    jz .no
    mov rcx, r13
    shl rcx, 4
    add rcx, [rbx+Tags.other]
    ccall text_equal_, rax, [rcx+Pair.value]
    test eax, eax
    jz .no
    inc r13
    jmp .pair
.yes:
    mov eax, 1
    done
.no:
    xor eax, eax
    done
endproc

; select_chosen(&tags, &choices) -> 1 by Steam's rule: a depot is chosen
; when every tag it has fits.
proc select_chosen
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    call select_fits
    test eax, eax
    jz .end
    cmp dword [rbx+Tags.has_dlc], 0
    je .end
    mov esi, [rbx+Tags.dlc]
    mov rdi, r12
    call choices_without_has
    xor eax, 1
.end:
    done
endproc

; select_skip(&tagmap, &choices, ids): append to the Buf `ids` the depots
; the choices leave out, 4 bytes each, ascending.
proc select_skip
    lvar .id
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor r14d, r14d
.next:
    cmp r14, [rbx+TagMap.count]
    jae .end
    mov rdi, r14
    shl rdi, 6
    add rdi, [rbx+TagMap.items]
    mov rax, [rdi+Tagged.id]
    mov [rbp+.id], rax
    add rdi, Tagged.tags
    ccall select_chosen, rdi, r12
    test eax, eax
    jnz .step
    ccall buf_put, r13, &rbp+.id, 4
.step:
    inc r14
    jmp .next
.end:
    done
endproc

; size_of_(sizes, nsizes, id) -> the size listed for the depot, 0 if none is.
size_of_:
    mov rcx, rdx
    mov edx, Sized_size
    push rdi
    call id_search_
    pop rdi
    mov rcx, rax
    xor eax, eax
    test edx, edx
    jz .end
    shl rcx, 4
    mov rax, [rdi+rcx+Sized.size]
.end:
    ret

; select_dlc_size(&tagmap, sizes, nsizes, &choices, dlc) -> what ticking
; the DLC adds under the other choices.
proc select_dlc_size
    lvar .sizes
    lvar .nsizes
    lvar .total
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov [rbp+.sizes], rsi
    mov [rbp+.nsizes], rdx
    mov r12, rcx
    mov r13d, r8d
    mov qword [rbp+.total], 0
    xor r14d, r14d
.next:
    cmp r14, [rbx+TagMap.count]
    jae .end
    mov r15, r14
    shl r15, 6
    add r15, [rbx+TagMap.items]
    inc r14
    cmp dword [r15+Tagged.tags+Tags.has_dlc], 0
    je .next
    cmp [r15+Tagged.tags+Tags.dlc], r13d
    jne .next
    lea rdi, [r15+Tagged.tags]
    ccall select_fits, rdi, r12
    test eax, eax
    jz .next
    ccall size_of_, [rbp+.sizes], [rbp+.nsizes], [r15+Tagged.id]
    add [rbp+.total], rax
    jmp .next
.end:
    mov rax, [rbp+.total]
    done
endproc

; select_value_size(&tagmap, sizes, nsizes, &choices, &selector) -> what
; choosing a value of the selector's kind, as `choices` has it, adds under
; the other choices: the depots chosen that would not be with no value of
; that kind chosen at all.
proc select_value_size
    lvar .sizes
    lvar .nsizes
    lvar .total
    lvar .none, Choices_size
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov [rbp+.sizes], rsi
    mov [rbp+.nsizes], rdx
    mov r12, rcx
    mov r13, r8
    mov qword [rbp+.total], 0
    ccall choices_clone, r12, &rbp+.none
    mov rax, [r13+Selector.kind]
    cmp rax, SEL_SYSTEM
    jne .not_system
    mov dword [rbp+.none+Choices.has_system], 0
    jmp .sum
.not_system:
    cmp rax, SEL_ARCH
    jne .not_arch
    mov qword [rbp+.none+Choices.arch], 0
    jmp .sum
.not_arch:
    cmp rax, SEL_LANGUAGE
    jne .not_language
    mov qword [rbp+.none+Choices.language], 0
    jmp .sum
.not_language:
    cmp rax, SEL_LOW_VIOLENCE
    jne .not_low_violence
    mov qword [rbp+.none+Choices.low_violence], 0
    jmp .sum
.not_low_violence:
    cmp rax, SEL_OTHER
    jne .dlc
    lea rdi, [rbp+.none+Choices.other]
    ccall pairs_remove_, rdi, [r13+Selector.name]
    jmp .sum
.dlc:
    ; Without any DLC at all.
    xor r14d, r14d
.dlc_next:
    cmp r14, [rbx+TagMap.count]
    jae .sum
    mov r15, r14
    shl r15, 6
    add r15, [rbx+TagMap.items]
    inc r14
    cmp dword [r15+Tagged.tags+Tags.has_dlc], 0
    je .dlc_next
    mov esi, [r15+Tagged.tags+Tags.dlc]
    lea rdi, [rbp+.none+Choices.without]
    call u32_insert_
    jmp .dlc_next
.sum:
    xor r14d, r14d
.next:
    cmp r14, [rbx+TagMap.count]
    jae .end
    mov r15, r14
    shl r15, 6
    add r15, [rbx+TagMap.items]
    inc r14
    lea rdi, [r15+Tagged.tags]
    ccall select_chosen, rdi, r12
    test eax, eax
    jz .next
    lea rdi, [r15+Tagged.tags]
    ccall select_chosen, rdi, &rbp+.none
    test eax, eax
    jnz .next
    ccall size_of_, [rbp+.sizes], [rbp+.nsizes], [r15+Tagged.id]
    add [rbp+.total], rax
    jmp .next
.end:
    ccall choices_free, &rbp+.none
    mov rax, [rbp+.total]
    done
endproc

; arch_name(arch) -> "<arch>-bit".
proc arch_name
    lvar .text, Buf_size
    frame rbx
    xor eax, eax
    mov [rbp+.text+Buf.ptr], rax
    mov [rbp+.text+Buf.len], rax
    mov [rbp+.text+Buf.cap], rax
    mov rax, rdi
    ccall buf_fmt, &rbp+.text, "%s-bit", rax
    ccall intern_n, [rbp+.text+Buf.ptr], [rbp+.text+Buf.len]
    mov rbx, rax
    ccall buf_free, &rbp+.text
    mov rax, rbx
    done
endproc

; language_name(code) -> the name of a Steam language code, from Steam's
; own list; a code not in it as Steam wrote it.
proc language_name
    frame rbx, r12
    mov rbx, rdi
    lea r12, [.names]
.next:
    cmp byte [r12], 0
    je .unknown
    ccall strcmp, rbx, r12
    mov ecx, eax
    ; On to the name, after the code.
.code:
    cmp byte [r12], 0
    lea r12, [r12+1]
    jne .code
    test ecx, ecx
    jz .found
.name:
    cmp byte [r12], 0
    lea r12, [r12+1]
    jne .name
    jmp .next
.found:
    mov rax, r12
    done
.unknown:
    mov rax, rbx
    done
    rodata
; A code, then its name; an empty code ends the list.
.names:
    db "english", 0, "English", 0
    db "german", 0, "German", 0
    db "french", 0, "French", 0
    db "italian", 0, "Italian", 0
    db "koreana", 0, "Korean", 0
    db "spanish", 0, "Spanish (Spain)", 0
    db "latam", 0, "Spanish (Latin America)", 0
    db "schinese", 0, "Chinese (Simplified)", 0
    db "tchinese", 0, "Chinese (Traditional)", 0
    db "russian", 0, "Russian", 0
    db "thai", 0, "Thai", 0
    db "japanese", 0, "Japanese", 0
    db "portuguese", 0, "Portuguese", 0
    db "brazilian", 0, "Portuguese (Brazil)", 0
    db "polish", 0, "Polish", 0
    db "danish", 0, "Danish", 0
    db "dutch", 0, "Dutch", 0
    db "finnish", 0, "Finnish", 0
    db "norwegian", 0, "Norwegian", 0
    db "swedish", 0, "Swedish", 0
    db "hungarian", 0, "Hungarian", 0
    db "czech", 0, "Czech", 0
    db "romanian", 0, "Romanian", 0
    db "turkish", 0, "Turkish", 0
    db "arabic", 0, "Arabic", 0
    db "bulgarian", 0, "Bulgarian", 0
    db "greek", 0, "Greek", 0
    db "ukrainian", 0, "Ukrainian", 0
    db "vietnamese", 0, "Vietnamese", 0
    db "indonesian", 0, "Indonesian", 0
    db 0
endproc
