; main.asm - trashpanda: download Steam depots from a manifest package.
; Given a package it runs in the terminal; without arguments it opens a
; window.

%define MODULE_MAIN
%include "defs.inc"

extern depot_ids_fmt                ; download.asm: (buf, package) "[1, 2, 3]"
extern strings_free                 ; download.asm: (buf) free its C strings and it

%macro zero3 1
    xor eax, eax
    mov [%1], rax
    mov [%1+8], rax
    mov [%1+16], rax
%endmacro

section .rodata
usage:
    db "Usage: trashpanda PACKAGE.zip [-o DIR] [-j N] [-d ID,ID...] [-l] [--log FILE]", 10
    db "       trashpanda           (opens the window)", 10
    db "       trashpanda --update  (replaces this program with the newest release)", 10
    db 10
    db "Downloads every depot in PACKAGE.zip (a .lua file with depot keys plus the", 10
    db "depots' .manifest files) into the current directory. Run it again to resume:", 10
    db "chunks already on disk are checked and kept, so it also repairs damaged files.", 10
    db "A package of a newer version updates the same directory in place: content the", 10
    db "new version only moved is copied rather than downloaded, and the files it", 10
    db "dropped are removed. .trashpanda-installed.json lists the files this program", 10
    db "put there, and nothing else is ever removed.", 10
    db 10
    db "  -o, --output DIR      download into DIR instead of the current directory", 10
    db "  -j, --jobs N          parallel chunk downloads (default 16)", 10
    db "  -d, --depots ID,ID    download only these depots", 10
    db "  -l, --list            show the app and depots in the package and stop", 10
    db "      --log FILE        save a detailed log to FILE, for bug reports", 0
    align 8
gib:        dq 1073741824.0
hundred:    dd 100.0
five:       dd 5.0

section .text

; put_(fd, buf): write the Buf's text to the file, then empty the Buf.
proc put_
    frame rbx
    mov rbx, rsi
    ccall fd_write_all, rdi, [rbx+Buf.ptr], [rbx+Buf.len]
    ccall buf_clear, rbx
    done
endproc

; fail_(message) -> 1. Say what went wrong, on stderr and in the log.
proc fail_
    lvar .text, Buf_size
    frame rbx
    mov rbx, rdi
    zero3 rbp+.text
    ccall log_fmt, "Error: %s", rbx
    ccall buf_fmt, &rbp+.text, `Error: %s\n`, rbx
    ccall put_, 2, &rbp+.text
    ccall buf_free, &rbp+.text
    mov eax, 1
    done
endproc

; fail_err_(err) -> 1. fail_ with an error and all its causes, which it frees.
proc fail_err_
    lvar .text, Buf_size
    frame rbx
    mov rbx, rdi
    zero3 rbp+.text
    ccall buf_fmt, &rbp+.text, "%e", rbx
    ccall err_free, rbx
    ccall buf_cstr, &rbp+.text
    ccall fail_, rax
    ccall buf_free, &rbp+.text
    mov eax, 1
    done
endproc

; is_(text, short, long) -> 1 if the text is either of the two options.
proc is_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall strcmp, rbx, r12
    test eax, eax
    jz .yes
    ccall strcmp, rbx, r13
    test eax, eax
    jz .yes
    xor eax, eax
    done
.yes:
    mov eax, 1
    done
endproc

; main(argc, argv) -> the exit code: 0, or 1 after an error.
proc main
    lvar .text, Buf_size
    lvar .depots, Buf_size          ; the IDs --depots gave, 4 bytes each
    lvar .lines, Buf_size
    lvar .has_depots
    lvar .package
    lvar .output
    lvar .jobs
    lvar .list
    lvar .log_file
    lvar .pkg
    lvar .value
    lvar .cwd, 4096
    frame rbx, r12, r13, r14, r15
    mov r12d, edi
    mov r13, rsi
    zero3 rbp+.text
    zero3 rbp+.depots
    zero3 rbp+.lines
    mov [rbp+.has_depots], rax
    mov [rbp+.package], rax
    mov [rbp+.output], rax
    mov [rbp+.list], rax
    mov [rbp+.log_file], rax
    mov [rbp+.pkg], rax
    mov qword [rbp+.jobs], DEFAULT_JOBS
    call crypto_init
    call http_init
    lea rdi, [.s_window]
    lea rax, [.s_terminal]
    cmp r12d, 1
    cmova rdi, rax
    ccall log_start, rdi, r12, r13
    cmp r12d, 1
    ja .arguments
    call gui_run
    xor ebx, ebx
    test rax, rax
    jz .finish
    ccall buf_fmt, &rbp+.text, "could not open the window: %e", rax
    jmp .fail_text

