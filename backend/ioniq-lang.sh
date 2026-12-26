#!/bin/sh
# ioniq-lang.sh - Translated backend messages, atomic settings writer, and cached
# Hyundai/Kia brand detection. Sourced by other scripts (not executed directly).
# Callers set SETTINGS_FILE (usually /rw_data/ioniqapp/settings.conf) and optionally LANG_DIR.
#
# Detection policy:
#   - detect_brand() runs ONLY on USB install, on boot, and when the user manually
#     switches Brand back to "auto".
#   - Resolved results are cached via save_setting() (atomic rename, preserves VEHICLE=
#     and all other keys, skips disk writes when the value is unchanged).
#
# Message templates in lang_<code>.txt may contain brand tokens expanded by msg():
#   @BRAND@    -> "Hyundai" or "Kia"
#   @BRAND_S@  -> "Hyundais" or "Kias"   (Swedish possessive form)
#   @CONNECT@  -> "Bluelink" or "Kia Connect"
#   @APP@      -> "IONIQ Control" or "Kia Control"
#   @TOOLS@    -> "IONIQ Tools" or "Kia Tools"
LANG_DIR=${LANG_DIR:-${0%/*}}

# A language exists when it has a lang_<code>.txt file
is_lang() {
    case "$1" in ''|*[!a-z]*) return 1 ;; esac
    [ -f "$LANG_DIR/lang_$1.txt" ]
}

get_lang() {
    _v=$(sed -n 's/^LANG=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_lang "$_v"; then echo "$_v"; else echo "en"; fi
}

# Atomically update one KEY=VALUE in $SETTINGS_FILE while preserving all other keys
# (including VEHICLE=). Skips writing completely when the key already holds that value.
save_setting() {
    _sk=$1
    _sv=$2
    _base=${SETTINGS_FILE%/*}
    if [ -f "$SETTINGS_FILE" ]; then
        if grep -q "^${_sk}=" "$SETTINGS_FILE" 2>/dev/null; then
            _cur=$(sed -n "s/^${_sk}=//p" "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
            [ "$_cur" = "$_sv" ] && return 0
        fi
    fi
    mkdir -p "$_base" 2>/dev/null || true
    _tmp="${SETTINGS_FILE}.tmp.$$"
    if [ -f "$SETTINGS_FILE" ]; then
        _others=$(grep -v "^${_sk}=" "$SETTINGS_FILE" 2>/dev/null || true)
        { printf '%s=%s\n' "$_sk" "$_sv"; [ -z "$_others" ] || printf '%s\n' "$_others"; } > "$_tmp" 2>/dev/null || {
            rm -f "$_tmp" 2>/dev/null || true
            return 1
        }
    else
        printf '%s=%s\n' "$_sk" "$_sv" > "$_tmp" 2>/dev/null || {
            rm -f "$_tmp" 2>/dev/null || true
            return 1
        }
    fi
    chmod 644 "$_tmp" 2>/dev/null || true
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$SETTINGS_FILE" 2>/dev/null || {
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    }
}

# Write a single-line file atomically only when its content differs (or file is missing).
write_if_changed() {
    _wf=$1
    _wv=$2
    if [ -f "$_wf" ]; then
        _wc=$(sed -n '1p' "$_wf" 2>/dev/null | tr -d '\r\n')
        [ "$_wc" = "$_wv" ] && return 0
    fi
    mkdir -p "${_wf%/*}" 2>/dev/null || true
    _wt="${_wf}.tmp.$$"
    printf '%s\n' "$_wv" > "$_wt" 2>/dev/null || { rm -f "$_wt" 2>/dev/null || true; return 1; }
    chmod 644 "$_wt" 2>/dev/null || true
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_wt" 2>/dev/null || true
    mv -f "$_wt" "$_wf" 2>/dev/null || { rm -f "$_wt" 2>/dev/null || true; return 1; }
}

# Valid BRAND= values: "auto" (use cached detection) or manual override ("hyundai" / "kia")
is_brand_mode() {
    case "$1" in auto|hyundai|kia) return 0 ;; *) return 1 ;; esac
}

# Best-effort vehicle brand detection using read-only firmware metadata (POSIX /bin/sh).
# Called ONLY on install, on boot, or when the user manually switches Brand to "auto".
# Priority:
#   1. Firmware platform prefixes in /etc/version.txt (then /app/share/version/*):
#      real Kia EV6 units report CV_E.EUR.S5W_L... / CV.EUR.S5W_L... (no literal "kia"!).
#   2. Default Device Name in /Data/bluetooth/vbt.conf and /app/data/vbt/VBTConfig.json
#      (JSON or key=value format).
#   3. Safe fallback to "hyundai".
# Note: -gui:3 / qml_eco3.0 is shared across Hyundai AND Kia eco3.0 builds, so it is NOT used.
detect_brand() {
    # 1. Firmware chassis prefixes (uppercased; e.g. CV_E/CV=EV6, SG2=Niro, CE=IONIQ 6, NE=IONIQ 5)
    for _vf in ${IONIQ_VERSION_FILE:-/etc/version.txt /app/share/version/*}; do
        [ -f "$_vf" ] || continue
        _ver=$(sed -n '1p' "$_vf" 2>/dev/null | tr -d '\r\n' | tr '[:lower:]' '[:upper:]')
        case "$_ver" in
            CV_E*|CV.*|CV*|SG2*|MV*|NQ5*|DL3*|DE*|QL*|CD*|MQ4*|SK3*|KA4*|JA*|YB*|SP2*|CK*|SV*|SW*)
                echo "kia"; return 0 ;;
            CE*|NE*|AX*|OS*|SX2*|NX4*|TM*|MX5*|CN7*|PD*|BC3*|AC3*|DN8*|US4*|AE*|JX*|JK*|RG3*|IK*)
                echo "hyundai"; return 0 ;;
        esac
    done

    # 2. Bluetooth Default Device Name in /Data/bluetooth/vbt.conf and /app/data/vbt/VBTConfig.json
    for _cf in "${IONIQ_VBT_CONF:-/Data/bluetooth/vbt.conf}" "${IONIQ_VBT_JSON:-/app/data/vbt/VBTConfig.json}"; do
        [ -f "$_cf" ] || continue
        _vbt=$(tr -d '\r' < "$_cf" 2>/dev/null | tr '\n' ' ' | sed -n 's/.*"Default Device Name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
        if [ -z "$_vbt" ]; then
            _vbt=$(sed -n 's/^[[:space:]]*Default Device Name[[:space:]]*=[[:space:]]*//p' "$_cf" 2>/dev/null | tr -d '\r"' | sed -n '1p')
        fi
        [ -n "$_vbt" ] || continue
        _vbt_lc=$(printf '%s' "$_vbt" | tr '[:upper:]' '[:lower:]')
        case "$_vbt_lc" in
            *kia*|*ev6*|*ev9*|*ev3*|*ev4*|*ev5*|*niro*|*sportage*|*xceed*|*proceed*|*ceed*|*sorento*|*soul*|*seltos*|*stinger*|*carnival*|*picanto*|*stonic*|*rio*|*k5*|*k8*|*optima*|*forte*|*telluride*)
                echo "kia"; return 0 ;;
            *hyundai*|*ioniq*|*inster*|*kona*|*tucson*|*santa*|*elantra*|*avante*|*sonata*|*i10*|*i20*|*i30*|*bayon*|*staria*|*palisade*|*venue*|*nexo*|*veloster*|*casper*|*genesis*|*gv60*|*gv70*|*gv80*|*g70*|*g80*|*g90*)
                echo "hyundai"; return 0 ;;
        esac
    done

    # 3. Default fallback when no signature matches
    echo "hyundai"
}

