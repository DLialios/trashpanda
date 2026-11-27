; download.inc - what the files of the download engine share with each
; other and with nobody else: download.asm (what is on disk, the check),
; download_moved.asm (content an older version has elsewhere) and
; download_fetch.asm (the download itself).

%ifndef DOWNLOAD_INC
%define DOWNLOAD_INC

%include "defs.inc"

; After this many chunks fail (each after retries on every server), give up.
MAX_FAILURES    equ 20
; How often a download logs how far it has got.
REPORT_EVERY    equ 15 * 1000000000
; The most content kept in memory while chunks that swap places are copied.
HOLD            equ 256 << 20
; The largest answer a content server may give for a chunk.
CHUNK_LIMIT     equ 64 << 20

; One output file: where it goes and what it holds.
struc Target
    .path:      resq 1
    .pathlen:   resq 1
    .entry:     resq 1
    .depot:     resq 1
endstruc                            ; 32 bytes
TARGET_SHIFT    equ 5

; Where every entry of a package goes: the folders, then the files.
struc Plan
    .arena:     resb Arena_size     ; the paths live here
    .folders:   resb Buf_size       ; C strings
    .targets:   resb Buf_size       ; Target each
endstruc

; What is already in an output folder. A later check trusts this for files
; that have not changed. Counted, and it owns all its text, in its arena.
struc OnDisk
    .refs:      resq 1
    .arena:     resb Arena_size
    .interned:  resb Map_size       ; every path held here, once
    .files:     resb Map_size       ; path -> Found, for each file found
    ; Chunks seen somewhere other than their place: SHA-1 -> Else. Each is
    ; checked again when it is copied, so an entry may be out of date.
    .elsewhere: resb Map_size
    .searched:  resb Map_size       ; the files already searched for such chunks
    ; The chunks, with their checksums, that every file in `searched` was
    ; searched for, unless `elsewhere` already knew where one was. Depots
    ; ticked later may want others, and then every file is searched again.
    .sought:    resb Map_size       ; SHA-1 -> checksum
endstruc

; A file found: its length and modification time when it was checked, and
; which of its chunks matched the manifest.
struc Found
    .depot:     resq 1              ; the depot and manifest the file was checked against
    .manifest:  resq 1
    .len:       resq 1
    .has_mtime: resq 1
    .mtime:     resq 2              ; seconds, nanoseconds
    .ngood:     resq 1
    .good:                          ; a byte for each chunk follows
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
extern plan_                        ; (package, output, plan) -> Err; plan_free_ either way
extern plan_free_                   ; (plan)
extern ondisk_new_                  ; () -> OnDisk
extern ondisk_intern_               ; (on_disk, path) -> its own copy of the path
extern ondisk_found_                ; (on_disk, path, length) -> Found or 0
extern ondisk_good_                 ; (found or 0, chunk index) -> 1 if that chunk is in place
extern ondisk_add_                  ; (on_disk, target, chunk index) mark it written and correct
extern ondisk_restat_               ; (on_disk, target) -> Err
extern ondisk_else_                 ; (on_disk, sha) -> Else or 0
extern ondisk_set_else_             ; (on_disk, sha, path, offset)
extern ondisk_searched_             ; (on_disk, path, length) -> 1 if the file has been searched
extern ondisk_searched_add_         ; (on_disk, path) note that it has been
extern ondisk_sought_add_           ; (on_disk, sha, sum) note that the searched files were searched for it
extern depot_ids_fmt                ; (buf, package) append the depots' IDs as "[1, 2, 3]"
extern strings_free                 ; (buf) free the C strings a Buf holds, and the Buf
extern check_files_                 ; (targets, count, previous, progress, &on_disk) -> Err
extern seconds_since_               ; (ns) -> the seconds since then, as a double's bits
extern create_folder_               ; (path) -> Err
%endif

%ifndef MODULE_DOWNLOAD_MOVED
extern each_chunk_                  ; (targets, count, on_disk, function, context): call
                                    ;   function(context, target, chunk, in place, target index, chunk index)
extern find_elsewhere_              ; (targets, count, stale paths, count, on_disk, progress) -> 1 unless stopped
extern relocate_                    ; (targets, count, on_disk, progress, written buf) -> Err
%endif

%ifndef MODULE_DOWNLOAD_FETCH
extern download                     ; (package, output, jobs, servers, count, previous, progress, &summary) -> Err
%endif

%endif
