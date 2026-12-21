#!/bin/bash
# Build the minimal sandbox guest kernel -> out/vmlinux (PVH-bootable ELF)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
KVER=${KVER:-6.18.70}
build=$here/build
out=$here/out
src=$build/linux-$KVER
frag=$here/kernel/sandbox.config
mkdir -p "$build" "$out"

if [ ! -d "$src" ]; then
    tarball=$build/linux-$KVER.tar.xz
    if [ ! -f "$tarball" ]; then
        curl -sSfL -o "$tarball.part" "https://cdn.kernel.org/pub/linux/kernel/v${KVER%%.*}.x/linux-$KVER.tar.xz"
        mv "$tarball.part" "$tarball"
    fi
    curl -sSfL "https://cdn.kernel.org/pub/linux/kernel/v${KVER%%.*}.x/sha256sums.asc" \
        | grep " linux-$KVER.tar.xz\$" | (cd "$build" && sha256sum -c --quiet)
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
