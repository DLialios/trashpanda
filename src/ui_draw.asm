; ui_draw.asm - drawing: shapes and images with cairo, text with pango.
; The fonts are Noto Sans and its semibold, carried in the program and
; handed to fontconfig, so that the window looks the same on every system.

%define MODULE_UI
%define UI_PART_DRAW
%include "ui.inc"

PANGO_SCALE equ 1024

section .rodata
font_regular:
    incbin "assets/fonts/NotoSans-Regular.ttf"
font_regular_end:
font_bold:
    incbin "assets/fonts/NotoSans-SemiBold.ttf"
font_bold_end:

    align 8
f_inv255:       dq 0.00392156862745098
f_half:         dq 0.5
f_zero:         dq 0.0
f_halfpi:       dq 1.5707963267948966
f_pi:           dq 3.141592653589793
f_3halfpi:      dq 4.71238898038469
f_2pi:          dq 6.283185307179586
f_mhalfpi:      dq -1.5707963267948966
f_scale:        dq 1024.0

section .bss
draw_ready:     resd 1

section .text

; ui_draw_init_(): once, before any text is laid out.
proc ui_draw_init_
    frame
    cmp dword [draw_ready], 0
    jne .end
    mov dword [draw_ready], 1
    ccall ui_add_font_, &font_regular, font_regular_end - font_regular
    ccall ui_add_font_, &font_bold, font_bold_end - font_bold
.end:
    done
endproc

; Give fontconfig a font that is in memory: through a file that is too.
proc ui_add_font_
    lvar .path, 64
    frame rbx, r12, r13
    mov r12, rdi
    mov r13, rsi
    ccall memfd_create, "trashpanda-font", 0
    test eax, eax
    js .end
    mov ebx, eax
    ccall fd_write_all, rbx, r12, r13
    vcall snprintf, &rbp+.path, 64, "/proc/self/fd/%d", rbx
    ccall FcConfigAppFontAddFile, 0, &rbp+.path
    ; The file stays open: the font is read from it when first used.
.end:
    done
endproc

; ui_source_(colour): what cairo draws with next. A disabled region's
; fading comes in here.
proc ui_source_
    frame
    mov eax, edi
    shr eax, 24
    cvtsi2sd xmm0, eax
    mov eax, edi
    shr eax, 16
    and eax, 255
    cvtsi2sd xmm1, eax
    mov eax, edi
    shr eax, 8
    and eax, 255
    cvtsi2sd xmm2, eax
    and edi, 255
    cvtsi2sd xmm3, edi
    movsd xmm4, [f_inv255]
    mulsd xmm0, xmm4
    mulsd xmm1, xmm4
    mulsd xmm2, xmm4
    mulsd xmm3, xmm4
    mulsd xmm3, [ui_s+UiState.opacity]
    mov rdi, [ui_s+UiState.cr]
    call cairo_set_source_rgba wrt ..plt
    done
endproc

; ui_path_rect_(xmm0-3: x, y, w, h; xmm4: corner radius): give cairo the
; outline of a rectangle, its corners rounded.
proc ui_path_rect_
    lvar .x
    lvar .y
    lvar .w
    lvar .h
    lvar .r
    lvar .x0
    lvar .y0
    lvar .x1
    lvar .y1
    frame
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    movsd [rbp+.w], xmm2
    movsd [rbp+.h], xmm3
    mulsd xmm2, [f_half]
    mulsd xmm3, [f_half]
    minsd xmm4, xmm2
    minsd xmm4, xmm3
    movsd [rbp+.r], xmm4
    comisd xmm4, [f_zero]
    ja .round
    crcall cairo_rectangle, [rbp+.x], [rbp+.y], [rbp+.w], [rbp+.h]
    done
.round:
    movsd xmm0, [rbp+.x]
    movsd xmm1, xmm0
    addsd xmm0, xmm4
    movsd [rbp+.x0], xmm0
    addsd xmm1, [rbp+.w]
    subsd xmm1, xmm4
    movsd [rbp+.x1], xmm1
    movsd xmm0, [rbp+.y]
    movsd xmm1, xmm0
    addsd xmm0, xmm4
    movsd [rbp+.y0], xmm0
    addsd xmm1, [rbp+.h]
    subsd xmm1, xmm4
    movsd [rbp+.y1], xmm1
    ccall cairo_new_sub_path, [ui_s+UiState.cr]
    crcall cairo_arc, [rbp+.x1], [rbp+.y0], [rbp+.r], [f_mhalfpi], [f_zero]
    crcall cairo_arc, [rbp+.x1], [rbp+.y1], [rbp+.r], [f_zero], [f_halfpi]
    crcall cairo_arc, [rbp+.x0], [rbp+.y1], [rbp+.r], [f_halfpi], [f_pi]
    crcall cairo_arc, [rbp+.x0], [rbp+.y0], [rbp+.r], [f_pi], [f_3halfpi]
    ccall cairo_close_path, [ui_s+UiState.cr]
    done
