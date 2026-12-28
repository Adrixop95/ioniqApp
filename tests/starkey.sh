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
CLIM_REQ='screentransition.request int32:304 int32:13 int32:801 int32:1 int32:0'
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
# Stock ★ ("Home") already switched 110 -> 11 (<1 s ago): treat as toggled back to Home WITHOUT sending
# a second Home D-Bus transition (prevents Page 1 App Grid -> Page 0 Widgets double-Home bounce) and
# WITHOUT re-opening CarPlay!
front 11 110 9970
printf '11' > "$TMP/front"; : > "$TMP/calls"
sk simulate panel
[ ! -s "$TMP/calls" ] || fail "already at Home (11<-110) must not send duplicate Home or reopen CarPlay: $(cat "$TMP/calls")"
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
    pg=$(cat "$TMP/run/starkey.pgid"); sk off; sk wheel off; sk map off; sk nav off; sk media off; sk mode off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "the watcher left processes behind"; fi
    echo carplay > "$BASE/starkey_mode"
fi
sk toggle off
press panel 110 'ctl carplay_front'
if sk toggle maybe 2>/dev/null; then fail "bad value accepted"; fi

# ---- #81: mapkey_mode, navkey_mode, mediakey_mode, modekey_mode, carplay_home/maps/music/nowplaying, climate (13/801) & hwkey.fifo ----
rm -f "$TMP/run/starkey.front"
echo carplay_maps > "$BASE/mapkey_mode"
echo carplay_home > "$BASE/navkey_mode"
echo carplay_music > "$BASE/mediakey_mode"
echo carplay_nowplaying > "$BASE/modekey_mode"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" map_state)" = "carplay_maps" ] || fail "map_state"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" nav_state)" = "carplay_home" ] || fail "nav_state"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" media_state)" = "carplay_music" ] || fail "media_state"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" mode_state)" = "carplay_nowplaying" ] || fail "mode_state"

# From Home (11): writes cpaac.requi AND calls carplay_front
rm -f "$TMP/iap2/cpaac.requi"
press map 11 'ctl carplay_front'
[ "$(cat "$TMP/iap2/cpaac.requi")" = "maps:" ] || fail "cpaac.requi maps:"

rm -f "$TMP/iap2/cpaac.requi"
press nav 11 'ctl carplay_front'
[ -f "$TMP/iap2/cpaac.requi" ] && [ "$(cat "$TMP/iap2/cpaac.requi")" = "" ] || fail "cpaac.requi empty (CarPlay Home)"

rm -f "$TMP/iap2/cpaac.requi"
press media 11 'ctl carplay_front'
[ "$(cat "$TMP/iap2/cpaac.requi")" = "music:" ] || fail "cpaac.requi music:"

rm -f "$TMP/iap2/cpaac.requi"
press mode 11 'ctl carplay_front'
[ "$(cat "$TMP/iap2/cpaac.requi")" = "nowplaying:" ] || fail "cpaac.requi nowplaying:"

# Regression (#81): pressing MAP / NAV / MEDIA while CarPlay (110) is ALREADY front AND star_toggle is ON
# must NEVER bounce back to Hyundai Home (304 11) and must skip redundant carplay_front!
sk toggle on
printf '110' > "$TMP/front"; : > "$TMP/calls"; rm -f "$TMP/iap2/cpaac.requi"
sk simulate map
[ "$(cat "$TMP/iap2/cpaac.requi")" = "maps:" ] || fail "MAP inside CarPlay did not write maps:"
[ ! -s "$TMP/calls" ] || fail "MAP inside CarPlay unexpectedly fired: $(cat "$TMP/calls")"

printf '110' > "$TMP/front"; : > "$TMP/calls"; rm -f "$TMP/iap2/cpaac.requi"
sk simulate nav
[ -f "$TMP/iap2/cpaac.requi" ] && [ "$(cat "$TMP/iap2/cpaac.requi")" = "" ] || fail "NAV inside CarPlay did not write empty requi"
[ ! -s "$TMP/calls" ] || fail "NAV inside CarPlay unexpectedly fired: $(cat "$TMP/calls")"

printf '110' > "$TMP/front"; : > "$TMP/calls"; rm -f "$TMP/iap2/cpaac.requi"
sk simulate media
[ "$(cat "$TMP/iap2/cpaac.requi")" = "music:" ] || fail "MEDIA inside CarPlay did not write music:"
[ ! -s "$TMP/calls" ] || fail "MEDIA inside CarPlay unexpectedly fired: $(cat "$TMP/calls")"

