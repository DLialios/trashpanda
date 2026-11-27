#!/usr/bin/env bash

set -euo pipefail
cd "$(dirname "$0")"

repo=DLialios/trashpanda
key=${MINISIGN_KEY:-$HOME/.minisign/trashpanda.key}
windows=x86_64-pc-windows-gnu
glibc=2.31
image=rust:$(rustc --version | cut -d' ' -f2)-bullseye
linux=target/glibc-$glibc

die() {
    echo "release.sh: $*" >&2
    exit 1
}

for tool in cargo docker gh jq minisign objdump x86_64-w64-mingw32-gcc; do
    command -v "$tool" >/dev/null || die "$tool is not installed"
done
[[ -f $key ]] || die "no signing key at $key (set MINISIGN_KEY)"

version=$(cargo metadata --no-deps --format-version 1 | jq -r '.packages[0].version')
tag=v$version
commit=$(git rev-parse HEAD)

[[ -z $(git status --porcelain) ]] || die "commit or stash your changes first"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "tag $tag already exists; raise the version"
git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null && die "tag $tag already exists on GitHub"
gh release view "$tag" -R "$repo" >/dev/null 2>&1 && die "release $tag already exists, perhaps as a draft"
git fetch -q origin
[[ -n $(git branch -r --contains "$commit") ]] || die "push $commit to GitHub first"

cargo test --locked --quiet
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/src" -w /src \
    -e CARGO_HOME="/src/$linux/cargo" -e CARGO_TARGET_DIR="/src/$linux" \
    "$image" cargo build --locked --release
cargo build --locked --release --target "$windows"

needs=$(objdump -T "$linux/release/trashpanda" | grep -o 'GLIBC_[0-9.]*' | cut -d_ -f2 | sort -uV | tail -n 1)
[[ -n $needs ]] || die "found no glibc symbols in $linux/release/trashpanda"
[[ $(printf '%s\n' "$glibc" "$needs" | sort -V | tail -n 1) == "$glibc" ]] ||
    die "the Linux build needs glibc $needs, newer than $glibc"

out=target/release-$tag
rm -rf "$out"
mkdir -p "$out"
cp "$linux/release/trashpanda" "$out/trashpanda-linux-x86_64"
cp "target/$windows/release/trashpanda.exe" "$out/trashpanda-windows-x86_64.exe"

sign() {
    minisign -S -s "$key" -m "$out/$1" -t "trashpanda $version $2"
    minisign -V -q -p minisign.pub -m "$out/$1" || die "$key does not match minisign.pub"
}
sign trashpanda-linux-x86_64 linux-x86_64
sign trashpanda-windows-x86_64.exe windows-x86_64

jq -n --arg version "$version" '{version: $version, assets: {
    "linux-x86_64": "trashpanda-linux-x86_64",
    "windows-x86_64": "trashpanda-windows-x86_64.exe"}}' >"$out/latest.json"

gh release create "$tag" -R "$repo" --draft --target "$commit" --title "trashpanda $version" \
    --generate-notes "$out"/*
gh release edit "$tag" -R "$repo" --draft=false --latest
git fetch -q --tags origin
echo "Published https://github.com/$repo/releases/tag/$tag"
