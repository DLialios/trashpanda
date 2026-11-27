; model.inc - what the window offers to choose, and how the choice picks
; depots: the layouts and procedures of glimpse.asm, select.asm and
; appinfo.asm. Include defs.inc first.
;
; Memory, in short:
;
; - The text of a tag - an architecture, a language code, a kind this
;   program does not know, a value of one - is interned: there is one copy
;   of each, made by `intern`, which lives until the program ends. So Tags,
;   Offer, Choices, Selector and Value hold plain pointers to such text and
;   never free it, and copying one of them copies only the pointers. Text
;   you put into one of them yourself (a Selector's name, a hand-made Offer)
;   has to be interned too, or at least outlive everything made from it.
;   Text is compared by content, never by address.
; - Lists are a pointer to malloc'd items followed by a count, 16 bytes; the
;   pointer is 0 when the count is. Whoever owns the structure frees them
;   with the structure's *_free, which leaves it empty and usable again.
; - A structure passed as `&x` for a result is storage of the caller's, and
;   is overwritten: it need not be cleared first, and must not hold
;   anything that still needs freeing.
; - Record and Lookup are made on the heap and handed over as pointers.
;
; Nothing here locks, but `intern` and Lookup; a Record, TagMap, Offer or
; Choices belongs to one thread at a time.

%ifndef MODEL_INC
%define MODEL_INC

; ---------------------------------------------------------------------------
; glimpse.asm - the systems a depot is for, guessed from its files' names

; In the order the window offers them.
PLATFORM_WINDOWS    equ 0
PLATFORM_MAC        equ 1
PLATFORM_LINUX      equ 2
PLATFORM_NONE       equ -1          ; "no system", where one is optional

; A set of systems is a bit mask: bit PLATFORM_x is set for system x.

%ifndef MODULE_GLIMPSE
extern platform_name                ; (platform) -> "Windows", "macOS" or "Linux"; static text
extern platform_from_steam          ; (text, length) -> the system an app's record calls that in a
                                    ;   depot's oslist ("windows", "macos", "linux"), or PLATFORM_NONE
extern platform_here                ; () -> the system this program runs on: PLATFORM_LINUX
extern glimpse_mark                 ; (name) -> eax: PLATFORM_NONE if the file's name shows nothing, else
                                    ;   the system it is a program or library for, plus 256 if a library
extern glimpse_systems              ; (depot) -> eax: the set of systems a Depot has programs or
                                    ;   libraries for; 0 if it is only data
%endif

; ---------------------------------------------------------------------------
; select.asm - which depots to download, by Steam's own rule

; A kind of tag this program does not know, or the value chosen for one.
struc Pair
    .kind:      resq 1              ; interned
    .value:     resq 1              ; interned
endstruc

; The tags on a depot. Each one left out means "for everyone". All zero is
; a depot with no tags.
struc Tags
    .systems:   resd 1              ; the set of systems it is for (oslist); it fits any one of them
    .nsys:      resd 1              ; how many, and
    .sys:       resb 4              ;   which, in the order the record lists them (PLATFORM_x bytes)
    .low_violence: resd 1           ; 1: only for installs that want low violence
    .arch:      resq 1              ; osarch: "32" or "64"; 0 if none
    .language:  resq 1              ; a Steam language code, such as "german"; 0 if none
    .has_dlc:   resd 1              ; 1 if it belongs to
    .dlc:       resd 1              ;   this DLC app (dlcappid or optionaldlc)
    .other:     resq 1              ; list of Pair in byte order of kind: tags of kinds this
    .nother:    resq 1              ;   program does not know, as Steam wrote them
endstruc                            ; 56 bytes

; The tags of each depot: a list of Tagged in order of depot ID.
struc Tagged
    .id:        resq 1
    .tags:      resb Tags_size
endstruc                            ; 64 bytes

struc TagMap
    .items:     resq 1
    .count:     resq 1
endstruc

; The names of DLC, as far as they are known: a list of Named in ID order.
struc Named
    .id:        resq 1
    .name:      resq 1              ; malloc'd, the list's own
endstruc

struc Names
    .items:     resq 1
    .count:     resq 1
endstruc

; The size of a depot. A list of these in ID order says how big each is.
struc Sized
    .id:        resq 1
    .size:      resq 1
endstruc

; A kind of tag that can be chosen. 16 bytes, compared with selector_equal.
struc Selector
    .kind:      resq 1              ; SEL_x
    .name:      resq 1              ; for SEL_OTHER, Steam's name for the kind; else 0
endstruc

SEL_SYSTEM          equ 0
SEL_ARCH            equ 1
SEL_LANGUAGE        equ 2
SEL_LOW_VIOLENCE    equ 3
SEL_OTHER           equ 4           ; a kind this program does not know
SEL_DLC             equ 5

; The values of one unknown kind that the depots' tags take.
struc OfferKind
    .kind:      resq 1
    .values:    resq 1              ; list of text, in byte order
    .nvalues:   resq 1
endstruc

; The values the depots' tags take, each kind in the order it is offered.
struc Offer
    .systems:   resd 1              ; a set; offered as Windows, macOS, Linux
    .low_violence: resd 1           ; 1 if a depot is only for low violence
    .archs:     resq 1              ; list of text, in byte order
    .narchs:    resq 1
    .languages: resq 1              ; list of text, in the order of the first depot with each
    .nlanguages: resq 1
    .other:     resq 1              ; list of OfferKind, in byte order of kind
    .nother:    resq 1
    .dlc:       resq 1              ; list of u32 (4 bytes each), ascending
    .ndlc:      resq 1
endstruc                            ; 72 bytes

; What is chosen for each kind of tag. All zero is nothing chosen at all.
struc Choices
    .has_system: resd 1             ; 1 if a system is chosen:
    .system:    resd 1              ;   this one
    .arch:      resq 1              ; or 0
    .language:  resq 1              ; 0 for no extra language: only the depots without one
    .low_violence: resq 1           ; 0 or 1
    .other:     resq 1              ; list of Pair in byte order of kind: the value chosen for each
    .nother:    resq 1              ;   unknown kind; a kind left out has none chosen, which leaves
                                    ;   out the depots tagged with it
    .without:   resq 1              ; list of u32, ascending: the DLC left out
    .nwithout:  resq 1
endstruc                            ; 64 bytes

; One value of a kind of tag, as offer_values lists them.
struc Value
    .name:      resq 1              ; what to call it: static or interned text
    .none:      resd 1              ; 1 if it is "No extra" or "None": no value of the kind at all
    .chosen:    resd 1              ; 1 if it is the value chosen now
    .choices:   resb Choices_size   ; the choices with this value chosen; the Value's own
endstruc                            ; 80 bytes

%ifndef MODULE_SELECT
extern intern                       ; (text) -> the one lasting copy of a C string
extern intern_n                     ; (text, length) -> the same, of bytes

; Tags
extern tags_add_system              ; (&tags, platform) add a system, unless it is there
extern tags_set_other               ; (&tags, kind, value) set an unknown kind's value; interns both
extern tags_clone                   ; (&from, &to)
extern tags_equal                   ; (&a, &b) -> 1 if they say the same
extern tags_free                    ; (&tags)
extern tags_words                   ; (&tags, &names or 0, words buf) append the tags in the words the
                                    ;   selectors use, each a malloc'd C string: the systems, "64-bit",
                                    ;   the language's name, "Low violence", "kind: value", then the
                                    ;   DLC's name as dlc_name gives it. Free them with words_free.
extern words_free                   ; (words buf) free the strings and the Buf's memory

; TagMap
extern select_tags                  ; (depots, count, record or 0, &tagmap) the tags of each depot:
                                    ;   depots is an array of pointers to Depot, as Package.depots is.
                                    ;   With a Record, its tags for the depot (none if it does not
                                    ;   list it); without, just the systems glimpse_systems finds.
extern tagmap_put                   ; (&tagmap, id, &tags) set a depot's tags. The map takes the tags
                                    ;   over: do not free or use them afterwards.
extern tagmap_get                   ; (&tagmap, id) -> its Tags, or 0
extern tagmap_clone                 ; (&from, &to)
extern tagmap_free                  ; (&tagmap)

; Names
extern names_put                    ; (&names, id, text) remember a DLC's name; copies the text
extern names_get                    ; (&names, id) -> its name, or 0
extern names_free                   ; (&names)
extern dlc_name                     ; (&names or 0, id, buf) append the DLC's name, or "DLC <id>"

; Selector
extern selector_label               ; (&selector) -> "System", "Architecture", "Language",
                                    ;   "Low violence", "DLC", or an unknown kind's own name
extern selector_equal               ; (&a, &b) -> 1 if they are the same kind

; Offer
extern offer_of                     ; (&tagmap, &offer) what the tags offer to choose
extern offer_free                   ; (&offer)
extern offer_selectors              ; (&offer, buf) append the Selectors there is a choice in, in the
                                    ;   order they are shown: System, Architecture, Language, Low
                                    ;   violence and the unknown kinds, each only if offer_count is
                                    ;   above 1, then DLC if there is any
extern offer_count                  ; (&offer, &selector) -> how many values a kind offers, counting
                                    ;   "No extra" or "None" where it has one; for DLC, how many DLC
extern offer_values                 ; (&offer, &selector, &choices, buf) append a Value for each value
                                    ;   the kind can be set to, in the order they are offered ("No
                                    ;   extra" and "None" first; "Off" before "On"); none for DLC.
                                    ;   Free them with values_free.
extern values_free                  ; (buf) free the Values' choices and the Buf's memory
extern offer_start                  ; (&offer, here, &choices) what is chosen at first: the system
                                    ;   `here` (PLATFORM_x or PLATFORM_NONE) if it is offered, else the
                                    ;   first; 64-bit, else the first architecture; English if there
                                    ;   is one, else no extra language; no low violence; every DLC;
                                    ;   for an unknown kind with several values the first, with one
                                    ;   value none

; Choices
extern choices_clone                ; (&from, &to)
extern choices_equal                ; (&a, &b) -> 1 if they choose the same
extern choices_free                 ; (&choices)
extern choices_set_other            ; (&choices, kind, value) choose a value of an unknown kind;
                                    ;   interns both
extern choices_remove_other         ; (&choices, kind) choose none of an unknown kind
extern choices_get_other            ; (&choices, kind) -> the value chosen, or 0
extern choices_without_insert       ; (&choices, dlc) leave a DLC out
extern choices_without_remove       ; (&choices, dlc) take a DLC in again
extern choices_without_has          ; (&choices, dlc) -> 1 if it is left out

; Steam's rule
extern select_fits                  ; (&tags, &choices) -> 1 if a depot's tags fit, its DLC aside
extern select_chosen                ; (&tags, &choices) -> 1 if the depot is chosen: every tag fits
extern select_skip                  ; (&tagmap, &choices, ids buf) append the IDs of the depots the
                                    ;   choices leave out, 4 bytes each, ascending
extern select_dlc_size              ; (&tagmap, sizes, nsizes, &choices, dlc) -> what ticking the DLC
                                    ;   adds under the other choices; sizes is a list of Sized
extern select_value_size            ; (&tagmap, sizes, nsizes, &choices, &selector) -> what choosing
                                    ;   a value of the kind, as `choices` has it, adds under the
                                    ;   other choices: the depots chosen that would not be with no
                                    ;   value of that kind chosen at all
extern arch_name                    ; (arch) -> "<arch>-bit", interned
extern language_name                ; (code) -> the language's name from Steam's own list, or the
                                    ;   code itself if it is not in it
%endif

; ---------------------------------------------------------------------------
; appinfo.asm - Steam's record of an app, from the mirror or the package

; `<MIRROR>/<appid>` answers {"status": "success", "data": {"<appid>": {...}}}.
%define MIRROR "https://api.steamcmd.net/v1/info"

; The most DLC whose names are looked up for one package, one request each.
LOOKUP_NAMES    equ 64

; An app's record: its name, and the tags of each depot it lists.
struc Record
    .name:      resq 1              ; malloc'd, or 0
    .depots:    resb TagMap_size
endstruc

; What a lookup found, as lookup_found hands it over.
struc Found
    .kind:      resq 1              ; FOUND_RECORD or FOUND_NAME
    .record:    resq 1              ; FOUND_RECORD: the app's Record, yours to record_free; 0 if it
                                    ;   could not be had
    .dlc:       resq 1              ; FOUND_NAME: the DLC, and
    .name:      resq 1              ;   its name, yours to free()
endstruc

FOUND_RECORD    equ 0
FOUND_NAME      equ 1

%ifndef MODULE_APPINFO
extern appinfo_parse                ; (json, length, app, &record) -> Err. Reads the mirror's answer
                                    ;   for the app into a new Record, stored at `record`.
extern record_free                  ; (record); null is fine
extern record_clone                 ; (record) -> a new Record saying the same
extern record_dlc                   ; (record, depot ids: u32 array, count, ids buf) append the DLC
                                    ;   those depots belong to, 4 bytes each, ascending, each once
extern appinfo_bundled              ; (package, &record, &names) -> 1 if the package carries its app's
                                    ;   record: then `record` is a new Record and `names` (your
                                    ;   storage, overwritten) the names of its DLC that the package
                                    ;   carries too. 0 if it does not, and then neither is touched.
extern mirror_new                   ; (base url) -> a Mirror, with an Http of its own
extern mirror_record                ; (mirror, app, &record) -> Err. Asks the mirror for the app.
extern mirror_free                  ; (mirror)
extern lookup_start                 ; (base url, app, depot ids: u32 array, count) -> a Lookup: a
                                    ;   thread that asks the mirror at `base` for the app's record,
                                    ;   then for the names of the DLC those depots belong to, at most
                                    ;   LOOKUP_NAMES of them, one at a time. The ids are copied.
extern lookup_found                 ; (lookup, &found) -> 1 if something has been found since the last
                                    ;   call: then `found` is it, and its record or name is yours.
                                    ;   Call until it returns 0. The record comes first, once.
extern lookup_is_done               ; (lookup) -> 1 once the lookup has ended and lookup_found has
                                    ;   handed over everything it found
extern lookup_drop                  ; (lookup) let go of it. Never waits: the thread stops after the
                                    ;   request in flight, nothing that request finds reaches anyone,
                                    ;   and the Lookup is freed once the thread is gone.
%endif

%endif
