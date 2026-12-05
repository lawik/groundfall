#!/bin/sh
# Builds the Alpine guest image for groundfall: a kernel, an initramfs and
# a raw ext4 root filesystem, written to <out_dir>.
#
#   sudo priv/images/alpine/build.sh ~/.local/share/groundfall/images/alpine
#
# Needs Linux, root (apk's triggers chroot into the tree), curl, tar and
# mke2fs. It only builds for the architecture it runs on. Without root,
# or on macOS, use build-in-vm.sh, which runs this script in a
# throwaway VM.
#
# Environment:
#   ALPINE_BRANCH   release branch (default latest-stable)
#   ALPINE_MIRROR   mirror URL
#   GND_AGENTS      agents to install, space separated (default "claude")
#   GND_ROOTFS_MB   size of the base filesystem (default 3072); session
#                   disks grow past it on first boot
set -eu

out=${1:?usage: build.sh <out_dir>}
branch=${ALPINE_BRANCH:-latest-stable}
mirror=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
agents=${GND_AGENTS-claude}
size_mb=${GND_ROOTFS_MB:-3072}
arch=$(uname -m)

# The serial port QEMU gives the guest: a PL011 on ARM's virt machine, a
# 16550 on x86.
case $arch in
  aarch64) tty=ttyAMA0 ;;
  *) tty=ttyS0 ;;
esac

[ "$(id -u)" = 0 ] || { echo "build.sh: must run as root" >&2; exit 1; }

# Session disks are thin layers over rootfs.raw. Replacing it under them
# corrupts every one, so an image is never rebuilt in place.
if [ -e "$out/rootfs.raw" ]; then
  echo "build.sh: $out already holds an image; build into a new directory" >&2
  echo "          and select it with: gnd config set image <name>" >&2
  exit 1
fi