.arguments:
    mov r14d, 1
.argument:
    cmp r14d, r12d
    jae .parsed
    mov r15, [r13+r14*8]
    inc r14d
    ccall is_, r15, "-h", "--help"
    test eax, eax
    jnz .help
    ccall strcmp, r15, "--update"
    test eax, eax
    jz .update
    ccall is_, r15, "-o", "--output"
    test eax, eax
    jnz .output_dir
    ccall is_, r15, "-j", "--jobs"
    test eax, eax
    jnz .jobs_number
    ccall is_, r15, "-d", "--depots"
    test eax, eax
    jnz .depot_ids
    ccall is_, r15, "-l", "--list"
    test eax, eax
    jnz .list_only
    ccall strcmp, r15, "--log"
    test eax, eax
    jz .log_to
    cmp byte [r15], '-'
    je .unknown
    cmp qword [rbp+.package], 0
    jne .two_packages
    mov [rbp+.package], r15
    jmp .argument

.help:
    ccall buf_fmt, &rbp+.text, `%s\n`, &usage
    ccall put_, 1, &rbp+.text
    xor ebx, ebx
    jmp .finish
.update:
    call self_update_
    mov ebx, eax
    jmp .finish
.output_dir:
    lea rdi, [.s_output_needs]
    cmp r14d, r12d
    jae .fail
    mov rax, [r13+r14*8]
    inc r14d
    mov [rbp+.output], rax
    jmp .argument
.jobs_number:
    lea rdi, [.s_jobs_needs]
    cmp r14d, r12d
    jae .fail
    mov r15, [r13+r14*8]
    inc r14d
    ccall strlen, r15
    ccall parse_u64, r15, rax, &rbp+.jobs
    lea rdi, [.s_jobs_needs]
    test eax, eax
    jz .fail
    cmp qword [rbp+.jobs], 0
    je .fail
    jmp .argument
.depot_ids:
    lea rdi, [.s_depots_need]
    cmp r14d, r12d
    jae .fail
    mov r15, [r13+r14*8]
    inc r14d
    mov qword [rbp+.depots+Buf.len], 0
    mov qword [rbp+.has_depots], 1
.depot_id:
    ; One ID: up to the comma, without the space around it.
    mov rsi, r15
.id_end:
    movzx eax, byte [rsi]
    test al, al
    jz .id_trim
    cmp al, ','
    je .id_trim
    inc rsi
    jmp .id_end
.id_trim:
    mov rbx, rsi                    ; where this one ends
.trim_start:
    cmp r15, rsi
    jae .trimmed
    movzx eax, byte [r15]
    call .is_space
    jne .trim_end
    inc r15
    jmp .trim_start
.trim_end:
    cmp r15, rsi
    jae .trimmed
    movzx eax, byte [rsi-1]
    call .is_space
    jne .trimmed
    dec rsi
    jmp .trim_end
.trimmed:
    sub rsi, r15
    ccall parse_u32, r15, rsi, &rbp+.value
    lea rdi, [.s_depots_need]
    test eax, eax
    jz .fail
    ccall buf_put, &rbp+.depots, &rbp+.value, 4
    lea r15, [rbx+1]
    cmp byte [rbx], 0
    jne .depot_id
    jmp .argument
.list_only:
    mov qword [rbp+.list], 1
    jmp .argument
.log_to:
    lea rdi, [.s_log_needs]
    cmp r14d, r12d
    jae .fail
    ; A second --log: the first file gets what there is so far.
    call .save_log
    mov rax, [r13+r14*8]
    inc r14d
    mov [rbp+.log_file], rax
    jmp .argument
.unknown:
    ccall buf_fmt, &rbp+.text, `unknown option %s\n\n%s`, r15, &usage
    jmp .fail_text
.two_packages:
    lea rdi, [.s_one_package]
    jmp .fail

.parsed:
    cmp qword [rbp+.package], 0
    jne .where
    ccall buf_fmt, &rbp+.text, `no package given\n\n%s`, &usage
    jmp .fail_text
