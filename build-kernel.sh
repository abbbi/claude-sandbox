#!/bin/bash
# Build the minimal sandbox guest kernel -> out/vmlinux (PVH-bootable ELF)
#
#   KSERIES=6.18   kernel series to track (default; kernel/sandbox.config is
#                  tested against it). The newest point release from
#                  kernel.org is used.
#   KVER=6.18.70   pin an exact version instead (no lookup).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
KSERIES=${KSERIES:-6.18}
build=$here/build
out=$here/out
frag=$here/kernel/sandbox.config

# --- host requirements (Debian/Ubuntu package names) -----------------------
need=()
chk() { command -v "$1" >/dev/null 2>&1 || need+=("$2"); }
chk gcc gcc
chk make make
chk flex flex
chk bison bison
chk bc bc
chk perl perl
chk ld binutils
chk strip binutils
chk curl curl
chk tar tar
chk xz xz-utils
chk sha256sum coreutils
# objtool (CONFIG_UNWINDER_ORC) needs libelf headers
if command -v gcc >/dev/null 2>&1; then
    printf '#include <gelf.h>\n' | gcc -E -x c - >/dev/null 2>&1 || need+=(libelf-dev)
fi
if [ ${#need[@]} -gt 0 ]; then
    mapfile -t need < <(printf '%s\n' "${need[@]}" | sort -u)
    echo "build-kernel: missing build dependencies: ${need[*]}" >&2
    echo "  Debian/Ubuntu: sudo apt install ${need[*]}" >&2
    exit 1
fi

mkdir -p "$build" "$out"

# --- pick version -----------------------------------------------------------
major=${KVER:-$KSERIES}; major=${major%%.*}
base="https://cdn.kernel.org/pub/linux/kernel/v$major.x"
sums=$(curl -sSfL --max-time 20 "$base/sha256sums.asc" 2>/dev/null) || sums=
if [ -z "${KVER:-}" ]; then
    if [ -n "$sums" ]; then
        KVER=$(grep -oE " linux-${KSERIES//./\\.}(\.[0-9]+)?\.tar\.xz\$" <<<"$sums" \
            | sed 's/^ linux-//; s/\.tar\.xz$//' | sort -V | tail -n1)
        [ -n "$KVER" ] || { echo "build-kernel: no release found for series $KSERIES" >&2; exit 1; }
    else
        # offline: fall back to the newest source tree already unpacked
        KVER=$(cd "$build" && ls -d "linux-$KSERIES" "linux-$KSERIES".* 2>/dev/null \
            | grep -E "^linux-${KSERIES//./\\.}(\.[0-9]+)?\$" | sed 's/^linux-//' | sort -V | tail -n1) || true
        [ -n "$KVER" ] || { echo "build-kernel: cannot reach kernel.org and no local source in $build" >&2; exit 1; }
        echo "build-kernel: kernel.org unreachable, using local linux-$KVER" >&2
    fi
fi
echo "build-kernel: linux-$KVER"
src=$build/linux-$KVER

if [ ! -d "$src" ]; then
    [ -n "$sums" ] || { echo "build-kernel: cannot fetch checksums from kernel.org" >&2; exit 1; }
    tarball=$build/linux-$KVER.tar.xz
    if [ ! -f "$tarball" ]; then
        curl -sSfL -o "$tarball.part" "$base/linux-$KVER.tar.xz"
        mv "$tarball.part" "$tarball"
    fi
    grep " linux-$KVER.tar.xz\$" <<<"$sums" | (cd "$build" && sha256sum -c --quiet) \
        || { echo "build-kernel: checksum mismatch for $tarball" >&2; rm -f "$tarball"; exit 1; }
    tar -C "$build" -xf "$tarball"
fi

make -C "$src" -s KCONFIG_ALLCONFIG="$frag" allnoconfig

# allnoconfig silently drops options whose dependencies are missing: check.
missing=0
while IFS= read -r line; do
    case $line in CONFIG_*=*) ;; *) continue ;; esac
    opt=${line%%=*} val=${line#*=}
    if [ "$val" = n ]; then
        grep -q "^$opt=" "$src/.config" && { echo "WARN: $opt should be off"; missing=1; }
    else
        grep -qx "$line" "$src/.config" || { echo "WARN: $line not applied"; missing=1; }
    fi
done < "$frag"
[ "$missing" = 0 ] || [ "${IGNORE_CONFIG_WARN:-0}" = 1 ] || { echo "config check failed (IGNORE_CONFIG_WARN=1 to override)"; exit 1; }

make -C "$src" -s -j"$(nproc)" vmlinux
cp "$src/vmlinux" "$out/vmlinux"
strip --strip-debug "$out/vmlinux" 2>/dev/null || true
cp "$src/.config" "$out/kernel.config"
ls -lh "$out/vmlinux"
