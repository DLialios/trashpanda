; gui.inc - what the window's own files share: gui.asm (what is chosen and
; what runs), gui_view.asm (the banner, the fields, the readout, the log and
; the depots) and gui_package.asm (the package's heading and its choices).
;
; Lengths and positions are doubles in memory, as the toolkit takes them
; (ui.inc). The macros below keep the sums readable:
;
;       fcalc [rbp+.x], [rbp+.left], add, 8.0, mul, 0.5
;
; works from left to right, with no precedence, in xmm15, and stores the
; result. An operand is a double in memory, an xmm register, or a constant
; written with its decimal point. The operations are the scalar ones of the
; processor: add, sub, mul, div, max, min.

%ifndef GUI_INC
%define GUI_INC

%include "defs.inc"
%include "model.inc"
%include "ui.inc"

; A constant double has to be written as one: 8 would be stored as the
; integer 8, which as a double is next to nothing.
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

; fload xmm, operand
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

; fcalc destination, operand [, operation, operand]...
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

; fargs a, b, ...: load xmm0, xmm1, ... for a call of the toolkit.
%macro fargs 1-8
    %assign %%i 0
    %rep %0
        fload xmm%[%%i], %1
        %assign %%i %%i + 1
        %rotate 1
    %endrep
%endmacro

; fcmp a, b: compare two doubles; follow with ja, jae, jb, jbe, je, jne.
%macro fcmp 2
    fload xmm15, %1
    fload xmm14, %2
    comisd xmm15, xmm14
%endmacro

; rset base, x, y, w, h: fill in the Rect at [base].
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

; uitext destination, text, font, colour, size [, width [, spacing]]: lay a
; text out with ui_text and keep the pointer to its Text.
%macro uitext 5-7 0.0, 0.0
    fargs %5, %6, %7
    ccall ui_text, %2, %3, %4
    mov %1, rax
%endmacro

; uidraw text, x, y [, colour]: draw a Text with its top left corner there.
%macro uidraw 3-4 0
    fargs %2, %3
    ccall ui_text_draw, %1, %4
%endmacro

; bufzero base: an empty Buf at [base].
%macro bufzero 1
    xor eax, eax
    mov [%1+Buf.ptr], rax
    mov [%1+Buf.len], rax
    mov [%1+Buf.cap], rax
%endmacro

; ---------------------------------------------------------------------------
; Sizes, as gui.rs has them.

%define BANNER          52.0        ; the height of the banner, which is the window's title bar
%define MARK_W          36.0        ; the raccoon's head on the banner
%define MARK_H          30.0
%define WINDOW_BUTTON   46.0        ; the width of the buttons that minimise, maximise and close
%define EDGE            5.0         ; how near an edge of the window a press resizes it,
%define CORNER          14.0        ;   and how near a corner along it both ways
%define BIG_BUTTON_W    140.0
%define BIG_BUTTON_H    40.0
%define ICON_BUTTON     40.0
%define NOTE            260.0       ; the width of the small lines beside the big number
%define TIME_GAP        20.0        ; between the time left and the buttons after it
%define MODAL_MARGIN    48.0        ; how far inside the window's edges the log and the depots open
%define LABEL           96.0        ; the width of the path fields' labels
%define TILE_HEIGHT     52.0
%define TILE_GAP        8.0
%define ROW_HEIGHT      36.0
%define LIST_ROWS       10.0        ; rows a list shows before it scrolls
%define PANEL_MARGIN    8.0         ; egui's margin round a panel's content
LIST_FROM       equ 12              ; a kind with this many values or more is a list, not tiles
NEWS            equ 0xff8f00ff      ; the colour of news: the dot on a release to install
ACCENT_AT_BITS  equ 0x3feae147ae147ae1  ; 0.84: how far across the banner the accent colour is taken from

; ---------------------------------------------------------------------------
; What is chosen: the package path and output folder as typed, which reading
; of the package, and the depots left out.

struc Choice
    .package:   resq 1              ; malloc'd, trimmed
    .output:    resq 1              ; malloc'd, trimmed
    .read:      resq 1              ; counts the times a package was read, so that one read again
                                    ;   at the same path is checked again
    .skip:      resq 1              ; malloc'd u32 list, ascending, or 0
    .nskip:     resq 1
endstruc

; What a list is searched for.
struc Search
    .sel:       resb Selector_size
    .text:      resb Buf_size
endstruc

; What the window offers to choose for the package last read: from Steam's
; record of the app once it arrives, and from the depots' files until then
; or if it never does.
struc Picker
    .lookup:    resq 1              ; the lookup of the record and the DLC's names, while it runs
    .record:    resq 1
    .names:     resb Names_size     ; the names of DLC, as far as they are known
    .sizes:     resq 1              ; list of Sized, in ID order
    .nsizes:    resq 1
    .tags:      resb TagMap_size
    .offer:     resb Offer_size
    .choices:   resb Choices_size
    .search:    resb Buf_size       ; pointers to Search
    .list_open: resd 1              ; the depots window is open,
    .list_all:  resd 1              ;   and shows every depot rather than only the chosen ones
endstruc

; A check or a download, as its thread is given it and hands it back.
struc Job
    .kind:      resq 1              ; JOB_*
    .package:   resq 1              ; counted
    .output:    resq 1              ; malloc'd
    .previous:  resq 1              ; an OnDisk, counted, or 0
    .progress:  resq 1              ; counted
    .on_disk:   resq 1              ; what it found, or 0
    .err:       resq 1
    .summary:   resb Summary_size
endstruc

JOB_CHECK       equ 0
JOB_DOWNLOAD    equ 1
JOB_IDLE        equ 2               ; for tests: a download that fetches nothing until it is paused

; A check for a newer version, or its install, as its thread hands it back.
struc UpdateJob
    .err:       resq 1
    .newer:     resq 1
    .release:   resb Release_size
    .exe:       resb Buf_size
endstruc

; Checking for a newer version, and installing it.
UPDATE_IDLE         equ 0           ; not checked yet, or nothing newer, or the check failed
UPDATE_CHECKING     equ 1
UPDATE_AVAILABLE    equ 2
UPDATE_INSTALLING   equ 3
UPDATE_RESTARTING   equ 4           ; the new version is installed and started; this window is closing
UPDATE_FAILED       equ 5

; What a file dialog is open for.
PICK_NONE       equ 0
PICK_PACKAGE    equ 1
PICK_OUTPUT     equ 2
PICK_LOG        equ 3               ; where to save the log

; What the main button does before a download, which its label says.
NEXT_CHECKING   equ 0
NEXT_DOWNLOAD   equ 1
NEXT_PATCH      equ 2               ; the folder holds another version, which this one replaces
NEXT_RESUME     equ 3
NEXT_DONE       equ 4               ; everything is there already: downloading again only checks it

; How a kind of tag is drawn.
LOOK_TILES      equ 0               ; a tile for each value, to click
LOOK_LIST       equ 1               ; a boxed list of rows

; A kind of tag and how it is drawn, as gui_arranged lists them.
struc Kind
    .sel:       resb Selector_size
    .look:      resq 1
endstruc

; The drawings on the buttons that have no words.
ICON_LOG        equ 0
ICON_MINIMIZE   equ 1
ICON_MAXIMIZE   equ 2
ICON_RESTORE    equ 3
ICON_CLOSE      equ 4

struc App
    .package:   resb Buf_size       ; as typed
    .output:    resb Buf_size
    .skip:      resb Buf_size       ; depots not to download: u32, ascending
    ; The package last read for display, and what reading it gave.
    .has_info:  resd 1
    .info_has_stamp: resd 1
    .info_path: resq 1              ; its path as typed, malloc'd
    .info_size: resq 1              ; its size and modification time when it was read
    .info_mtime: resq 2
    .info_package: resq 1           ; counted; 0 if it could not be read, and then
    .info_error: resq 1             ;   why, malloc'd
    .reads:     resq 1              ; the Choice.read of the info
    .reread:    resd 1              ; read the package again though its path is unchanged
    .restat:    resd 1              ; read it again if its size or modification time changed
    .focused:   resd 1              ; whether the window was in front at the last frame
    .picking:   resd 1              ; PICK_*: the file dialog that is open
    .picker:    resb Picker_size
    .mirror:    resq 1              ; where Steam's records of apps come from; 0 for nowhere
    .shown:     resb Choice_size    ; the choice whose state the readout shows
    .has_on_disk: resq 1
    .on_disk_choice: resb Choice_size ; what is on disk for a choice, from the last check or
    .on_disk:   resq 1              ;   download of it
    .progress:  resq 1
    .meter:     resb Meter_size
    .task:      resq 1              ; a check or a download running on its own thread
    .task_download: resq 1
    .task_choice: resb Choice_size
    .update:    resq 1              ; UPDATE_*
    .update_task: resq 1
    .release:   resb Release_size   ; the newer release, while it is offered or being installed
    .update_message: resq 1         ; what went wrong with the update, malloc'd, and the release
    .update_page: resq 1            ;   page if it has to be downloaded by hand, malloc'd or 0
    .log_open:  resd 1
    .pad:       resd 1
    .mark:      resq 1              ; the raccoon's head, once it has been loaded
    .error:     resq 1              ; what last went wrong with a check, a download or saving
                                    ;   the log, in a few words; malloc'd or 0
    .log_text:  resb Buf_size       ; the log, while its window is open
    .log_rows:  resb Buf_size       ; where each of its lines begins
endstruc

; What a frame works out first and its parts then go by.
struc FrameState
    .downloading: resd 1
    .checking:  resd 1
    .updating:  resd 1
    .next:      resd 1
    .press:     resq 1              ; what to press, for a package with nothing to choose; or 0
    .done:      resq 1
    .total:     resq 1
    .top:       resq 1              ; a double: where the readout at the foot begins
endstruc

%ifndef GUI_PART_APP
extern app                          ; the App
extern fst                          ; the FrameState
extern gui_frame                    ; () the window's frame procedure
extern gui_parsed                   ; () -> the package read, not counted, or 0
extern gui_start                    ; () the main button was pressed
extern gui_pick                     ; (PICK_*) open a file dialog, unless one is open
extern gui_install_update           ; () install the release on offer
extern gui_take_skip                ; () the depots the picker's choices leave out become the skip list
extern gui_skip_has                 ; (depot) -> 1 if the depot is left out
extern gui_skip_toggle              ; (depot) leave it out, or take it in again
extern gui_blue_at                  ; (xmm0: across) -> eax: the banner's colour there
extern gui_what_to_press            ; (NEXT_*, folder chosen, downloading) -> the words, or 0
extern gui_next_of                  ; (checking, update, done, total) -> NEXT_*
extern gui_next_label               ; (NEXT_*) -> the main button's label
extern gui_trimmed                  ; (text) -> rax: where it starts past white space, rdx: its length
extern banner_stops                 ; the banner's GradientStops, four of them
%endif
%ifndef GUI_PART_VIEW
extern gui_banner                   ; ()
extern gui_readout                  ; () draws the foot of the window, and sets fst.top
extern gui_central                  ; () what is between the banner and the readout
extern gui_show_log                 ; ()
extern gui_show_depots              ; ()
extern gui_resize_edges             ; ()
extern gui_edge_at                  ; (&room; xmm0: x, xmm1: y) -> UI_EDGE_*, or -1
extern gui_centered                 ; (text, font, colour, &pos; xmm0: size) pos: x, y, width
%endif
%ifndef GUI_PART_PACKAGE
extern gui_show_package             ; (&area: x, y, w, bottom as doubles, editable, press or 0)
extern gui_arranged                 ; (&offer, kinds buf) append a Kind for each kind of tag shown
extern gui_picker_search            ; (&selector) -> the Search for that kind, made if there is none
%endif

%endif