get_brand_mode() {
    _b=$(sed -n 's/^BRAND=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_brand_mode "$_b"; then echo "$_b"; else echo "auto"; fi
}

get_detected_brand() {
    _db=$(sed -n 's/^DETECTED_BRAND=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    case "$_db" in
        kia|hyundai) echo "$_db" ;;
        *) echo "hyundai" ;;
    esac
}

# Effective active brand (cached lookup only; NEVER calls detect_brand())
get_brand() {
    _bm=$(get_brand_mode)
    case "$_bm" in
        kia|hyundai) echo "$_bm" ;;
        *) get_detected_brand ;;
    esac
}

brand_name()         { if [ "$(get_brand)" = "kia" ]; then echo "Kia"; else echo "Hyundai"; fi; }
brand_name_s()       { if [ "$(get_brand)" = "kia" ]; then echo "Kias"; else echo "Hyundais"; fi; }
brand_connect_name() { if [ "$(get_brand)" = "kia" ]; then echo "Kia Connect"; else echo "Bluelink"; fi; }
brand_app_name()     { if [ "$(get_brand)" = "kia" ]; then echo "Kia Control"; else echo "IONIQ Control"; fi; }
brand_tools_name()   { if [ "$(get_brand)" = "kia" ]; then echo "Kia Tools"; else echo "IONIQ Tools"; fi; }

