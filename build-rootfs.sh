#!/bin/bash
# Build the Debian rootfs with Claude Code -> out/rootfs-<stamp>.ext4, with
# out/rootfs.ext4 a symlink to it (rootless, via mmdebstrap). Older images
# stay while a persistent overlay (claude-sandbox --persist) is based on them.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$here/out
# config file; variables already set in the environment win
_env=$(declare -p SUITE MIRROR SECURITY_MIRROR IMAGE_SIZE EXTRA_PACKAGES 2>/dev/null || true)
[ ! -f "$here/sandbox.conf" ] || . "$here/sandbox.conf"
eval "$_env"
SUITE=${SUITE:-trixie}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
SECURITY_MIRROR=${SECURITY_MIRROR:-http://deb.debian.org/debian-security}
IMAGE_SIZE=${IMAGE_SIZE:-8G}             # sparse; guest-visible disk size
GUEST_USER=${GUEST_USER:-$(id -un)}
GUEST_UID=${GUEST_UID:-$(id -u)}
GUEST_GID=${GUEST_GID:-$(id -g)}
# timezone of the build host, baked into the image
GUEST_TZ=${GUEST_TZ:-$(cat /etc/timezone 2>/dev/null || readlink /etc/localtime | sed 's|.*zoneinfo/||')}
GUEST_TZ=${GUEST_TZ:-Etc/UTC}
CLAUDE_KEY=${CLAUDE_KEY:-/etc/apt/keyrings/claude-code.asc}
CLAUDE_KEY_URL=https://downloads.claude.ai/keys/claude-code.asc
PACKAGES=openssh-server,sudo,ca-certificates,git,curl,procps,less,vim-tiny,iproute2,tzdata,python3,claude-code
for p in ${EXTRA_PACKAGES:-}; do PACKAGES+=",$p"; done

mkdir -p "$out/ssh"
sbx() { CLAUDE_SANDBOX_IMAGES=$out "$here/bin/claude-sandbox" "$@"; }
# a plain out/rootfs.ext4 from before versioning becomes rootfs-<mtime>.ext4
sbx migrate-image || { echo "build-rootfs: fix the above first, nothing built" >&2; exit 1; }
# per-installation keys: client key to log in, host key so known_hosts is fixed
[ -f "$out/ssh/id_ed25519" ]   || ssh-keygen -q -t ed25519 -N '' -C sandbox-client -f "$out/ssh/id_ed25519"
[ -f "$out/ssh/host_ed25519" ] || ssh-keygen -q -t ed25519 -N '' -C sandbox-host   -f "$out/ssh/host_ed25519"
echo "sandbox $(cut -d' ' -f1-2 "$out/ssh/host_ed25519.pub")" > "$out/ssh/known_hosts"

if [ ! -r "$CLAUDE_KEY" ]; then
    CLAUDE_KEY=$out/claude-code.asc
    curl -sSfL -o "$CLAUDE_KEY" "$CLAUDE_KEY_URL"
fi

# stable releases get their security and point-update suites, so the image is
# built patched and apt in the guest sees fixes too; sid/unstable have neither
sources=("deb $MIRROR $SUITE main")
case $SUITE in
    sid|unstable|experimental) ;;
    *) sources+=("deb $MIRROR $SUITE-updates main"
                 "deb $SECURITY_MIRROR $SUITE-security main") ;;
esac

tmp=$out/rootfs.ext4.tmp
rm -f "$tmp"
mmdebstrap --mode=unshare --variant=minbase --format=ext4 \
    --include="$PACKAGES" \
    --dpkgopt='path-exclude=/usr/share/man/*' \
    --dpkgopt='path-exclude=/usr/share/doc/*' \
    --dpkgopt='path-include=/usr/share/doc/*/copyright' \
    --dpkgopt='path-exclude=/usr/share/locale/*' \
    --dpkgopt='path-exclude=/usr/share/info/*' \
    --setup-hook='mkdir -p "$1/etc/apt/keyrings"' \
    --setup-hook="copy-in $CLAUDE_KEY /etc/apt/keyrings/" \
    --customize-hook="upload $out/ssh/host_ed25519 /etc/ssh/ssh_host_ed25519_key" \
    --customize-hook="upload $out/ssh/id_ed25519.pub /tmp/authorized_keys" \
    --customize-hook="upload $here/rootfs/sandbox-init /sbin/sandbox-init" \
    --customize-hook="$here/rootfs/customize.sh \"\$1\" $GUEST_USER $GUEST_UID $GUEST_GID $GUEST_TZ" \
    "$SUITE" "$tmp" \
    "${sources[@]}" \
    "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main"

# grow to IMAGE_SIZE (sparse) so the guest has room to work
truncate -s "$IMAGE_SIZE" "$tmp"
/sbin/e2fsck -fy "$tmp" >/dev/null || [ $? -le 1 ]
/sbin/resize2fs -f "$tmp" >/dev/null 2>&1
img=rootfs-$(date +%Y%m%d-%H%M%S).ext4
mv "$tmp" "$out/$img"
ln -sfn "$img" "$out/rootfs.ext4.new" && mv -T "$out/rootfs.ext4.new" "$out/rootfs.ext4"
echo "rootfs: $img, $(du -h --apparent-size "$out/$img" | cut -f1) apparent, $(du -h "$out/$img" | cut -f1) on disk"
sbx prune