endproc

; ui_fill_rect(&rect, colour; xmm0: corner radius)
proc ui_fill_rect
    lvar .r
    frame rbx
    mov rbx, rdi
    movsd [rbp+.r], xmm0
    mov edi, esi
    call ui_source_
    movsd xmm0, [rbx+Rect.x]
    movsd xmm1, [rbx+Rect.y]
    movsd xmm2, [rbx+Rect.w]
    movsd xmm3, [rbx+Rect.h]
    movsd xmm4, [rbp+.r]
    call ui_path_rect_
    ccall cairo_fill, [ui_s+UiState.cr]
    done
endproc

; ui_stroke_rect(&rect, colour, kind; xmm0: corner radius, xmm1: line width):
; the rectangle's edge, the line inside it (UI_STROKE_INSIDE) or half in
; and half out (UI_STROKE_MIDDLE).
proc ui_stroke_rect
    lvar .r
    lvar .width
    frame rbx, r12
    mov rbx, rdi
    mov r12d, edx
    movsd [rbp+.r], xmm0
    movsd [rbp+.width], xmm1
    mov edi, esi
    call ui_source_
    pxor xmm5, xmm5                 ; how far in from the edge the line's middle runs
    cmp r12d, UI_STROKE_INSIDE
    jne .path
    movsd xmm5, [rbp+.width]
    mulsd xmm5, [f_half]
.path:
    movsd xmm0, [rbx+Rect.x]
    addsd xmm0, xmm5
    movsd xmm1, [rbx+Rect.y]
    addsd xmm1, xmm5
    movsd xmm2, [rbx+Rect.w]
    subsd xmm2, xmm5
    subsd xmm2, xmm5
    movsd xmm3, [rbx+Rect.h]
    subsd xmm3, xmm5
    subsd xmm3, xmm5
    comisd xmm2, [f_zero]
    jbe .end
    comisd xmm3, [f_zero]
    jbe .end
    movsd xmm4, [rbp+.r]
    subsd xmm4, xmm5
    maxsd xmm4, [f_zero]
    call ui_path_rect_
    crcall cairo_set_line_width, [rbp+.width]
    ccall cairo_stroke, [ui_s+UiState.cr]
.end:
    done
endproc

; ui_fill_circle(colour; xmm0: centre x, xmm1: centre y, xmm2: radius)
proc ui_fill_circle
    lvar .x
    lvar .y
    lvar .r
    frame
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    movsd [rbp+.r], xmm2
    call ui_source_
    ccall cairo_new_sub_path, [ui_s+UiState.cr]
    crcall cairo_arc, [rbp+.x], [rbp+.y], [rbp+.r], [f_zero], [f_2pi]
    ccall cairo_fill, [ui_s+UiState.cr]
    done
endproc

; ui_stroke_circle(colour; xmm0: centre x, xmm1: centre y, xmm2: radius,
; xmm3: line width)
proc ui_stroke_circle
    lvar .x
    lvar .y
    lvar .r
    lvar .width
    frame
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    movsd [rbp+.r], xmm2
    movsd [rbp+.width], xmm3
    call ui_source_
    ccall cairo_new_sub_path, [ui_s+UiState.cr]
    crcall cairo_arc, [rbp+.x], [rbp+.y], [rbp+.r], [f_zero], [f_2pi]
    crcall cairo_set_line_width, [rbp+.width]
    ccall cairo_stroke, [ui_s+UiState.cr]
    done
endproc

; ui_line(points, count, colour; xmm0: line width): a line through the
; points, each an x and a y.
proc ui_line
    lvar .width
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    movsd [rbp+.width], xmm0
    mov edi, edx
    call ui_source_
    test r12, r12
    jz .end
    crcall cairo_set_line_width, [rbp+.width]
    ccall cairo_set_line_join, [ui_s+UiState.cr], 1
    ccall cairo_new_path, [ui_s+UiState.cr]
    crcall cairo_move_to, [rbx], [rbx+8]
