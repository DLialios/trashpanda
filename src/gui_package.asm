; gui_package.asm - what the window shows of the package last read: the
; app's name and build, and under them each kind of tag the depots have, as
; tiles or as a list. Changing one chooses the depots again by Steam's rule.

%define MODULE_GUI
%define GUI_PART_PACKAGE
%include "gui.inc"

; Where the kinds are being drawn: each adds itself at `cy` and moves it on.
struc Spot
    .x:         resq 1
    .w:         resq 1
    .cy:        resq 1
    .fill:      resq 1              ; for the last list: the height left of it; below 0 for none
endstruc

; One of the things on the package's heading line.
struc Item
    .on:        resq 1
    .w:         resq 1
    .h:         resq 1
    .x:         resq 1
    .row:       resq 1
endstruc

section .bss
    align 8
pk:     resb Spot_size

section .text

; ---------------------------------------------------------------------------
; Which kinds, and how

; gui_arranged(&offer, kinds buf): append a Kind for each kind of tag shown,
; with how it is drawn: tiles for a short choice, a list for a long one and
; for DLC. Every tile kind comes first, in the order of offer_selectors,
; then every list, DLC last.
proc gui_arranged
    lvar .sels, Buf_size
    lvar .kind, Kind_size
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    mov r12, rsi
    bufzero rbp+.sels
    ccall offer_selectors, rbx, &rbp+.sels
    mov r13, [rbp+.sels+Buf.len]
    shr r13, 4
    xor r15d, r15d                  ; first the tiles, then the lists
.pass:
    xor r14d, r14d
.next:
    cmp r14, r13
    jae .passed
    mov rax, r14
    shl rax, 4
    add rax, [rbp+.sels+Buf.ptr]
    movdqu xmm0, [rax]
    movdqu [rbp+.kind+Kind.sel], xmm0
    inc r14
    mov ecx, LOOK_LIST
    cmp qword [rax+Selector.kind], SEL_DLC
    je .look
    ccall offer_count, rbx, &rbp+.kind
    xor ecx, ecx
    cmp rax, LIST_FROM
    setae cl
.look:
    cmp ecx, r15d
    jne .next
    mov [rbp+.kind+Kind.look], rcx
    ccall buf_put, r12, &rbp+.kind, Kind_size
    jmp .next
.passed:
    inc r15d
    cmp r15d, 2
    jb .pass
    ccall buf_free, &rbp+.sels
    done
endproc

; gui_picker_search(&selector) -> the Search for that kind: what its list
; is searched for. Made, empty, if there is none yet.
proc gui_picker_search
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, [app+App.picker+Picker.search+Buf.ptr]
    mov r13, [app+App.picker+Picker.search+Buf.len]
    shr r13, 3
.next:
    test r13, r13
    jz .new
    dec r13
    ccall selector_equal, [r12+r13*8], rbx
    test eax, eax
    jz .next
    mov rax, [r12+r13*8]
    done
.new:
    ccall calloc, 1, Search_size
    test rax, rax
    jz oom
    mov r12, rax
    movdqu xmm0, [rbx]
    movdqu [r12+Search.sel], xmm0
    ccall buf_push8, &app+App.picker+Picker.search, r12
    mov rax, r12
    done
endproc

; sel_id_(&selector) -> an id for the kind, to make its widgets' ids from.
proc sel_id_
    frame rbx
    mov rbx, rdi
    cmp qword [rbx+Selector.kind], SEL_OTHER
    je .other
    ccall ui_id, "kind of tag"
    ccall ui_id_mix, rax, [rbx+Selector.kind]
    done
.other:
    ccall ui_id, [rbx+Selector.name]
    ccall ui_id_mix, rax, 0x7461
    done
endproc

; ---------------------------------------------------------------------------
; Headings

; heading_(label, note or 0, &texts): lay out the heading over a kind of
; tag: its label in capitals, and a weak note. texts gets the two Texts,
; the second 0 without a note.
proc heading_
    frame rbx, r12, r13
    mov r12, rsi
    mov r13, rdx
    ccall ui_strdup, rdi
    mov rbx, rax
.upper:
    movzx ecx, byte [rax]
    test cl, cl
    jz .laid
    lea edx, [rcx-'a']
    cmp edx, 25
    ja .next
    and cl, 0xdf
    mov [rax], cl
.next:
    inc rax
    jmp .upper
.laid:
    uitext [r13], rbx, UI_FONT_REGULAR, UI_TEXT, 14.0, 0.0, 0.7
    mov qword [r13+8], 0
    test r12, r12
    jz .end
    uitext [r13+8], r12, UI_FONT_REGULAR, UI_TEXT_WEAK, 13.0
.end:
    done
endproc

