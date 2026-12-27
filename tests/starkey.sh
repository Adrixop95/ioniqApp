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
sk toggle off
press panel 110 'ctl carplay_front'
if sk toggle maybe 2>/dev/null; then fail "bad value accepted"; fi
echo "starkey.sh: ALL PASS"
