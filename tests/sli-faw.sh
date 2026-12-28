#!/bin/sh
# tests/sli-faw.sh - Regression tests for Issue #96 (Auto-Disable Forward Attention Warning on Ignition)
# and shared Q_Appsetting_TopBar_New.qml overlay lifecycle with SLI.
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)

cleanup() {
    if [ -f "$TMP/run/sli.pgid" ]; then
        _p=$(cat "$TMP/run/sli.pgid" 2>/dev/null || true)
        [ -n "$_p" ] && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export IONIQAPP_BASE="$TMP/base"
export IONIQAPP_RUNDIR="$TMP/run"
export IONIQAPP_APPSETUP_SHARE="$TMP/appsetup"
export IONIQAPP_VER_DIR="$TMP/ver"
export IONIQAPP_ETC_VER="$TMP/etc-version.txt"
export IONIQAPP_MOUNTS_FILE="$TMP/mounts"
export IONIQAPP_MOCK=1
export IONIQAPP_ALLOW_MOCK_MOUNT=1
mkdir -p "$IONIQAPP_BASE" "$IONIQAPP_RUNDIR" "$IONIQAPP_VER_DIR" \
         "$IONIQAPP_APPSETUP_SHARE/qml_eco3.0/components/mainComponents"
: > "$IONIQAPP_MOUNTS_FILE"

TB="$IONIQAPP_APPSETUP_SHARE/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml"
cat > "$TB" <<'EOF'
import QtQuick 2.0
import AppSetting_Enum 1.0
Item {
    id: rootTopBar
    width: 1920; height: 90
}
EOF
cp "$TB" "$TMP/TopBar.orig"

cat > "$TMP/mock-mount" <<EOF
#!/bin/sh
# mock mount --bind <src> <dst>
src="\$2"; dst="\$3"
cp -f "\$src" "\$dst"
grep -qxF "\$dst" "$IONIQAPP_MOUNTS_FILE" 2>/dev/null || echo "\$dst" >> "$IONIQAPP_MOUNTS_FILE"
EOF
cat > "$TMP/mock-umount" <<EOF
#!/bin/sh
# mock umount [-l] <dst>
[ "\$1" = "-l" ] && shift
dst="\$1"
cp -f "$TMP/TopBar.orig" "\$dst"
grep -vxF "\$dst" "$IONIQAPP_MOUNTS_FILE" > "$IONIQAPP_MOUNTS_FILE.n" 2>/dev/null || : > "$IONIQAPP_MOUNTS_FILE.n"
mv -f "$IONIQAPP_MOUNTS_FILE.n" "$IONIQAPP_MOUNTS_FILE"
EOF
chmod 755 "$TMP/mock-mount" "$TMP/mock-umount"
export IONIQAPP_MOUNT_CMD="$TMP/mock-mount"
export IONIQAPP_UMOUNT_CMD="$TMP/mock-umount"

SLI="$REPO/backend/ioniq-sli.sh"

# 1. Enable FAW alone -> mounts shared TopBar overlay with ioniqFawBridge, starts watcher, writes faw_off:true
OUT=$(sh "$SLI" faw_on)
[ "$OUT" = "on" ] || fail "faw_on returned $OUT"
grep -q 'ioniqFawBridge' "$TB" || fail "faw_on did not mount ioniqFawBridge into TopBar"
grep -q 'Q_Appsetting_TopBar_New.qml' "$IONIQAPP_MOUNTS_FILE" || fail "TopBar not recorded as mounted"
grep -q '"target":"disabled"' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json target should stay disabled"
grep -q '"faw_off":true' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json faw_off should be true"
[ "$(sh "$SLI" watcher_state)" = "running" ] || fail "watcher not running after faw_on"

# 2. Enable SLI oem alongside FAW -> keeps overlay mounted and sets both active
OUT=$(sh "$SLI" oem)
[ "$OUT" = "oem" ] || fail "oem returned $OUT"
grep -q '"target":"auto"' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json target should be auto"
grep -q '"faw_off":true' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json faw_off lost after sli oem"

# 3. Disable SLI while FAW stays ON -> MUST keep TopBar mounted & watcher running
OUT=$(sh "$SLI" off)
[ "$OUT" = "off" ] || fail "sli off returned $OUT"
grep -q 'ioniqFawBridge' "$TB" || fail "sli off unmounted TopBar while FAW is still enabled"
[ "$(sh "$SLI" watcher_state)" = "running" ] || fail "sli off stopped watcher while FAW is still enabled"
grep -q '"target":"disabled"' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json target should be disabled"
grep -q '"faw_off":true' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json faw_off should stay true"

# 4. Disable FAW while SLI is OFF -> unmounts TopBar and stops watcher cleanly
OUT=$(sh "$SLI" faw_off)
[ "$OUT" = "off" ] || fail "faw_off returned $OUT"
! grep -q 'ioniqFawBridge' "$TB" || fail "faw_off left TopBar mounted when both SLI & FAW are off"
[ "$(sh "$SLI" watcher_state)" = "stopped" ] || fail "watcher still running when both SLI & FAW are off"
grep -q '"faw_off":false' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json faw_off should be false"

# 5. Pre-reboot CAN fallback verification (mock busctl, TopBar NOT live)
BUS_LOG="$TMP/busctl.log"
cat > "$TMP/mock-busctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$BUS_LOG"
EOF
chmod 755 "$TMP/mock-busctl"
export IONIQAPP_BUSCTL_BIN="$TMP/mock-busctl"

# 5a. Hyundai Inster (AX_E, 2D/3DLow) -> 0x00DB d3=0x40 (64) + zero release
: > "$BUS_LOG"
printf 'AX_E.EUR.S5W_L.001.001.260820\n' > "$IONIQAPP_ETC_VER"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force)
[ "$RES" = "ok:can_00db" ] || fail "Inster FAW fallback expected ok:can_00db, got $RES"
grep -q 'SetUSMInitialRequest' "$BUS_LOG" || fail "missing SetUSMInitialRequest"
grep -q 'SetCANMicomRecv ay 11 0 219 8 0 0 0 64 0 0 0 0' "$BUS_LOG" || fail "missing 0x00DB OFF pulse: $(cat "$BUS_LOG")"
grep -q 'SetCANMicomRecv ay 11 0 219 8 0 0 0 0 0 0 0 0' "$BUS_LOG" || fail "missing 0x00DB zero-release pulse: $(cat "$BUS_LOG")"

