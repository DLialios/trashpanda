; macros.inc - the conventions every source file shares.
;
; Calling convention: System V AMD64 throughout, so libc and the other
; libraries are called the same way as the program's own procedures.
; rbx, rbp, r12-r15 survive calls; everything else does not.
;
; A procedure is written as
;
;       proc name
;           lvar .count             ; an 8-byte local, at [rbp+.count]
;           lvar .path, 4096        ; a buffer, at [rbp+.path]
;           frame rbx, r12          ; prologue; saves these registers
;           ...
;           done                    ; epilogue and ret; may appear many times
;       endproc
;
; and called as
;
;       ccall name, rbx, [rbp+.count], "a string", &rbp+.path
;
; A function of a shared library is declared with `cextern`, so that the
; call goes through the procedure linkage table, as a position-independent
; program needs. A call of one written by hand needs `wrt ..plt`.
;
; Arguments go to rdi, rsi, rdx, rcx, r8, r9 in order, then to the stack. A
; string in double quotes or backquotes is put in .rodata and its address
; passed; one in single quotes is a character; `&x` passes the address of [x]. An argument may not be an argument register that an
; earlier argument has already filled, nor r11, which carries stack arguments.

%ifndef MACROS_INC
%define MACROS_INC

bits 64
default rel

%macro proc 1
    %push proc
    %assign %$loff 0
    %assign %$bias 0
    %assign %$retpop 0
    %assign %$nregs 0
    section .text
    global %1:function hidden
    align 16
%1:
%endmacro

; public name: a procedure written without `proc`. Like those, it goes in
; .text whatever section the lines before it were in, and is hidden from
; the shared libraries, so that one of them with a function of the same
; name still calls its own.
%macro public 1
    section .text
    global %1:function hidden
%endmacro

%macro endproc 0
    %pop
%endmacro

; lvar name [, bytes]: a local variable below rbp.
%macro lvar 1-2 8
    %assign %$loff %$loff + ((%2 + 7) / 8) * 8
    %1 equ -%$loff
%endmacro

; frame [registers]: set up rbp, make room for the locals, save registers,
; and leave rsp aligned for calls.
%macro frame 0-*
    push rbp
    mov rbp, rsp
    %assign %$nregs %0
    %assign %$pad (%$bias + 1600 - (%$loff + 8 * %0)) % 16
    %assign %$lsize %$loff + %$pad
    %assign %$total %$lsize + 8 * %0
    %if %$lsize > 0
        sub rsp, %$lsize
    %endif
    %if %0 > 0
        %xdefine %$regs %{1:-1}
        %rep %0
            push %1
            %rotate 1
        %endrep
    %endif
%endmacro

%macro popregs 0-*
    %rep %0
        %rotate -1
        pop %1
    %endrep
%endmacro

%macro done 0
    %if %$nregs > 0
        lea rsp, [rbp - %$total]
        popregs %$regs
    %endif
    leave
    %if %$retpop > 0
        ret %$retpop
    %else
        ret
    %endif
%endmacro

; va_enter n: for a procedure with n fixed arguments followed by any number
; of 8-byte arguments. Put it straight after `proc`; after `frame`, the
; variable arguments are an array at [rbp+16]. Floating-point values are
; passed as their bits.
%macro va_enter 1
    pop rax
    %if %1 < 6
        push r9
    %endif
    %if %1 < 5
        push r8
    %endif
    %if %1 < 4
        push rcx
    %endif
    %if %1 < 3
        push rdx
    %endif
    %if %1 < 2
        push rsi
    %endif
    push rax
    %assign %$retpop 8 * (6 - %1)
    %assign %$bias (8 * (6 - %1)) % 16
%endmacro

; lstr reg, "text": the address of a NUL-terminated string constant.
%macro lstr 2+
    [section .rodata]
%%s: db %2, 0
    __SECT__
    lea %1, [%%s]
%endmacro

; A string of one character in single quotes is that character; any other
; string is put in .rodata.
%macro isliteral_ 1
    %assign %$$literal 0
    %ifstr %1
        %assign %$$literal 1
        %strlen %%n %1
        %if %%n == 1
            %defstr %%s %1
            %substr %%c %%s 1
            %ifidn %%c, "'"
                %assign %$$literal 0
            %endif
        %endif
    %endif
%endmacro

