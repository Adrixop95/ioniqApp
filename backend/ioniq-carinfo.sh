#!/bin/sh
# ioniq-carinfo.sh - Starts and stops ioniq-carinfo, the CAN reader behind the side panel (IoniqFuelPanel.qml)
# and the service reminder on petrol, diesel and hybrid cars.
#
# It runs only on cars without EV features, and only while the panel is on ($BASE/fuelpanel_slot = compass | clock)
# or a service reminder is set or the drive history is on (SERVICE_KM, DRIVE_LOG in settings.conf). Electric cars use ioniq-evpanel.sh instead; both
# serve /tmp/ioniq_panel, so only one of them may run.
#
# Usage: ioniq-carinfo.sh {start|stop|restart|state|remind <km>}
#   start   starts the reader when it is needed, stops it when it no longer is
#   remind  shows the service pop-up (called by ioniq-carinfo; a negative number = overdue)
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR=/tmp
B=${IONIQ_PANELBOX:-/tmp/ioniq_panel}
LOGDIR="$BASE/logs"
mkdir -p "$LOGDIR" 2>/dev/null || LOGDIR=/tmp
LOG="$LOGDIR/carinfo.log"
PIDF="$RUNDIR/carinfo.pid"
SETTINGS_FILE="$BASE/settings.conf"
SELF_DIR=${0%/*}
BIN="$BASE/bin/ioniq-carinfo"
EVP="$SELF_DIR/ioniq-evpanel.sh"
. "$SELF_DIR/ioniq-lang.sh"
. "$SELF_DIR/ioniq-vehicle.sh"

log() {
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 32768 ]; then
        tail -n 100 "$LOG" > "$LOG.n" 2>/dev/null && mv -f "$LOG.n" "$LOG" 2>/dev/null
    fi
    printf '[%s] %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

# needed: does this car use the reader with the current settings?
needed() {
    _slot=$(tr -d '\r\n ' 2>/dev/null < "$BASE/fuelpanel_slot" || echo "")
    _km=$(sed -n 's/^SERVICE_KM=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r ' | sed -n '1p')
    _dl=$(sed -n 's/^DRIVE_LOG=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r ' | sed -n '1p')
    case "$_slot:$_km:$_dl" in
        compass:*|clock:*|*:500:*|*:1000:*|*:2000:*|*:on) ;;
        *) return 1 ;;
    esac
    ! has_ev_features
}

is_reader() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$1" 2>/dev/null || return 1
    [ -r "/proc/$1/cmdline" ] || return 0
    tr '\0' ' ' 2>/dev/null < "/proc/$1/cmdline" | grep -q 'ioniq-carinfo run'
}

# Every running reader, also one whose pid file is gone
readers() {
    _seen=" "
    for _p in $(cat "$PIDF" 2>/dev/null) $(pidof ioniq-carinfo 2>/dev/null); do
        case "$_seen" in *" $_p "*) continue ;; esac
        is_reader "$_p" && { echo "$_p"; _seen="$_seen$_p "; }
    done
}

ev_box_running() {
    pgrep -f 'ioniq-evpanel\.sh box' >/dev/null 2>&1
}

# A car counts as electric until Hyundai's apps have told its type, so the EV feeder can still be running here.
# It must be gone before the reader makes its own box, or it deletes or overwrites it.
stop_ev_box() {
    ev_box_running || return 0
    [ -f "$EVP" ] && /bin/sh "$EVP" stop >/dev/null 2>&1
    _i=0
    while ev_box_running; do
        if [ "$_i" -ge 30 ]; then
            pkill -9 -f 'ioniq-evpanel\.sh box' 2>/dev/null || true
            break
        fi
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    log "stopped the EV panel feeder"
}

do_stop() {
    _pids=$(readers)
    rm -f "$PIDF" 2>/dev/null || true
    [ -n "$_pids" ] || return 0
    # shellcheck disable=SC2086
    kill -TERM $_pids 2>/dev/null || true
    _i=0
    while [ "$_i" -lt 30 ]; do
        _left=""
        for _p in $_pids; do is_reader "$_p" && _left="$_left $_p"; done
        [ -n "$_left" ] || break
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    # shellcheck disable=SC2086
    [ -z "$_left" ] || kill -9 $_left 2>/dev/null || true
    rm -rf "$B" 2>/dev/null || true
    log "stopped${_left:+ (killed)}"
    return 0
}

do_start() {
    needed || { do_stop; return 0; }
    [ -x "$BIN" ] || { log "not started: $BIN is missing"; return 0; }
    [ -z "$(readers)" ] || return 0
    stop_ev_box
    export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUNDIR" IONIQ_PANELBOX="$B"
    if command -v setsid >/dev/null 2>&1; then
        setsid "$BIN" run </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    else
        nohup "$BIN" run </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    fi
    _p=$!
    echo "$_p" > "$PIDF" 2>/dev/null || true
    # Until setsid has become the reader, a second start or "state" would not recognise it
    _i=0
    while ! is_reader "$_p" && kill -0 "$_p" 2>/dev/null && [ "$_i" -lt 10 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    log "started pid=$_p slot=${_slot:-off} service_km=${_km:-off} drives=${_dl:-off}"
    return 0
}

do_remind() {
    _n=${1#-}
    case "$_n" in
        ''|*[!0-9]*|???????*) echo "bad km" >&2; return 2 ;;
    esac
    # The engine can be on before Hyundai's session is up; ioniq-popup.sh would then show nothing
    _i=0
    while [ ! -s /tmp/session_appmgr.env ] && [ ! -s /tmp/session_appmgr ] && [ "$_i" -lt "${IQ_SESSION_WAIT:-60}" ]; do
        sleep 1
        _i=$((_i + 1))
    done
    case "$1" in
        -*) _body=$(msg service_popup_overdue "$_n") ;;
        *)  _body=$(msg service_popup_due "$_n") ;;
    esac
    log "service reminder: $1 km"
    IQ_POPUP_WAIT=30 /bin/sh "$SELF_DIR/ioniq-popup.sh" "$(msg service_popup_title)" "$_body" 9000 >/dev/null 2>&1
}

case "${1:-state}" in
    start)   do_start ;;
    stop)    do_stop ;;
    restart) do_stop; do_start ;;
    state)   [ -n "$(readers)" ] && echo "running" || echo "stopped" ;;
    remind)  do_remind "${2:-}" ;;
    *)       echo "Usage: $0 {start|stop|restart|state|remind <km>}" >&2; exit 2 ;;
esac
