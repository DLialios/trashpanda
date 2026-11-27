; json.asm - reading JSON into a tree, and writing JSON strings.
;
; A value is a JVal in an arena, so a whole tree is freed with its arena.
; Everywhere a value is taken, a null pointer is fine and reads as JSON's
; null: looking up a key in something that is not an object gives null, as
; serde_json's indexing does.

%define MODULE_JSON
%include "rt.inc"
%include "defs.inc"

JSON_DEPTH equ 128                  ; how deep arrays and objects may nest

section .text

; While parsing, these registers hold the state, across every procedure:
;   r12  the next byte to read      r13  the end of the text
;   r14  the arena                  r15  a Buf used as a stack of items
;   rbx  how deep the value being read is nested

; json_parse(text, length, arena) -> rax: the value, or 0 if the text is not
; JSON, and then rdx: how many bytes in the mistake is.
proc json_parse
    lvar .stack, Buf_size
    lvar .start
    frame rbx, r12, r13, r14, r15
    mov r12, rdi
    lea r13, [rdi+rsi]
    mov r14, rdx
    mov [rbp+.start], rdi
    xor ebx, ebx
    lea r15, [rbp+.stack]
    mov [r15+Buf.ptr], rbx
    mov [r15+Buf.len], rbx
    mov [r15+Buf.cap], rbx
    call json_value_
    test rax, rax
    jz .failed
    ; Nothing but space may follow.
    call json_space_
    cmp r12, r13
    jb .failed
    mov rbx, rax
    ccall buf_free, r15
    mov rax, rbx
    xor edx, edx
    done
.failed:
    ccall buf_free, r15
    mov rdx, r12
    sub rdx, [rbp+.start]
    xor eax, eax
    done
endproc

; Skip spaces, tabs and line ends. Keeps rax.
json_space_:
    cmp r12, r13
    jae .end
    movzx ecx, byte [r12]
    cmp cl, ' '
    je .skip
    cmp cl, 10
    je .skip
    cmp cl, 13
    je .skip
    cmp cl, 9
    jne .end
.skip:
    inc r12
    jmp json_space_
.end:
    ret

; json_new_(type) -> a new JVal of that type.
proc json_new_
    frame rbx
    mov ebx, edi
    ccall arena_alloc, r14, JVal_size
    mov [rax+JVal.type], rbx
    mov qword [rax+JVal.a], 0
    mov qword [rax+JVal.b], 0
    done
endproc

; json_value_() -> the value at r12, or 0.
proc json_value_
    lvar .base
    lvar .node
    lvar .key
    frame
    call json_space_
    cmp r12, r13
    jae .fail
    movzx eax, byte [r12]
    cmp al, '"'
    je .string
    cmp al, '{'
    je .object
    cmp al, '['
    je .array
    cmp al, '-'
    je .number
    lea ecx, [rax-'0']
    cmp ecx, 9
    jbe .number
    cmp al, 't'
    je .true
    cmp al, 'f'
    je .false
    cmp al, 'n'
    je .null
.fail:
    xor eax, eax
    done

.true:
    lea rsi, [.s_true]
    mov edx, 4
    mov edi, JSON_TRUE
    jmp .literal
.false:
    lea rsi, [.s_false]
    mov edx, 5
    mov edi, JSON_FALSE
    jmp .literal
.null:
    lea rsi, [.s_null]
    mov edx, 4
    mov edi, JSON_NULL
.literal:
    mov rax, r13
    sub rax, r12
    cmp rax, rdx
    jb .fail
    mov [rbp+.node], rdi
    mov [rbp+.base], rdx
    ccall memcmp, r12, rsi, rdx
    test eax, eax
    jnz .fail
    add r12, [rbp+.base]
    ccall json_new_, [rbp+.node]
    done

.string:
    call json_string_
    test rax, rax
    jz .fail
    mov [rbp+.key], rax
    mov [rbp+.base], rdx
    ccall json_new_, JSON_STRING
    mov rcx, [rbp+.key]
    mov [rax+JVal.a], rcx
    mov rcx, [rbp+.base]
    mov [rax+JVal.b], rcx
    done

.number:
    mov [rbp+.base], r12
    cmp byte [r12], '-'
    jne .int
    inc r12
