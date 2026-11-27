%ifndef MODEL_INC
%define MODEL_INC

PLATFORM_WINDOWS    equ 0
PLATFORM_MAC        equ 1
PLATFORM_LINUX      equ 2
PLATFORM_NONE       equ -1

GLIMPSE_LIBRARY_BIT equ 8
GLIMPSE_LIBRARY     equ 1 << GLIMPSE_LIBRARY_BIT

%ifndef MODULE_GLIMPSE
extern platform_name
extern platform_from_steam
extern platform_here
extern glimpse_mark
extern glimpse_systems
%endif

struc Pair
    .kind:      resq 1
    .value:     resq 1
endstruc

struc Tags
    .systems:   resd 1
    .nsys:      resd 1
    .sys:       resb 4
    .low_violence: resd 1
    .arch:      resq 1
    .language:  resq 1
    .has_dlc:   resd 1
    .dlc:       resd 1
    .other:     resq 1
    .nother:    resq 1
endstruc

struc Tagged
    .id:        resq 1
    .tags:      resb Tags_size
endstruc

struc TagMap
    .items:     resq 1
    .count:     resq 1
endstruc

struc Named
    .id:        resq 1
    .name:      resq 1
endstruc

struc Names
    .items:     resq 1
    .count:     resq 1
endstruc

struc Sized
    .id:        resq 1
    .size:      resq 1
endstruc

struc Selector
    .kind:      resq 1
    .name:      resq 1
endstruc

SEL_SYSTEM          equ 0
SEL_ARCH            equ 1
SEL_LANGUAGE        equ 2
SEL_LOW_VIOLENCE    equ 3
SEL_OTHER           equ 4
SEL_DLC             equ 5

struc OfferKind
    .kind:      resq 1
    .values:    resq 1
    .nvalues:   resq 1
endstruc

struc Offer
    .systems:   resd 1
    .low_violence: resd 1
    .archs:     resq 1
    .narchs:    resq 1
    .languages: resq 1
    .nlanguages: resq 1
    .other:     resq 1
    .nother:    resq 1
    .dlc:       resq 1
    .ndlc:      resq 1
endstruc

struc Choices
    .has_system: resd 1
    .system:    resd 1
    .arch:      resq 1
    .language:  resq 1
    .low_violence: resq 1
    .other:     resq 1
    .nother:    resq 1
    .without:   resq 1
    .nwithout:  resq 1
endstruc

struc Value
    .name:      resq 1
    .none:      resd 1
    .chosen:    resd 1
    .choices:   resb Choices_size
endstruc

%ifndef MODULE_SELECT
extern intern
extern intern_n

extern tags_add_system
extern tags_set_other
extern tags_clone
extern tags_equal
extern tags_free
extern tags_words
extern words_free

extern select_tags
extern tagmap_put
extern tagmap_get
extern tagmap_clone
extern tagmap_free

extern names_put
extern names_get
extern names_free
extern dlc_name

extern selector_label
extern selector_equal

extern offer_of
extern offer_free
extern offer_selectors
extern offer_count
extern offer_values
extern values_free
extern offer_start

extern choices_clone
extern choices_equal
extern choices_free
extern choices_set_other
extern choices_remove_other
extern choices_get_other
extern choices_without_insert
extern choices_without_remove
extern choices_without_has

extern select_fits
extern select_chosen
extern select_skip
extern select_dlc_size
extern select_value_size
extern arch_name
extern language_name
%endif

%define MIRROR "https://api.steamcmd.net/v1/info"

LOOKUP_NAMES    equ 64

struc Record
    .name:      resq 1
    .depots:    resb TagMap_size
endstruc

struc Found
    .kind:      resq 1
    .record:    resq 1
    .dlc:       resq 1
    .name:      resq 1
endstruc

FOUND_RECORD    equ 0
FOUND_NAME      equ 1

%ifndef MODULE_APPINFO
extern appinfo_parse
extern record_free
extern record_clone
extern record_dlc
extern appinfo_bundled
extern mirror_new
extern mirror_record
extern mirror_free
extern lookup_start
extern lookup_found
extern lookup_is_done
extern lookup_drop
%endif

%endif
