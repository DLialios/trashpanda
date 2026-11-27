%ifndef GUI_INC
%define GUI_INC

%include "defs.inc"
%include "model.inc"
%include "ui.inc"

%macro fcheck_ 1
    %defstr %%s %1
    %strlen %%n %%s
    %assign %%found 0
    %assign %%i 1
    %rep %%n
        %substr %%c %%s %%i
        %ifidn %%c, '.'
            %assign %%found 1
        %endif
        %assign %%i %%i + 1
    %endrep
    %if %%found == 0
        %error a constant double needs its decimal point: %1
    %endif
%endmacro

%macro fload 2
    %defstr %%s %2
    %substr %%c %%s 1
    %ifidn %%c, '['
        movsd %1, %2
    %elifidn %%c, 'x'
        %ifnidni %1, %2
            movaps %1, %2
        %endif
    %else
        fcheck_ %2
        fconst %1, %2
    %endif
%endmacro

%macro fop_ 2
    %defstr %%s %2
    %substr %%c %%s 1
    %ifidn %%c, '['
        %{1}sd xmm15, %2
    %elifidn %%c, 'x'
        %{1}sd xmm15, %2
    %else
        fcheck_ %2
        [section .rodata]
        align 8
%%k:    dq %2
        __SECT__
        %{1}sd xmm15, [%%k]
    %endif
%endmacro

%macro fcalc 2-*
    %define %%dst %1
    fload xmm15, %2
    %rotate 2
    %rep (%0 - 2) / 2
        fop_ %1, %2
        %rotate 2
    %endrep
    movsd %%dst, xmm15
%endmacro

%macro fargs 1-8
    %assign %%i 0
    %rep %0
        fload xmm%[%%i], %1
        %assign %%i %%i + 1
        %rotate 1
    %endrep
%endmacro

%macro fcmp 2
    fload xmm15, %1
    fload xmm14, %2
    comisd xmm15, xmm14
%endmacro

%macro rset 5
    fload xmm15, %2
    movsd [%1+Rect.x], xmm15
    fload xmm15, %3
    movsd [%1+Rect.y], xmm15
    fload xmm15, %4
    movsd [%1+Rect.w], xmm15
    fload xmm15, %5
    movsd [%1+Rect.h], xmm15
%endmacro

%macro uitext 5-7 0.0, 0.0
    fargs %5, %6, %7
    ccall ui_text, %2, %3, %4
    mov %1, rax
%endmacro

%macro uidraw 3-4 0
    fargs %2, %3
    ccall ui_text_draw, %1, %4
%endmacro

%macro bufzero 1
    xor eax, eax
    mov [%1+Buf.ptr], rax
    mov [%1+Buf.len], rax
    mov [%1+Buf.cap], rax
%endmacro

%define BANNER          52.0
%define MARK_W          36.0
%define MARK_H          30.0
%define WINDOW_BUTTON   46.0
%define EDGE            5.0
%define CORNER          14.0
%define BIG_BUTTON_W    140.0
%define BIG_BUTTON_H    40.0
%define ICON_BUTTON     40.0
%define NOTE            260.0
%define TIME_GAP        20.0
%define MODAL_MARGIN    48.0
%define LABEL           96.0
%define TILE_HEIGHT     52.0
%define TILE_GAP        8.0
%define ROW_HEIGHT      36.0
%define LIST_ROWS       10.0
%define PANEL_MARGIN    8.0
LIST_FROM       equ 12
NEWS            equ 0xff8f00ff
%define ACCENT_AT       0.84

struc Choice
    .package:   resq 1
    .output:    resq 1
    .read:      resq 1
    .skip:      resq 1
    .nskip:     resq 1
endstruc

struc Search
    .sel:       resb Selector_size
    .text:      resb Buf_size
endstruc