# Climate screen (APP_CLIMATE = 13, reason = 801) + toggle back to previous CarPlay (110) or Home (11)
echo climate > "$BASE/modekey_mode"
press mode 11 "$CLIM_REQ"
echo '13 110 9970' > "$TMP/run/starkey.front"
echo '105.00 1.00' > "$TMP/uptime"
press mode 13 "$CP_REQ"
rm -f "$TMP/run/starkey.front"
press mode 13 "$HOME_REQ"
sk toggle off

# IONIQ Control from another screen: a key the car did not get has to go Home itself, or Control opens much later
sed '/^case "${1:-state}" in/,$d' "$BASE/bin/ioniq-starkey.sh" > "$BASE/bin/fns.sh"
echo control > "$BASE/starkey_mode"
control() {  # taken by the shim, front app, expected call, does the press count?
    printf '%s' "$2" > "$TMP/front"; : > "$TMP/calls"; echo '5 0' > "$TMP/run/starkey.n"
    /bin/sh -c '_taken=$1; . "$0"; handle_press panel' "$BASE/bin/fns.sh" "$1"
    [ "$(cat "$TMP/calls")" = "$3" ] || fail "control on app '$2' (taken=$1): expected '$3'"
    [ "$(cut -d' ' -f1 "$TMP/run/starkey.n")" = "$4" ] || fail "control on app '$2' (taken=$1): counter"
}
control 1 110 "$HOME_REQ" 6; control 1 1 "$HOME_REQ" 6		# CarPlay, radio
control 1 11 '' 6; control 1 10 '' 6; control 1 '' '' 6		# Home, start screen, no answer
control 1 25 '' 5; control 1 12 '' 5				# a camera
control 0 110 '' 6						# without the shim the car goes Home itself
grep -q 'panel pressed (#6)' "$BASE/logs/starkey.log" || fail "the log does not name the button"

# CarPlay came up with the first press; the second one half a second later goes back. Only without the shim can the
# change be the car's own answer to this very press.
echo carplay > "$BASE/starkey_mode"; sk toggle on; echo '100.08 1.00' > "$TMP/uptime"
quick() {
    front 110 11 9960; printf 110 > "$TMP/front"; : > "$TMP/calls"
    /bin/sh -c '_taken=$1; . "$0"; handle_press panel' "$BASE/bin/fns.sh" "$1" > /dev/null
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 30 ]; do sleep 0.1 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "$2" ] || fail "a quick second press (taken=$1): $(cat "$TMP/calls")"
}
quick 1 "$HOME_REQ"; quick 0 'ctl carplay_front'
rm -f "$TMP/run/starkey.front"; sk toggle off

# Live hwkey.fifo dispatch test when setsid + /proc are available
if [ "$real" = 1 ]; then
    rm -f "$TMP/press"
    echo carplay > "$BASE/starkey_mode"
    echo sli > "$BASE/wheelkey_mode"
    echo carplay_maps > "$BASE/mapkey_mode"
    echo carplay_home > "$BASE/navkey_mode"
    echo carplay_music > "$BASE/mediakey_mode"
    echo climate > "$BASE/modekey_mode"
    sk restart
    n=0; while [ ! -p "$TMP/iap2/hwkey.fifo" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ -p "$TMP/iap2/hwkey.fifo" ] || fail "hwkey.fifo not created by watcher"
    printf '11' > "$TMP/front"

    : > "$TMP/calls"
    printf 'panel\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "hwkey.fifo panel dispatch: $(cat "$TMP/calls")"

    : > "$TMP/calls"
    printf 'wheel\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "sli trigger" ] || fail "hwkey.fifo wheel dispatch: $(cat "$TMP/calls")"

    rm -f "$TMP/iap2/cpaac.requi"; : > "$TMP/calls"
    printf 'map\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "hwkey.fifo map dispatch: $(cat "$TMP/calls")"
    [ "$(cat "$TMP/iap2/cpaac.requi")" = "maps:" ] || fail "hwkey.fifo map requi"

    echo control > "$BASE/navkey_mode"; printf 110 > "$TMP/front"; : > "$TMP/calls"
    printf 'nav\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "$HOME_REQ" ] || fail "hwkey.fifo control outside Home: $(cat "$TMP/calls")"
    echo carplay_home > "$BASE/navkey_mode"; printf 11 > "$TMP/front"

    rm -f "$TMP/iap2/cpaac.requi"; : > "$TMP/calls"
    printf 'nav\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "hwkey.fifo nav dispatch: $(cat "$TMP/calls")"
    [ -f "$TMP/iap2/cpaac.requi" ] && [ "$(cat "$TMP/iap2/cpaac.requi")" = "" ] || fail "hwkey.fifo nav requi"

    rm -f "$TMP/iap2/cpaac.requi"; : > "$TMP/calls"
    printf 'media\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "hwkey.fifo media dispatch: $(cat "$TMP/calls")"
    [ "$(cat "$TMP/iap2/cpaac.requi")" = "music:" ] || fail "hwkey.fifo media requi"

    : > "$TMP/calls"
    printf 'mode\n' > "$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 20 ]; do sleep 0.2 2>/dev/null || sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "$CLIM_REQ" ] || fail "hwkey.fifo mode dispatch: $(cat "$TMP/calls")"
    pg=$(cat "$TMP/run/starkey.pgid"); sk off; sk wheel off; sk map off; sk nav off; sk media off; sk mode off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "hwkey.fifo watcher left processes behind"; fi
