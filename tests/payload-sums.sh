#!/bin/sh
# Regression test for deploy/payload.sh SHA256SUMS verification (#40):
#   1. Clean ioniqapp/SHA256SUMS passes (+ ignores macOS ._* AppleDouble files)
#   2. CRLF + UTF-8 BOM in ioniqapp/SHA256SUMS passes
#   3. 0-byte ioniqapp/SHA256SUMS falls back to root SHA256SUMS safely
#   4. Unlisted extra binary in ioniqapp/bin/ is refused fail-closed
#   5. Tampered binary is refused fail-closed
#   6. 0-byte ioniqapp/SHA256SUMS with no root SHA256SUMS writes IONIQAPP-INSTALL-FAILED.txt & calls popup
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

sha256_gen() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

APPSHARE="$TMP/appshare"
RWDATA="$TMP/rw_data"
USB="$TMP/usb"
mkdir -p "$APPSHARE" "$RWDATA" "$USB/ioniqapp/bin" "$USB/ioniqapp/ui" "$USB/ioniqapp/systemd"

cp "$ROOT/deploy/payload.sh" "$USB/payload.sh"
cp "$ROOT/deploy/payload.sh" "$USB/ioniqapp/payload.sh"
for f in ioniqappd ioniqtermd ioniq-qmlpatch ioniqapp-ctl.sh ioniqapp-boot.sh; do
    printf '#!/bin/sh\nexit 0\n' > "$USB/ioniqapp/bin/$f"
done
cat > "$USB/ioniqapp/bin/ioniq-popup.sh" <<EOF
#!/bin/sh
printf '%s | %s\n' "\$1" "\$2" >> "$TMP/popup.calls"
EOF
chmod 755 "$USB/ioniqapp/bin/ioniq-popup.sh"
printf 'Item {}\n' > "$USB/ioniqapp/ui/IoniqControlApp.qml"
printf '[Unit]\n' > "$USB/ioniqapp/systemd/ioniqapp.service"
printf '1\n' > "$USB/deploy-all"

( cd "$USB/ioniqapp" && find payload.sh bin ui systemd -type f | sort | xargs sh -c 'if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi' _ > SHA256SUMS )
( cd "$USB" && find ioniqapp -type f ! -name SHA256SUMS | sort | xargs sh -c 'if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi' _ > SHA256SUMS )

run_check() {
    IONIQ_TEST_APPSHARE="$APPSHARE" IONIQ_TEST_RWDATA="$RWDATA" IONIQ_TEST_SUMS_ONLY=1 \
        /bin/sh "$USB/payload.sh" "$USB"
}

# 1. Clean ioniqapp/SHA256SUMS + macOS AppleDouble ._* file ignored
printf 'appledouble' > "$USB/ioniqapp/bin/._ioniqappd"
run_check || fail "clean SHA256SUMS with ._* file failed"
rm -f "$USB/ioniqapp/bin/._ioniqappd"

# 2. UTF-8 BOM + CRLF line endings in ioniqapp/SHA256SUMS
cp "$USB/ioniqapp/SHA256SUMS" "$TMP/orig.sums"
{
    printf '\357\273\277'
    awk '{ printf "%s\r\n", $0 }' "$TMP/orig.sums"
} > "$USB/ioniqapp/SHA256SUMS"
run_check || fail "UTF-8 BOM + CRLF SHA256SUMS failed"

# 3. 0-byte ioniqapp/SHA256SUMS falls back to root SHA256SUMS
: > "$USB/ioniqapp/SHA256SUMS"
run_check || fail "0-byte ioniqapp/SHA256SUMS -> root SHA256SUMS fallback failed"
grep -q "root SHA256SUMS fallback" "$USB/IONIQAPP-INSTALL.log" || fail "missing root fallback log line"

# 4. Unlisted extra file under ioniqapp/bin/ MUST fail closed
printf 'evil\n' > "$USB/ioniqapp/bin/unlisted.sh"
if run_check; then
    fail "unlisted file in ioniqapp/bin/ should have failed closed"
fi
rm -f "$USB/ioniqapp/bin/unlisted.sh" "$USB/IONIQAPP-INSTALL-FAILED.txt"

# 5. Tampered binary MUST fail closed
cp "$TMP/orig.sums" "$USB/ioniqapp/SHA256SUMS"
printf 'tampered\n' >> "$USB/ioniqapp/ui/IoniqControlApp.qml"
if run_check; then
    fail "tampered IoniqControlApp.qml should have failed closed"
fi
printf 'Item {}\n' > "$USB/ioniqapp/ui/IoniqControlApp.qml"
rm -f "$USB/IONIQAPP-INSTALL-FAILED.txt"

# 6. 0-byte ioniqapp/SHA256SUMS AND missing root SHA256SUMS writes IONIQAPP-INSTALL-FAILED.txt & triggers popup
: > "$USB/ioniqapp/SHA256SUMS"
rm -f "$USB/SHA256SUMS" "$TMP/popup.calls"
if run_check; then
    fail "0-byte SHA256SUMS without root fallback should have failed closed"
fi
[ -s "$USB/IONIQAPP-INSTALL-FAILED.txt" ] || fail "missing IONIQAPP-INSTALL-FAILED.txt on failure"
grep -q "USB Copy Incomplete" "$TMP/popup.calls" || fail "missing on-screen popup notification on failure"

# 7. The first message says what is being installed, in the car's language, and how it ends
cp "$TMP/orig.sums" "$USB/ioniqapp/SHA256SUMS"
printf 'v2.8.35\n' > "$USB/ioniqapp/bin/version.txt"
cp "$ROOT/backend/ioniq-lang.sh" "$ROOT"/backend/lang_*.txt "$USB/ioniqapp/bin/"
# first call of a run; the checks fail on the extra files, which is no matter here
IONIQ_MAPS_FILE="$TMP/maps"; export IONIQ_MAPS_FILE    # BusyBox does not export "VAR=x function"
first_popup() {
    rm -f "$TMP/popup.calls"
    run_check > /dev/null 2>&1 || true
    _n=0; while ! grep -q 'v2.8.35' "$TMP/popup.calls" 2>/dev/null && [ $_n -lt 10 ]; do sleep 1; _n=$((_n + 1)); done
    grep 'v2.8.35' "$TMP/popup.calls" 2>/dev/null || cat "$TMP/popup.calls"
}
: > "$TMP/maps"
got=$(first_popup)
[ "$got" = "Installing IONIQ Tools v2.8.35 | Please do not touch anything, unplug the USB stick or switch the car off. A message shows when it is done." ] || fail "live install: $got"
for l in de es fr it pl sk sv tr; do
    echo "7f00 r-xp 0 /app/share/AppHomeScreen/translation_$l.qm" > "$TMP/maps"
    got=$(first_popup)
    case "$got" in *'Tools v2.8.35'*'do not'*|'') fail "$l: $got" ;; *'Tools v2.8.35'*) ;; *) fail "$l: $got" ;; esac
done
: > "$TMP/maps"
mkdir -p "$USB/iap2"; echo 'ADDIO_VERSION=v1.2.65   # x' > "$USB/iap2/iap2_bridge.sh"
printf '#!/bin/sh\nexit 0\n' > "$USB/iap2/payload.sh"
got=$(first_popup)
case "$got" in
    "Installing IONIQ Tools v2.8.35 | "*"2-4 minutes, then the screen restarts by itself. (+ addioCable v1.2.65)") ;;
    *) fail "with addioCable: $got" ;;
esac
[ ! -e "$RWDATA/ioniqapp" ] || fail "written to the unit before the checks"

echo "payload-sums: ok"
