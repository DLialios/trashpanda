; defs.inc - the program's data layouts, and what each source file offers
; the others. One file per module of the Rust program it was translated
; from; the runtime they share is in rt.inc.
;
; Unless it says otherwise, a procedure that can fail returns an Err in rax,
; or 0 when all went well, and hands its results back through pointers.
; Text is a C string: paths and names never hold a 0.

%ifndef DEFS_INC
%define DEFS_INC

%include "rt.inc"

%define VERSION "0.4.0"
VERSION_MAJOR   equ 0
VERSION_MINOR   equ 4
VERSION_PATCH   equ 0
%define PLATFORM "linux-x86_64"
%strcat USER_AGENT "trashpanda/", VERSION

DEFAULT_JOBS    equ 16

; ---------------------------------------------------------------------------
; crypto.asm

AES_CTX         equ 240             ; bytes of an AES-256 decryption context

%ifndef MODULE_CRYPTO
extern crypto_init                  ; () once, before anything else here
extern aes_available                ; () -> 1 if the processor has AES instructions
extern crypto_use_sha_instructions  ; (on) for tests
extern sha1                         ; (data, length, digest[20])
extern aes256_decrypt_init          ; (context[AES_CTX], key[32])
extern aes256_decrypt_block         ; (context, block[16]) in place
extern aes256_cbc_decrypt           ; (context, iv[16], source, destination, length)
extern crc32_ieee                   ; (data, length) -> eax
extern adler0                       ; (data, length) -> eax: Adler-32 started from 0
%endif

; ---------------------------------------------------------------------------
; json.asm

struc JVal
    .type:  resq 1
    .a:     resq 1                  ; string, number: its text. array: its items. object: its members.
    .b:     resq 1                  ; string, number: its length. array, object: how many.
endstruc

JSON_NULL       equ 0
JSON_FALSE      equ 1
JSON_TRUE       equ 2
JSON_NUMBER     equ 3
JSON_STRING     equ 4
JSON_ARRAY      equ 5
JSON_OBJECT     equ 6

%ifndef MODULE_JSON
extern json_parse                   ; (text, length, arena) -> rax: value or 0; rdx: where the mistake is
extern json_type                    ; (value) -> JSON_*; a null pointer is JSON_NULL
extern json_get                     ; (value, key) -> member value or 0
extern json_str                     ; (value) -> rax: C string or 0 if not a string; rdx: length
extern json_len                     ; (value) -> items of an array, members of an object, else 0
extern json_at                      ; (value, index) -> item, or member's value, or 0
extern json_key                     ; (value, index) -> member's key, or 0
extern json_put_string              ; (buf, text) append quoted and escaped
%endif

; ---------------------------------------------------------------------------
; log.asm - the session log

%ifndef MODULE_LOG
extern log_start                    ; (mode, argc, argv) begin the log
extern log_write                    ; (text) add a line, stamped with the time
extern log_fmt                      ; (format, ...) the same, formatted as buf_fmt does
extern log_text                     ; (buf) append the whole log, each line ending in \n
extern log_save                     ; (path) -> Err
extern log_redact_keys              ; (buf, text) append text with each 64-digit hex run as <key>
extern log_clip                     ; (text, length, most) -> length to keep, cut at a character
extern log_brief                    ; (buf, err) append what went wrong in a few words, for people
%endif

; ---------------------------------------------------------------------------
; http.asm - HTTPS requests, through libcurl

%ifndef MODULE_HTTP
extern http_init                    ; () once
extern http_new                     ; (connect ms, stall s, total s or 0) -> Http, for one thread
extern http_free                    ; (http)
extern http_get                     ; (http, url, most bytes, body buf) -> Err; body is appended to
extern http_status                  ; (http) -> the status of the last answer
%endif

; ---------------------------------------------------------------------------
; depot.asm - Steam content formats: the package zip, manifests and chunks

MAX_CHUNK       equ 32 << 20        ; largest chunk accepted from a manifest
FLAG_DIRECTORY  equ 64
FLAG_SYMLINK    equ 512

struc Chunk
    .sha:       resb 20
    .sum:       resd 1              ; Steam's checksum of the content (adler0); 0 if the manifest has none
    .offset:    resq 1
    .size:      resd 1
    .pad:       resd 1
endstruc                            ; 40 bytes