fi

# dbus-monitor ends: the keys from addioCable still work, and it is started again
if [ "$real" = 1 ]; then
    printf '#!/bin/sh\necho x >> "%s/monitors"\nexit 1\n' "$TMP" > "$TMP/dbus-monitor"; rm -f "$TMP/monitors"
    echo carplay > "$BASE/starkey_mode"; printf 11 > "$TMP/front"; : > "$TMP/calls"
    sk restart; sleep 2
    printf 'panel\n' 1<>"$TMP/iap2/hwkey.fifo"
    n=0; while [ ! -s "$TMP/calls" ] && [ "$n" -lt 10 ]; do sleep 1; n=$((n + 1)); done
    [ "$(cat "$TMP/calls")" = "ctl carplay_front" ] || fail "no key works after dbus-monitor has ended"
    n=0; while [ "$(grep -c x "$TMP/monitors")" -lt 2 ] && [ "$n" -lt 10 ]; do sleep 1; n=$((n + 1)); done
    [ "$(grep -c x "$TMP/monitors")" -ge 2 ] || fail "dbus-monitor is not started again"
    pg=$(cat "$TMP/run/starkey.pgid"); sk off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "watcher left processes behind (dbus-monitor ended)"; fi
fi

# A key for preconditioning in a car that is not electric: addioCable reads the same files, so none may be left
k() { cat "$BASE/$1" 2>/dev/null || echo -; }
echo precond > "$BASE/mapkey_mode"; echo carplay > "$BASE/navkey_mode"; rm -f "$BASE/starkey_mode" "$BASE/wheelkey_mode"
sk restart; [ "$(k mapkey_mode)" = precond ] || fail "an unknown car counts as electric"
echo VEHICLE=other > "$BASE/settings.conf"
sk restart; [ "$(k mapkey_mode)" = - ] && [ "$(k navkey_mode)" = carplay ] || fail "MAP stays taken from a car that is not electric"
sk restart; echo VEHICLE=ev > "$BASE/settings.conf"
sk restart; [ "$(k mapkey_mode)" = precond ] && [ ! -e "$BASE/mapkey_mode.ev" ] || fail "MAP does not come back for an electric car"
echo VEHICLE=other > "$BASE/settings.conf"; sk restart; sk map climate; echo VEHICLE=ev > "$BASE/settings.conf"
sk restart; [ "$(k mapkey_mode)" = climate ] || fail "the old setting came back over a newer one"
sk map off; sk nav off; rm -f "$BASE/settings.conf"

# ---- #80: swrc_swap flag ----
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" swrc_swap state)" = "off" ] || fail "swrc_swap initial state"
sk swrc_swap on
[ -f "$BASE/swrc_swap" ] || fail "swrc_swap file not created"
[ "$(/bin/sh "$BASE/bin/ioniq-starkey.sh" swrc_swap state)" = "on" ] || fail "swrc_swap on state"
sk swrc_swap off
[ ! -e "$BASE/swrc_swap" ] || fail "swrc_swap file not removed"
if sk swrc_swap bogus 2>/dev/null; then fail "bad swrc_swap accepted"; fi

echo "starkey.sh: ALL PASS"