.where:
    cmp qword [rbp+.output], 0
    jne .read
    ccall getcwd, &rbp+.cwd, 4096
    test rax, rax
    jnz .have_cwd
    call err_errno
    mov rbx, rax
    ccall buf_fmt, &rbp+.text, "current directory: %e", rbx
    ccall err_free, rbx
    jmp .fail_text
.have_cwd:
    mov [rbp+.output], rax
.read:
    ccall read_package, [rbp+.package], &rbp+.pkg
    test rax, rax
    jnz .fail_err
    cmp qword [rbp+.has_depots], 0
    je .listing
    ; Every depot asked for has to be in the package.
    xor r14d, r14d
.asked:
    mov rax, r14
    shl rax, 2
    cmp rax, [rbp+.depots+Buf.len]
    jae .select
    mov rcx, [rbp+.depots+Buf.ptr]
    mov ecx, [rcx+rax]
    inc r14
    mov rdx, [rbp+.pkg]
    mov rsi, [rdx+Package.depots]
    mov rdx, [rdx+Package.ndepots]
.have:
    test rdx, rdx
    jz .not_there
    dec rdx
    mov rax, [rsi+rdx*8]
    cmp [rax+Depot.id], ecx
    jne .have
    jmp .asked
.not_there:
    ccall buf_fmt, &rbp+.text, "depot %u is not in the package (see --list)", rcx
    jmp .fail_text
.select:
    mov rdx, [rbp+.depots+Buf.len]
    shr rdx, 2
    ccall package_select, [rbp+.pkg], [rbp+.depots+Buf.ptr], rdx, 1
    mov rbx, rax
    ccall package_release, [rbp+.pkg]
    mov [rbp+.pkg], rbx
.listing:
    cmp qword [rbp+.list], 0
    je .download
    ccall describe, [rbp+.pkg], &rbp+.lines
    xor r14d, r14d
.line:
    cmp r14, [rbp+.lines+Buf.len]
    jae .warnings
    mov rax, [rbp+.lines+Buf.ptr]
    ccall buf_fmt, &rbp+.text, `%s\n`, [rax+r14]
    add r14, 8
    jmp .line
.warnings:
    xor r14d, r14d
    mov r15, [rbp+.pkg]
.warning:
    cmp r14, [r15+Package.nwarnings]
    jae .listed
    mov rax, [r15+Package.warnings]
    ccall buf_fmt, &rbp+.text, `%s\n`, [rax+r14*8]
    inc r14
    jmp .warning
.listed:
    ccall put_, 1, &rbp+.text
    xor ebx, ebx
    jmp .finish
.download:
    ccall buf_fmt, &rbp+.text, "cli: output %q, jobs %u, depots ", [rbp+.output], [rbp+.jobs]
    ccall depot_ids_fmt, &rbp+.text, [rbp+.pkg]
    ccall log_write, [rbp+.text+Buf.ptr]
    ccall buf_clear, &rbp+.text
    ccall cli_, [rbp+.pkg], [rbp+.output], [rbp+.jobs]
    mov ebx, eax
    jmp .finish

.fail_err:
    mov rdi, rax
    call fail_err_
    mov ebx, eax
    jmp .finish
.fail_text:
    ccall buf_cstr, &rbp+.text
    mov rdi, rax
.fail:
    call fail_
    mov ebx, eax
    ; The log is saved when main returns, however it returns.
.finish:
    call .save_log
    ccall package_release, [rbp+.pkg]
    ccall strings_free, &rbp+.lines
    ccall buf_free, &rbp+.depots
    ccall buf_free, &rbp+.text
    mov eax, ebx
    done

.save_log:
    push rbx
    mov rdi, [rbp+.log_file]
    test rdi, rdi
    jz .saved
    call log_save
    test rax, rax
    jz .saved
    mov rbx, rax
    ; Only the error itself, not what led to it.
    ccall buf_clear, &rbp+.text
    ccall buf_fmt, &rbp+.text, `Could not save the log to %s: %s\n`, [rbp+.log_file], [rbx+Err.msg]
    ccall put_, 2, &rbp+.text
    ccall err_free, rbx
.saved:
    pop rbx
    ret

; Sets the zero flag if al is white space.
.is_space:
    cmp al, ' '
    je .space
    lea ecx, [rax-9]
    cmp ecx, 4                      ; tab, line feed, vertical tab, form feed, carriage return
    ja .space
    cmp eax, eax
.space:
    ret

    rodata
