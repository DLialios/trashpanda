#!/usr/bin/env bash

set -euo pipefail
cd "$(dirname "$0")"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for size in 16 20 24; do
    rsvg-convert -w $size -h $size icon-small.svg -o "$tmp/$size.png"
done
for size in 32 40 48 64 256; do
    rsvg-convert -w $size -h $size icon.svg -o "$tmp/$size.png"
done

magick "$tmp"/{16,20,24,32,40,48,64}.png "$tmp/small.ico"
cp "$tmp/256.png" icon.png
rsvg-convert -w 108 -h 90 mark.svg -o mark.png

python3 -I - "$tmp/small.ico" icon.png icon.ico <<'EOF'
import struct, sys

ico, png = (open(path, "rb").read() for path in sys.argv[1:3])
count = struct.unpack_from("<H", ico, 4)[0]
images = []
for i in range(count):
    *head, size, offset = struct.unpack_from("<BBBBHHII", ico, 6 + 16 * i)
    images.append((head, ico[offset:offset + size]))
images.append(([0, 0, 0, 0, 1, 32], png))  # 0 means 256

directory, data = struct.pack("<HHH", 0, 1, len(images)), b""
offset = 6 + 16 * len(images)
for head, image in images:
    directory += struct.pack("<BBBBHHII", *head, len(image), offset + len(data))
    data += image
open(sys.argv[3], "wb").write(directory + data)
EOF