# 5b. Hyundai IONIQ 6 (CE_E, 3DHigh/H3rd) -> 0x04C2 d3=0x01 + zero release
: > "$BUS_LOG"
printf 'CE_E.EUR.S5W_L.001.001.260820\n' > "$IONIQAPP_ETC_VER"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force)
[ "$RES" = "ok:can_04c2" ] || fail "IONIQ 6 FAW fallback expected ok:can_04c2, got $RES"
grep -q 'SetCANMicomRecv ay 11 4 194 8 0 0 0 1 0 0 0 0' "$BUS_LOG" || fail "missing 0x04C2 OFF pulse: $(cat "$BUS_LOG")"
grep -q 'SetCANMicomRecv ay 11 4 194 8 0 0 0 0 0 0 0 0' "$BUS_LOG" || fail "missing 0x04C2 zero-release pulse: $(cat "$BUS_LOG")"

# 5c. TopBar LIVE + known Inster (AX_E) MUST STILL transmit direct 0x00DB OFF CAN pulse (#96)
: > "$BUS_LOG"
printf 'AX_E.EUR.S5W_L.001.001.260820\n' > "$IONIQAPP_ETC_VER"
printf '1\n' > "$IONIQAPP_RUNDIR/sli.topbar_live"
echo "$TB" >> "$IONIQAPP_MOUNTS_FILE"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force)
[ "$RES" = "ok:can_00db" ] || fail "topbar_live Inster expected ok:can_00db, got $RES"
grep -q 'SetCANMicomRecv ay 11 0 219 8 0 0 0 64 0 0 0 0' "$BUS_LOG" || fail "topbar_live skipped 0x00DB OFF pulse: $(cat "$BUS_LOG")"
grep -q 'SetCANMicomRecv ay 11 0 219 8 0 0 0 0 0 0 0 0' "$BUS_LOG" || fail "topbar_live skipped 0x00DB zero-release pulse: $(cat "$BUS_LOG")"