.int:
    cmp r12, r13
    jae .fail
    movzx eax, byte [r12]
    cmp al, '0'
    jne .int_digits
    inc r12
    jmp .fraction
.int_digits:
    call .digits
    jz .fail
.fraction:
    cmp r12, r13
    jae .number_end
    cmp byte [r12], '.'
    jne .exponent
    inc r12
    call .digits
    jz .fail
.exponent:
    cmp r12, r13
    jae .number_end
    movzx eax, byte [r12]
    or al, 0x20
    cmp al, 'e'
    jne .number_end
    inc r12
    cmp r12, r13
    jae .fail
    movzx eax, byte [r12]
    cmp al, '+'
    je .sign
    cmp al, '-'
    jne .exp_digits
.sign:
    inc r12
.exp_digits:
    call .digits
    jz .fail
.number_end:
    mov rdx, r12
    sub rdx, [rbp+.base]
    mov [rbp+.key], rdx
    ccall arena_dup, r14, [rbp+.base], rdx
    mov [rbp+.node], rax
    ccall json_new_, JSON_NUMBER
    mov rcx, [rbp+.node]
    mov [rax+JVal.a], rcx
    mov rcx, [rbp+.key]
    mov [rax+JVal.b], rcx
    done

; Skip digits; the zero flag is set if there were none.
.digits:
    xor edx, edx
.digit:
    cmp r12, r13
    jae .digits_end
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .digits_end
    inc r12
    inc edx
    jmp .digit
.digits_end:
    test edx, edx
    ret

.array:
    inc r12
    inc ebx
    cmp ebx, JSON_DEPTH
    ja .fail
    mov rax, [r15+Buf.len]
    mov [rbp+.base], rax
    call json_space_
    cmp r12, r13
    jae .fail
    cmp byte [r12], ']'
    jne .element
    inc r12
    jmp .array_end
.element:
    call json_value_
    test rax, rax
    jz .fail
    ccall buf_push8, r15, rax
    call json_space_
    cmp r12, r13
    jae .fail
    movzx eax, byte [r12]
    inc r12
    cmp al, ','
    je .element
    cmp al, ']'
    jne .fail
.array_end:
    mov edi, JSON_ARRAY
    mov ecx, 8
    jmp .collect

.object:
    inc r12
    inc ebx
    cmp ebx, JSON_DEPTH
    ja .fail
    mov rax, [r15+Buf.len]
    mov [rbp+.base], rax
    call json_space_
    cmp r12, r13
    jae .fail
    cmp byte [r12], '}'
    jne .member
    inc r12
    jmp .object_end
.member:
    call json_space_
    cmp r12, r13
    jae .fail
    cmp byte [r12], '"'
    jne .fail
    call json_string_
    test rax, rax
    jz .fail
    mov [rbp+.key], rax
    call json_space_
    cmp r12, r13
    jae .fail
    cmp byte [r12], ':'
    jne .fail
    inc r12
    call json_value_
    test rax, rax
    jz .fail
    mov [rbp+.node], rax
    ccall buf_push8, r15, [rbp+.key]
    ccall buf_push8, r15, [rbp+.node]
    call json_space_
    cmp r12, r13
    jae .fail
    movzx eax, byte [r12]
    inc r12
    cmp al, ','
    je .member
    cmp al, '}'
    jne .fail
.object_end:
    mov edi, JSON_OBJECT
    mov ecx, 16

; Move the items stacked since .base into the arena, under a new value of
; the type in edi whose items are ecx bytes each.
.collect:
    mov [rbp+.key], rcx
    call json_new_
    mov [rbp+.node], rax
    mov rsi, [r15+Buf.len]
    sub rsi, [rbp+.base]
    jz .collected
    ccall arena_alloc, r14, rsi
    mov rsi, [r15+Buf.ptr]
    add rsi, [rbp+.base]
    mov rdx, [r15+Buf.len]
    sub rdx, [rbp+.base]
    mov rdi, rax
    mov rcx, [rbp+.node]
    mov [rcx+JVal.a], rax
    mov rax, rdx
    xor edx, edx
    div qword [rbp+.key]
    mov [rcx+JVal.b], rax
    mul qword [rbp+.key]
    mov rdx, rax
    call memcpy wrt ..plt
    mov rax, [rbp+.base]
    mov [r15+Buf.len], rax
