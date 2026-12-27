#!/bin/sh
# tests/home-wait.sh - the notice on the Home screen after a tap that opened nothing: only while the phone is
# connecting or CarPlay has just started. The stages are those of real iap2bt runs.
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
ask() { IQ_ACTION=carplay_wait IQ_EXTRA=${1:-7} /bin/sh "$BASE/bin/ioniqapp-ctl.sh" </dev/null; }
is() { _r=$(ask); case "$_r" in *"$1"*) ;; *) fail "$2: $_r" ;; esac; }
no() { is '"wait":false' "$1"; }
boot='0.1 start\n0.3 adapter_found\n0.3 listen_ok iAP2\n1.9 waiting_for_phone\n'
dial='3.9 phone_bt_connected\n7.7 connect_after_bt\n7.9 session_start\n7.9 tap_event 240\n8.5 wifi_config_sent\n8.6 receiver_info_ok\n'
up='9.7 tunnel_start\n9.8 session_closed\n9.8 tunnel_identified\n10.3 tunnel_carplay_start_sent\n'

no "without a state file"
# shellcheck disable=SC2059
stages() { printf "$1" > "$RUN/state"; }
stages "$boot"; no "no phone yet"
stages "$boot$dial"; is '"wait":true,"text":"Connecting to the phone..."' "connecting"
stages "$boot$dial$up"; is '"wait":true,"text":"CarPlay is starting..."' "session just started"
stages "$boot$dial$up"'200.0 tap_event 5\n'; no "the session is old, although the file was written now"
stages "$boot$dial$up"'105.4 tunnel_end\n105.4 tunnel_session_closed\n105.9 receiver_info_ok\n'; no "the session ended"
stages "$boot$dial$up"'105.4 tunnel_end\n106.0 phone_bt_connected\n'; is '"text":"Connecting' "connecting again"
stages "$boot$dial"'12.0 aa_projection_active\n'; no "Android Auto is on"
stages "$boot$dial"; touch -t 202601010000 "$RUN/state"; no "the last stage is long ago"
printf '\000\001x\n{}' > "$RUN/state"; no "damaged file"

for l in de en es fr it pl sk sv tr; do
    for k in connecting starting; do
        [ "$(grep -c "^home_wait_$k=." "$ROOT/backend/lang_$l.txt")" = 1 ] || fail "text $k in $l"
    done
done
r=$(ask '7";x'); case "$r" in '{"ok":true,"wait":false}') ;; *) fail "odd item: $r" ;; esac
echo "home-wait.sh: ALL PASS"
