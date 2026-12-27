#!/bin/sh
# Regression test for ioniq-fastboot.sh A/B navigation slot detection (/navi & /navi2 via /update/activeNaviPath, issue #27)
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
FB="$REPO_DIR/backend/ioniq-fastboot.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/navi/Bin" "$TMP/navi2/Bin" "$TMP/update" "$TMP/base" "$TMP/bin"
printf 'bin1' > "$TMP/navi/Bin/AppNavi"
printf 'sig1' > "$TMP/navi/Bin/AppNavi.sign"
printf 'bin2' > "$TMP/navi2/Bin/AppNavi"
printf 'sig2' > "$TMP/navi2/Bin/AppNavi.sign"
chmod 755 "$TMP/navi/Bin/AppNavi" "$TMP/navi2/Bin/AppNavi"

# Source helper functions without executing the CLI case statement by extracting up to `case "${1:-state}" in`
sed '/^case "\${1:-state}" in$/,$d' "$FB" > "$TMP/fb_funcs.sh"

# 1. Default without /update/activeNaviPath selects first existing slot (/navi/Bin/AppNavi)
OUT1=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT1" = "$TMP/navi/Bin/AppNavi" ] || { echo "FAIL 1: got $OUT1" >&2; exit 1; }

# 2. /update/activeNaviPath pointing to /navi2/Bin/AppNavi selects slot B even when /navi/Bin/AppNavi also exists
printf '%s\r\n' "$TMP/navi2/Bin/AppNavi" > "$TMP/update/activeNaviPath"
OUT2=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT2" = "$TMP/navi2/Bin/AppNavi" ] || { echo "FAIL 2: got $OUT2" >&2; exit 1; }

# 3. Before /navi2 mounts at t=2..5s, configured /update/activeNaviPath still holds target on /navi2/Bin/AppNavi
#    so hide_navi does not falsely declare success after only binding inactive /navi/Bin/AppNavi.sign
rm -f "$TMP/navi2/Bin/AppNavi" "$TMP/navi2/Bin/AppNavi.sign"
OUT3=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT3" = "$TMP/navi2/Bin/AppNavi" ] || { echo "FAIL 3: got $OUT3" >&2; exit 1; }

# 4. release_navi_and_launch passes the active /navi2/Bin/AppNavi path to com.lge.avn.applauncher.request.launch
printf 'bin2' > "$TMP/navi2/Bin/AppNavi"
chmod 755 "$TMP/navi2/Bin/AppNavi"
cat > "$TMP/bin/dbus-send" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/dbus.calls"
if [ ! -f "$TMP/navi.started" ]; then
    : > "$TMP/navi.started"
fi
echo "method return"
EOF
cat > "$TMP/bin/pidof" <<EOF
#!/bin/sh
if [ "\$1" = "AppNavi" ] && [ -f "$TMP/navi.started" ]; then
    echo 6390
    exit 0
fi
exit 1
EOF
chmod 755 "$TMP/bin/dbus-send" "$TMP/bin/pidof"

DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake" \
    IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; PATH="'"$TMP/bin"':$PATH"; export PATH; HELD="'"$TMP/held"'"; : > "$HELD"; release_navi_and_launch'

grep -qF "com.lge.avn.applauncher.request.launch int32:30 string:AppNavi string:$TMP/navi2/Bin/AppNavi" "$TMP/dbus.calls" || {
    echo "FAIL 4: unexpected dbus calls:" >&2
    cat "$TMP/dbus.calls" >&2
    exit 1
}
[ ! -e "$TMP/held" ] || { echo "FAIL 4: HELD marker not cleaned up" >&2; exit 1; }

# 5. Regression test for Issue #30: AppHomeScreen nice -5 boost MUST be restored to 0 immediately at Home ready
#    (NOT left at -5 until release_navi_and_launch), and AppProjection / AppSetup must never be deprioritized.
mkdir -p "$TMP/run5" "$TMP/bin5"
cat > "$TMP/bin5/pidof" <<'EOF'
#!/bin/sh
case "$1" in
    AppHomeScreen) echo 101 ;;
    AppProjection) echo 102 ;;
    AppSetup)      echo 103 ;;
    TmsGuiApp)     echo 104 ;;
    weston)        echo 105 ;;
    *)             exit 1 ;;
