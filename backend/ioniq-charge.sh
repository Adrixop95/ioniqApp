#!/bin/sh
# ioniq-charge.sh - Experimental local Start / Stop EV charging via Micom CAN TX.
# Disassembly-verified on Gen5W_L 260820 (TmsRemoteApp + AppHomeScreen):
#   3GEN / E-GMP (IONIQ 5, IONIQ 6, EV6, etc.) via TestCrypto-staged busctl -> com.lge.car.micom:
#     1) IG3 Wakeup ON for BOTH start & stop:
#          /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 1
#          /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 1  (0x04F1 d[1]=0xD7)
#     2) C-CAN 0x039B (TMU_01_200MS) via /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 ...:
#          Start: 0 0 0 64 241 3 16 0 (00 00 00 40 f1 03 10 00), held 6 s (re-asserted at +2 s / +4 s)
#          Stop:  0 0 0 0 0 67 16 0   (00 00 00 00 00 43 10 00), held 0.8 s
#     3) Release IG3 cleanly:
#          SetTMUOBCWakeUp ay 1 0 + SetCANFixedMicomRecv ayiii 2 4 241 12 2 0 (0x04F1 d[1]=0xC7)
#          wait 0.3 s (start) / 1.0 s (stop) -> SetCCANMicomRecv ay 11 3 155 8 0 0 0 0 0 0 0 0
#   2GEN / 2D / PHEV (Kona EV, Niro EV, IONIQ Electric, Inster):
#     - M-CAN 0x0174 IG3 wakeup (TmsRemoteApp 0x163c41):
#         On:    00 04 00 00 00 00 00 00   |   Off:  ff 00 ff ff ff ff ff ff
#     - C-CAN 0x0587 (TmsRemoteApp 0x14b060) + M-CAN 0x0014 (AppHomeScreen PHEVHandle stop fallback):
#         Start: 00 00 80 f1 00 00 00 00 -> release 00 00 00 00 00 00 00 00
#         Stop:  00 00 00 00 10 00 00 00 -> release 00 00 00 00 00 00 00 00
# Usage: ioniq-charge.sh {start|stop}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
BIN="$BASE/bin"
LOGDIR="$BASE/logs"
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

TTY=${IONIQAPP_TTY:-/dev/ttyS1}
TTY_FILE=${IONIQAPP_TTY_FILE:-}
BUSCTL_BIN=${IONIQAPP_BUSCTL_BIN:-/usr/bin/busctl}
BUSCTL_DIR="$RUNDIR/TestCrypto"
BUSCTL_STAGE="$BUSCTL_DIR/TestCrypto"
LOG="$LOGDIR/charge.log"
SETTINGS_FILE="$BASE/settings.conf"
. "${0%/*}/ioniq-lang.sh"
. "${0%/*}/ioniq-vehicle.sh"

# Micom UART wire frames (2D / PHEV): AA 04 00 0B <id_hi> <id_lo> 08 <d0..d7> <xor(bytes[0..14])>
F2_174_ON='\252\004\000\013\001\164\010\000\004\000\000\000\000\000\000\334'
F2_174_OFF='\252\004\000\013\001\164\010\377\000\377\377\377\377\377\377\047'
F2_587_START='\252\004\000\013\005\207\010\000\000\200\361\000\000\000\000\136'
F2_587_STOP='\252\004\000\013\005\207\010\000\000\000\000\020\000\000\000\077'
F2_587_REL='\252\004\000\013\005\207\010\000\000\000\000\000\000\000\000\057'
F2_014_STOP='\252\004\000\013\000\024\010\375\377\377\377\377\377\377\377\273'
F2_014_REL='\252\004\000\013\000\024\010\374\377\377\377\377\377\377\377\272'

log_chg() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

smack_open() {
    command -v chsmack >/dev/null 2>&1 || return 0
    for _p in "$@"; do
        [ -e "$_p" ] && chsmack -a '_' "$_p" 2>/dev/null || true
    done
}