.s_window:       db "window", 0
.s_terminal:     db "terminal", 0
.s_output_needs: db "--output needs a directory", 0
.s_jobs_needs:   db "--jobs needs a number above 0", 0
.s_depots_need:  db "--depots needs depot IDs separated by commas", 0
.s_log_needs:    db "--log needs a file", 0
.s_one_package:  db "give only one package", 0
endproc

; self_update_() -> the exit code. Replace this program with the newest
; release, if there is a newer one.
proc self_update_
    lvar .release, Release_size
    lvar .newer
    lvar .text, Buf_size
    lvar .exe, Buf_size
    frame rbx, r12
    zero3 rbp+.text
    zero3 rbp+.exe
    call updater_new
    mov rbx, rax
    ccall updater_check, rbx, &rbp+.release, &rbp+.newer
    test rax, rax
    jnz .failed
    cmp qword [rbp+.newer], 0
    jne .install
    ccall buf_fmt, &rbp+.text, `trashpanda %s is the newest version.\n`, VERSION
    ccall put_, 1, &rbp+.text
    xor r12d, r12d
    jmp .out
.install:
    ccall buf_fmt, &rbp+.text, `Updating from %s to %u.%u.%u…\n`, VERSION, [rbp+.release+Version.major], [rbp+.release+Version.minor], [rbp+.release+Version.patch]
    ccall put_, 2, &rbp+.text
    ccall updater_install, rbx, &rbp+.release, &rbp+.exe
    mov r12, rax
    test rax, rax
    jnz .install_failed
    ccall buf_fmt, &rbp+.text, `Updated to %u.%u.%u.\n`, [rbp+.release+Version.major], [rbp+.release+Version.minor], [rbp+.release+Version.patch]
    ccall put_, 1, &rbp+.text
    ccall release_free, &rbp+.release
    xor r12d, r12d
    jmp .out
.install_failed:
    ccall release_free, &rbp+.release
    mov rax, r12
.failed:
    ccall fail_err_, rax
    mov r12d, eax
.out:
    ccall updater_free, rbx
    ccall buf_free, &rbp+.text
    ccall buf_free, &rbp+.exe
    mov eax, r12d
    done
endproc

; ---------------------------------------------------------------------------
; The download, in the terminal

; What the download's thread is given.
struc CliTask
    .package:   resq 1
    .output:    resq 1
    .jobs:      resq 1
    .progress:  resq 1
    .summary:   resb Summary_size
endstruc

; The thread: run the download and return its error, if any.
proc cli_task_
    frame rbx, r12
    mov rbx, rdi
    ccall download_run, [rbx+CliTask.package], [rbx+CliTask.output], [rbx+CliTask.jobs], 0, [rbx+CliTask.progress], &rbx+CliTask.summary
    mov r12, rax
    ccall ondisk_release, [rbx+CliTask.summary+Summary.on_disk]
    mov rax, r12
    done
endproc

; put_padded_(buf, text, width): append the text, with spaces after it up
; to `width` characters.
proc put_padded_
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    ccall buf_puts, rbx, r12
    ; Characters, not bytes: those that do not continue another.
.next:
    movzx eax, byte [r12]
    test al, al
    jz .pad
    inc r12
    and al, 0xc0
    cmp al, 0x80
    je .next
    dec r13
    jmp .next
.pad:
    ccall buf_pad, rbx, ' ', r13
    done
endproc

; status_line_(buf, progress, meter): append
; `[#######-----------]  37.5%  11.4/30.4 GiB  48.2 MiB/s  6m 15s left`.
proc status_line_
    lvar .rates, Rates_size
    lvar .speed, 40
    lvar .left, 40
    lvar .percent
    frame rbx, r12, r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    call now_ns
    ccall meter_update, r13, r12, rax, &rbp+.rates
    ccall progress_fraction, r12
    mulss xmm0, [hundred]
    movss xmm1, xmm0
    divss xmm1, [five]
    cvttss2si r13, xmm1
    mov eax, 20
    cmp r13, rax
    cmova r13, rax                  ; how much of the bar is filled
    cvtss2sd xmm0, xmm0
    movsd [rbp+.percent], xmm0
    ccall buf_putc, rbx, '['
    ccall buf_pad, rbx, '#', r13
    mov edx, 20
    sub rdx, r13
    ccall buf_pad, rbx, '-', rdx
    cvtsi2sd xmm0, qword [r12+Progress.done]
    divsd xmm0, [gib]
    movq rcx, xmm0
    cvtsi2sd xmm0, qword [r12+Progress.total]
    divsd xmm0, [gib]
    movq r8, xmm0
    ccall buf_fmt, rbx, "] %5.1f%%  %.1f/%.1f GiB  ", [rbp+.percent], rcx, r8
    cmp dword [r12+Progress.local], 0
    je .pace
    ccall buf_puts, rbx, "using what is already here"
    done
