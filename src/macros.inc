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

%macro public 1
    section .text
    global %1:function hidden
%endmacro

%macro endproc 0
    %pop
%endmacro

%macro lvar 1-2 8
    %assign %$loff %$loff + ((%2 + 7) / 8) * 8
    %1 equ -%$loff
%endmacro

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

%macro lstr 2+
    [section .rodata]
%%s: db %2, 0
    __SECT__
    lea %1, [%%s]
%endmacro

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
        push rax
        lstr rax, %1
        xchg rax, [rsp]
    %else
        %defstr %%s %1
        %substr %%c %%s 1
        %ifidn %%c, '&'
            %substr %%r %%s 2,-1
            %deftok %%t %%r
            push rax
            lea rax, [%%t]
            xchg rax, [rsp]
        %elifidn %%c, '['
            push qword %1
        %else
            push %1
        %endif
    %endif
    %pop
%endmacro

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

%macro cextern 1-*
    %rep %0
        extern %1
        %define plt_%1 1
        %rotate 1
    %endrep
%endmacro

%macro rodata 0
    section .rodata
%endmacro

%macro reltable 0
    section .data.rel.ro progbits alloc noexec write align=8
%endmacro

%endif
