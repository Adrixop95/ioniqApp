#!/bin/sh
# tests/save-errors.sh - a setting that could not be saved is not "ok", and a helper that says why it failed is heard.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'chmod 755 "$tmp/base" 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
CTL=${1:-backend/ioniqapp-ctl.sh}
mkdir -p "$tmp/base/bin" "$tmp/base/logs" "$tmp/run" "$tmp/om/iap2" "$tmp/bin"
cp backend/*.sh backend/lang_*.txt "$tmp/base/bin/"; cp "$CTL" "$tmp/base/bin/ioniqapp-ctl.sh"
for c in systemctl mount umount setsid nohup chsmack; do printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$c"; chmod +x "$tmp/bin/$c"; done
PATH=$tmp/bin:$PATH; export PATH
unset IONIQAPP_MOCK
export IONIQAPP_BASE="$tmp/base" IONIQAPP_RUNDIR="$tmp/run" IONIQAPP_IAP2_RUN="$tmp/run" IONIQAPP_OM_DIR="$tmp/om" IONIQAPP_OM_IAP2_DIR="$tmp/om/iap2"
printf 'VEHICLE=ev\nLANG_MODE=pl\nLANG=pl\n' > "$tmp/base/settings.conf"
ctl() { IQ_ACTION=$1 IQ_EXTRA=${2:-} /bin/sh "$tmp/base/bin/ioniqapp-ctl.sh" < /dev/null 2>/dev/null; }

# the reason of the helper reaches the driver
for c in 'bootlogo_set err:no_usb_mp4 no_usb_mp4' 'bootlogo_set err:missing_preset missing_preset' 'bootlogo_set err:mount_failed apply_failed' \
	'canlog_start err:no_dlt_convert no_dlt' 'canlog_start err:no_dlt_files no_dlt'; do
    set -- $c
    for h in bootlogo canlog; do printf '#!/bin/sh\necho %s\nexit 1\n' "$2" > "$tmp/base/bin/ioniq-$h.sh"; done
    r=$(ctl "$1" kia1)
    case "$r" in *"\"error\":\"$3\""*) ;; *) fail "$1, $2: $r" ;; esac
done
for h in bootlogo canlog; do printf '#!/bin/sh\nexit 1\n' > "$tmp/base/bin/ioniq-$h.sh"; done
case "$(ctl bootlogo_set kia1)" in *'"error":"apply_failed"'*) ;; *) fail "a helper that says nothing" ;; esac
cp backend/ioniq-bootlogo.sh backend/ioniq-canlog.sh "$tmp/base/bin/"

# "sent" and "blocked" only when it was
for c in 'sli_trigger ok:oem true sli_sent' 'sli_trigger off false sli_trigger_off' 'sli_trigger err:not_sent false trigger_not_sent' \
	'sli_trigger - false trigger_not_sent' 'faw_trigger ok:can_00db true faw_sent' 'faw_trigger ok:needs_reboot true trigger_needs_reboot' \
	'faw_trigger err:not_sent false trigger_not_sent' 'ota_enable blocked true ota_blocked' 'ota_enable armed true ota_armed'; do
    set -- $c
    for h in sli ota; do printf '#!/bin/sh\n[ %s = - ] && exit 1\necho %s\n' "$2" "$2" > "$tmp/base/bin/ioniq-$h.sh"; done
    r=$(ctl "$1"); t=$(sed -n "s/^$4=//p" backend/lang_pl.txt | sed 's/@CONNECT@.*//')
    case "$r" in "{\"ok\":$3,"*"\"message\":\"$t"*) ;; *) fail "$1, $2: $r" ;; esac
done
cp backend/ioniq-sli.sh backend/ioniq-ota.sh "$tmp/base/bin/"

# storage: normal, then not writable, then normal again

set_all='starkey_mode=control swrc_swap=on dual_nav=on tbt_source=onboard aa_dpi=200 autoproj_enable= confirm_enable= precond_auto=on ota_enable='
for a in $set_all; do
    case "$(ctl "${a%%=*}" "${a#*=}")" in *'"ok":true'*) ;; *) fail "$a on a normal storage" ;; esac
done
if [ "$(id -u)" != 0 ]; then      # root writes everywhere
    chmod 555 "$tmp/base"
    for a in $set_all; do
        r=$(ctl "${a%%=*}" "${a#*=}")
        case "$r" in *'"error":"save_failed","message":"N'*) ;; *) fail "$a, not writable: $r" ;; esac
    done
    chmod 755 "$tmp/base"
fi
# a full disk: the file can be made, but not written
awk '/^can_save\(\) \{/ {f=1} f {print} f && /^\}/ {exit}' "$CTL" > "$tmp/fn.sh"
(. "$tmp/fn.sh"; BASE=$tmp/base; can_save) || fail "can_save on a normal storage"
if [ -c /dev/full ]; then
    ln -s /dev/full "$tmp/base/.can_save.$$"
    if (. "$tmp/fn.sh"; BASE=$tmp/base; can_save); then fail "a full disk counts as saved"; fi
fi
case "$(ctl starkey_mode off)" in *'"ok":true'*) ;; *) fail "writable again" ;; esac
[ -z "$(find "$tmp/base" -name '.can_save*')" ] || fail "test files left behind"
echo "save errors: ok"