# Update $_base/brand and fallback icon PNGs only when the active brand changed (or files missing).
sync_brand_assets() {
    _ab=$1
    _base=${SETTINGS_FILE%/*}
    _prev=""
    [ -f "$_base/brand" ] && _prev=$(sed -n '1p' "$_base/brand" 2>/dev/null | tr -d '\r\n')
    write_if_changed "$_base/brand" "$_ab"
    for _icon in control terminal; do
        _src="$_base/ui/icon_ioniq_${_icon}_${_ab}.png"
        _dst="$_base/ui/icon_ioniq_${_icon}.png"
        if [ -f "$_src" ] && { [ "$_prev" != "$_ab" ] || [ ! -f "$_dst" ]; }; then
            cp -f "$_src" "$_dst.tmp.$$" 2>/dev/null && \
            chmod 644 "$_dst.tmp.$$" 2>/dev/null && \
            { command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_dst.tmp.$$" 2>/dev/null || true; } && \
            mv -f "$_dst.tmp.$$" "$_dst" 2>/dev/null || rm -f "$_dst.tmp.$$" 2>/dev/null || true
        fi
    done
}

# Run brand detection once (install/boot), preserving VEHICLE=, LANG=, and manual BRAND=.
sync_brand_once() {
    _db=$(detect_brand)
    _bm=$(get_brand_mode)
    save_setting DETECTED_BRAND "$_db"
    save_setting BRAND "$_bm"
    case "$_bm" in
        kia|hyundai) _ab="$_bm" ;;
        *) _ab="$_db" ;;
    esac
    sync_brand_assets "$_ab"
}

# msg <key> [printf args...]: look up message in current language (fallback: English),
# expand brand tokens (@BRAND_S@, @BRAND@, @CONNECT@, @APP@, @TOOLS@) using cached get_brand(),
# then printf the format arguments.
msg() {
    _k=$1; shift
    _t=$(sed -n "s/^$_k=//p" "$LANG_DIR/lang_$(get_lang).txt" 2>/dev/null)
    [ -n "$_t" ] || _t=$(sed -n "s/^$_k=//p" "$LANG_DIR/lang_en.txt" 2>/dev/null)
    _ab=$(get_brand)
    if [ "$_ab" = "kia" ]; then
        _bn="Kia"; _bs="Kias"; _cn="Kia Connect"; _an="Kia Control"; _tn="Kia Tools"
    else
        _bn="Hyundai"; _bs="Hyundais"; _cn="Bluelink"; _an="IONIQ Control"; _tn="IONIQ Tools"
    fi
    _t=$(printf '%s' "$_t" | sed \
        -e "s/@BRAND_S@/$_bs/g" \
        -e "s/@BRAND@/$_bn/g" \
        -e "s/@CONNECT@/$_cn/g" \
        -e "s/@APP@/$_an/g" \
        -e "s/@TOOLS@/$_tn/g")
    # shellcheck disable=SC2059
    printf "${_t:-$_k}" "$@"
}
