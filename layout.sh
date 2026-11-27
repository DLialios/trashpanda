#!/bin/sh
set -eu
export LC_ALL=C

fail() { echo "layout: $*" >&2; bad=1; }
le() { echo "$1" | sed 's/\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)/\8\7\6\5\4\3\2\1/'; }
le4() { echo "$1" | sed 's/\(..\)\(..\)\(..\)\(..\)/\4\3\2\1/'; }
files() { ls src/shared/$2/*.hex src/$1/$2/*.hex 2>/dev/null | awk -F/ '{ print $NF, $0 }' | sort | cut -d' ' -f2; }
segments() { ls -d src/shared/*/ src/$1/*/ | awk -F/ '{ print $(NF - 1) }' | sort -u; }

spans() {
    for seg in $(segments $1); do
        at=$((0x${seg%%.*}))
        case $seg in *.assets) at=$((at + $(cat $assets | wc -c))) ;; esac
        for file in $(files $1 $seg); do
            name=$(basename "$file")
            [ $((0x${name%%.*})) -eq $at ] || fail "$file starts at $(printf %x $at)"
            digits=$(tr -d ' \n' < "$file")
            case $digits in *[!0-9a-f]*) fail "$file holds something other than hex" ;; esac
            [ $((${#digits} % 2)) -eq 0 ] || fail "$file ends in half a byte"
            at=$((at + ${#digits} / 2))
        done
        size=$((at - 0x${seg%%.*}))
        [ $((size % 4096)) -eq 0 ] || fail "$seg of $1 holds $(printf %x $size) bytes, which is not whole pages"
        echo "$seg $size"
    done
}

slots() {
    for file in $(files $1 410000.text); do basename "$file"; done | awk -F. 'NF == 4 && $2 != "imp" { print "f", $1, $3, $2 }' > "$tmp"
    cat $(files $1 500000.rodata | grep '\.vectors\.hex$') | awk -v bad=0 -v platform=$1 '
        FILENAME == "-" { vector[FNR - 1] = $1; next }
        $1 == "f" { at[$4 "." $3] = $2; next }
        $2 == "v" || $2 == "l" {
            slot = (strtonum("0x" $1) - 0x500000) / 8
            want = at[$4 "." $3]
            seen[$4 "." $3] = 1
            if (want == "") { print "layout: " platform " has no file for " $3 " of " $4; bad = 1; next }
            got = vector[slot]
            addr = substr(got, 5, 2) substr(got, 3, 2) substr(got, 1, 2)
            if (addr != want || substr(got, 7) != "0000000000") {
                print "layout: on " platform " slot " $1 " of " $3 " holds " got ", but the function is at " want
                bad = 1
            }
        }
        END {
            for (name in at) if (!(name in seen)) { print "layout: " name " of " platform " has no slot in the symbols"; bad = 1 }
            exit bad
        }
    ' - "$tmp" src/shared/symbols src/$1/symbols >&2 || bad=1
}

bad=0
tmp="${TMPDIR:-/tmp}/layout.$$"
assets=$(sed -n '/^ASSETS/,/[^\\]$/p' Makefile | tr -d '\\' | sed 's/^ASSETS *:=//')

loads=$(awk '$1 == "01000000"' src/linux/400000.head/400040.phdr.hex)
offset=0
segment=0
spans linux > "$tmp.spans"
while read -r seg size; do
    segment=$((segment + 1))
    set -- $(echo "$loads" | sed -n "${segment}p")
    [ $((0x$(le "$3"))) -eq $offset ] || fail "$seg is at offset $(printf %x $offset), not what its program header says"
    [ $((0x$(le "$4"))) -eq $((0x${seg%%.*})) ] || fail "the program header of $seg has another address"
    [ $((0x$(le "$6"))) -eq $size ] || fail "$seg holds $(printf %x $size) bytes, not what its program header says"
    offset=$((offset + size))
done < "$tmp.spans"
set -- $(echo "$loads" | sed -n "$((segment + 1))p")
[ $((0x$(le "$3"))) -eq $offset ] || fail "the assets are at offset $(printf %x $offset), not what their program header says"
[ $((0x$(le "$6"))) -eq $(cat $assets | wc -c) ] || fail "the assets are not the size their program header says"
slots linux

if [ -d src/windows ]; then
    head=src/windows/400000.head/400000.pe.hex
    offset=0
    section=0
    spans windows > "$tmp.spans"
    while read -r seg size; do
        if [ $section -gt 0 ]; then
            set -- $(sed -n "$((23 + section))p" $head)
            [ $((0x$(le4 "$3") + 0x400000)) -eq $((0x${seg%%.*})) ] || fail "the section header of $seg has another address"
            [ $((0x$(le4 "$4"))) -eq $size ] || fail "$seg holds $(printf %x $size) bytes, not what its section header says"
            [ $((0x$(le4 "$5"))) -eq $offset ] || fail "$seg is at offset $(printf %x $offset), not what its section header says"
        fi
        section=$((section + 1))
        offset=$((offset + size))
    done < "$tmp.spans"
    set -- $(sed -n 3p $head)
    [ $((0x$(echo "$2" | sed 's/\(..\)\(..\)/\2\1/'))) -eq $((section - 1)) ] || fail "the PE header counts another number of sections"
    slots windows
    ls src/windows/410000.text | awk -F. '$2 == "imp" && $3 != "missing" { print $3, $1 }' > "$tmp"
    awk -v bad=0 '
        FILENAME ~ /dynstr/ { name = ""; for (i = 1; i < length($0); i += 2) { c = strtonum("0x" substr($0, i, 2)); if (!c) break; name = name sprintf("%c", c) } slot[name] = FNR - 1; next }
        FILENAME ~ /imports/ { held[FNR - 1] = substr($1, 5, 2) substr($1, 3, 2) substr($1, 1, 2); next }
        { if (!($1 in slot)) { print "layout: " $1 " is no import of the shared code"; bad = 1 } else if (held[slot[$1]] != $2) { print "layout: the import slot of " $1 " holds " held[slot[$1]] ", but its stand-in is at " $2; bad = 1 } }
        END { exit bad }
    ' src/linux/400000.head/404000.dynstr.hex src/windows/600000.data/601000.imports.hex "$tmp" >&2 || bad=1
fi

rm -f "$tmp" "$tmp.spans"
[ $bad -eq 0 ] && echo "layout: ok"
exit $bad
