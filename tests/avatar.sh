#!/bin/sh
# ioniq-avatar.sh with a fake car: folders, mount table and mount/umount are stand-ins (a mount swaps the
# file and keeps the one below), the converter is the real one when a C compiler is there.
set -eu
cd "$(dirname "$0")/.."
command -v cc >/dev/null 2>&1 || { echo "avatar checks skipped (no C compiler)"; exit 0; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; [ ! -f "$T/base/logs/avatar.log" ] || cat "$T/base/logs/avatar.log" >&2; exit 1; }

mkdir -p "$T/bin" "$T/base/bin" "$T/usb/my photos"
cc -O1 backend/ioniq-avatar.c -o "$T/base/bin/ioniq-avatar" -lm
"$T/base/bin/ioniq-avatar" --selftest >/dev/null
stock() { mkdir -p "$(dirname "$T/share/$1")"; printf '%s\n' "$2" > "$T/share/$1"; }
clock='Item { property string pfImage; QThemeImage { id: imgShow; themeSource: local ? m.pic : pfImage } OpacityMask { } }'
for d in qml_eco3.0 new_qml; do stock "AppStandbyClock/$d/components/QHMI_ProfileImage.qml" "$clock"; done
for d in qml_eco3.0 qml_new2.0; do
    stock "Statusbar/$d/main.qml" 'Item { QThemeImage { id: bug; themeSource: AppStatusbarModel.profileImageSource } }'
    stock "AppSetup/$d/profile/Q_DriverImage.qml" 'Item { property alias img: bug.themeSource; Q_ThemeImage { id: bug; themeSource: "" } }'
    stock "AppSetup/$d/Screen_AppSetting_Profile.qml" 'Item { Q_ThemeImage { id: bug; themeSource: getImageProfile() } }'
    stock "AppSetup/$d/profile/Q_AppSetting_Profile_Lv2.qml" 'Item { Q_ThemeImage { id: bug; themeSource: getImageProfile() } }'
done
sbar="$T/share/Statusbar/qml_new2.0/main.qml"
cp -R "$T/share" "$T/stock"

# A red 16x16 PNG
if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import struct, sys, zlib
c = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 2, 0, 0, 0))
    + c(b"IDAT", zlib.compress((b"\0" + b"\xff\0\0" * 16) * 16)) + c(b"IEND", b""))' "$T/photo.png"
else
    echo "avatar checks skipped (no python3 for the test photo)"; exit 0
fi

usb_line="/dev/sda1 $T/usb vfat rw 0 0"
echo "$usb_line" > "$T/mounts"
sed "s|\\^/media/usb|^$T/usb|" backend/ioniq-avatar.sh > "$T/avatar.sh"
cat > "$T/bin/mount" <<'S'
#!/bin/sh
[ "$1" = "--bind" ] || exit 0
[ ! -e "$T/mount_fails" ] || exit 1
n=0; while [ -e "$3.below$n" ]; do n=$((n + 1)); done
mv "$3" "$3.below$n"; cp "$2" "$3"
S
cat > "$T/bin/umount" <<'S'
#!/bin/sh
[ ! -e "$T/umount_fails" ] || exit 1
[ "$1" != "-l" ] || shift
n=0; while [ -e "$1.below$((n + 1))" ]; do n=$((n + 1)); done
[ -e "$1.below$n" ] || exit 1
mv "$1.below$n" "$1"
S
chmod +x "$T/bin/"*
export T
av() {
    PATH="$T/bin:$PATH" IONIQAPP_BASE="$T/base" IONIQAPP_RUN="$T/run" IONIQ_AVATAR_SHARE="$T/share" \
        IONIQ_AVATAR_MOUNTS="$T/mounts" sh "$T/avatar.sh" "$@" || true
}
expect() { [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"; }
hooked() { grep -rl "^// ioniq-avatar $1\$" "$T/share" --include='*.qml' 2>/dev/null | wc -l | tr -d ' '; }
is_stock() { diff -r "$T/share" "$T/stock" >/dev/null || fail "$1: the car's files are not stock"; }

expect "$(av apply 1)" err:no_photo "nothing on the stick"
expect "$(av apply 4)" err:bad_slot "unknown slot"
echo "text" > "$T/usb/profile1.jpg"
expect "$(av apply 1)" err:bad_photo "not a photo"
is_stock "bad photo"
rm "$T/usb/profile1.jpg"
cp "$T/photo.png" "$T/usb/profile1.png"
cp "$T/photo.png" "$T/usb/my photos/Profile2.PNG"
expect "$(av apply 1)" ok:1 "first photo"
expect "$(hooked 1:12)" 10 "every theme and screen"
grep -q "alias img: bug.ioniqStockSource;" "$T/share/AppSetup/qml_new2.0/profile/Q_DriverImage.qml" || fail "alias"
expect "$(av apply 2)" ok:2 "photo in a folder, capital letters"
expect "$(hooked 1:12,2:11)" 10 "both photos"
[ ! -e "$sbar.below1" ] || fail "mounted twice"
expect "$(ls "$T/base/profiles/1" | tr '\n' ' ')" "01.png 02.png 03.png 05.png 06.png " "every size"
expect "$(av list | sed "s|$T||")" "available 1
1 1 1 /usb/profile1.png
2 1 1 /usb/my photos/Profile2.PNG
3 0 0 " "list"

# Our own status bar goes below the photos
av unhook
is_stock "unhook"
expect "$(av list | sed -n '2p' | cut -c1-5)" "1 1 0" "kept, not in use"
echo '// quick actions
Item { QThemeImage { id: bug; themeSource: AppStatusbarModel.profileImageSource } }' > "$T/ours.qml"
"$T/bin/mount" --bind "$T/ours.qml" "$sbar"
av boot_apply
grep -q 'quick actions' "$sbar" && grep -q ioniqStockSource "$sbar" || fail "photos on top of our status bar"
av boot_apply
[ ! -e "$sbar.below2" ] || fail "a second start mounts twice"
av unhook
cmp -s "$sbar" "$T/ours.qml" || fail "only our layer is taken off"
"$T/bin/umount" "$sbar"

# One file of a new firmware is not as expected: that one stays stock, the others work
echo 'Item { }' > "$sbar"; cp "$sbar" "$T/stock/Statusbar/qml_new2.0/main.qml"
av boot_apply
expect "$(hooked 1:12,2:11)" 9 "unknown file is left alone"
expect "$(av restore 1)" ok:1 "restore one"
expect "$(hooked 2:11)" 9 "the other photo stays"
touch "$T/umount_fails"
expect "$(av restore 2)" err:unmount "restore while it cannot be unmounted"
[ -d "$T/base/profiles/2" ] || fail "kept when restore fails"
rm "$T/umount_fails"
expect "$(av restore all | cut -c1-3)" ok: "restore all"
is_stock "restore all"
[ ! -e "$T/base/profiles" ] || fail "nothing is left"

touch "$T/mount_fails"
expect "$(av apply 1)" err:no_stock "no mount works"
is_stock "no mount works"
[ ! -d "$T/base/profiles/1" ] || fail "a photo that cannot be shown is not kept"
rm "$T/mount_fails"
rm -rf "$T/share"; mkdir "$T/share"
expect "$(av apply 1)" err:no_stock "firmware without these files"
expect "$(av list | head -n 1)" "available 0" "list without these files"
echo "avatar checks passed"
