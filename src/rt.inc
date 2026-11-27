; rt.inc - the runtime's data layouts and procedures (see rt.asm).

%ifndef RT_INC
%define RT_INC

%include "macros.inc"

; A growable run of bytes: text, or a vector of fixed-size items. The byte
; after the last is always there and always 0, so text is a C string too.
struc Buf
    .ptr:   resq 1
    .len:   resq 1
    .cap:   resq 1
endstruc

; Memory handed out piecemeal and freed all at once.
struc Arena
    .head:  resq 1
    .cur:   resq 1
    .end:   resq 1
endstruc

; A hash map from a run of bytes to 8 bytes. Keys are not copied.
struc Map
    .ents:  resq 1
    .cap:   resq 1
    .count: resq 1
    .used:  resq 1
endstruc

; An entry of a Map, as map_get, map_entry and map_iter return it.
MAP_KEY     equ 0
MAP_LEN     equ 8
MAP_HASH    equ 16
MAP_VAL     equ 24
MAP_ENT     equ 32

; An error: what went wrong, and the error that caused it, if any.
struc Err
    .msg:   resq 1
    .cause: resq 1
    .kind:  resd 1
    .code:  resd 1
endstruc

ERR_OTHER       equ 0
ERR_IO          equ 1       ; code is the errno
ERR_STATUS      equ 2       ; code is the HTTP status
ERR_TIMEOUT     equ 3
ERR_CONNECT     equ 4
ERR_NETWORK     equ 5
ERR_UNWRITABLE  equ 6       ; the program's folder cannot be written to

; A thread whose end can be polled.
struc Task
    .thread: resq 1
    .fn:     resq 1
    .arg:    resq 1
    .result: resq 1
    .done:   resq 1
endstruc

%ifndef MODULE_RT
extern oom, die
extern buf_reserve, buf_put, buf_putc, buf_puts, buf_alloc, buf_push8
extern buf_free, buf_clear, buf_cstr, buf_take, buf_pad, buf_put_quoted
extern buf_vfmt, buf_fmt
extern human_into, duration_into, date_into
extern err_make, err_io, err_errno, err_free, err_chain
extern map_hash, map_get, map_entry, map_del, map_iter, map_free
extern arena_alloc, arena_zalloc, arena_dup, arena_free
extern file_read_all, file_write_all, pread_exact, pwrite_all, mkdir_p, fd_write_all
extern task_spawn, task_finished, task_join, threads_run, cpu_count
extern now_ns, now_ms, sleep_ms
extern parse_u64, parse_u32, sort_u64, sort_strs, lower_ascii
%endif

cextern malloc, calloc, realloc, free, memcpy, memmove, memset, memcmp, memchr, memmem
cextern strlen, strcmp, strncmp, strchr, strrchr, strdup, strstr, strerror_r, qsort
cextern snprintf, abort, exit, getenv, getpid
cextern open, close, read, write, pread, pwrite, fstat, stat, lstat, unlink, rmdir, mkdir, rename
cextern ftruncate, fchmod, chmod, fsync, getcwd, readlink, isatty, access
cextern pthread_create, pthread_join, pthread_mutex_lock, pthread_mutex_unlock, pthread_mutex_trylock
cextern pthread_mutex_init
cextern clock_gettime, nanosleep, time, sysconf, __errno_location
cextern fork, execv, _exit, waitpid, pipe, dup2

; struct stat on x86-64 Linux.
ST_MODE     equ 24
ST_SIZE     equ 48
ST_MTIME    equ 88          ; seconds; nanoseconds follow at +8
STAT_SIZE   equ 144
S_IFMT      equ 0o170000
S_IFDIR     equ 0o040000
S_IFREG     equ 0o100000
S_IFLNK     equ 0o120000

O_RDONLY    equ 0
O_WRONLY    equ 1
O_RDWR      equ 2
O_CREAT     equ 0o100
O_EXCL      equ 0o200
O_TRUNC     equ 0o1000
O_CLOEXEC   equ 0o2000000

ENOENT      equ 2
EEXIST      equ 17
ENOTDIR     equ 20

MUTEX_SIZE  equ 40          ; pthread_mutex_t; all zero is an unlocked one

%endif