struc Entry
    .name:      resq 1              ; relative path with '/', checked for safety
    .size:      resq 1
    .chunks:    resq 1              ; array of Chunk, sorted by offset, covering the file
    .nchunks:   resd 1
    .flags:     resd 1
    .namelen:   resq 1
endstruc                            ; 40 bytes

struc Depot
    .id:        resd 1
    .has_created: resd 1
    .manifest:  resq 1
    .created:   resq 1              ; when the manifest was made (Unix time), if has_created
    .name:      resq 1              ; the .lua file's comment for the depot, or 0
    .key:       resb 32
    .entries:   resq 1              ; array of Entry
    .nentries:  resq 1
    .files:     resq 1              ; how many entries are not folders
    .size:      resq 1              ; the sum of the entries' sizes
endstruc

; An app's record carried by a package: appinfo/<appid>.json.
struc PackRecord
    .app:       resq 1
    .json:      resq 1
endstruc

; A package is counted: package_ref and package_release. One made by
; package_select shares its parent's depots and keeps the parent alive.
struc Package
    .refs:      resq 1
    .parent:    resq 1
    .arena:     resb Arena_size
    .has_app:   resd 1
    .app:       resd 1
    .app_name:  resq 1              ; or 0
    .build:     resq 1              ; or 0
    .depots:    resq 1              ; array of pointers to Depot
    .ndepots:   resq 1
    .records:   resq 1              ; array of PackRecord, by app ID
    .nrecords:  resq 1
    .warnings:  resq 1              ; array of C strings
    .nwarnings: resq 1
endstruc

%ifndef MODULE_DEPOT
extern read_package                 ; (path, &package) -> Err
extern package_ref                  ; (package) -> package
extern package_release              ; (package); null is fine
extern package_select               ; (package, ids: u32 array, count, keep) -> a new Package with only
                                    ;   the depots listed (keep = 1) or only those not listed (keep = 0)
extern package_build_id             ; (package, &id) -> 1 if the build comment starts with a number
extern steam_decrypt                ; (data, length, key, out buf) -> Err
extern decompress                   ; (data, length, size, out buf) -> Err
extern decode_chunk                 ; (data, length, key, chunk, out buf) -> Err; out is cleared first
extern parse_key                    ; (hex, length, key[32]) -> 1 if it is 64 hex digits
%endif

; ---------------------------------------------------------------------------
; moved.asm - content an update moved

MOVED_WINDOW    equ 1 << 20         ; the size of the chunks looked for

struc Region                        ; bytes start..end of a file
    .file:      resq 1              ; index into the list of paths
    .start:     resq 1
    .end:       resq 1
endstruc

struc Wanted                        ; a chunk to look for
    .sha:       resb 20
    .sum:       resd 1
endstruc                            ; 24 bytes

struc Place                         ; where a wanted chunk was found
    .file:      resq 1              ; -1 if it was not
    .offset:    resq 1
endstruc

struc MoveTo
    .file:      resq 1
    .offset:    resq 1
endstruc

struc Move                          ; one chunk to copy to every place the new version has it
    .from_file: resq 1
    .from_off:  resq 1
    .size:      resq 1
    .to:        resq 1              ; array of MoveTo
    .nto:       resq 1
endstruc

; A step of a schedule is 8 bytes: the move's index times 2, plus 1 for
; "hold it in memory" rather than "copy it".
STEP_HOLD       equ 1

%ifndef MODULE_MOVED
extern moved_segment                ; dq: how much of a file a thread reads at a time (tests lower it)
extern moved_search                 ; (paths, regions, nregions, wanted, nwanted, threads, &stop, places)
                                    ;   paths: array of C strings; places: nwanted Place, filled in
extern moved_schedule               ; (moves, nmoves, budget, steps buf)
%endif

; ---------------------------------------------------------------------------
; common.asm - what the download and the installed list both need

; Progress shared between the download threads and the display. Counted.
struc Progress
    .refs:      resq 1
    .total:     resq 1              ; bytes of file content in the package
    .done:      resq 1              ; bytes finished, whether found on disk or downloaded
    .fetched:   resq 1              ; the part of done that had to be downloaded
    .received:  resq 1              ; bytes received from the network
    .elsewhere: resq 1              ; bytes on disk but not where they belong
    .local:     resd 1              ; set while content is looked for and copied on disk
    .update:    resd 1              ; set when the folder holds another version
    .stop:      resd 1              ; set to ask the download to stop
    .pad:       resd 1
    .mutex:     resb MUTEX_SIZE
    .lines:     resb Buf_size       ; C strings, for the user