.next:
    add rbx, 16
    dec r12
    jz .stroke
    crcall cairo_line_to, [rbx], [rbx+8]
    jmp .next
.stroke:
    ccall cairo_stroke, [ui_s+UiState.cr]
.end:
    done
endproc

; ui_fill_gradient(&rect, stops, count): fill the rectangle with colours
; running from its left to its right.
proc ui_fill_gradient
    lvar .x1
    lvar .pattern
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    movsd xmm0, [rbx+Rect.x]
    movsd xmm1, [rbx+Rect.y]
    movsd xmm2, xmm0
    addsd xmm2, [rbx+Rect.w]
    movsd xmm3, xmm1
    call cairo_pattern_create_linear wrt ..plt
    mov [rbp+.pattern], rax
.stop:
    test r13, r13
    jz .fill
    mov edi, [r12+GradientStop.color]
    mov eax, edi
    shr eax, 24
    cvtsi2sd xmm1, eax
    mov eax, edi
    shr eax, 16
    and eax, 255
    cvtsi2sd xmm2, eax
    mov eax, edi
    shr eax, 8
    and eax, 255
    cvtsi2sd xmm3, eax
    and edi, 255
    cvtsi2sd xmm4, edi
    movsd xmm5, [f_inv255]
    mulsd xmm1, xmm5
    mulsd xmm2, xmm5
    mulsd xmm3, xmm5
    mulsd xmm4, xmm5
    mulsd xmm4, [ui_s+UiState.opacity]
    movsd xmm0, [r12+GradientStop.at]
    mov rdi, [rbp+.pattern]
    call cairo_pattern_add_color_stop_rgba wrt ..plt
    add r12, GradientStop_size
    dec r13
    jmp .stop
.fill:
    ccall cairo_set_source, [ui_s+UiState.cr], [rbp+.pattern]
    crcall cairo_rectangle, [rbx+Rect.x], [rbx+Rect.y], [rbx+Rect.w], [rbx+Rect.h]
    ccall cairo_fill, [ui_s+UiState.cr]
    ccall cairo_pattern_destroy, [rbp+.pattern]
    done
endproc

; ---------------------------------------------------------------------------
; Images

; ui_image_load(png bytes, length) -> an image, or 0 if the bytes are no PNG.
proc ui_image_load
    lvar .source, 16
    frame rbx
    mov [rbp+.source], rdi
    mov [rbp+.source+8], rsi
    ccall cairo_image_surface_create_from_png_stream, &.read, &rbp+.source
    mov rbx, rax
    ccall cairo_surface_status, rbx
    test eax, eax
    jz .ok
    ccall cairo_surface_destroy, rbx
    xor ebx, ebx
.ok:
    mov rax, rbx
    done

; cairo asks for the next `edx` bytes of the PNG.
.read:
    mov ecx, edx
    cmp rcx, [rdi+8]
    ja .short
    mov rax, [rdi]
    add [rdi], rcx
    sub [rdi+8], rcx
    mov rdi, rsi
    mov rsi, rax
    rep movsb
    xor eax, eax
    ret
.short:
    mov eax, 10                     ; CAIRO_STATUS_READ_ERROR
    ret
endproc

; ui_image_size(image, &size): its width and height in pixels, as doubles.
proc ui_image_size
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall cairo_image_surface_get_width, rbx
    cvtsi2sd xmm0, eax
    movsd [r12], xmm0
    ccall cairo_image_surface_get_height, rbx
    cvtsi2sd xmm0, eax
    movsd [r12+8], xmm0
    done
endproc

