; glimpse.asm - the systems a depot is for, guessed from the names of its
; programs and libraries: what the window goes by when Steam's record of
; the app cannot be had.

%define MODULE_GLIMPSE
%include "defs.inc"
%include "model.inc"

section .text

; platform_name(platform) -> its name, as the window shows it.
public platform_name
platform_name:
    lea rax, [.windows]
    cmp edi, PLATFORM_MAC
    jb .end
    lea rax, [.mac]
    je .end
    lea rax, [.linux]
.end:
    ret
    rodata
.windows:   db "Windows", 0
.mac:       db "macOS", 0
.linux:     db "Linux", 0
    section .text

; platform_from_steam(text, length) -> the system an app's record calls that
; in a depot's `oslist`, or PLATFORM_NONE.
proc platform_from_steam
    frame rbx, r12
    mov rbx, rdi
    mov r12, rsi
    cmp r12, 7
    jne .five
    ccall memcmp, rbx, "windows", 7
    test eax, eax
    jnz .none
    mov eax, PLATFORM_WINDOWS
    done
.five:
    cmp r12, 5
    jne .none
    ccall memcmp, rbx, "macos", 5
    test eax, eax
    jnz .linux
    mov eax, PLATFORM_MAC
    done
.linux:
    ccall memcmp, rbx, "linux", 5
    test eax, eax
    jnz .none
    mov eax, PLATFORM_LINUX
    done
.none:
    mov eax, PLATFORM_NONE
    done
endproc

; platform_here() -> the system this program runs on.
public platform_here
platform_here:
    mov eax, PLATFORM_LINUX
    ret

; ends_with_(text, length, ending) -> 1 if the text ends with the C string.
proc ends_with_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall strlen, r13
    cmp rax, r12
    ja .no
    lea rdi, [rbx+r12]
    sub rdi, rax
    ccall memcmp, rdi, r13, rax
    test eax, eax
    jnz .no
    mov eax, 1
    done
.no:
    xor eax, eax
    done
endproc

; glimpse_mark(name) -> the system a file is a program or library for, plus
; 256 if it is a library, if its name shows that; PLATFORM_NONE if not.
; Steam's executable flag is no help: of 839 manifests one Steam client
; had, only two set it on anything.
proc glimpse_mark
    lvar .last
    frame rbx, r12, r13, r14
    ccall strdup, rdi
    test rax, rax
    jz oom
    mov rbx, rax                    ; the name, in small letters
    ccall lower_ascii, rbx
    ccall strrchr, rbx, '/'
    lea r12, [rax+1]                ; the file's own name
    test rax, rax
    cmovz r12, rbx
    ccall strlen, r12
    mov r13, rax

    mov r14d, PLATFORM_MAC | 256
    ccall ends_with_, r12, r13, ".dylib"
    test eax, eax
    jnz .end
    mov r14d, PLATFORM_MAC
    ccall strstr, rbx, ".app/contents/macos/"
    test rax, rax
    jnz .end
    mov r14d, PLATFORM_LINUX | 256
    ccall ends_with_, r12, r13, ".so"
    test eax, eax
    jnz .end
    ; libfoo.so.1.2: after the last ".so.", nothing but digits and dots.
    mov qword [rbp+.last], 0
    mov rdi, r12
.find:
    ccall strstr, rdi, ".so."
    test rax, rax
    jz .found
    mov [rbp+.last], rax
    lea rdi, [rax+1]
    jmp .find
.found:
    mov rsi, [rbp+.last]
    test rsi, rsi
    jz .programs
    add rsi, 4
.version:
    movzx eax, byte [rsi]
    inc rsi
    test al, al
    jz .end
    cmp al, '.'
    je .version
    sub al, '0'
    cmp al, 9
    jbe .version
.programs:
    mov r14d, PLATFORM_LINUX
    ccall ends_with_, r12, r13, ".x86_64"
    test eax, eax
    jnz .end
    ccall ends_with_, r12, r13, ".x86"
    test eax, eax
    jnz .end
    ccall ends_with_, r12, r13, ".appimage"
    test eax, eax
    jnz .end
    mov r14d, PLATFORM_WINDOWS
    ccall ends_with_, r12, r13, ".exe"
    test eax, eax
    jnz .end
    mov r14d, PLATFORM_WINDOWS | 256
    ccall ends_with_, r12, r13, ".dll"
    test eax, eax
    jnz .end
    mov r14d, PLATFORM_NONE
.end:
    ccall free, rbx
    mov eax, r14d
    done
endproc

; glimpse_systems(depot) -> the set of systems a depot has programs or
; libraries for; none if it is only data.
proc glimpse_systems
    frame rbx, r12, r13, r14
    mov rbx, [rdi+Depot.entries]
    mov r12, [rdi+Depot.nentries]
    xor r14d, r14d                  ; bit 2 * system + 1 if library: what the names show
.entry:
    test r12, r12
    jz .decide
    test dword [rbx+Entry.flags], FLAG_DIRECTORY
    jnz .next
    ccall glimpse_mark, [rbx+Entry.name]
    cmp eax, PLATFORM_NONE
    je .next
    movzx ecx, al
    shr eax, 8
    lea ecx, [rax+rcx*2]
    bts r14d, ecx
.next:
    add rbx, Entry_size
    dec r12
    jmp .entry
.decide:
    xor eax, eax
    test r14d, 3 << (2 * PLATFORM_MAC)
    jz .linux
    or eax, 1 << PLATFORM_MAC
.linux:
    test r14d, 3 << (2 * PLATFORM_LINUX)
    jz .windows
    or eax, 1 << PLATFORM_LINUX
.windows:
    ; Games for every system ship .dll files, as Unity's scripts are, so
    ; a .dll shows Windows only where nothing shows another system.
    test r14d, 1
    jnz .is_windows
    test r14d, 2
    jz .end
    test eax, eax
    jnz .end
.is_windows:
    or eax, 1 << PLATFORM_WINDOWS
.end:
    done
endproc
