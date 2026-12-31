#!/bin/sh
# ioniq-avatar.sh - own photos in place of the last three built-in profile pictures (#39).
# Slot 1, 2, 3 = profile1, profile2, profile3 (.jpg/.png) on the USB stick = built-in picture 12, 11, 10.
#
# The profile screens and the status bar show pro_ic_detailinfo_<kind>_<number>, each kind in its own size.
# ioniq-avatar makes the photo in these sizes, and changes the one line of the car's QML that picks the
# picture. The changed files are bind-mounted read-only from tmpfs over whatever is there (the stock file or our
# status bar), so '/' is never written, and without photos nothing is changed at all.
# Usage: ioniq-avatar.sh {apply <slot>|restore <slot|all>|list|boot_apply|unhook}
set -u

PATH=$PATH:/usr/sbin:/sbin:/usr/bin:/bin
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUN:-/run/ioniqapp}
SHARE=${IONIQ_AVATAR_SHARE:-/app/share}
MOUNTS=${IONIQ_AVATAR_MOUNTS:-/proc/mounts}
TOOL="$BASE/bin/ioniq-avatar"
KEEP="$BASE/profiles"
LIVE="$RUNDIR/profiles"
LOG="$BASE/logs/avatar.log"
# <kind> <size>: 01, 02 clock and status bar, 03 driver choice, 05, 06 profile overview
KINDS="01 159 02 99 03 183 05 279 06 249"
MARK="// ioniq-avatar"

mkdir -p "$BASE/logs" "$RUNDIR" 2>/dev/null || true

log_av() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

fail() {
    log_av "ERROR: slot ${SLOT:-?}: $1${2:+ ($2)}"
    echo "err:$1"
    exit 1
}

number_of() {
    case "$1" in 1) echo 12 ;; 2) echo 11 ;; 3) echo 10 ;; *) return 1 ;; esac
}

# The QML files that show a profile picture. Looked up once when a photo is set: a search costs time at boot
find_targets() {
    find "$SHARE/AppStandbyClock" "$SHARE/AppHomeScreen" "$SHARE/AppSetup" "$SHARE/Statusbar" -type f \
        \( -name QHMI_ProfileImage.qml -o -name Q_DriverImage.qml \
        -o -name Screen_AppSetting_Profile.qml -o -name Q_AppSetting_Profile_Lv2.qml -o -path "$SHARE/Statusbar/qml_*/main.qml" \) 2>/dev/null | sort
}

# Is our changed file the one on top? Its first line says so
is_hooked() {
    _first=""
    read -r _first < "$1" 2>/dev/null
    case "$_first" in "$MARK"*) return 0 ;; esac
    return 1
}

unhook() {
    [ -s "$KEEP/targets" ] || return 0
    _left=0
    while IFS= read -r _t; do
        [ -f "$_t" ] || continue
        _i=0
        while is_hooked "$_t" && [ "$_i" -lt 5 ]; do
            umount "$_t" 2>/dev/null || umount -l "$_t" 2>/dev/null || break
            _i=$((_i + 1))
        done
        is_hooked "$_t" && _left=1
    done < "$KEEP/targets"
    [ "$_left" = 0 ]
}

# Changes the QML files for the photos there are. Fails when no file could be changed
hook() {
    _slots=""
    for _s in 1 2 3; do
        [ -s "$KEEP/$_s/02.png" ] && _slots="$_slots${_slots:+,}$_s:$(number_of "$_s")"
    done
    [ -n "$_slots" ] || return 0
    rm -rf "$LIVE"
    mkdir -p "$LIVE" || return 1
    set --
    _n=0
    while IFS= read -r _t; do
        _n=$((_n + 1))
        [ -f "$_t" ] && set -- "$@" "$_t" "$LIVE/$_n.qml"
    done < "$KEEP/targets"
    [ $# -gt 0 ] || return 1
    "$TOOL" --hook "file://$KEEP" "$_slots" "$@" 2>> "$LOG" || return 1
    chmod 755 "$LIVE"
    chmod 644 "$LIVE"/*.qml
    chsmack -a '_' "$LIVE" "$LIVE"/*.qml 2>/dev/null || true
    _ok=0
    while [ $# -gt 0 ]; do
        if [ -s "$2" ]; then
            if mount --bind "$2" "$1" 2>> "$LOG"; then
                mount -o remount,ro,bind "$1" 2>/dev/null || true
                _ok=$((_ok + 1))
            else
                log_av "ERROR: mount over $1 failed - it shows the built-in picture"
            fi
        fi
        shift 2
    done
    log_av "photos $_slots in $_ok of $_n QML files"
    [ "$_ok" -gt 0 ]
}

usb_is_ignored() {
    [ -n "${1:-}" ] || return 1
    [ -e "$1/.ioniqapp-ignore" ] || [ -e "$1/ioniqapp-ignore" ] || \
    [ -e "$1/.ioniqapp-ignore.txt" ] || [ -e "$1/ioniqapp-ignore.txt" ]
}

find_photo() {
    awk '$2 ~ "^/media/usb" || $2 ~ "^/run/media" || $2 ~ "^/mnt/usb" {print $2}' "$MOUNTS" 2>/dev/null |
        while IFS= read -r _m; do
            usb_is_ignored "$_m" && continue
            for _f in "$_m"/[Pp][Rr][Oo][Ff][Ii][Ll][Ee]"$1".* "$_m"/*/[Pp][Rr][Oo][Ff][Ii][Ll][Ee]"$1".*; do
                case "$_f" in *.[Jj][Pp][Gg]|*.[Jj][Pp][Ee][Gg]|*.[Pp][Nn][Gg]) ;; *) continue ;; esac
                [ -f "$_f" ] && [ -r "$_f" ] || continue
                printf '%s\n' "$_f"
                break 2
            done
        done
}

