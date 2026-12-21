#!/bin/bash
# Boot the sandbox VM, measure time-to-ssh, run a few checks, shut it down.
# usage: boot-test.sh [workdir] [runs]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$here/out
work=$(cd "${1:-$PWD}" && pwd)
runs=${2:-1}
MEM=${MEM:-2G}
CPUS=${CPUS:-4}
CHECKS=${CHECKS:-1}

ms() { date +%s%3N; }
port=$(( 20000 + RANDOM % 20000 ))
sshcmd=(ssh -q -p "$port" -i "$out/ssh/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes
        -o UserKnownHostsFile="$out/ssh/known_hosts" -o HostKeyAlias=sandbox
        -o ConnectTimeout=1 "$(id -un)@127.0.0.1")

boot() {
    log=$out/console.log; rm -f "$log"
    qemu-system-x86_64 \
        -M microvm,acpi=off,pit=off,pic=off,isa-serial=on,rtc=on \
        -enable-kvm -cpu host -smp "$CPUS" -m "$MEM" \
        ${BIOS:+-bios "$BIOS"} -nodefaults -no-user-config -nographic -serial "file:$log" \
        -kernel "$out/vmlinux" \
        -append "console=ttyS0 quiet root=/dev/vda rw rootfstype=ext4 init=/sbin/sandbox-init random.trust_cpu=on tsc=reliable sandbox.work=$work sandbox.name=$(basename "$work")" \
        -drive id=root,file="$out/rootfs.ext4",format=raw,if=none,snapshot=on \
        -device virtio-blk-device,drive=root \
        -netdev user,id=ssh,restrict=on,ipv6=off,net=10.0.3.0/24,hostfwd=tcp:127.0.0.1:$port-10.0.3.15:22 -device virtio-net-device,netdev=ssh,mac=52:54:00:00:03:0f \
        -fsdev local,id=work,path="$work",security_model=none -device virtio-9p-device,fsdev=work,mount_tag=work \
        -device virtio-rng-device &
    qpid=$!
}

for i in $(seq "$runs"); do
    t0=$(ms)
    boot
    # wait for sshd's own "listening" line on the serial console: connecting
    # earlier makes slirp's SYN to the guest get lost -> 1s TCP retransmit
    until grep -qa 'Server listening' "$out/console.log" 2>/dev/null; do
        kill -0 $qpid 2>/dev/null || { echo "qemu died"; cat "$out/console.log"; exit 1; }
        sleep 0.002
    done
    tl=$(ms)
    "${sshcmd[@]}" true
    t1=$(ms)
    guest=$(grep -ao 'sandbox-init: up [0-9.]*s' "$out/console.log" | awk '{print $3}')
    echo "run $i: sshd listening after $((tl - t0)) ms, first ssh done after $((t1 - t0)) ms  (guest kernel->init: ${guest:-?})"
    if [ "$CHECKS" = 1 ] && [ "$i" = 1 ]; then
        t2=$(ms); "${sshcmd[@]}" true; echo "  extra ssh round trip: $(( $(ms) - t2 )) ms"
        "${sshcmd[@]}" "uname -r; nproc; free -m | sed -n 2p; date; pwd; cd '$work' && ls | head -5; df -h / '$work' | tail -2; cat /etc/resolv.conf; curl -sS -o /dev/null -w 'https to api.anthropic.com: %{http_code}\n' https://api.anthropic.com/ || true"
        t2=$(ms); "${sshcmd[@]}" claude --version; echo "  claude --version: $(( $(ms) - t2 )) ms"
    fi
    kill $qpid; wait $qpid 2>/dev/null || true
done