%macro setarg_ 2
    %push arg
    isliteral_ %2
    %if %$$literal
        lstr %1, %2
    %else
        %defstr %%s %2
        %substr %%c %%s 1
        %ifidn %%c, '&'
            %substr %%r %%s 2,-1
            %deftok %%t %%r
            lea %1, [%%t]
        %elifidni %1, %2
        %else
            mov %1, %2
        %endif
    %endif
    %pop
%endmacro

%macro pusharg_ 1
    %push arg
    isliteral_ %1
    %if %$$literal
        lstr r11, %1
        push r11
    %else
        %defstr %%s %1
        %substr %%c %%s 1
        %ifidn %%c, '&'
            %substr %%r %%s 2,-1
            %deftok %%t %%r
            lea r11, [%%t]
            push r11
        %elifidn %%c, '['
            push qword %1
        %else
            push %1
        %endif
    %endif
    %pop
%endmacro

; ccall_ variadic?, function, arguments...
%macro ccall_ 2-*
    %assign %%va %1
    %define %%fn %2
    %ifdef plt_%2
        %assign %%plt 1
    %else
        %assign %%plt 0
    %endif
    %assign %%n %0 - 2
    %assign %%stack 0
    %if %%n > 6
        %assign %%stack %%n - 6
        %if %%stack % 2 == 1
            sub rsp, 8
        %endif
        %rotate -1
        %rep %%stack
            pusharg_ %1
            %rotate -1
        %endrep
        %rotate 1
        %rotate %%stack
    %endif
    %rotate 2
    %assign %%i 0
    %rep %%n
        %if %%i == 0
            setarg_ rdi, %1
        %elif %%i == 1
            %ifidni %1, rdi
                %error argument 2 is rdi, which argument 1 filled
            %endif
            setarg_ rsi, %1
        %elif %%i == 2
            %ifidni %1, rdi
                %error argument 3 is rdi, which argument 1 filled
            %elifidni %1, rsi
                %error argument 3 is rsi, which argument 2 filled
            %endif
            setarg_ rdx, %1
        %elif %%i == 3
            %ifidni %1, rdi
                %error argument 4 is rdi, which argument 1 filled
            %elifidni %1, rsi
                %error argument 4 is rsi, which argument 2 filled
            %elifidni %1, rdx
                %error argument 4 is rdx, which argument 3 filled
            %endif
            setarg_ rcx, %1
        %elif %%i == 4
            %ifidni %1, rdi
                %error argument 5 is rdi, which argument 1 filled
            %elifidni %1, rsi
                %error argument 5 is rsi, which argument 2 filled
            %elifidni %1, rdx
                %error argument 5 is rdx, which argument 3 filled
            %elifidni %1, rcx
                %error argument 5 is rcx, which argument 4 filled
            %endif
            setarg_ r8, %1
        %elif %%i == 5
            %ifidni %1, rdi
                %error argument 6 is rdi, which argument 1 filled
            %elifidni %1, rsi
                %error argument 6 is rsi, which argument 2 filled
            %elifidni %1, rdx
                %error argument 6 is rdx, which argument 3 filled
            %elifidni %1, rcx
                %error argument 6 is rcx, which argument 4 filled
            %elifidni %1, r8
                %error argument 6 is r8, which argument 5 filled
            %endif
            setarg_ r9, %1
        %endif
        %assign %%i %%i + 1
        %rotate 1
    %endrep
    %if %%va
        xor eax, eax
    %endif
    %if %%plt
        call %%fn wrt ..plt
    %else
        call %%fn
    %endif
    %if %%stack > 0
        add rsp, 8 * (%%stack + (%%stack % 2))
    %endif
%endmacro

%macro ccall 1-*
    ccall_ 0, %{1:-1}
%endmacro

; vcall: a call of a C function with a variable argument list, such as
; snprintf, which wants the number of vector registers used in al.
%macro vcall 1-*
    ccall_ 1, %{1:-1}
%endmacro

; cextern names: functions of shared libraries.
%macro cextern 1-*
    %rep %0
        extern %1
        %define plt_%1 1
        %rotate 1
    %endrep
%endmacro

; rodata / data / bss: switch section.
%macro rodata 0
    section .rodata
%endmacro

; A table of addresses, which a position-independent program has to keep
; where the loader can fix it up.
%macro reltable 0
    section .data.rel.ro progbits alloc noexec write align=8
%endmacro

%endif