# 5d. Unknown model + TopBar LIVE -> zero SetCANMicomRecv frames, returns ok:oem_bridge
: > "$BUS_LOG"
printf 'ZZ_E.EUR.S5W_L.001.001.260820\n' > "$IONIQAPP_ETC_VER"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force)
[ "$RES" = "ok:oem_bridge" ] || fail "unknown model with topbar_live expected ok:oem_bridge, got $RES"
! grep -q 'SetCANMicomRecv' "$BUS_LOG" || fail "unknown model must not transmit raw CAN: $(cat "$BUS_LOG")"

# 5e. Unknown model + TopBar NOT live -> zero SetCANMicomRecv frames, returns ok:needs_reboot
rm -f "$IONIQAPP_RUNDIR/sli.topbar_live"
: > "$IONIQAPP_MOUNTS_FILE"
: > "$BUS_LOG"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force)
[ "$RES" = "ok:needs_reboot" ] || fail "unknown model expected ok:needs_reboot, got $RES"
! grep -q 'SetCANMicomRecv' "$BUS_LOG" || fail "unknown model must not transmit raw CAN: $(cat "$BUS_LOG")"

# 5f. the car refuses the frames -> not "ok", and not remembered as sent
printf 'AX_E.EUR.S5W_L.001.001.260820\n' > "$IONIQAPP_ETC_VER"
printf '#!/bin/sh\nexit 1\n' > "$TMP/mock-busctl"
cp "$TMP/mock-busctl" "$IONIQAPP_RUNDIR/AppHomeScreen"; rm -f "$IONIQAPP_RUNDIR/faw.last"
RES=$(IONIQAPP_ALLOW_MOCK_CAN=1 sh "$SLI" faw_trigger --force || true)
[ "$RES" = "err:not_sent" ] || fail "refused FAW frames expected err:not_sent, got $RES"
[ ! -e "$IONIQAPP_RUNDIR/faw.last" ] || fail "refused FAW frames remembered as sent"

# 6. ioniqapp-ctl.sh faw_set / faw_trigger / status JSON
CTL="$REPO/backend/ioniqapp-ctl.sh"
R1=$(IONIQAPP_BASE="$IONIQAPP_BASE" IONIQAPP_RUNDIR="$IONIQAPP_RUNDIR" IONIQAPP_MOCK=1 IQ_EXTRA=on sh "$CTL" faw_set)
case "$R1" in
    *'"ok":true,"enabled":true'*) ;;
    *) fail "ctl faw_set on failed: $R1" ;;
esac
ST=$(IONIQAPP_BASE="$IONIQAPP_BASE" IONIQAPP_RUNDIR="$IONIQAPP_RUNDIR" IONIQAPP_MOCK=1 sh "$CTL" status)
case "$ST" in
    *'"faw":{"enabled":true,"last_event":"'*) ;;
    *) fail "status JSON missing faw enabled: $ST" ;;
esac
R2=$(IONIQAPP_BASE="$IONIQAPP_BASE" IONIQAPP_RUNDIR="$IONIQAPP_RUNDIR" IONIQAPP_MOCK=1 sh "$CTL" faw_trigger)
case "$R2" in
    *'"ok":true,"result":"ok:mock"'*) ;;
    *) fail "ctl faw_trigger failed: $R2" ;;
esac
R3=$(IONIQAPP_BASE="$IONIQAPP_BASE" IONIQAPP_RUNDIR="$IONIQAPP_RUNDIR" IONIQAPP_MOCK=1 IQ_EXTRA=off sh "$CTL" faw_set)
case "$R3" in
    *'"ok":true,"enabled":false'*) ;;
    *) fail "ctl faw_set off failed: $R3" ;;
esac

sh "$SLI" stop >/dev/null 2>&1 || true
echo "sli-faw.sh: ALL PASS"
