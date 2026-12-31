#!/bin/sh
# scripts/build-dropbear.sh - Build static x86_64-linux-musl Dropbear (dropbear + dropbearkey)
# for Intel Atom E3940 (Silvermont/Goldmont, Gen5W_L) from pinned official Matt Johnston release.
#
# Usage:
#   sh scripts/build-dropbear.sh [output_path]
# Default output: build/dropbearmulti
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-"$REPO/build/dropbearmulti"}

DROPBEAR_VER="2024.86"
DROPBEAR_TAR="dropbear-${DROPBEAR_VER}.tar.bz2"
DROPBEAR_SHA256="e78936dffc395f2e0db099321d6be659190966b99712b55c530dd0a1822e0a5e"
DROPBEAR_URLS="https://matt.ucc.asn.au/dropbear/releases/${DROPBEAR_TAR} https://dropbear.nl/mirror/releases/${DROPBEAR_TAR}"

CACHE_DIR="${DROPBEAR_CACHE_DIR:-$REPO/build/.cache}"
mkdir -p "$CACHE_DIR" "$(dirname "$OUT")"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        echo "ERROR: need sha256sum or shasum" >&2
        exit 1
    fi
}

TAR_PATH="$CACHE_DIR/$DROPBEAR_TAR"
if [ -f "$TAR_PATH" ]; then
    GOT=$(sha256_file "$TAR_PATH")
    if [ "$GOT" != "$DROPBEAR_SHA256" ]; then
        echo "WARN: cached $TAR_PATH hash mismatch ($GOT) - re-downloading" >&2
        rm -f "$TAR_PATH"
    fi
fi

if [ ! -f "$TAR_PATH" ]; then
    DL_OK=0
    for url in $DROPBEAR_URLS; do
        echo "Downloading $url ..."
        if curl -fsSL --retry 3 --connect-timeout 15 -o "$TAR_PATH.tmp" "$url"; then
            GOT=$(sha256_file "$TAR_PATH.tmp")
            if [ "$GOT" = "$DROPBEAR_SHA256" ]; then
                mv -f "$TAR_PATH.tmp" "$TAR_PATH"
                DL_OK=1
                break
            else
                echo "ERROR: SHA-256 mismatch from $url: got $GOT expected $DROPBEAR_SHA256" >&2
                rm -f "$TAR_PATH.tmp"
            fi
        else
            rm -f "$TAR_PATH.tmp"
        fi
    done
    if [ "$DL_OK" != "1" ]; then
        echo "ERROR: failed to download verified $DROPBEAR_TAR" >&2
        exit 1
    fi
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

tar -xjf "$TAR_PATH" -C "$WORK"
SRC="$WORK/dropbear-${DROPBEAR_VER}"

# Wrapper scripts so autoconf/make cross-compile cleanly with zig cc on both macOS and Linux
mkdir -p "$WORK/wrap"
cat > "$WORK/wrap/cc" <<'EOF'
#!/bin/sh
exec zig cc -target x86_64-linux-musl \
    -march=silvermont -mcpu=silvermont \
    -mno-avx -mno-avx2 -mno-fma -mno-bmi -mno-bmi2 -mno-lzcnt \
    "$@"
EOF
cat > "$WORK/wrap/ar" <<'EOF'
#!/bin/sh
exec zig ar "$@"
EOF
cat > "$WORK/wrap/ranlib" <<'EOF'
#!/bin/sh
exec zig ranlib "$@"
EOF
chmod 755 "$WORK/wrap/cc" "$WORK/wrap/ar" "$WORK/wrap/ranlib"

# Keep default path hygiene & reduce binary size on Gen5W_L
cat > "$SRC/localoptions.h" <<'EOF'
#define DROPBEAR_SVR_AGENTFWD 0
#define DROPBEAR_CLI_AGENTFWD 0
#define DROPBEAR_X11FWD 0
#define DROPBEAR_SFTPSERVER 0
#define DEFAULT_PATH "/usr/sbin:/sbin:/usr/bin:/bin"
EOF

BUILD_TRIPLET=$("$SRC/config.guess" 2>/dev/null || echo "x86_64-pc-linux-gnu")
NCPU=$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || echo 2)

(
    cd "$SRC"
    CC="$WORK/wrap/cc" \
    AR="$WORK/wrap/ar" \
    RANLIB="$WORK/wrap/ranlib" \
    CFLAGS="-Os -ffunction-sections -fdata-sections" \
    LDFLAGS="-static -Wl,--gc-sections -Wl,-s" \
    ./configure \
        --build="$BUILD_TRIPLET" \
        --host=x86_64-linux-musl \
        --enable-static \
        --disable-zlib \
        --disable-syslog \
        --disable-lastlog \
        --disable-utmp \
        --disable-utmpx \
        --disable-wtmp \
        --disable-wtmpx \
        --disable-pututline \
        --disable-pututxline \
        --disable-harden >/dev/null

    make -j"$NCPU" \
        PROGRAMS="dropbear dropbearkey" \
        MULTI=1 \
        STATIC=1 \
        SCPPROGRESS=0 \
        CC="$WORK/wrap/cc" \
        AR="$WORK/wrap/ar" \
        RANLIB="$WORK/wrap/ranlib" \
        STRIP=true \
        dropbearmulti
)

[ -f "$SRC/dropbearmulti" ] || { echo "ERROR: dropbearmulti not produced" >&2; exit 1; }

# Verify Silvermont Atom E3940 ABI (zero AVX/AVX2/BMI/LZCNT)
OBJDUMP=""
for cand in /opt/homebrew/opt/llvm/bin/llvm-objdump /usr/local/opt/llvm/bin/llvm-objdump llvm-objdump objdump; do
    if command -v "$cand" >/dev/null 2>&1; then
        OBJDUMP="$cand"
        break
    fi
done
if [ -n "$OBJDUMP" ]; then
    BAD=$("$OBJDUMP" -d "$SRC/dropbearmulti" | grep -E '\t(v[a-z0-9]+|andn|bextr|blsi|blsmsk|blsr|bzhi|mulx|pdep|pext|rorx|sarx|shlx|shrx|tzcnt|lzcnt)\b' | head -n 10 || true)
    if [ -n "$BAD" ]; then
        echo "ERROR: Silvermont ABI violation in dropbearmulti:" >&2
        printf '%s\n' "$BAD" >&2
        exit 1
    fi
    echo "Silvermont ABI check OK: dropbearmulti (0 AVX/AVX2/BMI/LZCNT)"
fi

cp -f "$SRC/dropbearmulti" "$OUT.tmp"
chmod 755 "$OUT.tmp"
mv -f "$OUT.tmp" "$OUT"
ls -lh "$OUT"
