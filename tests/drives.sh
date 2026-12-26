#!/bin/sh
# Drive history API: list (newest first, capped, damaged lines left out), export to USB, clear. Made-up drives.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'chmod 755 "$TMP/usb" 2>/dev/null || true; rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
eq() { [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"; }
has() { case "$1" in *"$2"*) ;; *) fail "$3: $1" ;; esac; }

BASE="$TMP/base"; CSV="$BASE/drives.csv"
mkdir -p "$BASE/bin" "$TMP/run" "$TMP/usb"
cp "$ROOT/backend/ioniq-lang.sh" "$ROOT/backend/ioniq-vehicle.sh" "$ROOT/backend/"lang_*.txt "$BASE/bin/"
# The stand-in stick of the mock mode, moved into our folder
sed "s#/tmp/mock-usb#$TMP/usb#g" "$ROOT/backend/ioniqapp-ctl.sh" > "$BASE/bin/ioniqapp-ctl.sh"
printf 'LANG=en\nLANG_MODE=en\nVEHICLE=other\n' > "$BASE/settings.conf"
export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$TMP/run" IONIQAPP_MOCK=1
api() { IQ_ACTION=$1 /bin/sh "$BASE/bin/ioniqapp-ctl.sh" </dev/null; }
HEAD=$(sed -n 's/^#define DRIVES_HEAD "\(.*\)\\n"$/\1/p' "$ROOT/backend/ioniq-carinfo.c")
[ -n "$HEAD" ] || fail "no header in ioniq-carinfo.c"

# 1. Nothing stored
eq "$(api drives_list)" '{"ok":true,"drives":[]}' "empty list"
has "$(api drives_export)" '"error":"no_drives"' "export without drives"
echo "$HEAD" > "$CSV"
eq "$(api drives_list)" '{"ok":true,"drives":[]}' "header only"
has "$(api drives_export)" '"error":"no_drives"' "export of a header only"

# 2. List
cat >> "$CSV" <<'C'
2026-12-24 08:10,23.4,15.4,39,92,2810,6.1,38650,
,5.0,1.2,14,,,,,
$(id)",1,1,1,1,1,1,1,
2026-12-25 09:00,x,1.0,1,1,1,1,1,
2026-12-25 12:41,100.0,120.0,72,-5,0,10.2,38770,1798200000
C
printf '2026-12-25 13:00,5.0' >> "$CSV"
eq "$(api drives_list)" '{"ok":true,"drives":[{"start":"2026-12-25 12:41","min":100,"km":120,"avg_kmh":72,"clt_max":-5,"rpm_max":0,"car_avg":10.2,"odo":38770},{"start":"","min":5,"km":1.2,"avg_kmh":14,"clt_max":null,"rpm_max":null,"car_avg":null,"odo":null},{"start":"2026-12-24 08:10","min":23.4,"km":15.4,"avg_kmh":39,"clt_max":92,"rpm_max":2810,"car_avg":6.1,"odo":38650}]}' "list"

# 3. Export: own header, no end time, never over an older file
{ echo "$HEAD"; echo "2026-12-24 08:10,23.4,15.4,39,92,2810,6.1,38650,"; echo "2026-12-25 12:41,100.0,120.0,72,95,3000,6.2,38770,1798200000"; } > "$CSV"
cp "$CSV" "$TMP/before"
has "$(api drives_export)" '"ok":true,"file":"ioniq-drives-20' "export"
api drives_export > /dev/null; api drives_export > /dev/null
eq "$(find "$TMP/usb" -type f -name 'ioniq-drives-*.csv' | wc -l | tr -d ' ')" 3 "three exports, three files"
eq "$(find "$TMP/usb" -type f | wc -l | tr -d ' ')" 3 "no temporary files"
for f in "$TMP/usb/"*.csv; do
    has "$(sed -n 1p "$f")" 'Start,Minutes,Distance (km),' "export header"
    eq "$(sed -n '2,$p' "$f")" "2026-12-24 08:10,23.4,15.4,39,92,2810,6.1,38650
2026-12-25 12:41,100.0,120.0,72,95,3000,6.2,38770" "exported drives"
    eq "$(awk -F, '{ print NF }' "$f" | sort -u)" 8 "same columns in every line"
done
cmp -s "$CSV" "$TMP/before" || fail "the export changed the history"
if [ "$(id -u)" != 0 ]; then
    chmod 555 "$TMP/usb"
    has "$(api drives_export 2>/dev/null)" '"error":"export_failed"' "read-only stick"
    chmod 755 "$TMP/usb"
fi
if ! grep -q ' /media/usb\| /run/media\| /mnt/usb' /proc/mounts 2>/dev/null; then
    has "$(IONIQAPP_MOCK=0 api drives_export)" '"error":"no_usb","message":"No writable USB' "no stick"
    has "$(IONIQAPP_MOCK=0 api drives_list)" '"km":120' "list outside the mock mode"
fi

# 4. A full history fits into the daemon's reply
{ echo "$HEAD"; i=0; while [ $i -lt 230 ]; do i=$((i + 1)); echo "2026-12-25 12:41,1234.5,1234.5,120,120,16000,102.2,1600000,1798200000"; done; } > "$CSV"
api drives_list > "$TMP/out"
eq "$(grep -o '"start"' "$TMP/out" | wc -l | tr -d ' ')" 200 "200 drives at most"
[ "$(wc -c < "$TMP/out")" -lt 65536 ] || fail "reply too long"

# 5. Clear
has "$(api drives_clear)" '"ok":true' "clear"
[ ! -e "$CSV" ] || fail "clear left the file"
has "$(api drives_clear)" '"ok":true' "clear twice"
grep -q VEHICLE=other "$BASE/settings.conf" || fail "clear touched the settings"

# 6. Routes in the daemon
for r in list record export clear; do grep -q "\"/api/drives/$r\"" "$ROOT/backend/ioniqappd.c" || fail "no route $r"; done
echo "drives: ok"
