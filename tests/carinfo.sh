#!/bin/sh
# Side panel and service reminder for cars that are not electric: (1) when ioniq-carinfo runs, and only once;
# (2) API input and status; (3) reminder numbers; (4) card binding order when the vehicle type changes, and
# that an electric car's mounts are never touched. No car, no real mounts.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
BASE="$TMP/base"; RUN="$TMP/run"
cleanup() {
    for p in $(cat "$TMP/started" 2>/dev/null); do kill -9 "$p" 2>/dev/null || true; done
    rm -rf "$TMP"
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; cat "$BASE/logs/carinfo.log" >&2 2>/dev/null || true; exit 1; }
eq() { [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"; }

mkdir -p "$BASE/bin" "$BASE/logs" "$RUN"
for f in ioniq-carinfo.sh ioniqapp-ctl.sh ioniq-lang.sh ioniq-vehicle.sh; do cp "$ROOT/backend/$f" "$BASE/bin/"; done
cp "$ROOT/backend/"lang_*.txt "$BASE/bin/"
# Stand-ins: the reader notes its pid and runs until TERM; the pop-up and the boot script note their arguments
cat > "$BASE/bin/ioniq-carinfo" <<'E'
#!/bin/sh
[ "${1:-}" = run ] || exit 2
echo $$ >> "$IONIQAPP_BASE/../started"
mkdir -p "$IONIQ_PANELBOX"
trap 'exit 0' TERM
n=0; while [ $n -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
E
cat > "$BASE/bin/ioniq-popup.sh" <<'E'
#!/bin/sh
printf '%s|%s\n' "$1" "$2" >> "$IONIQAPP_BASE/../popup"
E
cat > "$BASE/bin/ioniqapp-boot.sh" <<'E'
#!/bin/sh
echo "$1" >> "$IONIQAPP_BASE/../boot"
E
chmod 755 "$BASE/bin/"*
export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUN" IONIQ_PANELBOX="$TMP/box" IQ_SESSION_WAIT=0 IONIQAPP_MOCK=1

ci() { /bin/sh "$BASE/bin/ioniq-carinfo.sh" "$@" </dev/null; }
car() { printf 'LANG=en\nLANG_MODE=en\nVEHICLE=%s\n' "$1" > "$BASE/settings.conf"; [ -z "${2:-}" ] || echo "SERVICE_KM=$2" >> "$BASE/settings.conf"; }
count() { grep -c . "$TMP/started" 2>/dev/null || true; }
# the stand-in needs a moment to write its pid
wait_count() { i=0; while [ "$(count)" != "$1" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; eq "$(count)" "$1" "$2"; }
: > "$TMP/started"

# 1. When it runs
car other; ci start; eq "$(ci state)" stopped "panel off, no reminder"
echo clock > "$BASE/fuelpanel_slot"
car ev 500; ci start; eq "$(ci state)" stopped "electric car"
car auto 500; ci start; eq "$(ci state)" stopped "unknown car counts as electric"
echo electricity > "$BASE/fuelpanel_slot"; car other; ci start; eq "$(ci state)" stopped "bad slot"
car other 750; ci start; eq "$(ci state)" stopped "bad SERVICE_KM"
echo clock > "$BASE/fuelpanel_slot"
car other; ci start; eq "$(ci state)" running "panel on"; wait_count 1 "one reader"
ci start; ci start; sleep 0.3; eq "$(count)" 1 "a second start"
p=$(cat "$RUN/carinfo.pid")
ci stop; eq "$(ci state)" stopped "stop"
if kill -0 "$p" 2>/dev/null; then fail "stop did not wait for the reader"; fi
[ ! -e "$TMP/box" ] || fail "stop left the box"
rm "$BASE/fuelpanel_slot"; car other 1000; ci start; eq "$(ci state)" running "reminder only"; wait_count 2 "reader for the reminder"
car ev 1000; ci start; eq "$(ci state)" stopped "start stops a reader that is no longer needed"
car other; echo DRIVE_LOG=on >> "$BASE/settings.conf"; ci start; eq "$(ci state)" running "drive history only"; wait_count 3 "reader for the history"
car other; echo DRIVE_LOG=yes >> "$BASE/settings.conf"; ci start; eq "$(ci state)" stopped "bad DRIVE_LOG"
car ev; echo DRIVE_LOG=on >> "$BASE/settings.conf"; ci start; eq "$(ci state)" stopped "history on an electric car"
mkdir "$TMP/box"; ci stop; [ -d "$TMP/box" ] || fail "stop without a reader removed the EV panel's box"

# 2. API and status
api() { IQ_ACTION=$1 IQ_EXTRA=$2 /bin/sh "$BASE/bin/ioniqapp-ctl.sh" </dev/null; }
has() { case "$1" in *"$2"*) ;; *) fail "$3: $1" ;; esac; }
panel() { api status "" | sed -n 's/.*"fuelpanel":\({[^}]*}\).*/\1/p'; }
: > "$TMP/boot"
car ev
has "$(api fuelpanel_slot clock)" '"error":"electric"' "panel on an electric car"
has "$(api service_remind 500)" '"error":"electric"' "reminder on an electric car"
[ ! -e "$BASE/fuelpanel_slot" ] && [ ! -s "$TMP/boot" ] || fail "an electric car was changed"
car other
for bad in "" ev electricity 'clock;id' ../x; do has "$(api fuelpanel_slot "$bad")" '"error":"invalid_slot"' "slot '$bad'"; done
for bad in "" 0 750 -500 '500;id' 05; do has "$(api service_remind "$bad")" '"error":"invalid_km"' "km '$bad'"; done
[ ! -e "$BASE/fuelpanel_slot" ] || fail "a bad slot was stored"
eq "$(panel)" '{"slot":"off","bound":false,"running":false,"service_km":"off","svc":null,"drives":"off"}' "status, all off"
has "$(api fuelpanel_slot compass)" '"ok":true,"enabled":true,"slot":"compass"' "slot"
eq "$(cat "$BASE/fuelpanel_slot") $(cat "$TMP/boot") $(ci state)" "compass bind-fuelpanel running" "slot applied"
has "$(api service_remind 2000)" '"ok":true' "reminder"
grep -q '^VEHICLE=other$' "$BASE/settings.conf" || fail "the reminder lost VEHICLE"
printf 'odo=39114.8\nsvc=1500\nsvc_odo=39014.2\n' > "$BASE/carinfo.state"
eq "$(panel)" '{"slot":"compass","bound":true,"running":true,"service_km":"2000","svc":1400,"drives":"off"}' "status"
echo 'odo=41000 svc=1500 svc_odo=39000' > "$BASE/carinfo.state"; has "$(panel)" '"svc":-500,' "overdue"
echo 'odo=x svc=$(id) svc_odo=' > "$BASE/carinfo.state"; has "$(panel)" '"svc":null,' "damaged state"
has "$(api fuelpanel_slot off)" '"slot":"off"' "slot off"
eq "$(tail -n 1 "$TMP/boot") $(ci state)" "unbind-fuelpanel running" "panel off, reminder still on"
has "$(api service_remind off)" '"ok":true' "reminder off"; eq "$(ci state)" stopped "all off"
for bad in "" 1 ON 'on;id'; do has "$(api drives_record "$bad")" '"error":"invalid_mode"' "history '$bad'"; done
has "$(api drives_record on)" '"ok":true,"drives":"on"' "history on"; eq "$(ci state)" running "history on starts the reader"
has "$(panel)" '"drives":"on"}' "status, history on"
has "$(api drives_record off)" '"ok":true,"drives":"off"' "history off"; eq "$(ci state)" stopped "history off"
grep -q '^VEHICLE=other$' "$BASE/settings.conf" || fail "the history switch lost VEHICLE"
car ev; has "$(api drives_record on)" '"error":"electric"' "history on an electric car"; car other

# 3. Reminder numbers
for bad in "" abc 1.5 '5 0' '5;id' 1234567 - --5; do
    if ci remind "$bad" 2>/dev/null; then fail "remind '$bad' accepted"; fi
done
[ ! -e "$TMP/popup" ] || fail "pop-up for a bad number"
ci remind 480; ci remind -20
eq "$(cat "$TMP/popup")" "Service reminder|Next service in 480 km.
Service reminder|Service is overdue by 20 km." "pop-up text"

# 4. Mounts: the real functions of the boot script with stand-ins for mount and umount
grab() { awk -v n="$1" 'index($0, n "() {") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$ROOT/systemd/ioniqapp-boot.sh"; }
for f in get_evpanel_slot do_bind_evpanel do_unbind_evpanel get_fuelpanel_slot do_bind_fuelpanel do_unbind_fuelpanel do_apply_vehicle; do grab $f; done > "$TMP/fn.sh"
eq "$(grep -c '() {' "$TMP/fn.sh")" 7 "boot functions found"
. "$TMP/fn.sh"
BASE="$TMP/b2"; mkdir -p "$BASE/ui" "$BASE/bin" "$TMP/app"
for c in RL RL4 MAW SAW COMPASS_AW CLOCK_AW PHEV_AW; do echo stock > "$TMP/app/$c"; eval "DST_$c=\"$TMP/app/$c\""; done
SPLIT_QML_DIR="$BASE/qml/split"; SPLIT_META="$TMP/meta"; : > "$SPLIT_META"
: > "$BASE/ui/IoniqFuelPanel.qml"; : > "$BASE/ui/IoniqSplitPanel.qml"; : > "$BASE/no_statusbar"
for h in carinfo evpanel; do printf '#!/bin/sh\necho "%s $1" >> "%s"\n' $h "$TMP/order" > "$BASE/bin/ioniq-$h.sh"; done
chmod 755 "$BASE/bin/"*
unset IONIQAPP_MOCK
MNT="$TMP/mnt"; EV=1; BAD=none
log() { :; }
label_floor() { :; }
has_ev_features() { [ "$EV" = 1 ]; }
ensure_split_qml_patched() { return 0; }
is_mounted() { grep -q "^${1##*/} " "$MNT"; }
umount() { grep -v "^${2##*/} " "$MNT" > "$MNT.n" || true; mv "$MNT.n" "$MNT"; }
safe_bind_qml() { [ "${3##*/}" != "$BAD" ] || return 1; is_mounted "$3" || echo "${3##*/} ${2##*/}" >> "$MNT"; }
mnt() { sort "$MNT" | tr '\n' ';'; }
RING="RL QHMI_RingList.qml;RL4 QHMI_RingList4G.qml;"
EVM="MAW main_AW.qml;${RING}SAW IoniqSplitPanel.qml;"
: > "$MNT"

do_bind_evpanel; eq "$(mnt)" "$EVM" "EV panel"
echo compass > "$BASE/fuelpanel_slot"
do_bind_fuelpanel; do_unbind_fuelpanel; eq "$(mnt)" "$EVM" "petrol functions on an electric car"
EV=0; : > "$TMP/order"; do_apply_vehicle
eq "$(mnt)" "COMPASS_AW IoniqFuelPanel.qml;$RING" "electric -> petrol"
eq "$(tr '\n' ';' < "$TMP/order")" "carinfo stop;evpanel restart;carinfo start;" "feeder order"
echo clock > "$BASE/fuelpanel_slot"; do_bind_fuelpanel
eq "$(mnt)" "CLOCK_AW IoniqFuelPanel.qml;$RING" "another card"
EV=1; do_apply_vehicle; eq "$(mnt)" "$EVM" "petrol -> electric"
EV=0; do_apply_vehicle; : > "$BASE/no_evpanel"
EV=1; do_apply_vehicle; eq "$(mnt)" "" "petrol -> electric with the EV panel off"
EV=0; do_apply_vehicle; do_unbind_fuelpanel; eq "$(mnt)" "" "unbind"
BAD=CLOCK_AW; if do_bind_fuelpanel; then fail "a failed mount counts as done"; fi
eq "$(mnt)" "" "a failed mount leaves stock cards"
BAD=none; rm "$BASE/fuelpanel_slot"; do_bind_fuelpanel; eq "$(mnt)" "" "off by default"
echo clock > "$BASE/fuelpanel_slot"; rm "$TMP/app/CLOCK_AW"; do_bind_fuelpanel; eq "$(mnt)" "" "car without that card"
echo "carinfo: ok"
