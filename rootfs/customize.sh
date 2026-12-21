#!/bin/sh
# mmdebstrap customize hook. Runs (as namespaced root) outside the chroot.
# usage: customize.sh <rootdir> <user> <uid> <gid> <timezone>
set -eu
root=$1 user=$2 uid=$3 gid=$4 tz=$5

# guest user mirrors the host user so 9p file ownership lines up
chroot "$root" groupadd -g "$gid" "$user"
chroot "$root" useradd -m -u "$uid" -g "$gid" -G sudo -s /bin/bash "$user"
chroot "$root" usermod -p '*' "$user"        # no password, but not "locked" for sshd
echo "$user" > "$root/etc/sandbox-user"
echo "$user ALL=(ALL) NOPASSWD:ALL" > "$root/etc/sudoers.d/sandbox"
chmod 440 "$root/etc/sudoers.d/sandbox"

# sshd: key-only, single host key (uploaded by build-rootfs.sh), nothing slow
find "$root/etc/ssh" -name "ssh_host_*" ! -name ssh_host_ed25519_key -delete
chown root:root "$root/etc/ssh/ssh_host_ed25519_key"
chmod 600 "$root/etc/ssh/ssh_host_ed25519_key"
cat > "$root/etc/ssh/sshd_config.d/sandbox.conf" <<'EOF'
HostKey /etc/ssh/ssh_host_ed25519_key
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
UseDNS no
PrintMotd no
PrintLastLog no
AcceptEnv COLORTERM
EOF
install -d -m 700 -o "$uid" -g "$gid" "$root/home/$user/.ssh"
install -m 600 -o "$uid" -g "$gid" "$root/tmp/authorized_keys" "$root/home/$user/.ssh/authorized_keys"
rm -f "$root/tmp/authorized_keys"

# static network/env bits (qemu user-mode networking: dns is 10.0.2.3)
echo "nameserver 10.0.2.3" > "$root/etc/resolv.conf"
echo "sandbox" > "$root/etc/hostname"
printf '127.0.0.1 localhost sandbox\n::1 localhost\n' > "$root/etc/hosts"
echo 'LANG=C.UTF-8' > "$root/etc/default/locale"
printf 'export LANG=C.UTF-8\n' > "$root/etc/profile.d/sandbox.sh"
: > "$root/etc/fstab"
if [ -f "$root/usr/share/zoneinfo/$tz" ]; then
    ln -sf "/usr/share/zoneinfo/$tz" "$root/etc/localtime"
    echo "$tz" > "$root/etc/timezone"
else
    echo "customize.sh: unknown timezone '$tz', keeping UTC" >&2
fi

chmod 755 "$root/sbin/sandbox-init"