struc Picker
    .lookup:    resq 1
    .record:    resq 1
    .names:     resb Names_size
    .sizes:     resq 1
    .nsizes:    resq 1
    .tags:      resb TagMap_size
    .offer:     resb Offer_size
    .choices:   resb Choices_size
    .search:    resb Buf_size
    .list_open: resd 1
    .list_all:  resd 1
endstruc

struc Job
    .kind:      resq 1
    .package:   resq 1
    .output:    resq 1
    .previous:  resq 1
    .progress:  resq 1
    .on_disk:   resq 1
    .err:       resq 1
    .summary:   resb Summary_size
endstruc

JOB_CHECK       equ 0
JOB_DOWNLOAD    equ 1
JOB_IDLE        equ 2

struc UpdateJob
    .err:       resq 1
    .newer:     resq 1
    .release:   resb Release_size
    .exe:       resb Buf_size
endstruc

UPDATE_IDLE         equ 0
UPDATE_CHECKING     equ 1
UPDATE_AVAILABLE    equ 2
UPDATE_INSTALLING   equ 3
UPDATE_RESTARTING   equ 4
UPDATE_FAILED       equ 5

PICK_NONE       equ 0
PICK_PACKAGE    equ 1
PICK_OUTPUT     equ 2
PICK_LOG        equ 3

NEXT_CHECKING   equ 0
NEXT_DOWNLOAD   equ 1
NEXT_PATCH      equ 2
NEXT_RESUME     equ 3
NEXT_DONE       equ 4

LOOK_TILES      equ 0
LOOK_LIST       equ 1

struc Kind
    .sel:       resb Selector_size
    .look:      resq 1
endstruc

ICON_LOG        equ 0
ICON_MINIMIZE   equ 1
ICON_MAXIMIZE   equ 2
ICON_RESTORE    equ 3
ICON_CLOSE      equ 4

struc App
    .package:   resb Buf_size
    .output:    resb Buf_size
    .skip:      resb Buf_size
    .has_info:  resd 1
    .info_has_stamp: resd 1
    .info_path: resq 1
    .info_size: resq 1
    .info_mtime: resq 2
    .info_package: resq 1
    .info_error: resq 1
    .reads:     resq 1
    .reread:    resd 1
    .restat:    resd 1
    .focused:   resd 1
    .picking:   resd 1
    .picker:    resb Picker_size
    .mirror:    resq 1
    .shown:     resb Choice_size
    .has_on_disk: resq 1
    .on_disk_choice: resb Choice_size
    .on_disk:   resq 1
    .progress:  resq 1
    .meter:     resb Meter_size
    .task:      resq 1
    .task_download: resq 1
    .task_choice: resb Choice_size
    .update:    resq 1
    .update_task: resq 1
    .release:   resb Release_size
    .update_message: resq 1
    .update_page: resq 1
    .log_open:  resd 1
    .pad:       resd 1
    .error:     resq 1
    .log_text:  resb Buf_size
    .log_rows:  resb Buf_size
endstruc

struc FrameState
    .downloading: resd 1
    .checking:  resd 1
    .updating:  resd 1
    .next:      resd 1
    .press:     resq 1
    .done:      resq 1
    .total:     resq 1
    .top:       resq 1
endstruc

%ifndef GUI_PART_APP
extern app
extern fst
extern gui_frame
extern gui_parsed
extern gui_start
extern gui_pick
extern gui_install_update
extern gui_take_skip
extern gui_skip_has
extern gui_skip_toggle
extern gui_blue_at
extern gui_what_to_press
extern gui_next_of
extern gui_next_label
extern gui_trimmed
extern banner_stops
%endif
%ifndef GUI_PART_VIEW
extern gui_banner
extern gui_readout
extern gui_central
extern gui_show_log
extern gui_show_depots
extern gui_resize_edges
extern gui_edge_at
extern gui_centered
%endif
%ifndef GUI_PART_PACKAGE
extern gui_show_package
extern gui_arranged
extern gui_picker_search
%endif

%endif
