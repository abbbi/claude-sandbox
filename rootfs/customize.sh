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
AuthorizedKeysFile /etc/ssh/authorized_keys/%u .ssh/authorized_keys
EOF
# key lives outside $HOME: a sandbox root at or above the home dir is
# mounted over it and would hide ~/.ssh
install -d -m 755 "$root/etc/ssh/authorized_keys"
install -m 644 "$root/tmp/authorized_keys" "$root/etc/ssh/authorized_keys/$user"
rm -f "$root/tmp/authorized_keys"

# static network/env bits (qemu user-mode networking: dns is 10.0.2.3)
echo "nameserver 10.0.2.3" > "$root/etc/resolv.conf"
echo "sandbox" > "$root/etc/hostname"
printf '127.0.0.1 localhost sandbox\n::1 localhost\n' > "$root/etc/hosts"
echo 'LANG=C.UTF-8' > "$root/etc/default/locale"
printf 'export LANG=C.UTF-8\n' > "$root/etc/profile.d/sandbox.sh"

# colored prompt with a red [sbx] marker. Debian's skel ~/.bashrc sets PS1
# itself, so source this at the end of both the system and the user bashrc.
cat > "$root/etc/sandbox-prompt.bash" <<'EOF'
if [ "$(id -u)" -eq 0 ]; then _sbx_u='\[\e[1;31m\]'; else _sbx_u='\[\e[1;32m\]'; fi
PS1='\[\e[1;31m\][sbx]\[\e[0m\] '"$_sbx_u"'\u@\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\$ '
unset _sbx_u
EOF
for rc in "$root/etc/bash.bashrc" "$root/home/$user/.bashrc"; do
    printf '\n[ -r /etc/sandbox-prompt.bash ] && . /etc/sandbox-prompt.bash\n' >> "$rc"
done
: > "$root/etc/fstab"
if [ -f "$root/usr/share/zoneinfo/$tz" ]; then
    ln -sf "/usr/share/zoneinfo/$tz" "$root/etc/localtime"
    echo "$tz" > "$root/etc/timezone"
else
    echo "customize.sh: unknown timezone '$tz', keeping UTC" >&2
fi

chmod 755 "$root/sbin/sandbox-init"
