# claude-sandbox

One fast Debian microVM per project directory. `cd` into a sandbox directory
and execute a shell inside a qemu microVM (bootup ~200 ms) that has the
directory mounted at the same path, plus your `~/.claude`. Run `claude` there.

## Setup

```sh
./build-kernel.sh      # newest 6.18 LTS kernel   -> out/vmlinux       (~90 s)
./build-rootfs.sh      # Debian + Claude Code     -> out/rootfs.ext4   (~20 s, rootless; symlink to out/rootfs-<stamp>.ext4)
echo "source $(pwd)/shell/claude-sandbox.bash" >> ~/.bashrc
```

Requirements: `qemu-system-x86_64` (≥ 7.2), `passt` (passt and pasta), `nftables`, `iproute2`, `bubblewrap`, `mmdebstrap`, e2fsprogs, `socat`, kernel
build tools (`gcc make flex bison bc perl binutils libelf-dev curl xz-utils`), read/write access to `/dev/kvm`.

## Usage

A directory is a sandbox if its name matches `PATTERN` (default `claude_*`)
or it contains a `.claude-sandbox` file.

```sh
cd claude_project1           # boots/attaches the VM, opens a shell in it
claude                       # inside the VM
exit                         # back on the host, still in claude_project1
sbx run                      # on the host, in a sandbox: start claude in the VM directly
sbx enter                    # on the host, any folder: shell in a VM, no marker needed
```

Moving around inside a sandbox does not re-trigger the hook; entering it from
outside does. Bypass with `builtin cd` or `CLAUDE_SANDBOX_DISABLE=1`.

`bin/claude-sandbox` (alias `sbx` once the hook is sourced):

| command                    | does                                                       |
|----------------------------|------------------------------------------------------------|
| `sbx [shell] [dir]`        | login shell in the VM (starts it if needed; cwd = dir or `$PWD`) |
| `sbx run [dir]`            | same, but run `CLAUDE_CMD` directly                        |
| `sbx enter`                | same as `shell`, without checking for a sandbox marker     |
| `sbx exec [dir] -- cmd...` | run a command in the VM                                    |
| `sbx stop [dir]`           | stop the VM (kills attached sessions)                      |
| `sbx list`                 | running instances: qemu pid, ssh port, persist, network, root, run directory (`console.log`, sockets, pid files) |
| `sbx list-persistent`      | roots with a persistent overlay: size, last use, state (`running`, `gone` if the root no longer exists), image (`current`, `outdated`, `missing`), overlay file path |
| `sbx prune`                | delete old images that no overlay uses any more (`build-rootfs.sh` runs it) |
| `sbx root [dir]`           | print the sandbox root containing dir (exit 1 if none)     |

Add `--persist` to `shell`, `run`, `enter` or `exec` to keep rootfs changes
across VM restarts (see below). Once a sandbox root has been started with
`--persist`, later starts use its overlay automatically; `--no-persist` boots a
throwaway VM instead (the overlay is kept). Without either flag a session
attaches to whatever VM is running; an explicit flag that does not match the
running VM is refused until it is stopped. `--reset` (with `shell`, `run`,
`enter`, `exec`; VM must not be running) discards the root's overlay and
starts a fresh persistent one on the current image.

Add `--share-env` to `run` or `enter` to pass your exported host environment
into that session (for example API keys or proxy settings).

### Network filter

By default the VM can reach only DNS and TCP ports in `ALLOW_PORTS` (default
`80 443`) on any address, so the Anthropic API, web sites and internal web
services (Jenkins, GitLab over https) work; ssh, SMB, databases and the like
do not. The host itself is never reachable (loopback and all of its
addresses), except for DNS. `BLOCKED_NETWORKS` lists addresses, CIDR networks
or host names that are denied on every port, overriding `ALLOW_PORTS`.
`ALLOWED_NETWORKS` (same syntax) are allowed on every port and protocol,
overriding both. The host stays blocked even if it is in `ALLOWED_NETWORKS`.
Host names are resolved when the VM starts; all of these are read at VM
start (stop the VM to apply changes).

`--share-network` (with `shell`, `run`, `enter`, `exec`) boots the VM without
the filter: everything is reachable, the host included (at 10.0.2.2). Like
`--persist` it applies to the whole VM: an explicit flag that does not match
the running VM is refused; without it a session attaches to whatever runs
(with a note if that VM is unfiltered). `sbx list` shows `net-filt` or
`net-open`.

## Configuration

