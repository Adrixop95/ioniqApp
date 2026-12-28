#!/bin/sh
# tests/precond-auto.sh - Auto Preconditioning (Google Maps / Apple Maps) toggle,
# /rw_data/om/aa-precond contract, USB pre-existing marker readback, non-EV rejection,
# and boot-time mirror sync.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

BASE="$TMP/base"
RUN="$TMP/run"
IAP2="$TMP/iap2"
OM="$TMP/om"
mkdir -p "$BASE/bin" "$RUN" "$IAP2" "$OM/iap2"
cp "$ROOT"/backend/*.sh "$ROOT"/backend/lang_*.txt "$BASE/bin/"

export IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUN" IONIQAPP_IAP2_RUN="$IAP2" \
    IONIQAPP_OM_DIR="$OM" IONIQAPP_OM_IAP2_DIR="$OM/iap2" IONIQAPP_MOCK=1

ctl() {
    IQ_ACTION=$1 IQ_EXTRA=${2:-} /bin/sh "$BASE/bin/ioniqapp-ctl.sh" </dev/null
}

# 1. Default state (EV vehicle): auto=false, no files
printf 'VEHICLE=ev\n' > "$BASE/settings.conf"
st=$(ctl status)
case "$st" in *'"precond":{"running":false,"auto":false,'*) ;; *) fail "initial status: $st" ;; esac
[ ! -e "$BASE/auto_precond" ] && [ ! -e "$OM/aa-precond" ] || fail "initial files present"

# 2. Pre-existing USB marker /rw_data/om/aa-precond -> status reports auto=true
: > "$OM/aa-precond"
st=$(ctl status)
case "$st" in *'"precond":{"running":false,"auto":true,'*) ;; *) fail "USB marker status: $st" ;; esac

# 3. Toggle OFF clears BOTH /rw_data/om/aa-precond and $BASE/auto_precond
r=$(ctl precond_auto off)
case "$r" in *'"ok":true,"auto":false'*) ;; *) fail "precond_auto off: $r" ;; esac
[ ! -e "$OM/aa-precond" ] && [ ! -e "$BASE/auto_precond" ] || fail "files not removed on off"
st=$(ctl status)
case "$st" in *'"precond":{"running":false,"auto":false,'*) ;; *) fail "status after off: $st" ;; esac

# 4. Toggle ON creates BOTH $BASE/auto_precond=1 and /rw_data/om/aa-precond
r=$(ctl precond_auto on)
case "$r" in *'"ok":true,"auto":true'*) ;; *) fail "precond_auto on: $r" ;; esac
[ "$(cat "$BASE/auto_precond")" = "1" ] || fail "BASE/auto_precond != 1"
[ -f "$OM/aa-precond" ] || fail "OM/aa-precond missing"
st=$(ctl status)
case "$st" in *'"precond":{"running":false,"auto":true,'*) ;; *) fail "status after on: $st" ;; esac

# 5. Boot-time sync restores /rw_data/om/aa-precond if wiped (e.g., bridge reinstall)
rm -f "$OM/aa-precond"
awk '/^    sync_nav_flags\(\) \{/ { f = 1 } f { print } f && /^    \}$/ { exit }' "$ROOT/systemd/ioniqapp-boot.sh" > "$TMP/boot_sync.sh"
(
    BASE="$BASE"
    SETTINGS_FILE="$BASE/settings.conf"
    IONIQAPP_IAP2_RUN="$IAP2"
    IONIQAPP_OM_DIR="$OM"
    export BASE SETTINGS_FILE IONIQAPP_IAP2_RUN IONIQAPP_OM_DIR
    . "$BASE/bin/ioniq-vehicle.sh"
    . "$TMP/boot_sync.sh"
    sync_nav_flags
)
[ -f "$OM/aa-precond" ] || fail "boot sync did not restore OM/aa-precond"

# 6. Numeric 0 / 1 values accepted; bogus value rejected
r=$(ctl precond_auto 0)
case "$r" in *'"ok":true,"auto":false'*) ;; *) fail "precond_auto 0: $r" ;; esac
r=$(ctl precond_auto 1)
case "$r" in *'"ok":true,"auto":true'*) ;; *) fail "precond_auto 1: $r" ;; esac
r=$(ctl precond_auto bogus)
case "$r" in *'"ok":false'*) ;; *) fail "bad precond_auto accepted: $r" ;; esac

# 7. Non-EV vehicle: status reports auto=false, toggle is rejected by require_ev,
# and boot sync does not recreate /rw_data/om/aa-precond
printf 'VEHICLE=other\n' > "$BASE/settings.conf"
st=$(ctl status)
case "$st" in *'"precond":{"running":false,"auto":false,'*) ;; *) fail "non-EV status: $st" ;; esac
r=$(ctl precond_auto on)
case "$r" in *'"ok":false'*) ;; *) fail "non-EV toggle accepted: $r" ;; esac
rm -f "$OM/aa-precond"
(
    BASE="$BASE"
    SETTINGS_FILE="$BASE/settings.conf"
    IONIQAPP_IAP2_RUN="$IAP2"
    IONIQAPP_OM_DIR="$OM"
    export BASE SETTINGS_FILE IONIQAPP_IAP2_RUN IONIQAPP_OM_DIR
    . "$BASE/bin/ioniq-vehicle.sh"
    . "$TMP/boot_sync.sh"
    sync_nav_flags
)
[ ! -e "$OM/aa-precond" ] || fail "non-EV boot sync created OM/aa-precond"

echo "precond-auto.sh: ALL PASS"
