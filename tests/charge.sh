#!/bin/sh
# tests/charge.sh - Regression tests for Local Start / Stop EV Charging (#171):
#   - 3D / E-GMP: TestCrypto-staged busctl -> SetTMUOBCWakeUp(1) + SetCANFixedMicomRecv(0x04F1,12,2,1)
#     -> SetCCANMicomRecv(0x039B) start (with re-asserts) or stop -> IG3 OFF -> C-CAN neutral release
#   - 2D / PHEV: Micom UART 0x0174 wakeup + 0x0587 (+ 0x0014 on stop) + XOR checksums
#   - EV-only guard: refuses ICE/HEV/unknown vehicles without transmitting
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

BASE="$TMP/base"
RUN="$TMP/run"
mkdir -p "$BASE/bin" "$BASE/logs" "$RUN"
for f in ioniq-charge.sh ioniq-lang.sh ioniq-vehicle.sh ioniqapp-ctl.sh lang_en.txt; do
    cp "$REPO/backend/$f" "$BASE/bin/"
done
chmod +x "$BASE/bin/"*.sh
printf '8\n' > "$BASE/vehicle_et"

BUSLOG="$TMP/busctl.log"
cat > "$TMP/mock-busctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$BUSLOG"
exit 0
EOF
chmod +x "$TMP/mock-busctl"

export IONIQAPP_BASE="$BASE"
export IONIQAPP_RUNDIR="$RUN"
export IONIQAPP_BUSCTL_BIN="$TMP/mock-busctl"
export IONIQAPP_CHARGE_DELAY=0

# 1. 3D Start Charge: IG3 ON -> 0x039B start (3x: initial + 2 re-asserts) -> IG3 OFF -> 0x039B neutral
: > "$BUSLOG"
res=$(IONIQAPP_CHARGE_PROTO=3d /bin/sh "$BASE/bin/ioniq-charge.sh" start)
printf '%s' "$res" | grep -q '"ok":true' || fail "3D start failed: $res"
printf '%s' "$res" | grep -q '"action":"start"' || fail "3D start missing action: $res"

expected_start="call com.lge.car.micom /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 1
call com.lge.car.micom /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 1
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 64 241 3 16 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 64 241 3 16 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 64 241 3 16 0
call com.lge.car.micom /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 0 0 0 0 0"
got_start=$(cat "$BUSLOG")
[ "$got_start" = "$expected_start" ] || fail "3D start busctl sequence mismatch:\nGOT:\n$got_start\nWANT:\n$expected_start"

# 2. 3D Stop Charge: IG3 ON -> 0x039B stop -> IG3 OFF -> 0x039B neutral
: > "$BUSLOG"
res=$(IONIQAPP_CHARGE_PROTO=3d /bin/sh "$BASE/bin/ioniq-charge.sh" stop)
printf '%s' "$res" | grep -q '"ok":true' || fail "3D stop failed: $res"
printf '%s' "$res" | grep -q '"action":"stop"' || fail "3D stop missing action: $res"

expected_stop="call com.lge.car.micom /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 1
call com.lge.car.micom /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 1
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 0 0 67 16 0
call com.lge.car.micom /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 0
call com.lge.car.micom /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 0 0 0 0 0 0 0 0"
got_stop=$(cat "$BUSLOG")
[ "$got_stop" = "$expected_stop" ] || fail "3D stop busctl sequence mismatch:\nGOT:\n$got_stop\nWANT:\n$expected_stop"

# 3. 2D Start & Stop UART fallback (0x0174 + 0x0587 + 0x0014 on stop)
check_uart() {
    python3 - "$1" "$2" <<'PY'
import sys
raw = open(sys.argv[1], "rb").read()
expected = [bytes.fromhex(h) for h in sys.argv[2].split(",")]
assert len(raw) % 16 == 0 and len(raw) > 0, f"bad uart len {len(raw)}"
frames = [raw[i:i+16] for i in range(0, len(raw), 16)]
for fr in frames:
    x = 0
    for b in fr[:15]:
        x ^= b
    assert x == fr[15], f"bad xor in {fr.hex()}"
for exp in expected:
    assert exp in frames, f"missing {exp.hex()} in {[f.hex() for f in frames]}"
PY
}

rm -f "$TMP/tty2d_start.bin" "$TMP/tty2d_stop.bin"
res=$(IONIQAPP_TTY_FILE="$TMP/tty2d_start.bin" IONIQAPP_CHARGE_PROTO=2d /bin/sh "$BASE/bin/ioniq-charge.sh" start)
printf '%s' "$res" | grep -q '"ok":true' || fail "2D start failed: $res"
check_uart "$TMP/tty2d_start.bin" "aa04000b0174080004000000000000dc,aa04000b058708000080f1000000005e,aa04000b05870800000000000000002f,aa04000b017408ff00ffffffffffff27"

res=$(IONIQAPP_TTY_FILE="$TMP/tty2d_stop.bin" IONIQAPP_CHARGE_PROTO=2d /bin/sh "$BASE/bin/ioniq-charge.sh" stop)
printf '%s' "$res" | grep -q '"ok":true' || fail "2D stop failed: $res"
check_uart "$TMP/tty2d_stop.bin" "aa04000b0174080004000000000000dc,aa04000b05870800000000100000003f,aa04000b001408fdffffffffffffffbb,aa04000b05870800000000000000002f,aa04000b001408fcffffffffffffffba,aa04000b017408ff00ffffffffffff27"

# 4. Non-EV refusal (must emit zero D-Bus or UART traffic)
printf '0\n' > "$BASE/vehicle_et"
: > "$BUSLOG"
if IONIQAPP_CHARGE_PROTO=3d /bin/sh "$BASE/bin/ioniq-charge.sh" start >/dev/null 2>&1; then
    fail "non-EV start must fail"
fi
[ ! -s "$BUSLOG" ] || fail "non-EV start emitted busctl calls"

echo "tests/charge.sh: PASS"