; heading_draw_(&texts; xmm0: the row's height): draw them at the place,
; the label at its left, the note after it, both in the middle of the row.
proc heading_draw_
    lvar .rowh
    lvar .x
    lvar .y
    frame rbx
    mov rbx, rdi
    movsd [rbp+.rowh], xmm0
    mov rax, [rbx]
    fcalc [rbp+.y], [rbp+.rowh], sub, [rax+Text.h], mul, 0.5, add, [pk+Spot.cy]
    uidraw [rbx], [pk+Spot.x], [rbp+.y]
    mov rcx, [rbx+8]
    test rcx, rcx
    jz .end
    mov rax, [rbx]
    fcalc [rbp+.x], [pk+Spot.x], add, [rax+Text.w], add, UI_SPACING_X
    fcalc [rbp+.y], [rbp+.rowh], sub, [rcx+Text.h], mul, 0.5, add, [pk+Spot.cy]
    uidraw [rbx+8], [rbp+.x], [rbp+.y]
.end:
    done
endproc

; ---------------------------------------------------------------------------
; Tiles

; tile_(id, text, chosen, &rect) -> UI_* bits. One value as a tile: lit
; with the accent colour when it is the one chosen.
proc tile_
    lvar .bits
    lvar .fill
    lvar .stroke
    lvar .width
    lvar .t
    lvar .x
    lvar .y
    frame rbx, r12, r13, r14
    mov r12, rsi
    mov r13d, edx
    mov r14, rcx
    ccall ui_interact, rdi, r14, UI_CLICK
    mov [rbp+.bits], rax
    ccall ui_visible, r14
    test eax, eax
    jz .end
    test r13d, r13d
    jz .plain
    call ui_accent
    mov ebx, eax
    fargs 0.25
    mov edi, [ui_vis_noninteractive+WidgetVisuals.bg_fill]
    ccall ui_color_lerp, rdi, rbx
    mov [rbp+.fill], rax
    fargs 0.5
    ccall ui_color_lerp, rbx, UI_HYPERLINK
    mov [rbp+.stroke], rax
    fcalc [rbp+.width], 1.5
    jmp .draw
.plain:
    fargs 0.4
    mov eax, [ui_vis_noninteractive+WidgetVisuals.bg_stroke]
    mov [rbp+.stroke], rax
    test dword [rbp+.bits], UI_HOVERED
    jz .lift
    ccall ui_visuals, [rbp+.bits]
    mov eax, [rax+WidgetVisuals.bg_stroke]
    mov [rbp+.stroke], rax
    fargs 0.7
.lift:
    mov edi, [ui_vis_noninteractive+WidgetVisuals.bg_fill]
    mov esi, [ui_vis_inactive+WidgetVisuals.weak_bg_fill]
    call ui_color_lerp
    mov [rbp+.fill], rax
    fcalc [rbp+.width], 1.0
.draw:
    fargs 8.0
    ccall ui_fill_rect, r14, [rbp+.fill]
    fargs 8.0, [rbp+.width]
    ccall ui_stroke_rect, r14, [rbp+.stroke], UI_STROKE_INSIDE
    ; The words, cut short if the tile is too narrow for them.
    fcalc [rbp+.x], [r14+Rect.w], sub, 24.0, max, 1.0
    mov esi, UI_FONT_REGULAR | UI_TEXT_TRUNCATE
    mov edx, [ui_vis_inactive+WidgetVisuals.fg_stroke]
    test r13d, r13d
    jz .words
    mov esi, UI_FONT_BOLD | UI_TEXT_TRUNCATE
    mov edx, UI_TEXT_STRONG
.words:
    fargs 16.0, [rbp+.x], 0.0
    ccall ui_text, r12, rsi, rdx
    mov [rbp+.t], rax
    fcalc [rbp+.x], [r14+Rect.w], sub, [rax+Text.w], mul, 0.5, add, [r14+Rect.x]
    fcalc [rbp+.y], [r14+Rect.h], sub, [rax+Text.h], mul, 0.5, add, [r14+Rect.y]
    uidraw [rbp+.t], [rbp+.x], [rbp+.y]
.end:
    mov eax, [rbp+.bits]
    done
endproc

; tiles_(&selector) -> 1 if one was chosen. A kind's values as tiles, up to
; four a line and all as wide.
proc tiles_
    lvar .texts, 16
    lvar .values, Buf_size
    lvar .tw
    lvar .r, Rect_size
    lvar .changed
    lvar .id
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov qword [rbp+.changed], 0
    ccall selector_label, rbx
    ccall heading_, rax, 0, &rbp+.texts
    mov rax, [rbp+.texts]
    movsd xmm0, [rax+Text.h]
    lea rdi, [rbp+.texts]
    call heading_draw_
    mov rax, [rbp+.texts]
    fcalc [pk+Spot.cy], [pk+Spot.cy], add, [rax+Text.h], add, UI_SPACING_Y, add, 5.0

    bufzero rbp+.values
    ccall offer_values, &app+App.picker+Picker.offer, rbx, &app+App.picker+Picker.choices, &rbp+.values
    mov rax, [rbp+.values+Buf.len]
    xor edx, edx
    mov ecx, Value_size
    div rcx
    mov r12, rax                    ; how many
    ; As wide as the room allows, for up to four across.
    mov rax, r12
    mov ecx, 4
    cmp rax, rcx
    cmova rax, rcx
    mov ecx, 1
    cmp rax, rcx
    cmovb rax, rcx
    cvtsi2sd xmm14, rax
    dec rax
    cvtsi2sd xmm15, rax
    mulsd xmm15, [.gap]
    movsd xmm13, [pk+Spot.w]
    subsd xmm13, xmm15
    divsd xmm13, xmm14
    cvttsd2si rax, xmm13
    cvtsi2sd xmm13, rax
    movsd [rbp+.tw], xmm13
    ccall sel_id_, rbx
    mov [rbp+.id], rax
    xor r13d, r13d
.tile:
    cmp r13, r12
    jae .tiled
    imul r14, r13, Value_size
    add r14, [rbp+.values+Buf.ptr]
    mov rax, r13
    and eax, 3
    cvtsi2sd xmm15, rax
    movsd xmm14, [rbp+.tw]
    addsd xmm14, [.gap]
    mulsd xmm15, xmm14
    addsd xmm15, [pk+Spot.x]
    movsd [rbp+.r+Rect.x], xmm15
    mov rax, r13
    shr rax, 2
    cvtsi2sd xmm15, rax
    mulsd xmm15, [.line]
    addsd xmm15, [pk+Spot.cy]
    movsd [rbp+.r+Rect.y], xmm15
    fcalc [rbp+.r+Rect.w], [rbp+.tw]
    fcalc [rbp+.r+Rect.h], TILE_HEIGHT
    ccall ui_id_mix, [rbp+.id], r13
    mov edx, [r14+Value.chosen]
    ccall tile_, rax, [r14+Value.name], rdx, &rbp+.r
    inc r13
    test eax, UI_CLICKED
    jz .tile
    cmp dword [r14+Value.chosen], 0
    jne .tile
    ccall choices_free, &app+App.picker+Picker.choices
    ccall choices_clone, &r14+Value.choices, &app+App.picker+Picker.choices
    mov qword [rbp+.changed], 1
    jmp .tile
.tiled:
    ; Past the lines of tiles and the gaps between them.
    lea rax, [r12+3]
    shr rax, 2
    jz .spaced
    cvtsi2sd xmm15, rax
    mulsd xmm15, [.line]
    subsd xmm15, [.gap]
    addsd xmm15, [pk+Spot.cy]
    movsd [pk+Spot.cy], xmm15
.spaced:
    fcalc [pk+Spot.cy], [pk+Spot.cy], add, UI_SPACING_Y
    ccall values_free, &rbp+.values
    mov rax, [rbp+.changed]
    done
    rodata
    align 8
.gap:  dq TILE_GAP
.line: dq 60.0                      ; a tile and the gap under it
endproc

; ---------------------------------------------------------------------------
; Lists

; list_row_(id, tick, on, name, size or 0, &rect) -> UI_* bits. A row of a
; list: its mark - round for one of several, a box to tick otherwise - the
; name, and at the right what choosing it adds. The whole row can be
; clicked, the name too.
proc list_row_
    lvar .bits
    lvar .size
    lvar .left
    lvar .right
    lvar .cy
    lvar .r, Rect_size
    lvar .points, 48
    lvar .room
    lvar .t
    lvar .v
    lvar .name
    frame rbx, r12, r13, r14
    mov r12d, esi
    mov r13d, edx
    mov [rbp+.name], rcx
    mov [rbp+.size], r8
    mov r14, r9
    ccall ui_interact, rdi, r14, UI_CLICK
    mov [rbp+.bits], rax
    ccall ui_visible, r14
    test eax, eax
    jz .end
    ccall ui_visuals, [rbp+.bits]
    mov rbx, rax
    test dword [rbp+.bits], UI_HOVERED
    jz .mark
    fargs 0.25
    mov edi, [ui_vis_hovered+WidgetVisuals.weak_bg_fill]
    call ui_color_fade
    fargs 0.0
    ccall ui_fill_rect, r14, rax
.mark:
    fcalc [rbp+.left], [r14+Rect.x], add, 16.0
    fcalc [rbp+.right], [r14+Rect.x], add, [r14+Rect.w], sub, 16.0
    fcalc [rbp+.cy], [r14+Rect.h], mul, 0.5, add, [r14+Rect.y]
    test r12d, r12d
    jnz .tick
    fcalc [rbp+.v], [rbp+.left], add, 8.0
    fargs [rbp+.v], [rbp+.cy], 7.5
    mov edi, [rbx+WidgetVisuals.bg_fill]
    call ui_fill_circle
    test r13d, r13d
    jz .texts
    fargs [rbp+.v], [rbp+.cy], 3.5
    ccall ui_fill_circle, UI_TEXT_STRONG
    jmp .texts
.tick:
    fcalc [rbp+.r+Rect.x], [rbp+.left]
    fcalc [rbp+.r+Rect.y], [rbp+.cy], sub, 8.0
    fcalc [rbp+.r+Rect.w], 16.0
    fcalc [rbp+.r+Rect.h], 16.0
    fargs 2.0
    mov esi, [rbx+WidgetVisuals.bg_fill]
    ccall ui_fill_rect, &rbp+.r, rsi
    test r13d, r13d
    jz .texts
    fcalc [rbp+.points], [rbp+.left], add, 3.5
    fcalc [rbp+.points+8], [rbp+.cy]
    fcalc [rbp+.points+16], [rbp+.left], add, 7.0
    fcalc [rbp+.points+24], [rbp+.cy], add, 4.5
    fcalc [rbp+.points+32], [rbp+.left], add, 12.5
    fcalc [rbp+.points+40], [rbp+.cy], sub, 4.5
    fargs 2.0
    ccall ui_line, &rbp+.points, 3, UI_TEXT_STRONG
.texts:
    ; The size at the right, and the name in the room left, cut short if
    ; it has to be.
    fcalc [rbp+.left], [rbp+.left], add, 28.0
    fcalc [rbp+.room], [rbp+.right], sub, [rbp+.left]
    cmp qword [rbp+.size], 0
    je .name_text
    uitext [rbp+.t], [rbp+.size], UI_FONT_REGULAR, UI_TEXT, 15.0
    mov rax, [rbp+.t]
    fcalc [rbp+.room], [rbp+.room], sub, [rax+Text.w], sub, 16.0
    fcalc [rbp+.v], [rbp+.right], sub, [rax+Text.w]
    fcalc [rbp+.r+Rect.y], [rax+Text.h], mul, -0.5, add, [rbp+.cy]
    uidraw [rbp+.t], [rbp+.v], [rbp+.r+Rect.y]
.name_text:
    fcalc [rbp+.room], [rbp+.room], max, 1.0
    mov edx, [ui_vis_inactive+WidgetVisuals.fg_stroke]
    fargs 15.0, [rbp+.room], 0.0
    ccall ui_text, [rbp+.name], UI_FONT_REGULAR | UI_TEXT_TRUNCATE, rdx
    mov [rbp+.t], rax
    fcalc [rbp+.v], [rax+Text.h], mul, -0.5, add, [rbp+.cy]
    uidraw [rbp+.t], [rbp+.left], [rbp+.v]
.end:
    mov eax, [rbp+.bits]
    done
endproc

; found_(name, wanted) -> 1 if nothing is searched for, or the name has
; what is, whatever its case.
proc found_
    frame rbx, r12
    mov r12, rsi
    mov eax, 1
    cmp byte [r12], 0
    je .end
    ccall ui_strdup, rdi
    mov rbx, rax
    ccall lower_ascii, rbx
    ccall strstr, rbx, r12
    test rax, rax
    setnz al
    movzx eax, al
.end:
    done
endproc

; list_(&selector) -> 1 if the choice changed. A kind's values, or the DLC,
; as a boxed list with a row for each and what choosing it adds. A long
; list can be searched; DLC can also all be ticked or none. The box scrolls
; at LIST_ROWS rows, or if the place has a height to fill, at that.
proc list_
    lvar .dlc
    lvar .count
    lvar .values, Buf_size
    lvar .nvalues
    lvar .search
    lvar .all
    lvar .changed
    lvar .texts, 16
    lvar .rowh
    lvar .fieldh
    lvar .r, Rect_size
    lvar .size, 16
    lvar .rx
    lvar .start
    lvar .wanted
    lvar .listed
    lvar .rows
    lvar .height
    lvar .view, ScrollView_size
    lvar .id
    lvar .end
    lvar .y
    lvar .t
    lvar .name, Buf_size
    lvar .ticked
    frame rbx, r12, r13, r14, r15
    mov rbx, rdi
    xor eax, eax
    mov [rbp+.changed], rax
    cmp qword [rbx+Selector.kind], SEL_DLC
    sete al
    mov [rbp+.dlc], rax
    mov qword [rbp+.all], -1
    fcalc [rbp+.start], [pk+Spot.cy]
    ccall offer_count, &app+App.picker+Picker.offer, rbx
    mov [rbp+.count], rax
    bufzero rbp+.values
    ccall offer_values, &app+App.picker+Picker.offer, rbx, &app+App.picker+Picker.choices, &rbp+.values
    mov rax, [rbp+.values+Buf.len]
    xor edx, edx
    mov ecx, Value_size
    div rcx
    mov [rbp+.nvalues], rax
    ccall sel_id_, rbx
    mov [rbp+.id], rax

    ; The note: "No extra" and "None" are not counted among the values.
    cmp qword [rbp+.dlc], 0
    je .note_values
    mov rax, [rbp+.count]
    sub rax, [app+App.picker+Picker.choices+Choices.nwithout]
    ccall ui_fmt, "%u of %u chosen", rax, [rbp+.count]
    jmp .heading
.note_values:
    xor ecx, ecx
    xor edx, edx
    mov rsi, [rbp+.values+Buf.ptr]
.note_count:
    cmp rcx, [rbp+.nvalues]
    jae .note_counted
    imul rax, rcx, Value_size
    inc rcx
    cmp dword [rsi+rax+Value.none], 0
    jne .note_count
    inc rdx
    jmp .note_count
.note_counted:
    ccall ui_fmt, "%u to choose from", rdx
.heading:
    mov r12, rax
    ccall selector_label, rbx
    ccall heading_, rax, r12, &rbp+.texts
    mov rax, [rbp+.texts]
    mov rcx, [rbp+.texts+8]
    fcalc [rbp+.rowh], [rax+Text.h], max, [rcx+Text.h]
    ccall gui_picker_search, rbx
    mov [rbp+.search], rax
    cmp qword [rbp+.count], 8
    jbe .head_draw
    ; The search field's height: a line of its text and its margins.
    uitext [rbp+.t], "Search", UI_FONT_REGULAR, UI_TEXT, 14.0
    mov rax, [rbp+.t]
    fcalc [rbp+.fieldh], [rax+Text.h], add, 8.0
    fcalc [rbp+.rowh], [rbp+.rowh], max, [rbp+.fieldh]
.head_draw:
    lea rdi, [rbp+.texts]
    movsd xmm0, [rbp+.rowh]
    call heading_draw_
    cmp qword [rbp+.count], 8
    jbe .head_done
    ; At the right: for DLC, None and All; then the search field.
    fcalc [rbp+.rx], [pk+Spot.x], add, [pk+Spot.w]
    cmp qword [rbp+.dlc], 0
    je .field
    lea r12, [.s_none]
    xor r13d, r13d
.tool:
    ccall ui_button_size, r12, 0, &rbp+.size
    fcalc [rbp+.r+Rect.x], [rbp+.rx], sub, [rbp+.size]
    fcalc [rbp+.r+Rect.y], [rbp+.rowh], sub, [rbp+.size+8], mul, 0.5, add, [pk+Spot.cy]
    fcalc [rbp+.r+Rect.w], [rbp+.size]
    fcalc [rbp+.r+Rect.h], [rbp+.size+8]
    lea rsi, [r13+0x10001]
    ccall ui_id_mix, [rbp+.id], rsi
    ccall ui_button, rax, &rbp+.r, r12, 0
    test eax, UI_CLICKED
    jz .tool_next
    mov [rbp+.all], r13
.tool_next:
    fcalc [rbp+.rx], [rbp+.r+Rect.x], sub, UI_SPACING_X
    lea r12, [.s_all]
    inc r13d
    cmp r13d, 2
    jb .tool
.field:
    fcalc [rbp+.r+Rect.x], [rbp+.rx], sub, 250.0
    fcalc [rbp+.r+Rect.y], [rbp+.rowh], sub, [rbp+.fieldh], mul, 0.5, add, [pk+Spot.cy]
    fcalc [rbp+.r+Rect.w], 250.0
    fcalc [rbp+.r+Rect.h], [rbp+.fieldh]
    ccall ui_id_mix, [rbp+.id], 0x10003
    mov rdx, [rbp+.search]
    add rdx, Search.text
    fargs 14.0, 10.0
    ccall ui_text_edit, rax, &rbp+.r, rdx, "Search"
.head_done:
    fcalc [pk+Spot.cy], [pk+Spot.cy], add, [rbp+.rowh], add, UI_SPACING_Y, add, 5.0

    ; What is searched for, in lower case.
    mov rax, [rbp+.search]
    ccall gui_trimmed, [rax+Search.text+Buf.ptr]
    mov r12, rax
    mov r13, rdx
    lea rdi, [rdx+1]
    call ui_alloc
    mov [rbp+.wanted], rax
    mov byte [rax+r13], 0
    ccall memcpy, rax, r12, r13
    ccall lower_ascii, [rbp+.wanted]

    ; The rows: (DLC, its name) or (the index of a value, its name), for
    ; those the search finds.
    mov rdi, [rbp+.nvalues]
    add rdi, [app+App.picker+Picker.offer+Offer.ndlc]
    shl rdi, 4
    add rdi, 16
    call ui_alloc
    mov [rbp+.listed], rax
    xor r14d, r14d                  ; how many rows
    xor r13d, r13d
    cmp qword [rbp+.dlc], 0
    je .list_values
    bufzero rbp+.name
.list_dlc:
    cmp r13, [app+App.picker+Picker.offer+Offer.ndlc]
    jae .dlc_listed
    mov rax, [app+App.picker+Picker.offer+Offer.dlc]
    mov r15d, [rax+r13*4]
    inc r13
    ccall buf_clear, &rbp+.name
    ccall dlc_name, &app+App.picker+Picker.names, r15, &rbp+.name
    ccall ui_strdup, [rbp+.name+Buf.ptr]
    mov r12, rax
    ccall found_, r12, [rbp+.wanted]
    test eax, eax
    jz .list_dlc
    mov rax, r14
    shl rax, 4
    add rax, [rbp+.listed]
    mov [rax], r15
    mov [rax+8], r12
    inc r14
    jmp .list_dlc
.dlc_listed:
    ccall buf_free, &rbp+.name
    jmp .rows_known
.list_values:
    cmp r13, [rbp+.nvalues]
    jae .rows_known
    imul r15, r13, Value_size
    add r15, [rbp+.values+Buf.ptr]
    ccall found_, [r15+Value.name], [rbp+.wanted]
    test eax, eax
    jz .list_value_next
    mov rax, r14
    shl rax, 4
    add rax, [rbp+.listed]
    mov [rax], r13
    mov rcx, [r15+Value.name]
    mov [rax+8], rcx
    inc r14
.list_value_next:
    inc r13
    jmp .list_values
.rows_known:
    mov [rbp+.rows], r14

    ; All or None: of the DLC listed.
    mov r12, [rbp+.all]
    test r12, r12
    js .box
    mov qword [rbp+.changed], 1
    xor r13d, r13d
.all_next:
    cmp r13, r14
    jae .box
    mov rax, r13
    shl rax, 4
    add rax, [rbp+.listed]
    mov rsi, [rax]
    inc r13
    lea rdi, [app+App.picker+Picker.choices]
    test r12, r12
    jz .all_none
    call choices_without_remove
    jmp .all_next
.all_none:
    call choices_without_insert
    jmp .all_next

.box:
    ; At least LIST_ROWS rows tall if it has the rows for it, even where
    ; the window has less room left: then the kinds scroll as a whole.
    fcalc [rbp+.height], LIST_ROWS, mul, ROW_HEIGHT
    fcmp [pk+Spot.fill], 0.0
    jb .tall
    fcalc [rbp+.height], [pk+Spot.fill], add, [rbp+.start], sub, [pk+Spot.cy], sub, 10.0, max, [rbp+.height]
.tall:
    cvtsi2sd xmm15, r14
    mulsd xmm15, [.row_h]
    movsd [rbp+.y], xmm15            ; the height of all the rows
    minsd xmm15, [rbp+.height]
    movsd [rbp+.height], xmm15
    ; The box: its edge, a margin, the rows, a margin, its edge.
    fcalc [rbp+.r+Rect.x], [pk+Spot.x]
    fcalc [rbp+.r+Rect.y], [pk+Spot.cy]
    fcalc [rbp+.r+Rect.w], [pk+Spot.w]
    fcalc [rbp+.r+Rect.h], [rbp+.height], add, 10.0
    fargs 8.0
    ccall ui_fill_rect, &rbp+.r, UI_FAINT_BG
    fargs 8.0, 1.0
    mov esi, [ui_vis_noninteractive+WidgetVisuals.bg_stroke]
    ccall ui_stroke_rect, &rbp+.r, rsi, UI_STROKE_INSIDE
    fcalc [pk+Spot.cy], [pk+Spot.cy], add, [rbp+.r+Rect.h], add, UI_SPACING_Y
    fcalc [rbp+.r+Rect.x], [rbp+.r+Rect.x], add, 1.0
    fcalc [rbp+.r+Rect.y], [rbp+.r+Rect.y], add, 5.0
    fcalc [rbp+.r+Rect.w], [rbp+.r+Rect.w], sub, 2.0, max, 0.0
    fcalc [rbp+.r+Rect.h], [rbp+.height]
    ccall ui_id_mix, [rbp+.id], 0x10004
    ccall ui_scroll_begin, rax, &rbp+.r, UI_SCROLL_V, &rbp+.view
    fargs ROW_HEIGHT
    ccall ui_scroll_rows, &rbp+.view, [rbp+.rows]
    mov r13, rax
    mov [rbp+.end], rdx
.row:
    cmp r13, [rbp+.end]
    jae .rows_done
    cvtsi2sd xmm15, r13
    mulsd xmm15, [.row_h]
    addsd xmm15, [rbp+.view+ScrollView.y]
    movsd [rbp+.r+Rect.y], xmm15
    fcalc [rbp+.r+Rect.x], [rbp+.view+ScrollView.x]
    fcalc [rbp+.r+Rect.w], [rbp+.view+ScrollView.w]
    fcalc [rbp+.r+Rect.h], ROW_HEIGHT
    mov r14, r13
    shl r14, 4
    add r14, [rbp+.listed]
    inc r13
    ccall ui_id_mix, [rbp+.id], [r14]
    mov r12, rax
    cmp qword [rbp+.dlc], 0
    je .value_row
    ; A DLC: ticked unless it is left out, with what ticking it adds.
    ccall choices_without_has, &app+App.picker+Picker.choices, [r14]
    xor eax, 1
    mov [rbp+.ticked], rax
    ccall select_dlc_size, &app+App.picker+Picker.tags, [app+App.picker+Picker.sizes], [app+App.picker+Picker.nsizes], &app+App.picker+Picker.choices, [r14]
    ccall ui_fmt, "%H", rax
    ccall list_row_, r12, 1, [rbp+.ticked], [r14+8], rax, &rbp+.r
    test eax, UI_CLICKED
    jz .row
    mov qword [rbp+.changed], 1
    mov rsi, [r14]
    lea rdi, [app+App.picker+Picker.choices]
    cmp qword [rbp+.ticked], 0
    je .tick_on
    call choices_without_insert
    jmp .row
.tick_on:
    call choices_without_remove
    jmp .row
.value_row:
    ; A value: one of several, with what choosing it adds, unless it is
    ; "No extra" or "None".
    imul r15, [r14], Value_size
    add r15, [rbp+.values+Buf.ptr]
    xor eax, eax
    cmp dword [r15+Value.none], 0
    jne .value_draw
    ccall select_value_size, &app+App.picker+Picker.tags, [app+App.picker+Picker.sizes], [app+App.picker+Picker.nsizes], &r15+Value.choices, rbx
    ccall ui_fmt, "%H", rax
.value_draw:
    mov edx, [r15+Value.chosen]
    ccall list_row_, r12, 0, rdx, [r14+8], rax, &rbp+.r
    test eax, UI_CLICKED
    jz .row
    cmp dword [r15+Value.chosen], 0
    jne .row
    ccall choices_free, &app+App.picker+Picker.choices
    ccall choices_clone, &r15+Value.choices, &app+App.picker+Picker.choices
    mov qword [rbp+.changed], 1
    jmp .row
.rows_done:
    fargs [rbp+.view+ScrollView.w], [rbp+.y]
    call ui_scroll_end
    ccall values_free, &rbp+.values
    mov rax, [rbp+.changed]
    done
    rodata
    align 8
.row_h:  dq ROW_HEIGHT
.s_none: db "None", 0
.s_all:  db "All", 0
endproc

; ---------------------------------------------------------------------------
; The package

; selectors_(kinds, count, &area) -> 1 if a choice changed. Each kind of
; tag under its heading. The kinds scroll as a whole when the window is too
; short for them; each list scrolls in its own box, which for the last
; takes the height left.
proc selectors_
    lvar .r, Rect_size
    lvar .view, ScrollView_size
    lvar .room
    lvar .top
    lvar .changed
    lvar .last
    lvar .h
    frame rbx, r12, r13, r14
    mov rbx, rdi
    mov r12, rsi
    mov r14, rdx
    mov qword [rbp+.changed], 0
    fcalc [rbp+.room], [r14+24], sub, [r14+8], max, 0.0
    ; The last list is the one that may grow.
    mov qword [rbp+.last], -1
    xor ecx, ecx
.find:
    cmp rcx, r12
    jae .found
    imul rax, rcx, Kind_size
    cmp qword [rbx+rax+Kind.look], LOOK_LIST
    jne .find_next
    mov [rbp+.last], rcx
.find_next:
    inc rcx
    jmp .find
.found:
    ; The bar of the whole gets room of its own beside the kinds: floating
    ; over them, as the lists' own bars do, it would cover those.
    rset rbp+.r, [r14], [r14+8], [r14+16], [rbp+.room]
    ccall ui_id, "kinds"
    ccall ui_scroll_begin, rax, &rbp+.r, UI_SCROLL_V | UI_SCROLL_SOLID, &rbp+.view
    fcalc [pk+Spot.x], [rbp+.view+ScrollView.x]
    fcalc [pk+Spot.w], [rbp+.view+ScrollView.w]
    fcalc [pk+Spot.cy], [rbp+.view+ScrollView.y]
    fcalc [rbp+.top], [rbp+.view+ScrollView.y]
    xor r13d, r13d
.kind:
    cmp r13, r12
    jae .kinds_done
    test r13, r13
    jz .first
    fcalc [pk+Spot.cy], [pk+Spot.cy], add, 14.0
.first:
    imul rdi, r13, Kind_size
    add rdi, rbx
    cmp qword [rdi+Kind.look], LOOK_LIST
    je .list
    call tiles_
    jmp .kind_next
.list:
    fcalc [pk+Spot.fill], -1.0
    cmp r13, [rbp+.last]
    jne .listed
    fcalc [pk+Spot.fill], [rbp+.room], add, [rbp+.top], sub, [pk+Spot.cy]
.listed:
    call list_
.kind_next:
    or [rbp+.changed], rax
    inc r13
    jmp .kind
.kinds_done:
    fcalc [rbp+.h], [pk+Spot.cy], sub, [rbp+.top], sub, UI_SPACING_Y
    fargs [rbp+.view+ScrollView.w], [rbp+.h]
    call ui_scroll_end
    mov rax, [rbp+.changed]
    done
endproc

; gui_show_package(&area, editable, press or 0): the app's name and build,
; and under them each kind of tag the depots have. With nothing to choose,
; it says so and what to `press`. The area is four doubles: x, y, the
; width, and where the room ends.
proc gui_show_package
    lvar .area, 32
    lvar .items, 3 * Item_size
    lvar .name
    lvar .build
    lvar .build_text
    lvar .rowh, 24
    lvar .rowy, 24
    lvar .kinds, Buf_size
    lvar .cx
    lvar .v
    lvar .id
    lvar .r, Rect_size
    lvar .editable
    lvar .press
    lvar .number
    lvar .pos, 24
    frame rbx, r12, r13, r14, r15
    movdqu xmm0, [rdi]
    movdqu xmm1, [rdi+16]
    movdqu [rbp+.area], xmm0
    movdqu [rbp+.area+16], xmm1
    mov [rbp+.editable], rsi
    mov [rbp+.press], rdx
    call gui_parsed
    mov rbx, rax
    ccall memset, &rbp+.items, 0, 3 * Item_size

    ; The name: from Steam's record, else the .lua file's comment, else the ID.
    xor r12d, r12d
    mov rax, [app+App.picker+Picker.record]
    test rax, rax
    jz .lua_name
    mov r12, [rax+Record.name]
    test r12, r12
    jnz .named
.lua_name:
    mov r12, [rbx+Package.app_name]
    test r12, r12
    jnz .named
    cmp dword [rbx+Package.has_app], 0
    je .build_id
    mov eax, [rbx+Package.app]
    ccall ui_fmt, "App %u", rax
    mov r12, rax
.named:
    ; Wrapped, as a line too long for the window would push what is lined
    ; up on the right out of it.
    uitext [rbp+.name], r12, UI_FONT_BOLD, UI_TEXT_STRONG, 28.0
    mov rax, [rbp+.name]
    fcmp [rax+Text.w], [rbp+.area+16]
    jbe .name_fits
    uitext [rbp+.name], r12, UI_FONT_BOLD | UI_TEXT_WRAP, UI_TEXT_STRONG, 28.0, [rbp+.area+16]
    mov rax, [rbp+.name]
.name_fits:
    mov qword [rbp+.items+Item.on], 1
    fcalc [rbp+.items+Item.w], [rax+Text.w]
    fcalc [rbp+.items+Item.h], [rax+Text.h]
.build_id:
    ccall package_build_id, rbx, &rbp+.number
    test eax, eax
    jz .spinner
    ccall ui_fmt, "Build %u", [rbp+.number]
    mov [rbp+.build_text], rax
    mov edx, UI_HYPERLINK
    mov ecx, UI_TEXT
    cmp dword [rbx+Package.has_app], 0
    cmove edx, ecx
    fargs 14.0, 0.0, 0.0
    ccall ui_text, [rbp+.build_text], UI_FONT_REGULAR, rdx
    mov [rbp+.build], rax
    mov qword [rbp+.items+Item_size+Item.on], 1
    fcalc [rbp+.items+Item_size+Item.w], [rax+Text.w]
    fcalc [rbp+.items+Item_size+Item.h], [rax+Text.h]
.spinner:
    cmp qword [app+App.picker+Picker.lookup], 0
    je .flow
    mov qword [rbp+.items+2*Item_size+Item.on], 1
    fcalc [rbp+.items+2*Item_size+Item.w], UI_INTERACT_H
    fcalc [rbp+.items+2*Item_size+Item.h], UI_INTERACT_H

.flow:
    ; Along the line, and on to the next when one does not fit; each line
    ; as tall as its tallest, with all standing on its foot.
    pxor xmm0, xmm0
    movsd [rbp+.rowh], xmm0
    movsd [rbp+.rowh+8], xmm0
    movsd [rbp+.rowh+16], xmm0
    fcalc [rbp+.cx], [rbp+.area]
    xor r13d, r13d                  ; the line
    xor r14d, r14d                  ; whether the line has something
    xor r15d, r15d
.place:
    imul rax, r15, Item_size
    lea r12, [rbp+.items+rax]
    cmp qword [r12+Item.on], 0
    je .place_next
    test r14d, r14d
    jz .placed
    fcalc [rbp+.v], [rbp+.cx], add, [r12+Item.w], sub, [rbp+.area], sub, [rbp+.area+16]
    fcmp [rbp+.v], 0.5
    jbe .placed
    inc r13
    fcalc [rbp+.cx], [rbp+.area]
.placed:
    mov r14d, 1
    fcalc [r12+Item.x], [rbp+.cx]
    mov [r12+Item.row], r13
    fcalc [rbp+.cx], [rbp+.cx], add, [r12+Item.w], add, UI_SPACING_X
    fcalc [rbp+.rowh+r13*8], [rbp+.rowh+r13*8], max, [r12+Item.h]
.place_next:
    inc r15
    cmp r15, 3
    jb .place
    fcalc [rbp+.rowy], [rbp+.area+8]
    fcalc [rbp+.rowy+8], [rbp+.rowy], add, [rbp+.rowh], add, UI_SPACING_Y
    fcalc [rbp+.rowy+16], [rbp+.rowy+8], add, [rbp+.rowh+8], add, UI_SPACING_Y
    ; Where what follows the heading begins.
    fcalc [rbp+.area+8], [rbp+.rowy+r13*8], add, [rbp+.rowh+r13*8], add, UI_SPACING_Y, add, 12.0

    cmp qword [rbp+.items+Item.on], 0
    je .draw_build
    mov rax, [rbp+.items+Item.row]
    fcalc [rbp+.v], [rbp+.rowy+rax*8], add, [rbp+.rowh+rax*8], sub, [rbp+.items+Item.h]
    uidraw [rbp+.name], [rbp+.items+Item.x], [rbp+.v]
.draw_build:
    cmp qword [rbp+.items+Item_size+Item.on], 0
    je .draw_spinner
    mov rax, [rbp+.items+Item_size+Item.row]
    fcalc [rbp+.v], [rbp+.rowy+rax*8], add, [rbp+.rowh+rax*8], sub, [rbp+.items+Item_size+Item.h]
    cmp dword [rbx+Package.has_app], 0
    jne .build_link
    uidraw [rbp+.build], [rbp+.items+Item_size+Item.x], [rbp+.v]
    jmp .draw_spinner
.build_link:
    ccall ui_id, "build link"
    mov [rbp+.id], rax
    fargs [rbp+.items+Item_size+Item.x], [rbp+.v], 14.0
    ccall ui_link, rax, [rbp+.build_text], UI_FONT_REGULAR, 0
    mov r12d, eax
    ccall ui_tooltip, [rbp+.id], "The app's builds on SteamDB, to see whether there is a newer one"
    test r12d, UI_CLICKED
    jz .draw_spinner
    mov eax, [rbx+Package.app]
    ccall ui_fmt, "https://steamdb.info/app/%u/patchnotes/", rax
    ccall ui_open_url, rax
.draw_spinner:
    cmp qword [rbp+.items+2*Item_size+Item.on], 0
    je .kinds_
    mov rax, [rbp+.items+2*Item_size+Item.row]
    fcalc [rbp+.r+Rect.y], [rbp+.rowy+rax*8], add, [rbp+.rowh+rax*8], sub, UI_INTERACT_H
    fcalc [rbp+.r+Rect.x], [rbp+.items+2*Item_size+Item.x]
    fcalc [rbp+.r+Rect.w], UI_INTERACT_H
    fcalc [rbp+.r+Rect.h], UI_INTERACT_H
    ccall ui_id, "lookup spinner"
    mov [rbp+.id], rax
    ccall ui_interact, rax, &rbp+.r, UI_HOVER
    ccall ui_spinner, &rbp+.r
    ccall ui_tooltip, [rbp+.id], "Fetching Steam's record of the app and its DLC"

.kinds_:
    bufzero rbp+.kinds
    ccall gui_arranged, &app+App.picker+Picker.offer, &rbp+.kinds
    mov rax, [rbp+.kinds+Buf.len]
    xor edx, edx
    mov ecx, Kind_size
    div rcx
    mov r12, rax
    test r12, r12
    jnz .choose
    ; Nothing to choose: all there is to say is what to press, in the
    ; middle of the space left.
    cmp qword [app+App.picker+Picker.lookup], 0
    jne .end
    cmp qword [rbp+.press], 0
    je .end
    fcalc [rbp+.v], [rbp+.area+24], sub, [rbp+.area+8], sub, 30.0, mul, 0.5, max, 0.0
    fcalc [rbp+.pos], [rbp+.area]
    fcalc [rbp+.pos+8], [rbp+.area+8], add, [rbp+.v]
    fcalc [rbp+.pos+16], [rbp+.area+16]
    fargs 20.0
    ccall gui_centered, [rbp+.press], UI_FONT_BOLD, UI_TEXT_STRONG, &rbp+.pos
    jmp .end
.choose:
    ccall ui_enable_push, [rbp+.editable]
    ccall selectors_, [rbp+.kinds+Buf.ptr], r12, &rbp+.area
    test rax, rax
    jz .chosen
    call gui_take_skip
.chosen:
    call ui_enable_pop
.end:
    ccall buf_free, &rbp+.kinds
    done
endproc