endstruc

%ifndef MODULE_COMMON
extern progress_new                 ; () -> Progress
extern progress_ref                 ; (progress) -> progress
extern progress_release             ; (progress)
extern progress_log                 ; (progress, format, ...) a line for the user and the session log
extern progress_line                ; (progress, index) -> a copy of that line to free(), or 0 past the last
extern progress_fraction            ; (progress) -> xmm0: done / total as a float, 0 if total is 0
extern check_name                   ; (name) -> Err if the path could escape the output folder
extern destination                  ; (root, name, path buf) -> Err; path is cleared, then root/name
extern path_parent                  ; (path) -> length of its folder's path, 0 if it has none
extern err_rw                       ; (code from pread_exact or pwrite_all) -> Err
%endif

; ---------------------------------------------------------------------------
; installed.asm - the list of the files each depot put in the output folder

%ifndef MODULE_INSTALLED
extern installed_updating           ; (output, package) -> 1 if the folder holds another version
extern installed_leftovers          ; (output, package, paths buf) append malloc'd paths
extern installed_begin              ; (output, package, progress, stale paths buf, &removed) -> Err
extern installed_finish             ; (output, package, removed before, progress) -> Err
extern installed_complete           ; (output, package) -> Err
%endif

; ---------------------------------------------------------------------------
; download.asm - the download engine

struc Summary
    .files:     resq 1
    .bytes:     resq 1
    .fetched:   resq 1
    .reused:    resq 1
    .paused:    resq 1
    .on_disk:   resq 1              ; an OnDisk, or 0 if the run stopped before it finished checking
endstruc

struc Rates
    .has_speed: resd 1
    .has_left:  resd 1
    .speed:     resq 1              ; network bytes per second, a double
    .left:      resq 1              ; seconds until done, a double
endstruc

struc Meter
    .samples:   resb Buf_size       ; (time in ns, received, fetched), oldest first
endstruc

%ifndef MODULE_DOWNLOAD
extern describe                     ; (package, lines buf) append malloc'd lines: the app, each depot
extern download_run                 ; (package, output, jobs, previous on_disk or 0, progress, &summary) -> Err
extern download_check               ; (package, output, previous or 0, progress, &on_disk) -> Err;
                                    ;   on_disk is 0 if progress.stop cut the check short
extern ondisk_ref                   ; (on_disk) -> on_disk
extern ondisk_release               ; (on_disk); null is fine
extern parse_servers                ; (json, length, urls buf) -> Err; appends malloc'd "https://host"
extern download_agent               ; () -> an Http with the download's timeouts
extern meter_update                 ; (meter, progress, now in ns, &rates)
extern rates_speed_text             ; (rates, text[40])
extern rates_left_text              ; (rates, text[40])
%endif

; ---------------------------------------------------------------------------
; update.asm - updates from the project's GitHub releases

struc Version
    .major:     resq 1
    .minor:     resq 1
    .patch:     resq 1
endstruc

struc Release
    .version:   resb Version_size
    .page:      resq 1              ; malloc'd
    .asset:     resq 1              ; malloc'd
endstruc

%ifndef MODULE_UPDATE
extern version_parse                ; (text, length, &version) -> 1 if it is major.minor.patch
extern version_cmp                  ; (a, b) -> -1, 0, 1
extern updater_new                  ; () -> Updater for the real releases and this build
extern updater_with                 ; (releases url, platform, &current, public key text, &updater) -> Err
extern updater_free                 ; (updater)
extern updater_check                ; (updater, &release, &newer) -> Err; newer is 1 if release was filled in
extern updater_parse_latest         ; (updater, json, length, &release, &newer) -> Err
extern updater_install              ; (updater, &release, exe path buf) -> Err
extern updater_install_at           ; (updater, &release, exe path) -> Err
extern release_free                 ; (&release) free its strings
extern update_restart               ; (exe path) -> Err
%endif

; ---------------------------------------------------------------------------
; gui.asm

%ifndef MODULE_GUI
extern gui_run                      ; () -> Err if the window could not be opened
%endif

%endif
