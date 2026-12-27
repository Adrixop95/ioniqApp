#!/bin/sh
# tests/home-wait.sh - the "connecting" page on the Home screen: its words, how far the phone is (from real iap2bt
# stages), and a tap on a projection tile that opened nothing: noted, and opened later unless the car is on it.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

BASE="$TMP/base"; RUN="$TMP/run"
mkdir -p "$BASE/bin" "$RUN"
for f in ioniqapp-ctl.sh ioniq-lang.sh ioniq-vehicle.sh; do cp "$ROOT/backend/$f" "$BASE/bin/"; done
cp "$ROOT"/backend/lang_*.txt "$BASE/bin/"
export IONIQAPP_BASE="$BASE" IONIQAPP_IAP2_RUN="$RUN"
ask() { IQ_ACTION=carplay_wait IQ_EXTRA=$1 /bin/sh "$BASE/bin/ioniqapp-ctl.sh" </dev/null; }

r=$(ask 100)
case "$r" in '{"ok":true,"texts":{"phone":"Looking for the phone",'*'"close":"Close"}}') ;; *) fail "words: $r" ;; esac
for l in de en es fr it pl sk sv tr; do
    [ "$(grep -c '^opening_[a-z_]*=.' "$ROOT/backend/lang_$l.txt")" = 10 ] || fail "words in $l"
done

# ---- a tap that still shows Home ----
printf '#!/bin/sh\necho "$1 ${2:-}" >> "%s/opened"\n' "$TMP" > "$BASE/bin/ioniq-autoproj.sh"; chmod +x "$BASE/bin/ioniq-autoproj.sh"
opens() { sleep 0.4 2>/dev/null || sleep 1; [ "$(cat "$TMP/opened" 2>/dev/null || true)" = "$1" ] || fail "$2: got '$(cat "$TMP/opened" 2>/dev/null)'"; rm -f "$TMP/opened"; }
L="$BASE/logs/carplay-taps.log"
for odd in 7 '7";x' '' 1; do [ "$(ask "$odd")" = '{"ok":true}' ] || fail "odd item $odd"; done
opens "" "no projection tile"; [ ! -e "$L" ] || fail "noted without a tap"
ask 9 >/dev/null; opens "open_when_ready 110" "CarPlay"
ask 8 >/dev/null; opens "open_when_ready 111" "Android Auto"
grep -qE '^\(20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)[0-9][0-9]:[0-9][0-9]:[0-9][0-9] tap 9$' "$L" || fail "format of the tap"
[ "$(wc -l < "$L" | tr -d ' ')" = 2 ] || fail "not 2 taps"
ask 101 >/dev/null; opens "open_when_ready 110" "CarPlay broke off"
ask 102 >/dev/null; opens "open_cancel " "closed by the driver"
[ "$(wc -l < "$L" | tr -d ' ')" = 2 ] || fail "these are no taps"
i=0; while [ $i -lt 401 ]; do echo x; i=$((i + 1)); done > "$L"; ask 9 >/dev/null; opens "open_when_ready 110" "long log"
[ "$(wc -l < "$L" | tr -d ' ')" = 200 ] || fail "size limit"

# ---- how far the phone is: link_stage() of ioniqappd.c ----
if command -v cc >/dev/null 2>&1; then
    { printf '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <sys/stat.h>\n#include <time.h>\n'
      awk '/^static int link_stage\(void\)/ { on = 1 } on { print } on && /^}/ { exit }' "$ROOT/backend/ioniqappd.c"
      printf 'int main(void) { printf("%%d", link_stage()); return 0; }\n'; } > "$TMP/s.c"
    cc -Wall -Wextra -o "$TMP/s" "$TMP/s.c"
    export IONIQAPP_STATE_FILE="$RUN/state"
    stage() {  # expected, stages, what
        # shellcheck disable=SC2059
        printf "$2" > "$RUN/state"; [ "$("$TMP/s")" = "$1" ] || fail "$3: stage $("$TMP/s"), not $1"; }
    boot='0.1 start\n0.3 adapter_found\n0.3 listen_ok iAP2\n1.9 waiting_for_phone\n'
    dial='3.9 phone_bt_connected\n7.7 connect_after_bt\n7.9 session_start\n7.9 tap_event 240\n'
    up='9.7 tunnel_start\n9.8 session_closed\n9.8 tunnel_identified\n10.3 tunnel_carplay_start_sent\n'
    [ "$("$TMP/s")" = 0 ] || fail "no state file"
    stage 0 "$boot" "no phone yet"; stage 1 "$boot$dial" "phone found"
    stage 2 "$boot${dial}8.5 wifi_config_sent\n8.6 receiver_info_ok\n" "Wi-Fi details"
    stage 3 "$boot$dial$up" "session"; stage 3 "$boot$dial${up}900.0 tap_event 5\n905.0 redial\n" "a long session"
    stage 0 "$boot$dial${up}105.4 tunnel_end\n105.4 tunnel_session_closed\n105.9 receiver_info_ok\n" "the session ended"
    stage 1 "$boot$dial${up}105.4 tunnel_end\n106.0 phone_bt_connected\n" "connecting again"
    stage 3 "$boot${dial}12.0 aa_projection_active\n" "Android Auto"
    stage 0 "$boot${dial}70.0 tap_event 5\n" "stuck for a minute"
    printf "$boot$dial" > "$RUN/state"; touch -t 202601010000 "$RUN/state"; [ "$("$TMP/s")" = 0 ] || fail "the last stage is long ago"
    printf '\000\001x\n{}' > "$RUN/state"; [ "$("$TMP/s")" = 0 ] || fail "damaged file"
fi
grep -q '"\\"installed\\":%s"' "$ROOT/backend/ioniqappd.c" || grep -q '\\"installed\\":%s' "$ROOT/backend/ioniqappd.c" || fail "missing installed field in /api/carplay/opening"
echo "home-wait.sh: ALL PASS"
