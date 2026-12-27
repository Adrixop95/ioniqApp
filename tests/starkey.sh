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
export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$TMP/run" IONIQ_DBUS_SEND="$TMP/dbus-send" DBUS_SESSION_BUS_ADDRESS=unix:x
sk() { /bin/sh "$BASE/bin/ioniq-starkey.sh" "$@" > /dev/null; }
HOME_REQ='screentransition.request int32:304 int32:11 int32:30 int32:1 int32:0'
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
    pg=$(cat "$TMP/run/starkey.pgid"); sk off; sk wheel off; sleep 1
    if kill -0 "-$pg" 2>/dev/null; then fail "the watcher left processes behind"; fi
    echo carplay > "$BASE/starkey_mode"
fi
sk toggle off
press panel 110 'ctl carplay_front'
if sk toggle maybe 2>/dev/null; then fail "bad value accepted"; fi
echo "starkey.sh: ALL PASS"
