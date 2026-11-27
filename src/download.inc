%ifndef DOWNLOAD_INC
%define DOWNLOAD_INC

%include "defs.inc"

MAX_FAILURES    equ 20
REPORT_EVERY    equ 15 * 1000000000
HOLD            equ 256 << 20
CHUNK_LIMIT     equ 64 << 20

struc Target
    .path:      resq 1
    .pathlen:   resq 1
    .entry:     resq 1
    .depot:     resq 1
endstruc
TARGET_SHIFT    equ 5

struc Plan
    .arena:     resb Arena_size
    .folders:   resb Buf_size
    .targets:   resb Buf_size
endstruc

struc OnDisk
    .refs:      resq 1
    .arena:     resb Arena_size
    .interned:  resb Map_size
    .files:     resb Map_size
    .elsewhere: resb Map_size
    .searched:  resb Map_size
    .sought:    resb Map_size
endstruc

struc Found
    .depot:     resq 1
    .manifest:  resq 1
    .len:       resq 1
    .has_mtime: resq 1
    .mtime:     resq 2
    .ngood:     resq 1
    .good:
endstruc

struc Else
    .sha:       resb 20
    .pad:       resd 1
    .offset:    resq 1
    .path:      resq 1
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

%ifndef MODULE_DOWNLOAD
extern download_stall_ms, download_retry_delay_ms
extern plan_
extern plan_free_
extern ondisk_new_
extern ondisk_intern_
extern ondisk_found_
extern ondisk_good_
extern ondisk_add_
extern ondisk_restat_
extern ondisk_else_
extern ondisk_set_else_
extern ondisk_searched_
extern ondisk_searched_add_
extern ondisk_sought_add_
extern depot_ids_fmt
extern strings_free
extern check_files_
extern seconds_since_
extern create_folder_
%endif

%ifndef MODULE_DOWNLOAD_MOVED
extern each_chunk_
extern find_elsewhere_
extern relocate_
%endif

%ifndef MODULE_DOWNLOAD_FETCH
extern download
%endif

%endif
