#!/bin/sh
# tests/evpanel.sh - Regression tests for Split-Screen EV Panel (#55 fast visible updates,
# #56 preserving graph history across >40 s off-screen keeper restarts, and clean stop reset).
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
BOX_PID=""

cleanup() {
    if [ -n "$BOX_PID" ]; then
        kill "$BOX_PID" 2>/dev/null || true
    fi
    if [ -f "$TMP/evstats/pid" ]; then
        _kp=$(cat "$TMP/evstats/pid" 2>/dev/null || true)
        [ -n "$_kp" ] && { kill -TERM "-$_kp" 2>/dev/null || kill "$_kp" 2>/dev/null || true; }
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export IONIQAPP_BASE="$TMP/base"
export IONIQAPP_DLTDIR="$TMP/dlt"
export IONIQ_EVSTATS_TMP="$TMP/evstats"
export IONIQ_PANELBOX="$TMP/box"
export IONIQAPP_BRIDGE_RUN="$TMP/bridge"
mkdir -p "$IONIQAPP_BASE" "$IONIQAPP_DLTDIR" "$IONIQ_EVSTATS_TMP" "$IONIQ_PANELBOX" "$IONIQAPP_BRIDGE_RUN"

# Minimal synthetic DLT trace producing soc=, kw=, ph=, kh= through the real digest pipeline
NOW_STAMP=$(date +%Y%m%d_%H%M%S)
cat > "$IONIQAPP_DLTDIR/dlt_offlinetrace.${NOW_STAMP}.dlt" <<'EOF'
debugCANFrame CAN ID: 0x2fc, Data: 00 00 18 00 00 00 00 a0
debugCANFrame CAN ID: 0x25c, Data: 00 00 00 00 e8 03 00 00
debugCANFrame CAN ID: 0x227, Data: 00 0a 00 00 00 00 00 00
debugCANFrame CAN ID: 0x253, Data: 00 00 00 00 00 0f 00 00
debugCANFrame CAN ID: 0x25c, Data: 00 00 00 00 b6 03 00 00
debugCANFrame CAN ID: 0x227, Data: 00 14 00 00 00 00 00 00
debugCANFrame CAN ID: 0x253, Data: 00 00 00 00 00 12 00 00
EOF

EV="$REPO/backend/ioniq-evpanel.sh"

# 1. Verify `once` produces real telemetry + power history (ph=)
ONCE_OUT=$(sh "$EV" once)
case "$ONCE_OUT" in
    *"soc=80"*) ;;
    *) fail "once did not decode soc=80: $ONCE_OUT" ;;
esac
case "$ONCE_OUT" in
    *"ph="*) ;;
    *) fail "once did not emit ph= graph series: $ONCE_OUT" ;;
esac

# 2. Issue #55: `box` writes initial line with slow mode (no $FAST), then visible poll (`see.png`)
#    writes in fast mode ($FAST created) so keeper switches to the 3 s update cadence.
sh "$EV" box >/dev/null 2>&1 &
BOX_PID=$!

_w=0
while [ ! -s "$IONIQ_PANELBOX/line" ] && [ "$_w" -lt 40 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
[ -s "$IONIQ_PANELBOX/line" ] || fail "box did not write initial line"
[ ! -f "$IONIQ_EVSTATS_TMP/fast" ] || fail "initial hidden box line should stay slow (must not create \$FAST)"

# Simulate widget becoming visible (IoniqSplitPanel.qml writing see.png)
printf 'PNG' > "$IONIQ_PANELBOX/see.png"
_w=0
while [ ! -f "$IONIQ_EVSTATS_TMP/fast" ] && [ "$_w" -lt 40 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
[ -f "$IONIQ_EVSTATS_TMP/fast" ] || fail "visible see.png poll did not create \$FAST for 3 s keeper cadence (#55)"

# Stop box and reset so step 3 starts keeper in fast mode cleanly (no 10 s slow sleep)
kill "$BOX_PID" 2>/dev/null || true
wait "$BOX_PID" 2>/dev/null || true
BOX_PID=""
sh "$EV" stop
[ ! -e "$IONIQ_EVSTATS_TMP/state" ] || fail "stop did not clear state"
[ ! -e "$IONIQ_EVSTATS_TMP/line" ] || fail "stop did not clear line"

# 3. Issue #56: start keeper via fast `get`, let it settle to scan=0 with ph=,
#    simulate keeper exiting after >40 s off-screen, then verify returning (`get`)
#    preserves $OUT (ph= intact, NO scan=1 wipe) while respawning keeper.
COLD_LINE=$(sh "$EV" get)
case "$COLD_LINE" in
    *"scan=1"*|*"ph="*) ;;
    *) fail "unexpected cold start output: $COLD_LINE" ;;
esac

_w=0
while [ "$_w" -lt 100 ]; do
    if [ -s "$IONIQ_EVSTATS_TMP/state" ] && [ -s "$IONIQ_EVSTATS_TMP/line" ] && grep -q 'scan=0' "$IONIQ_EVSTATS_TMP/line" && grep -q 'ph=' "$IONIQ_EVSTATS_TMP/line"; then
        break
    fi
    sleep 0.1 2>/dev/null || sleep 1
    _w=$((_w + 1))
done
[ -s "$IONIQ_EVSTATS_TMP/state" ] || fail "keeper did not write state file"
[ -s "$IONIQ_EVSTATS_TMP/line" ] || fail "keeper did not write line file"
grep -q 'scan=0' "$IONIQ_EVSTATS_TMP/line" || fail "keeper did not settle to scan=0"
grep -q 'ph=' "$IONIQ_EVSTATS_TMP/line" || fail "keeper line missing ph= before idle exit"

OLD_PID=$(cat "$IONIQ_EVSTATS_TMP/pid" 2>/dev/null || true)
if [ -n "$OLD_PID" ]; then
    kill "$OLD_PID" 2>/dev/null || true
    sleep 0.2 2>/dev/null || sleep 1
fi
rm -f "$IONIQ_EVSTATS_TMP/pid"

RETURN_LINE=$(sh "$EV" get)
case "$RETURN_LINE" in
    *"scan=1"*) fail "returning after keeper exit emitted scan=1 wipe (#56): $RETURN_LINE" ;;
esac
case "$RETURN_LINE" in
    *"ph="*) ;;
    *) fail "returning after keeper exit lost ph= graph data (#56): $RETURN_LINE" ;;
esac
[ -s "$IONIQ_EVSTATS_TMP/pid" ] || fail "get did not respawn keeper after idle exit"

# 4. Clean stop so background keeper exits before trap cleanup
sh "$EV" stop
[ ! -e "$IONIQ_EVSTATS_TMP/state" ] || fail "final stop did not clear state"
[ ! -e "$IONIQ_EVSTATS_TMP/line" ] || fail "final stop did not clear line"

echo "evpanel.sh: ALL PASS"