; ui_image(image, &rect): draw the image scaled to the rectangle.
proc ui_image
    lvar .sx
    lvar .sy
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall cairo_image_surface_get_width, rbx
    cvtsi2sd xmm1, eax
    movsd xmm0, [r12+Rect.w]
    divsd xmm0, xmm1
    movsd [rbp+.sx], xmm0
    ccall cairo_image_surface_get_height, rbx
    cvtsi2sd xmm1, eax
    movsd xmm0, [r12+Rect.h]
    divsd xmm0, xmm1
    movsd [rbp+.sy], xmm0
    ccall cairo_save, [ui_s+UiState.cr]
    crcall cairo_translate, [r12+Rect.x], [r12+Rect.y]
    crcall cairo_scale, [rbp+.sx], [rbp+.sy]
    pxor xmm0, xmm0
    pxor xmm1, xmm1
    ccall cairo_set_source_surface, [ui_s+UiState.cr], rbx
    ccall cairo_get_source, [ui_s+UiState.cr]
    ccall cairo_pattern_set_filter, rax, 2  ; CAIRO_FILTER_BEST: smooth when drawn smaller
    crcall cairo_paint_with_alpha, [ui_s+UiState.opacity]
    ccall cairo_restore, [ui_s+UiState.cr]
    done
endproc

; ---------------------------------------------------------------------------
; Text

; pango's context for this frame, made for this frame's cairo context.
proc ui_frame_text_begin_
    frame
    call ui_draw_init_
    ccall pango_cairo_create_context, [ui_s+UiState.cr]
    mov [ui_s+UiState.pctx], rax
    done
endproc

; Let go of it, and of every text laid out this frame.
proc ui_frame_text_end_
    frame rbx, r12
    mov rbx, [ui_s+UiState.layouts+Buf.ptr]
    mov r12, [ui_s+UiState.layouts+Buf.len]
    add r12, rbx
.next:
    cmp rbx, r12
    jae .end
    ccall g_object_unref, [rbx]
    add rbx, 8
    jmp .next
.end:
    mov qword [ui_s+UiState.layouts+Buf.len], 0
    ccall g_object_unref, [ui_s+UiState.pctx]
    mov qword [ui_s+UiState.pctx], 0
    done
endproc

; ui_text(text, font + flags, colour; xmm0: font size, xmm1: width or 0,
; xmm2: extra letter spacing) -> a Text: laid out, measured, not yet drawn.
proc ui_text
    lvar .size
    lvar .width
    lvar .spacing
    lvar .desc
    lvar .w
    lvar .h
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    movsd [rbp+.size], xmm0
    movsd [rbp+.width], xmm1
    movsd [rbp+.spacing], xmm2
    test r12, r12
    jnz .have_text
    lea r12, [.empty]
.have_text:
    ccall arena_alloc, &ui_s+UiState.arena, Text_size
    mov rbx, rax
    ccall pango_layout_new, [ui_s+UiState.pctx]
    mov r15, rax
    mov [rbx+Text.layout], rax
    ccall buf_push8, &ui_s+UiState.layouts, r15

    call pango_font_description_new wrt ..plt
    mov [rbp+.desc], rax
    lea rsi, [.sans]
    movzx eax, r13b
    cmp eax, UI_FONT_MONO
    jne .family
    lea rsi, [.mono]
.family:
    ccall pango_font_description_set_family, [rbp+.desc], rsi
    movzx eax, r13b
    cmp eax, UI_FONT_BOLD
    jne .sized
    ccall pango_font_description_set_weight, [rbp+.desc], 600
.sized:
    movsd xmm0, [rbp+.size]
    mulsd xmm0, [f_scale]
    mov rdi, [rbp+.desc]
    call pango_font_description_set_absolute_size wrt ..plt
    ccall pango_layout_set_font_description, r15, [rbp+.desc]
    ccall pango_font_description_free, [rbp+.desc]

    test r13d, UI_TEXT_WRAP | UI_TEXT_TRUNCATE | UI_TEXT_CENTER
    jz .spacing_
    movsd xmm0, [rbp+.width]
    comisd xmm0, [f_zero]
    jbe .spacing_
    mulsd xmm0, [f_scale]
    cvttsd2si esi, xmm0
    ccall pango_layout_set_width, r15, rsi
    test r13d, UI_TEXT_TRUNCATE
    jz .wrap
    ccall pango_layout_set_ellipsize, r15, 3    ; at the end
    jmp .align
.wrap:
    ccall pango_layout_set_wrap, r15, 2         ; at words, or inside one too long
.align:
    test r13d, UI_TEXT_CENTER
    jz .spacing_
    ccall pango_layout_set_alignment, r15, 1
.spacing_:
    movsd xmm0, [rbp+.spacing]
    ucomisd xmm0, [f_zero]
    jp .spaced
    je .set_text
