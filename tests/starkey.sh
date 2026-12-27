#!/bin/sh
# tests/starkey.sh - the Star button as a toggle (#57): a second press goes from CarPlay / Android Auto back
# to Home; action modes, other screens and the default setting are unchanged.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$TMP/calls" >&2; exit 1; }

BASE="$TMP/base"; mkdir -p "$BASE/bin" "$TMP/run"
for f in ioniq-starkey.sh ioniq-lang.sh ioniq-vehicle.sh; do cp "$ROOT/backend/$f" "$BASE/bin/"; done
cat > "$BASE/bin/ioniqapp-ctl.sh" <<EOF2
#!/bin/sh
echo "ctl \$1" >> "$TMP/calls"
EOF2
cat > "$BASE/bin/ioniq-sli.sh" <<EOF2
#!/bin/sh
echo "sli \$1" >> "$TMP/calls"
EOF2
cat > "$TMP/dbus-send" <<EOF2
#!/bin/sh
case "\$*" in
    *info.ask_drawing_application\ int32:1) [ -s "$TMP/front" ] || exit 1; printf 'method return time=1.0\n   int32 %s\n' "\$(cat "$TMP/front")" ;;
    *) echo "\$*" | sed 's/.*screentransition/screentransition/' >> "$TMP/calls" ;;
esac
EOF2
chmod +x "$BASE/bin/"* "$TMP/dbus-send"
export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$TMP/run" IONIQAPP_IAP2_RUN="$TMP/iap2" IONIQ_DBUS_SEND="$TMP/dbus-send" DBUS_SESSION_BUS_ADDRESS=unix:x
sk() { /bin/sh "$BASE/bin/ioniq-starkey.sh" "$@" > /dev/null; }
HOME_REQ='screentransition.request int32:304 int32:11 int32:30 int32:1 int32:0'
CLIM_REQ='screentransition.request int32:304 int32:470 int32:30 int32:1 int32:0'
CP_REQ='screentransition.request int32:304 int32:110 int32:30 int32:1 int32:0'
press() {  # button, front app, expected call
    printf '%s' "$2" > "$TMP/front"; : > "$TMP/calls"; sk simulate "$1"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 30 ]; do sleep 0.1 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "$3" ] || fail "$1 button on app '$2': expected '$3'"
}

echo carplay > "$BASE/starkey_mode"; echo sli > "$BASE/wheelkey_mode"
press panel 110 'ctl carplay_front'			# the default: no toggle
sk toggle on
press panel 11 'ctl carplay_front'
press panel 110 "$HOME_REQ"
press panel 111 "$HOME_REQ"
press panel 32 'ctl carplay_front'			# the car's navigation
press panel '' 'ctl carplay_front'			# no answer from ApplicationManager
press wheel 110 'sli trigger'				# an action stays an action
echo carplay > "$BASE/wheelkey_mode"; press wheel 110 "$HOME_REQ"

# The car's own action for the button is quicker than ours: the screen from before the press counts.
export IONIQ_UPTIME_FILE="$TMP/uptime"; echo '100.08 1.00' > "$TMP/uptime"
front() { echo "$*" > "$TMP/run/starkey.front"; }
front 11 110 9970; press panel 11 "$HOME_REQ"			# the car just went Home from CarPlay
front 110 11 9970; press panel 110 'ctl carplay_front'		# the car just opened CarPlay from Home
front 110 11 9900; press panel 110 "$HOME_REQ"			# CarPlay is open for more than a second
front 110 0 9970; press panel 110 "$HOME_REQ"			# the first screen that was seen
for bad in '' '110' '110 x 9970' '110 11 ' '110 11 10999'; do front "$bad"; press panel 110 "$HOME_REQ"; done
rm -f "$TMP/run/starkey.front"

# The watcher itself: the session bus tells the app in front, the system bus the button.
command -v setsid >/dev/null 2>&1 && [ -d /proc/self ] && real=1 || real=0
cat > "$TMP/session.txt" <<'EOF2'
signal sender=org.freedesktop.DBus -> dest=:1.134 serial=2 path=/org/freedesktop/DBus; interface=org.freedesktop.DBus; member=NameAcquired
   string ":1.134"
signal sender=:1.5 -> dest=(null destination) serial=90 path=/Information; interface=com.lge.avn.appmanager.info; member=front_drawing_application
   int32 11
   int32 1
signal sender=:1.5 -> dest=(null destination) serial=91 path=/Information; interface=com.lge.avn.appmanager.info; member=front_drawing_application
   int32 110
   int32 1
signal sender=:1.5 -> dest=(null destination) serial=92 path=/Information; interface=com.lge.avn.appmanager.info; member=front_drawing_application
   int32 110
EOF2
sed '/^case "${1:-state}" in/,$d' "$BASE/bin/ioniq-starkey.sh" > "$BASE/bin/fns.sh"
/bin/sh -c '. "$0"; track_front' "$BASE/bin/fns.sh" < "$TMP/session.txt"
[ "$(cat "$TMP/run/starkey.front")" = "110 11 10008" ] || fail "front app: $(cat "$TMP/run/starkey.front")"
rm -f "$TMP/run/starkey.front"
if [ "$real" = 1 ]; then
    cat > "$TMP/dbus-monitor" <<EOF2