mark_can() {
    [ -x "$BIN/ioniq-canlog.sh" ] && /bin/sh "$BIN/ioniq-canlog.sh" mark "$*" >/dev/null 2>&1 || true
}

ensure_busctl_stage() {
    [ -x "$BUSCTL_STAGE" ] && return 0
    [ -x "$BUSCTL_BIN" ] || return 1
    mkdir -p "$BUSCTL_DIR" 2>/dev/null || return 1
    cp -f "$BUSCTL_BIN" "$BUSCTL_STAGE.tmp" 2>/dev/null || return 1
    chmod 755 "$BUSCTL_DIR" "$BUSCTL_STAGE.tmp" 2>/dev/null || true
    smack_open "$RUNDIR" "$BUSCTL_DIR" "$BUSCTL_STAGE.tmp"
    mv -f "$BUSCTL_STAGE.tmp" "$BUSCTL_STAGE" 2>/dev/null || return 1
    smack_open "$BUSCTL_STAGE"
    return 0
}

micom_call() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        log_chg "MOCK: busctl call com.lge.car.micom $*"
        return 0
    fi
    if [ -n "${IONIQAPP_BUSCTL_BIN:-}" ] && [ -x "$IONIQAPP_BUSCTL_BIN" ]; then
        "$IONIQAPP_BUSCTL_BIN" call com.lge.car.micom "$@" >/dev/null 2>&1
    elif ensure_busctl_stage; then
        "$BUSCTL_STAGE" call com.lge.car.micom "$@" >/dev/null 2>&1
    elif command -v busctl >/dev/null 2>&1; then
        busctl call com.lge.car.micom "$@" >/dev/null 2>&1
    else
        log_chg "ERROR: busctl unavailable for $*"
        return 1
    fi
    _mrc=$?
    [ "$_mrc" -ne 0 ] && log_chg "WARN: busctl $* rc=$_mrc"
    return "$_mrc"
}

ig3_wakeup_3d() {
    _on=$1
    micom_call /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 "$_on" || return 1
    micom_call /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 "$_on" || return 1
    return 0
}

ccan_tx_39b() {
    micom_call /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 3 155 8 "$@"
}

is_positive_ev() {
    detect_vehicle
    case "$VEHICLE_SETTING:$VEHICLE_TYPE" in
        ev:*|auto:ev) return 0 ;;
        *) return 1 ;;
    esac
}

charge_proto() {
    case "${IONIQAPP_CHARGE_PROTO:-}" in
        2d|3d) echo "$IONIQAPP_CHARGE_PROTO"; return ;;
    esac
    if is_inster; then
        echo "2d"
        return
    fi
    _ver=$(cat "${IONIQAPP_SW_VER_FILE:-/etc/version.txt}" /app/etc/version.txt 2>/dev/null | head -n 1 || echo "")
    case "$_ver" in
        OS_E*|DE_E*|AE_E*|AX_E*|SK3_E*)
            echo "2d"
            return
            ;;
    esac
    echo "3d"
}

send_frame() {
    if [ -n "$TTY_FILE" ]; then
        printf "$1" >> "$TTY_FILE" 2>/dev/null || { log_chg "ERROR: write to $TTY_FILE failed"; return 1; }
        return 0
    fi
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || [ ! -c "$TTY" ]; then
        return 0
    fi
    printf "$1" > "$TTY" 2>/dev/null || { log_chg "ERROR: write to $TTY failed"; return 1; }
}

pause_step() {
    _d="${IONIQAPP_CHARGE_DELAY:-$1}"
    [ "$_d" = "0" ] && return 0
    sleep "$_d" 2>/dev/null || sleep 1
}