esac
EOF
cat > "$TMP/bin5/renice" <<EOF
#!/bin/sh
echo "renice \$*" >> "$TMP/renice5.log"
EOF
cat > "$TMP/bin5/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP/bin5/dbus-monitor" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$TMP/bin5/pidof" "$TMP/bin5/renice" "$TMP/bin5/sleep" "$TMP/bin5/dbus-monitor"
: > "$TMP/prio5.log"
: > "$TMP/renice5.log"
echo 0 > "$TMP/tick5"

DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake" \
    IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '
        . "'"$TMP/fb_funcs.sh"'"
        PATH="'"$TMP/bin5"':$PATH"; export PATH
        RUNDIR="'"$TMP/run5"'"
        MON="$RUNDIR/fastboot.mon"
        PIDF="$RUNDIR/fastboot.pid"
        HOMEUP="$RUNDIR/homeup"
        ALT_HOMEUP="$RUNDIR/alt_homeup"
        HELD="$RUNDIR/held"
        LOG="'"$TMP/base/logs/fast-boot.log"'"
        active_sign_bound() { return 0; }
        any_navi_bound() { return 0; }
        navi_pid() { echo ""; }
        unmount_navi_binds() { :; }
        setprio() { echo "setprio $1 $2 $3" >> "'"$TMP/prio5.log"'"; }
        launcher_call() {
            cp "'"$TMP/prio5.log"'" "'"$TMP/at_home_ready_prio5.log"'"
            cp "'"$TMP/renice5.log"'" "'"$TMP/at_home_ready_renice5.log"'"
            echo "HOME_READY_LAUNCHED" >> "'"$TMP/prio5.log"'"
            echo "method return"
        }
        upn() {
            _t=$(cat "'"$TMP/tick5"'")
            _t=$((_t + 1))
            echo "$_t" > "'"$TMP/tick5"'"
            case "$_t" in
                1) echo 19 ;;
                2) printf "3 29\n" > "$HOMEUP"; echo 29 ;;
                3) echo 45 ;;
                *) echo 68 ;;
            esac
        }
        release_navi_and_launch() {
            echo "RELEASE_CALLED" >> "'"$TMP/prio5.log"'"
            restore_all_prios
        }
        run_late
    '

# Before Home ready: AppHomeScreen (101) was boosted to -5, TmsGuiApp (104) mildly lowered to +3
grep -q '^setprio 101 0 -5$' "$TMP/at_home_ready_prio5.log" || {
    echo "FAIL 5a: AppHomeScreen was not boosted to -5 before Home ready" >&2
    cat "$TMP/at_home_ready_prio5.log" >&2
    exit 1
}
# Immediately at Home ready (BEFORE launcher_call / release_navi_and_launch): AppHomeScreen restored to 0!
grep -q '^setprio 101 -5 0$' "$TMP/at_home_ready_prio5.log" || {
    echo "FAIL 5b: AppHomeScreen nice -5 was NOT restored to 0 immediately at Home ready!" >&2
    cat "$TMP/at_home_ready_prio5.log" >&2
    exit 1
}
# run_late shell itself restored from -15 to 0 at Home ready
grep -q '^renice 0 -p ' "$TMP/at_home_ready_renice5.log" || {
    echo "FAIL 5c: run_late shell was NOT restored to nice 0 at Home ready!" >&2
    cat "$TMP/at_home_ready_renice5.log" >&2
    exit 1
}
# AppProjection (102) and AppSetup (103) must NEVER be touched (never deprioritized!)
if grep -qE '^setprio (102|103) ' "$TMP/prio5.log"; then
    echo "FAIL 5d: AppProjection (102) or AppSetup (103) was deprioritized during Fast Boot!" >&2
    cat "$TMP/prio5.log" >&2
    exit 1
fi
# AppHomeScreen must NOT be re-boosted after Home ready
BOOST_CNT=$(grep -c '^setprio 101 0 -5$' "$TMP/prio5.log" || echo 0)
[ "$BOOST_CNT" = "1" ] || {
    echo "FAIL 5e: AppHomeScreen was boosted $BOOST_CNT times (expected 1)" >&2
    cat "$TMP/prio5.log" >&2
    exit 1
}
# Sanity: release_navi_and_launch ran after Home ready
grep -q '^RELEASE_CALLED$' "$TMP/prio5.log" || {
    echo "FAIL 5f: release_navi_and_launch was not reached" >&2
    cat "$TMP/prio5.log" >&2
    exit 1
}

echo "fastboot A/B navigation slot + priority tests passed"