.spaced:
    mulsd xmm0, [f_scale]
    cvtsd2si edi, xmm0
    call pango_attr_letter_spacing_new wrt ..plt
    mov [rbp+.w], rax
    call pango_attr_list_new wrt ..plt
    mov [rbp+.h], rax
    ccall pango_attr_list_insert, rax, [rbp+.w]
    ccall pango_layout_set_attributes, r15, [rbp+.h]
    ccall pango_attr_list_unref, [rbp+.h]
.set_text:
    ccall pango_layout_set_text, r15, r12, -1
    mov qword [rbp+.w], 0
    mov qword [rbp+.h], 0
    ccall pango_layout_get_size, r15, &rbp+.w, &rbp+.h
    cvtsi2sd xmm0, dword [rbp+.w]
    divsd xmm0, [f_scale]
    movsd [rbx+Text.w], xmm0
    cvtsi2sd xmm1, dword [rbp+.h]
    divsd xmm1, [f_scale]
    movsd [rbx+Text.h], xmm1
    ; Centred text is drawn at the left of its box, and starts further in.
    pxor xmm2, xmm2
    test r13d, UI_TEXT_CENTER
    jz .ox
    movsd xmm2, [rbp+.width]
    subsd xmm2, xmm0
    mulsd xmm2, [f_half]
    maxsd xmm2, [f_zero]
.ox:
    movsd [rbx+Text.ox], xmm2
    ccall pango_layout_get_baseline, r15
    cvtsi2sd xmm0, eax
    divsd xmm0, [f_scale]
    movsd [rbx+Text.ascent], xmm0
    mov [rbx+Text.color], r14d
    mov [rbx+Text.flags], r13d
    ccall ui_strdup, r12
    mov [rbx+Text.text], rax
    mov rax, rbx
    done
    rodata
.empty: db 0
.sans:  db "Noto Sans", 0
.mono:  db "monospace", 0
endproc

; ui_text_draw(Text, colour or 0 for its own; xmm0: x, xmm1: y): draw a
; laid-out text with its top left corner there, on whole pixels.
proc ui_text_draw
    lvar .x
    lvar .y
    frame rbx, r12
    mov rbx, rdi
    cvtsd2si rax, xmm0
    cvtsi2sd xmm0, rax
    cvtsd2si rax, xmm1
    cvtsi2sd xmm1, rax
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    mov edi, esi
    test edi, edi
    jnz .colour
    mov edi, [rbx+Text.color]
.colour:
    call ui_source_
    crcall cairo_move_to, [rbp+.x], [rbp+.y]
    ccall pango_cairo_show_layout, [ui_s+UiState.cr], [rbx+Text.layout]
    ; Remember it for tests, if any of it shows.
    movsd xmm0, [rbp+.x]
    addsd xmm0, [rbx+Text.ox]
    movsd [rbp+.x], xmm0
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x1]
    jae .end
    addsd xmm0, [rbx+Text.w]
    comisd xmm0, [ui_s+UiState.clip+UiEnt.x0]
    jbe .end
    movsd xmm1, [rbp+.y]
    comisd xmm1, [ui_s+UiState.clip+UiEnt.y1]
    jae .end
    addsd xmm1, [rbx+Text.h]
    comisd xmm1, [ui_s+UiState.clip+UiEnt.y0]
    jbe .end
    ccall buf_alloc, &ui_s+UiState.items, TextItem_size
    mov rcx, [rbx+Text.text]
    mov [rax+TextItem.text], rcx
    mov rcx, [rbp+.x]
    mov [rax+TextItem.x], rcx
    mov rcx, [rbp+.y]
    mov [rax+TextItem.y], rcx
    mov rcx, [rbx+Text.w]
    mov [rax+TextItem.w], rcx
    mov rcx, [rbx+Text.h]
    mov [rax+TextItem.h], rcx
.end:
    done
endproc

; ui_label(text, font + flags, colour; xmm0: x, xmm1: y, xmm2: font size,
; xmm3: width or 0) -> the Text, laid out and drawn.
proc ui_label
    lvar .x
    lvar .y
    frame rbx
    movsd [rbp+.x], xmm0
    movsd [rbp+.y], xmm1
    movsd xmm0, xmm2
    movsd xmm1, xmm3
    pxor xmm2, xmm2
    call ui_text
    mov rbx, rax
    movsd xmm0, [rbp+.x]
    movsd xmm1, [rbp+.y]
    ccall ui_text_draw, rbx, 0
    mov rax, rbx
    done
endproc