work=$(mktemp -d)
root=$work/rootfs
cleanup() {
  for m in proc dev sys; do umount -l "$root/$m" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT INT TERM

echo "==> fetching apk-tools-static ($branch, $arch)"
curl -fsSL "$mirror/$branch/main/$arch/APKINDEX.tar.gz" | tar -xz -C "$work" APKINDEX
apk_version=$(awk '/^P:apk-tools-static$/ {found=1} found && /^V:/ {print substr($0, 3); exit}' "$work/APKINDEX")
curl -fsSL "$mirror/$branch/main/$arch/apk-tools-static-$apk_version.apk" |
  tar -xz -C "$work" sbin/apk.static 2>/dev/null

echo "==> installing packages"
mkdir -p "$root"
# The tree has no keys yet, so the very first install cannot verify
# signatures; it is fetched over HTTPS and installs alpine-keys, which
# every later apk run inside the guest verifies against.
"$work/sbin/apk.static" \
  -X "$mirror/$branch/main" -X "$mirror/$branch/community" \
  -U --allow-untrusted --root "$root" --initdb add \
  alpine-base linux-virt openssh tmux curl git bash jq sudo \
  ca-certificates e2fsprogs-extra acpid libgcc libstdc++ ripgrep less \
  ncurses-terminfo

printf '%s\n' "$mirror/$branch/main" "$mirror/$branch/community" > "$root/etc/apk/repositories"

echo "==> configuring"
cat > "$root/etc/fstab" <<'FSTAB'
/dev/vda / ext4 rw,relatime,discard 0 1
FSTAB

printf '%s\n' virtio_net virtio_balloon virtio_rng > "$root/etc/modules"

# IPv6 is not routed by groundfall; without this clients stall on AAAA.
cat > "$root/etc/sysctl.d/groundfall.conf" <<'SYSCTL'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
SYSCTL

# Root login on the serial console, which only the host can reach.
cat > "$root/usr/local/bin/gnd-autologin" <<'LOGIN'
#!/bin/sh
exec /bin/login -f root
LOGIN
chmod +x "$root/usr/local/bin/gnd-autologin"
sed -i "/^tty[0-9]/d; /ttyS0/d; /$tty/d" "$root/etc/inittab"
echo "$tty::respawn:/sbin/getty -n -l /usr/local/bin/gnd-autologin 115200 $tty vt100" >> "$root/etc/inittab"

cat > "$root/etc/ssh/sshd_config.d/groundfall.conf" <<'SSHD'
PermitRootLogin prohibit-password
PasswordAuthentication no
AcceptEnv LANG LC_* TERM COLORTERM
SSHD

# The guest half of the seed contract: the host attaches a tar archive as
# the second virtio disk; it is unpacked and its setup.sh run on every
# boot, before sshd.
cat > "$root/etc/init.d/groundfall-seed" <<'SEED'
#!/sbin/openrc-run
description="Apply the groundfall seed disk"

depend() {
  need localmount
  after modules hwdrivers sysctl
  before sshd
}

start() {
  ebegin "Applying groundfall seed"
  rm -rf /run/groundfall
  mkdir -p /run/groundfall
  if [ -b /dev/vdb ] && tar -xf /dev/vdb -C /run/groundfall 2>/dev/null &&
     [ -f /run/groundfall/setup.sh ]; then
    sh /run/groundfall/setup.sh > /var/log/groundfall-seed.log 2>&1
  else
    false
  fi
  eend $? "no usable seed on /dev/vdb"
}
SEED
chmod +x "$root/etc/init.d/groundfall-seed"

rc() { mkdir -p "$root/etc/runlevels/$2"; ln -sf "/etc/init.d/$1" "$root/etc/runlevels/$2/$1"; }
for s in devfs dmesg mdev hwdrivers; do rc $s sysinit; done
for s in modules sysctl hostname bootmisc syslog groundfall-seed; do rc $s boot; done
for s in sshd acpid; do rc $s default; done
for s in mount-ro killprocs savecache; do rc $s shutdown; done

mkdir -p "$root/root/workspace" "$root/root/.ssh"
chmod 700 "$root/root/.ssh"

mount -t proc proc "$root/proc"
mount --bind /dev "$root/dev"
cp /etc/resolv.conf "$root/etc/resolv.conf"

for agent in $agents; do
  case $agent in
    claude)
      echo "==> installing Claude Code"
      chroot "$root" /bin/bash -c 'curl -fsSL https://claude.ai/install.sh | bash' ||
        echo "build.sh: Claude Code install failed, image built without it" >&2
      # The installer puts the launcher in ~/.local/bin, which is not on
      # the PATH of a non-login ssh command. The launcher is an absolute
      # symlink, so it is only resolvable inside the tree.
      if chroot "$root" /bin/sh -c 'test -e /root/.local/bin/claude'; then
        ln -sf /root/.local/bin/claude "$root/usr/local/bin/claude"
      fi
      ;;
    *) echo "build.sh: unknown agent $agent" >&2; exit 1 ;;
  esac
done

umount -l "$root/proc" "$root/dev"
: > "$root/etc/resolv.conf"
rm -rf "$root/var/cache/apk"/*

echo "==> writing image to $out"
mkdir -p "$out"
cp "$root/boot/vmlinuz-virt" "$out/vmlinuz"
cp "$root/boot/initramfs-virt" "$out/initramfs"
mke2fs -q -t ext4 -L gndroot -d "$root" "$out/rootfs.raw" "${size_mb}M"

cat > "$out/image.json" <<JSON
{
  "name": "$(basename "$out")",
  "arch": "$arch",
  "kernel": "vmlinuz",
  "initrd": "initramfs",
  "rootfs": "rootfs.raw",
  "rootfs_format": "raw",
  "cmdline": "root=/dev/vda rootfstype=ext4 rw modules=virtio_pci,virtio_blk,ext4 console=$tty quiet",
  "agents": "$agents"
}
JSON
echo "==> done: $(du -sh "$out" | cut -f1)"