do_apply() {
    SLOT=$1
    number_of "$SLOT" >/dev/null || fail bad_slot
    _photo=$(find_photo "$SLOT")
    [ -n "$_photo" ] || fail no_photo
    [ -x "$TOOL" ] || fail missing_tool
    "$TOOL" --check "$_photo" >/dev/null 2>> "$LOG" || fail bad_photo "$_photo"
    _new="$KEEP/.new$SLOT"
    rm -rf "$_new"
    mkdir -p "$_new" || fail write
    unhook || fail unmount
    find_targets > "$KEEP/targets"
    set -- "$_photo"
    for _w in $KINDS; do
        case "$_w" in 0?) _kind=$_w ;; *) set -- "$@" "$_w" "$_new/$_kind.png" ;; esac
    done
    if ! "$TOOL" "$@" 2>> "$LOG"; then
        rm -rf "$_new"
        hook
        fail convert "$_photo"
    fi
    chmod 755 "$KEEP" "$_new" 2>/dev/null
    chmod 644 "$_new"/* "$KEEP/targets" 2>/dev/null
    chsmack -a '_' "$KEEP" "$KEEP/targets" "$_new" "$_new"/* 2>/dev/null || true
    rm -rf "${KEEP:?}/$SLOT"
    mv "$_new" "$KEEP/$SLOT" || fail write
    sync 2>/dev/null || true
    if ! hook; then
        rm -rf "${KEEP:?}/$SLOT"
        fail no_stock
    fi
    log_av "slot $SLOT: $_photo"
    echo "ok:$SLOT"
}

do_restore() {
    for SLOT in $1; do number_of "$SLOT" >/dev/null || fail bad_slot; done
    unhook || fail unmount
    for SLOT in $1; do
        [ -d "$KEEP/$SLOT" ] && log_av "slot $SLOT: built-in picture restored"
        rm -rf "${KEEP:?}/$SLOT"
    done
    if ls "$KEEP"/[123]/02.png >/dev/null 2>&1; then hook; else rm -rf "$KEEP" "$LIVE"; fi
    echo "ok:$1"
}

# "available <0|1>", then "<slot> <kept 0|1> <in use 0|1> <photo on USB>"
do_list() {
    [ -n "$(find_targets | head -n 1)" ] && echo "available 1" || echo "available 0"
    _used=""
    [ -s "$KEEP/targets" ] && while IFS= read -r _t; do
        [ -f "$_t" ] && is_hooked "$_t" && { _used=" ${_first##* }"; break; }
    done < "$KEEP/targets"
    for _s in 1 2 3; do
        _k=0; _u=0
        [ -s "$KEEP/$_s/02.png" ] && _k=1
        case "$_used" in *[\ ,]$_s:*) _u=1 ;; esac
        echo "$_s $_k $_u $(find_photo "$_s")"
    done
}

case "${1:-list}" in
    apply)      do_apply "${2:-}" ;;
    restore)    case "${2:-}" in all) do_restore "1 2 3" ;; *) do_restore "${2:-0}" ;; esac ;;
    boot_apply) unhook && hook || log_av "ERROR: photos are not in use" ;;
    unhook)     unhook ;;
    list)       do_list ;;
    *)          echo "usage: $0 {apply <slot>|restore <slot|all>|list|boot_apply|unhook}" >&2; exit 2 ;;
esac