#!/bin/sh
case "\$1" in
    --session) cat "$TMP/session.txt"; : > "$TMP/told"; exec sleep 60 ;;
    --system) while [ ! -e "$TMP/press" ]; do sleep 1; done
        printf 'signal x member=NotifyKeyFrontPannelEvent\n   array of bytes [\n      17 01\n   ]\n'; exec sleep 60 ;;
esac
EOF2
    chmod +x "$TMP/dbus-monitor"; printf 110 > "$TMP/front"; : > "$TMP/calls"
    # the script puts the system folders first in PATH
    sed -i.bak "s#^PATH=/usr/sbin#PATH=$TMP:/usr/sbin#" "$BASE/bin/ioniq-starkey.sh"
    wait_for() { n=0; while [ ! -s "$1" ] && [ ! -e "$2" ] && [ $n -lt 15 ]; do sleep 1; n=$((n + 1)); done; }
    sk restart; wait_for "$TMP/told" "$TMP/told"; sleep 1
    [ "$(cut -d' ' -f1,2 "$TMP/run/starkey.front")" = "110 11" ] || fail "the watcher does not follow the app in front"
    : > "$TMP/press"; wait_for "$TMP/calls" "$TMP/none"
    [ "$(cat "$TMP/calls")" = 'ctl carplay_front' ] || fail "press after the car opened CarPlay itself"
    pg=$(cat "$TMP/run/starkey.pgid"); sk off; sk wheel off; sk map off; sk mode off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "the watcher left processes behind"; fi
    echo carplay > "$BASE/starkey_mode"
fi
sk toggle off
press panel 110 'ctl carplay_front'
if sk toggle maybe 2>/dev/null; then fail "bad value accepted"; fi

# ---- #81: mapkey_mode, modekey_mode, carplay_maps, carplay_music, climate (470) & hwkey.fifo ----
rm -f "$TMP/run/starkey.front"
echo carplay_maps > "$BASE/mapkey_mode"
echo carplay_music > "$BASE/modekey_mode"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" map_state)" = "carplay_maps" ] || fail "map_state"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" mode_state)" = "carplay_music" ] || fail "mode_state"
rm -f "$TMP/iap2/cpaac.requi"
press map 11 'ctl carplay_front'
[ "$(cat "$TMP/iap2/cpaac.requi")" = "maps:" ] || fail "cpaac.requi maps:"
rm -f "$TMP/iap2/cpaac.requi"
press mode 11 'ctl carplay_front'
[ "$(cat "$TMP/iap2/cpaac.requi")" = "nowplaying:" ] || fail "cpaac.requi nowplaying:"

# Toggle back to Home from CarPlay on carplay_maps
sk toggle on
rm -f "$TMP/iap2/cpaac.requi"
press map 110 "$HOME_REQ"
[ ! -e "$TMP/iap2/cpaac.requi" ] || fail "cpaac.requi should not be written when toggling back Home"

# Climate screen (APP_CLIMATE = 470) + toggle back to previous CarPlay (110) or Home (11)
echo climate > "$BASE/modekey_mode"
press mode 11 "$CLIM_REQ"
echo '470 110 9970' > "$TMP/run/starkey.front"
echo '105.00 1.00' > "$TMP/uptime"
press mode 470 "$CP_REQ"
rm -f "$TMP/run/starkey.front"
press mode 470 "$HOME_REQ"
sk toggle off

# Live hwkey.fifo dispatch test when setsid + /proc are available
if [ "$real" = 1 ]; then
    echo carplay_maps > "$BASE/mapkey_mode"
    echo climate > "$BASE/modekey_mode"
    sk off; sk wheel off
    sk restart
    n=0; while [ ! -p "$TMP/iap2/hwkey.fifo" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ -p "$TMP/iap2/hwkey.fifo" ] || fail "hwkey.fifo not created by watcher"
    rm -f "$TMP/iap2/cpaac.requi"; : > "$TMP/calls"
    printf 'map\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "hwkey.fifo map dispatch: $(cat "$TMP/calls")"
    [ "$(cat "$TMP/iap2/cpaac.requi")" = "maps:" ] || fail "hwkey.fifo map requi"
    : > "$TMP/calls"
    printf 'mode\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "$CLIM_REQ" ] || fail "hwkey.fifo mode dispatch: $(cat "$TMP/calls")"
    pg=$(cat "$TMP/run/starkey.pgid"); sk map off; sk mode off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "hwkey.fifo watcher left processes behind"; fi
fi

# ---- #80: swrc_swap flag ----
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" swrc_swap state)" = "off" ] || fail "swrc_swap initial state"
sk swrc_swap on
[ -f "$BASE/swrc_swap" ] || fail "swrc_swap file not created"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" swrc_swap state)" = "on" ] || fail "swrc_swap on state"
sk swrc_swap off
[ ! -e "$BASE/swrc_swap" ] || fail "swrc_swap file not removed"
if sk swrc_swap bogus 2>/dev/null; then fail "bad swrc_swap accepted"; fi

echo "starkey.sh: ALL PASS"