`sandbox.conf` (bash syntax): `EXTRA_PACKAGES`, `SUITE`, `IMAGE_SIZE` for the
image (re-run `./build-rootfs.sh`), and `MEM`, `CPUS`, `PATTERN`, `CLAUDE_CMD`,
`ALLOW_PORTS`, `BLOCKED_NETWORKS`, `ALLOWED_NETWORKS`, `GIT_READONLY`,
`QEMU_SECCOMP` (qemu's `-sandbox` seccomp filter, empty = off) at runtime. Runtime values can be overridden with `CLAUDE_SANDBOX_<NAME>`
environment variables. `CLAUDE_SANDBOX_VERBOSE=1` prints the boot time.

Image user (name, uid, gid) and timezone are taken from the build host.

### Read-only git

With `GIT_READONLY=1` (default) every `.git` directory in the sandbox root,
up to 4 levels deep (`node_modules`, `.venv`, `target` skipped), is read-only
for the VM: reading git history, `git diff`, `git log`, `git status` work;
`git commit`, `fetch`, `checkout` and the like fail inside the VM, do them on
the host. This keeps the guest from writing `.git/config` (`core.fsmonitor`,
`core.hooksPath`, filter drivers) or `.git/hooks`, which would run on the
host at your next git command there. It is enforced on the host: qemu runs
under `bwrap` (rootless) with those directories bound read-only, so even
root in the guest gets "Read-only file system". Directories are found when
the VM starts; repositories created or cloned inside the VM later are
writable, treat them as untrusted. Set `GIT_READONLY=0` to turn this off.

## How it works

- **Kernel**: `allnoconfig` + `kernel/sandbox.config`, everything built in,
  no PCI/ACPI/RTC/modules. Booted as uncompressed `vmlinux` via PVH on
  `qemu -M microvm`.
- **Rootfs**: `mmdebstrap` (unshare mode, no root) writes an ext4 image;
  Claude Code comes from Anthropic's apt repo. The disk is attached with
  `snapshot=on`: **changes outside the shared directories are discarded when
  the VM stops** (packages you need permanently go into `EXTRA_PACKAGES`).
  With `--persist` the disk is instead a qcow2 overlay on the image at
  `$XDG_DATA_HOME/claude-sandbox/<hash>/rootfs.qcow2` (one per sandbox root,
  outside every share so the guest cannot touch it; override the directory
  with `CLAUDE_SANDBOX_PERSIST_DIR`). Before such a VM is stopped the guest
  is told to `sync`. Images are versioned: `build-rootfs.sh` writes
  `out/rootfs-<stamp>.ext4` and repoints the `out/rootfs.ext4` symlink, so
  an overlay keeps running on the image it was created from after a rebuild
  (a note at boot says it is older; `--reset` moves it to the current one).
  Old images are deleted by `sbx prune` once no overlay uses them. The first
  build after this change renames a plain `out/rootfs.ext4` and repoints
  existing overlays; their VMs must be stopped for that.
- **Init**: `rootfs/sandbox-init` replaces systemd: mounts, network setup,
  then `exec sshd`.
- **Network**: two NICs. Outbound traffic goes through `passt`. Filtered,
  passt runs inside a private network namespace created rootless by `pasta`,
  where an nftables ruleset (`nft.rules` in the state dir) decides, first
  match wins: DNS allowed, the host's addresses rejected, `ALLOWED_NETWORKS`
  allowed, `BLOCKED_NETWORKS` rejected, TCP to `ALLOW_PORTS` allowed, the
  rest rejected. Both run with `--no-map-gw` and pasta forwards no ports,
  so the gateway never leads to the host; only DNS to 10.0.2.3 is forwarded
  to the host's resolver. With `--share-network` passt runs directly, gateway
  mapped to the host. ssh comes in over a second, `restrict=on` qemu
  user-mode NIC that the guest cannot send anything out on. pasta/passt
  output goes to `net.log` in the state dir.
- **Shares** (virtio-9p): the sandbox root and `~/.claude` at their host
  paths (read-write); a read-only per-instance state dir. `~/.claude.json`
  is a single file, so it is **copied in at boot**; changes to it inside the
  VM are not written back.
- **Instances**: state lives in `$XDG_RUNTIME_DIR/claude-sandbox/<hash>/`
  (pid, ssh port, console log). Each `cd` into the same root attaches another
  ssh session to the same VM; the VM stops when the last session exits
  (flock-based refcount), and its state dir is removed (kept when ssh
  failed, for `console.log`). The ssh port is picked by qemu (`hostfwd` port 0).
- **SSH**: per-install client and host keys in `out/ssh/`. The launcher waits
  for sshd's "Server listening" on the serial console before connecting:
  connecting earlier costs a 1 s TCP retransmit.

## Boot timing

| step                                  | time     |
|---------------------------------------|----------|
| `cd` → VM ready (sshd listening)      | ~200 ms  |
| guest kernel → init                   | ~60 ms   |
| further ssh session                   | ~90 ms   |

`boot-test.sh [dir] [runs]` boots the image standalone and reports timings.
For kernel debugging: `--debug` (with `shell`, `run`, `enter`, `exec`) boots
the VM with `loglevel=7 printk.time=1`, then read the instance's
`console.log`. It only applies when that call boots the VM.

## Security notes

The VM can read and write the project directory and `~/.claude` (including
your credentials), and it has outbound network access. It is isolation for
the rest of your host, not for those.

Network-wise (without `--share-network`) the VM reaches the host only for
DNS, and other machines only on `ALLOW_PORTS` (`ALLOWED_NETWORKS`: on any
port). A port is not a protocol:
anything listening on an allowed port is reachable, and traffic can be
tunnelled through it. DNS queries go out unfiltered.

Files the VM writes can still run on the host when you use them there:
`.claude/settings.json` hooks (in the project and in the shared
`~/.claude`), `.envrc`, `.vscode/tasks.json`, Makefiles, package scripts.
Only `.git` is protected (see Read-only git).
