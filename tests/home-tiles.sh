#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# CI does not have firmware. Exercise the exact awk invocation with the host
# or BusyBox shell, including both forms of the editor label.
if [ "$#" -eq 0 ]; then
    node tests/home-layout.cjs
    program=$(cat ui/HomeTiles.awk)
    for copies in 1 2; do
        label='TranslationsModel.getDefineLocalize(label)'
        {
            echo "$label"
            if [ "$copies" = 2 ]; then echo "$label"; fi
        } > "$tmp/labels"
        TILE_FILE=QMenuItemAllowEmptyComp.qml \
            awk "$program" "$tmp/labels" > "$tmp/result"
        [ "$(grep -c 'localIcon' "$tmp/result")" -eq "$copies" ]
    done
    exit 0
fi
stock=$1
main=HomeScreen/QHMI_HomeScreenMain_Advanced.qml
editor=component/QCustomizedMenuListAllowEmpty.qml
mkdir "$tmp/in" "$tmp/out"
cp -R "$stock/HomeScreen" "$stock/component" "$tmp/in/"
owner=ioniqapp
cc -O2 backend/ioniq-qmlpatch.c -o "$tmp/patch"
mkdir "$tmp/raw"
"$tmp/patch" "$stock" "$tmp/raw"
cp "$tmp/raw/${main##*/}" "$tmp/in/$main"
sh ui/HomeTiles.sh prepare "$tmp/in" "$tmp/out"
for path in "$main" "$editor"; do
    [ "$(grep -cF 'function prepareTiles()' "$tmp/out/$path")" = 1 ]
    [ "$(grep -cF 'HomeControl.rows(' "$tmp/out/$path")" = 1 ]
done
# Reject a firmware variant missing the expected editor save path.
sed 's/saveAllMenuDB/unknownSave/g' "$stock/$editor" > "$tmp/in/$editor"
if sh ui/HomeTiles.sh prepare "$tmp/in" "$tmp/reject" 2>"$tmp/log"; then
    echo "Unexpectedly accepted an unsupported editor" >&2
    exit 1
fi
grep -q 'saveAllMenuDB' "$tmp/log"
echo "Home tile integration passed for $owner"