.pace:
    ccall rates_speed_text, &rbp+.rates, &rbp+.speed
    ccall rates_left_text, &rbp+.rates, &rbp+.left
    ccall buf_fmt, rbx, "%s  %s left", &rbp+.speed, &rbp+.left
    done
endproc

; cli_(package, output, jobs) -> the exit code. Run the download on a thread
; and draw a progress bar on stderr.
proc cli_
    lvar .task, CliTask_size
    lvar .meter, Meter_size
    lvar .out, Buf_size
    lvar .bar, Buf_size
    lvar .terminal
    lvar .shown
    lvar .width                     ; length of the progress line now on screen
    lvar .last_report
    lvar .finished
    frame rbx, r12, r13, r14
    mov [rbp+.task+CliTask.package], rdi
    mov [rbp+.task+CliTask.output], rsi
    mov [rbp+.task+CliTask.jobs], rdx
    lea rdi, [rbp+.task+CliTask.summary]
    ccall memset, rdi, 0, Summary_size
    zero3 rbp+.meter
    zero3 rbp+.out
    zero3 rbp+.bar
    mov [rbp+.shown], rax
    mov [rbp+.width], rax
    call progress_new
    mov r12, rax
    mov [rbp+.task+CliTask.progress], rax
    ccall task_spawn, &cli_task_, &rbp+.task
    mov rbx, rax
    ccall isatty, 2
    cdqe
    mov [rbp+.terminal], rax
    call now_ns
    mov [rbp+.last_report], rax
.again:
    ccall task_finished, rbx
    mov [rbp+.finished], rax
    ; The lines the download has added since last time.
.line:
    ccall progress_line, r12, [rbp+.shown]
    test rax, rax
    jz .status
    mov r13, rax
    inc qword [rbp+.shown]
    cmp qword [rbp+.terminal], 0
    je .plain
    ccall buf_putc, &rbp+.out, 13
    ccall put_padded_, &rbp+.out, r13, [rbp+.width]
    jmp .line_end
.plain:
    ccall buf_puts, &rbp+.out, r13
.line_end:
    ccall buf_putc, &rbp+.out, 10
    ccall free, r13
    jmp .line
.status:
    mov qword [rbp+.bar+Buf.len], 0
    ccall status_line_, &rbp+.bar, r12, &rbp+.meter
    cmp qword [r12+Progress.total], 0
    je .write
    cmp qword [rbp+.terminal], 0
    je .piped
    ccall buf_putc, &rbp+.out, 13
    ccall put_padded_, &rbp+.out, [rbp+.bar+Buf.ptr], [rbp+.width]
    mov rax, [rbp+.bar+Buf.len]
    mov [rbp+.width], rax
    jmp .write
.piped:
    ; Not a terminal: the bar only at the end, and every half minute.
    call now_ns
    mov r13, rax
    cmp qword [rbp+.finished], 0
    jne .report
    sub rax, [rbp+.last_report]
    mov rcx, 30 * 1000000000
    cmp rax, rcx
    jb .write
.report:
    ccall buf_fmt, &rbp+.out, `%s\n`, [rbp+.bar+Buf.ptr]
    mov [rbp+.last_report], r13
.write:
    ccall put_, 2, &rbp+.out
    cmp qword [rbp+.finished], 0
    jne .ended
    ccall sleep_ms, 250
    jmp .again
.ended:
    cmp qword [rbp+.terminal], 0
    je .join
    ccall buf_putc, &rbp+.out, 10
    ccall put_, 2, &rbp+.out
.join:
    ccall task_join, rbx
    xor r14d, r14d
    test rax, rax
    jz .end
    ccall fail_err_, rax
    mov r14d, eax
.end:
    ccall progress_release, r12
    ccall buf_free, &rbp+.meter+Meter.samples
    ccall buf_free, &rbp+.out
    ccall buf_free, &rbp+.bar
    mov eax, r14d
    done
endproc