.collected:
    dec ebx
    mov rax, [rbp+.node]
    done

    rodata
.s_true:  db "true"
.s_false: db "false"
.s_null:  db "null"
endproc

; json_string_() -> rax: the text of the string at r12, in the arena with a
; 0 after it, or 0 if it is badly written; rdx: its length.
proc json_string_
    lvar .out
    lvar .start
    frame
    inc r12
    ; Find the closing quote, to know how much room the text needs at most.
    mov rsi, r12
.find:
    cmp rsi, r13
    jae .fail
    movzx eax, byte [rsi]
    cmp al, '"'
    je .found
    inc rsi
    cmp al, '\'
    jne .find
    inc rsi
    jmp .find
.found:
    sub rsi, r12
    inc rsi
    ccall arena_alloc, r14, rsi
    mov [rbp+.start], rax
    mov rdi, rax
.next:
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .end
    cmp al, 32
    jb .fail
    cmp al, '\'
    je .escape
    stosb
    jmp .next
.escape:
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .store
    cmp al, '\'
    je .store
    cmp al, '/'
    je .store
    mov ecx, 8
    cmp al, 'b'
    je .control
    mov ecx, 12
    cmp al, 'f'
    je .control
    mov ecx, 10
    cmp al, 'n'
    je .control
    mov ecx, 13
    cmp al, 'r'
    je .control
    mov ecx, 9
    cmp al, 't'
    je .control
    cmp al, 'u'
    jne .fail
    call .hex4
    jc .fail
    mov edx, eax
    and edx, 0xfc00
    cmp edx, 0xdc00
    je .fail                        ; the second half of a pair, alone
    cmp edx, 0xd800
    jne .encode
    ; The first half of a pair: the second has to follow.
    mov rdx, r13
    sub rdx, r12
    cmp rdx, 6
    jb .fail
    cmp word [r12], '\u'
    jne .fail
    add r12, 2
    mov esi, eax
    call .hex4
    jc .fail
    mov edx, eax
    and edx, 0xfc00
    cmp edx, 0xdc00
    jne .fail
    and esi, 0x3ff
    shl esi, 10
    and eax, 0x3ff
    lea eax, [rax+rsi+0x10000]
.encode:
    cmp eax, 0x80
    jb .store
    cmp eax, 0x800
    jb .two
    cmp eax, 0x10000
    jb .three
    mov edx, eax
    shr edx, 18
    or dl, 0xf0
    mov [rdi], dl
    mov edx, eax
    shr edx, 12
    and dl, 0x3f
    or dl, 0x80
    mov [rdi+1], dl
    mov edx, eax
    shr edx, 6
    and dl, 0x3f
    or dl, 0x80
    mov [rdi+2], dl
    and al, 0x3f
    or al, 0x80
    mov [rdi+3], al
    add rdi, 4
    jmp .next
.three:
    mov edx, eax
    shr edx, 12
    or dl, 0xe0
    mov [rdi], dl
    mov edx, eax
    shr edx, 6
    and dl, 0x3f
    or dl, 0x80
    mov [rdi+1], dl
    and al, 0x3f
    or al, 0x80
    mov [rdi+2], al
    add rdi, 3
    jmp .next
.two:
    mov edx, eax
    shr edx, 6
    or dl, 0xc0
    mov [rdi], dl
    and al, 0x3f
    or al, 0x80
    mov [rdi+1], al
    add rdi, 2
    jmp .next
.control:
    mov eax, ecx
.store:
    stosb
    jmp .next
.end:
    mov byte [rdi], 0
    mov rax, [rbp+.start]
    mov rdx, rdi
    sub rdx, rax
    done
.fail:
    xor eax, eax
    done

; Four hex digits at r12 -> eax; carry set if they are not there.
.hex4:
    mov rdx, r13
    sub rdx, r12
    cmp rdx, 4
    jb .hex_bad
    xor eax, eax
    mov ecx, 4
.hex_digit:
    movzx edx, byte [r12]
    inc r12
    sub edx, '0'
    cmp edx, 9
    jbe .hex_add
    or edx, 0x20
    sub edx, 'a' - '0' - 10
    cmp edx, 10
    jb .hex_bad
    cmp edx, 15
    ja .hex_bad
.hex_add:
    shl eax, 4
    or eax, edx
    dec ecx
    jnz .hex_digit
    clc
    ret
