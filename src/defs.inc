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

AES_CTX         equ 240

%ifndef MODULE_CRYPTO
extern crypto_init
extern aes_available
extern crypto_use_sha_instructions
extern sha1
extern aes256_decrypt_init
extern aes256_decrypt_block
extern aes256_cbc_decrypt
extern crc32_ieee
extern adler0
%endif

struc JVal
    .type:  resq 1
    .a:     resq 1
    .b:     resq 1
endstruc

JSON_NULL       equ 0
JSON_FALSE      equ 1
JSON_TRUE       equ 2
JSON_NUMBER     equ 3
JSON_STRING     equ 4
JSON_ARRAY      equ 5
JSON_OBJECT     equ 6

%ifndef MODULE_JSON
extern json_parse
extern json_type
extern json_get
extern json_str
extern json_len
extern json_at
extern json_key
extern json_put_string
%endif

%ifndef MODULE_LOG
extern log_start
extern log_write
extern log_fmt
extern log_text
extern log_save
extern log_redact_keys
extern log_clip
extern log_brief
%endif

%ifndef MODULE_HTTP
extern http_init
extern http_new
extern http_free
extern http_get
extern http_status
%endif

MAX_CHUNK       equ 32 << 20
FLAG_DIRECTORY  equ 64
FLAG_SYMLINK    equ 512

struc Chunk
    .sha:       resb 20
    .sum:       resd 1
    .offset:    resq 1
    .size:      resd 1
    .pad:       resd 1
endstruc

struc Entry
    .name:      resq 1
    .size:      resq 1
    .chunks:    resq 1
    .nchunks:   resd 1
    .flags:     resd 1
    .namelen:   resq 1
endstruc

struc Depot
    .id:        resd 1
    .has_created: resd 1
    .manifest:  resq 1
    .created:   resq 1
    .name:      resq 1
    .key:       resb 32
    .entries:   resq 1
    .nentries:  resq 1
    .files:     resq 1
    .size:      resq 1
endstruc

struc PackRecord
    .app:       resq 1
    .json:      resq 1
endstruc

struc Package
    .refs:      resq 1
    .parent:    resq 1
    .arena:     resb Arena_size
    .has_app:   resd 1
    .app:       resd 1
    .app_name:  resq 1
    .build:     resq 1
    .depots:    resq 1
    .ndepots:   resq 1
    .records:   resq 1
    .nrecords:  resq 1
    .warnings:  resq 1
    .nwarnings: resq 1
endstruc

%ifndef MODULE_DEPOT
extern read_package
extern package_ref
extern package_release
extern package_select
extern package_build_id
extern steam_decrypt
extern decompress
extern decode_chunk
extern parse_key
%endif

MOVED_WINDOW    equ 1 << 20

struc Region
    .file:      resq 1
    .start:     resq 1
    .end:       resq 1
endstruc

struc Wanted
    .sha:       resb 20
    .sum:       resd 1
endstruc

struc Place
    .file:      resq 1
    .offset:    resq 1
endstruc

struc MoveTo
    .file:      resq 1
    .offset:    resq 1
endstruc

struc Move
    .from_file: resq 1
    .from_off:  resq 1
    .size:      resq 1
    .to:        resq 1
    .nto:       resq 1
endstruc

STEP_HOLD       equ 1

%ifndef MODULE_MOVED
extern moved_segment
extern moved_search
extern moved_schedule
%endif

struc Progress
    .refs:      resq 1
    .total:     resq 1
    .done:      resq 1
    .fetched:   resq 1
    .received:  resq 1
    .elsewhere: resq 1
    .local:     resd 1
    .update:    resd 1
    .stop:      resd 1
    .pad:       resd 1
    .mutex:     resb MUTEX_SIZE
    .lines:     resb Buf_size
endstruc

%ifndef MODULE_COMMON
extern progress_new
extern progress_ref
extern progress_release
extern progress_log
extern progress_line
extern progress_fraction
extern check_name
extern destination
extern path_parent
extern err_rw
%endif

%ifndef MODULE_INSTALLED
extern installed_updating
extern installed_leftovers
extern installed_begin
extern installed_finish
extern installed_complete
%endif

struc Summary
    .files:     resq 1
    .bytes:     resq 1
    .fetched:   resq 1
    .reused:    resq 1
    .paused:    resq 1
    .on_disk:   resq 1
endstruc

struc Rates
    .has_speed: resd 1
    .has_left:  resd 1
    .speed:     resq 1
    .left:      resq 1
endstruc

struc Meter
    .samples:   resb Buf_size
endstruc

%ifndef MODULE_DOWNLOAD
extern describe
extern download_run
extern download_check
extern ondisk_ref
extern ondisk_release
extern parse_servers
extern download_agent
extern meter_update
extern rates_speed_text
extern rates_left_text
%endif

struc Version
    .major:     resq 1
    .minor:     resq 1
    .patch:     resq 1
endstruc

struc Release
    .version:   resb Version_size
    .page:      resq 1
    .asset:     resq 1
endstruc

%ifndef MODULE_UPDATE
extern version_parse
extern version_cmp
extern updater_new
extern updater_with
extern updater_free
extern updater_check
extern updater_parse_latest
extern updater_install
extern updater_install_at
extern release_free
extern update_restart
%endif

%ifndef MODULE_GUI
extern gui_run
%endif

%endif
