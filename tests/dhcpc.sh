#!/bin/sh
# tests/dhcpc.sh - Unit tests for built-in DHCPv4 client (ioniq-dhcpc) & Rust SINON v1.0+ fallback (#208)
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Compile host ioniq-dhcpc and run built-in RFC 2131 / checksum / hook-env selftest
cc -O2 -Wall -Wextra "$REPO/backend/ioniq-dhcpc.c" -o "$TMP/ioniq-dhcpc"
"$TMP/ioniq-dhcpc" --selftest >/dev/null || fail "ioniq-dhcpc --selftest failed"

# 2. Verify ensure_firewall_wlan opens UDP 67 -> 68 for DHCP replies
mkdir -p "$TMP/bin"
cat > "$TMP/bin/iptables" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP/ipt.log"
case "\$1" in
    -C) exit 1 ;;
    *) exit 0 ;;
esac
EOF
chmod 755 "$TMP/bin/iptables"
sed -n '/^ensure_firewall_wlan() {/,/^}/p' "$REPO/backend/ioniqapp-ctl.sh" > "$TMP/fw.sh"
PATH="$TMP/bin:$PATH" /bin/sh -c '. "$1"; ensure_firewall_wlan wlan0' _ "$TMP/fw.sh"
grep -q -- '-I INPUT 1 -i wlan0 -p udp --sport 67 --dport 68 -j ACCEPT' "$TMP/ipt.log" || \
    fail "ensure_firewall_wlan did not open UDP 67->68: $(cat "$TMP/ipt.log")"

# 3. Verify find_dropbear finds bundled $BASE/bin/dropbearmulti when /rw_data/lan is absent
mkdir -p "$TMP/base/bin" "$TMP/lan"
printf '#!/bin/sh\nexit 0\n' > "$TMP/base/bin/dropbearmulti"
chmod 755 "$TMP/base/bin/dropbearmulti"
sed -n '/^find_dropbear() {/,/^}/p; /^has_dropbear() {/,/^}/p' "$REPO/backend/ioniqapp-ctl.sh" > "$TMP/db.sh"
got_db=$(BASE="$TMP/base" LAN_DIR="$TMP/lan" IONIQAPP_DROPBEAR="" /bin/sh -c '. "$1"; find_dropbear' _ "$TMP/db.sh")
[ "$got_db" = "$TMP/base/bin/dropbearmulti" ] || fail "find_dropbear expected $TMP/base/bin/dropbearmulti, got: $got_db"
BASE="$TMP/base" LAN_DIR="$TMP/lan" IONIQAPP_DROPBEAR="" /bin/sh -c '. "$1"; has_dropbear' _ "$TMP/db.sh" || fail "has_dropbear returned false"

# 4. Verify cmd_wifi_connect DHCP fallback calls $BASE/bin/ioniq-dhcpc when udhcpc is absent
grep -q '"\$BASE/bin/ioniq-dhcpc" -i "\$W"' "$REPO/backend/ioniqapp-ctl.sh" || fail "missing ioniq-dhcpc fallback in ioniqapp-ctl.sh"
grep -q 'pkill -f "ioniq-dhcpc\.\*\$_if"' "$REPO/backend/ioniqapp-ctl.sh" || fail "stop_udhcpc does not stop ioniq-dhcpc"
grep -q 'busybox" --list 2>/dev/null | grep -qx udhcpc' "$REPO/backend/ioniqapp-ctl.sh" || fail "missing udhcpc applet check before running busybox udhcpc"

# 5. Verify deploy/payload.sh seeds busybox from either sinon-busybox or busybox and dropbearmulti from bundle
grep -q '"\$usb_root/busybox"' "$REPO/deploy/payload.sh" || fail "deploy/payload.sh missing generic busybox seed"
grep -q '"\$usb_root/ioniqapp/bin/dropbearmulti"' "$REPO/deploy/payload.sh" || fail "deploy/payload.sh missing bundled dropbearmulti seed"

echo "dhcpc.sh: ok"