.hex_bad:
    stc
    ret
endproc

; ---------------------------------------------------------------------------
; Looking at a value

; json_type(value) -> JSON_NULL ... JSON_OBJECT.
public json_type
json_type:
    xor eax, eax
    test rdi, rdi
    jz .end
    mov eax, [rdi+JVal.type]
.end:
    ret

; json_get(value, key) -> the member of an object with that key, or 0. Of
; members with the same key, the last counts.
proc json_get
    frame rbx, r12, r13
    xor eax, eax
    test rdi, rdi
    jz .end
    cmp dword [rdi+JVal.type], JSON_OBJECT
    jne .none
    mov r12, [rdi+JVal.a]
    mov rbx, [rdi+JVal.b]
    mov r13, rsi
.next:
    test rbx, rbx
    jz .none
    dec rbx
    mov rax, rbx
    shl rax, 4
    ccall strcmp, [r12+rax], r13
    test eax, eax
    jnz .next
    shl rbx, 4
    mov rax, [r12+rbx+8]
    done
.none:
    xor eax, eax
.end:
    done
endproc

; json_str(value) -> rax: the text of a string as a C string, or 0 if the
; value is not a string; rdx: its length.
public json_str
json_str:
    xor eax, eax
    xor edx, edx
    test rdi, rdi
    jz .end
    cmp dword [rdi+JVal.type], JSON_STRING
    jne .end
    mov rax, [rdi+JVal.a]
    mov rdx, [rdi+JVal.b]
.end:
    ret

; json_len(value) -> how many items an array or members an object has;
; 0 for anything else.
public json_len
json_len:
    xor eax, eax
    test rdi, rdi
    jz .end
    cmp dword [rdi+JVal.type], JSON_ARRAY
    jb .end
    mov rax, [rdi+JVal.b]
.end:
    ret

; json_at(value, index) -> the item of an array, or the value of the member
; of an object, at that index; 0 if there is none.
public json_at
json_at:
    xor eax, eax
    test rdi, rdi
    jz .end
    cmp dword [rdi+JVal.type], JSON_ARRAY
    jb .end
    cmp rsi, [rdi+JVal.b]
    jae .end
    mov rcx, [rdi+JVal.a]
    cmp dword [rdi+JVal.type], JSON_OBJECT
    je .member
    mov rax, [rcx+rsi*8]
    ret
.member:
    shl rsi, 4
    mov rax, [rcx+rsi+8]
.end:
    ret

; json_key(value, index) -> the key of the member of an object at that
; index, or 0.
public json_key
json_key:
    xor eax, eax
    test rdi, rdi
    jz .end
    cmp dword [rdi+JVal.type], JSON_OBJECT
    jne .end
    cmp rsi, [rdi+JVal.b]
    jae .end
    mov rcx, [rdi+JVal.a]
    shl rsi, 4
    mov rax, [rcx+rsi]
.end:
    ret

; ---------------------------------------------------------------------------
; Writing

; json_put_string(buf, text): append a C string as a JSON string, quoted
; and escaped as serde_json does.
proc json_put_string
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    ccall buf_putc, rbx, '"'
.next:
    movzx eax, byte [r12]
    test al, al
    jz .end
    inc r12
    cmp al, '"'
    je .quote
    cmp al, '\'
    je .backslash
    cmp al, 32
    jb .control
    ccall buf_putc, rbx, rax
    jmp .next
.quote:
    ccall buf_puts, rbx, `\\"`
    jmp .next
.backslash:
    ccall buf_puts, rbx, `\\\\`
    jmp .next
.control:
    cmp al, 8
    je .b
    cmp al, 12
    je .f
    cmp al, 10
    je .n
    cmp al, 13
    je .r
    cmp al, 9
    je .t
    ccall buf_fmt, rbx, "\u%04x", rax
    jmp .next
.b: ccall buf_puts, rbx, "\b"
    jmp .next
.f: ccall buf_puts, rbx, "\f"
    jmp .next
.n: ccall buf_puts, rbx, "\n"
    jmp .next
.r: ccall buf_puts, rbx, "\r"
    jmp .next
.t: ccall buf_puts, rbx, "\t"
    jmp .next
.end:
    ccall buf_putc, rbx, '"'
    done
endproc