do_start() {
    if ! is_positive_ev; then
        printf '{"ok":false,"error":"ev_only","message":"%s"}\n' "$(msg charge_ev_only)"
        return 1
    fi
    _proto=$(charge_proto)
    if [ "$_proto" = "2d" ]; then
        send_frame "$F2_174_ON" || { printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        pause_step 0.12
        send_frame "$F2_587_START" || { send_frame "$F2_174_OFF" || true; printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        pause_step 0.25
        send_frame "$F2_587_REL" || true
        send_frame "$F2_174_OFF" || true
        mark_can "charge START (2D): TX 0x0174 ON, 0x0587 start/rel, 0x0174 OFF"
    else
        ig3_wakeup_3d 1 || { printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        pause_step 0.3
        if ! ccan_tx_39b 0 0 0 64 241 3 16 0; then
            ig3_wakeup_3d 0 || true
            ccan_tx_39b 0 0 0 0 0 0 0 0 || true
            printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"
            return 1
        fi
        # Hold 6 s total matching TmsRemoteApp myHyundai AC start (re-assert at +2 s and +4 s)
        pause_step 2
        ccan_tx_39b 0 0 0 64 241 3 16 0 || true
        pause_step 2
        ccan_tx_39b 0 0 0 64 241 3 16 0 || true
        pause_step 2
        ig3_wakeup_3d 0 || true
        pause_step 0.3
        ccan_tx_39b 0 0 0 0 0 0 0 0 || true
        mark_can "charge START (3D): SetTMUOBCWakeUp+0x04F1 IG3 ON, C-CAN 0x039B start 6s, IG3 OFF + C-CAN release"
    fi
    log_chg "START sent (proto=$_proto)"
    printf '{"ok":true,"action":"start","proto":"%s","message":"%s"}\n' "$_proto" "$(msg charge_start_sent)"
    return 0
}

do_stop() {
    if ! is_positive_ev; then
        printf '{"ok":false,"error":"ev_only","message":"%s"}\n' "$(msg charge_ev_only)"
        return 1
    fi
    _proto=$(charge_proto)
    if [ "$_proto" = "2d" ]; then
        send_frame "$F2_174_ON" || { printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        pause_step 0.12
        send_frame "$F2_587_STOP" || { send_frame "$F2_174_OFF" || true; printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        send_frame "$F2_014_STOP" || true
        pause_step 0.25
        send_frame "$F2_587_REL" || true
        send_frame "$F2_014_REL" || true
        send_frame "$F2_174_OFF" || true
        mark_can "charge STOP (2D): TX 0x0174 ON, 0x0587+0x0014 stop/rel, 0x0174 OFF"
    else
        ig3_wakeup_3d 1 || { printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"; return 1; }
        pause_step 0.3
        if ! ccan_tx_39b 0 0 0 0 0 67 16 0; then
            ig3_wakeup_3d 0 || true
            ccan_tx_39b 0 0 0 0 0 0 0 0 || true
            printf '{"ok":false,"error":"tx_failed","message":"%s"}\n' "$(msg charge_tx_failed)"
            return 1
        fi
        # Hold 0.8 s matching TmsRemoteApp myHyundai AC stop, release IG3, wait 1.0 s, clear C-CAN 0x039B
        pause_step 0.8
        ig3_wakeup_3d 0 || true
        pause_step 1
        ccan_tx_39b 0 0 0 0 0 0 0 0 || true
        mark_can "charge STOP (3D): SetTMUOBCWakeUp+0x04F1 IG3 ON, C-CAN 0x039B stop 0.8s, IG3 OFF + C-CAN release"
    fi
    log_chg "STOP sent (proto=$_proto)"
    printf '{"ok":true,"action":"stop","proto":"%s","message":"%s"}\n' "$_proto" "$(msg charge_stop_sent)"
    return 0
}

case "${1:-}" in
    start) do_start ;;
    stop)  do_stop ;;
    *)
        echo "Usage: $0 {start|stop}" >&2
        exit 2
        ;;
esac
