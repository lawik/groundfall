#!/bin/sh
# Builds the Alpine guest image without root, on macOS or Linux, by
# running build.sh inside a throwaway Alpine VM. The result is the same
# image build.sh writes when run as root on Linux.
#
#   priv/images/alpine/build-in-vm.sh ~/.local/share/groundfall/images/alpine
#
# Needs qemu-system-<arch>, qemu-img, curl and tar: what groundfall needs
# anyway. The VM boots from Alpine's netboot kernel and initramfs, which
# are fetched over HTTPS, and is accelerated with HVF on macOS and with
# KVM on Linux when /dev/kvm is usable (otherwise emulated, and slow).
# It only builds for the architecture it runs on.
#
# Takes the same environment as build.sh (ALPINE_BRANCH, ALPINE_MIRROR,
# GND_AGENTS, GND_ROOTFS_MB), and:
#   GND_BUILD_CPUS       vCPUs for the build VM (default 2)
#   GND_BUILD_MEMORY_MB  its memory (default 2048)
#
# How it works: the VM's initramfs fetches an overlay (an "apkovl") that
# holds build.sh and a boot script. QEMU's user-mode network serves it,
# and the netboot modloop, from 10.0.2.100 by running ./serve for each
# connection; everything else the VM fetches comes from the mirror. The
# boot script builds onto a scratch disk, copies the root filesystem to
# a second disk, which is the image's rootfs.raw on the host, writes the
# kernel, initramfs and image.json as a tar archive to a third, and
# powers off.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
out=${1:?usage: build-in-vm.sh <out_dir>}
branch=${ALPINE_BRANCH:-latest-stable}
mirror=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
agents=${GND_AGENTS-claude}
size_mb=${GND_ROOTFS_MB:-3072}
cpus=${GND_BUILD_CPUS:-2}
memory_mb=${GND_BUILD_MEMORY_MB:-2048}

case $(uname -m) in
  arm64 | aarch64) arch=aarch64 machine=virt console=ttyAMA0 ;;
  x86_64 | amd64) arch=x86_64 machine=q35 console=ttyS0 ;;
  *) echo "build-in-vm.sh: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

case $(uname -s) in
  Darwin) accel=hvf cpu=host ;;
  *)
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
      accel=kvm cpu=host
    else
      echo "build-in-vm.sh: /dev/kvm is not usable, emulating the VM (slow)" >&2
      accel=tcg cpu=max
    fi
    ;;
esac

qemu=qemu-system-$arch
for tool in "$qemu" qemu-img curl tar; do
  command -v "$tool" > /dev/null || { echo "build-in-vm.sh: $tool is not installed" >&2; exit 1; }
done

# Session disks are thin layers over rootfs.raw. Replacing it under them
# corrupts every one, so an image is never rebuilt in place.
if [ -e "$out/rootfs.raw" ]; then
  echo "build-in-vm.sh: $out already holds an image; build into a new directory" >&2
  echo "                and select it with: gnd config set image <name>" >&2
  exit 1
fi

name=$(basename "$out")
parent=$(dirname "$out")
mkdir -p "$parent"
# Next to the output, so the finished root filesystem is moved into
# place, sparse, rather than copied.
work=$(mktemp -d "$parent/.build-$name.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT TERM

netboot=$mirror/$branch/releases/$arch/netboot
echo "==> fetching Alpine's netboot files ($branch, $arch)"
mkdir -p "$work/www"
curl -fsSL -o "$work/vmlinuz" "$netboot/vmlinuz-virt"
curl -fsSL -o "$work/initramfs" "$netboot/initramfs-virt"
curl -fsSL -o "$work/www/modloop-virt" "$netboot/modloop-virt"

# The overlay. With .default_boot_services the initramfs still enables
# the usual boot services, the modloop among them; the local service
# runs the boot script.
ovl=$work/ovl
mkdir -p "$ovl/etc/apk" "$ovl/etc/local.d" "$ovl/etc/runlevels/default" "$ovl/root"
: > "$ovl/etc/.default_boot_services"
ln -s /etc/init.d/local "$ovl/etc/runlevels/default/local"
echo "alpine-base curl e2fsprogs coreutils" > "$ovl/etc/apk/world"
cp "$here/build.sh" "$ovl/root/build.sh"
{
  printf "ALPINE_BRANCH='%s'\n" "$branch"
  printf "ALPINE_MIRROR='%s'\n" "$mirror"
  printf "GND_AGENTS='%s'\n" "$agents"
  printf "GND_ROOTFS_MB='%s'\n" "$size_mb"
  printf "image='%s'\n" "$name"
} > "$ovl/root/build.env"

cat > "$ovl/etc/local.d/gnd-build.start" <<'START'
#!/bin/sh
# Runs once, at the end of boot: builds the image onto the disks the
# host attached, reports what happened and powers off.
#   /dev/vda  scratch space for the build
#   /dev/vdb  the image's root filesystem, written as-is
#   /dev/vdc  a tar archive of the image's other files and the outcome
# Its output goes to the serial console, which the host prints.
# coreutils' dd, in /usr/bin, is the one that can write sparsely.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

build() {
  set -eu
  . /root/build.env
  export ALPINE_BRANCH ALPINE_MIRROR GND_AGENTS GND_ROOTFS_MB
  mke2fs -q -t ext4 -F /dev/vda
  modprobe ext4
  mount -t ext4 /dev/vda /tmp
  sh /root/build.sh "/tmp/$image"
  echo "==> handing the image to the host"
  dd if="/tmp/$image/rootfs.raw" of=/dev/vdb bs=1M conv=sparse status=none
  mkdir -p /run/result
  cp "/tmp/$image/vmlinuz" "/tmp/$image/initramfs" "/tmp/$image/image.json" /run/result/
}

(build) > /dev/console 2>&1
status=$?
mkdir -p /run/result
echo "$status" > /run/result/status
tar -cf /dev/vdc -C /run/result .
sync
poweroff -f
START
chmod +x "$ovl/etc/local.d/gnd-build.start"

if tar --version 2>/dev/null | grep -q GNU; then
  set -- --owner=0 --group=0 --numeric-owner
else
  set -- --uid 0 --gid 0
fi
COPYFILE_DISABLE=1 tar -czf "$work/www/gnd-build.apkovl.tar.gz" --format=ustar "$@" -C "$ovl" etc root

# A one-request HTTP server, which QEMU runs with the connection on its
# standard input and output.
cat > "$work/serve" <<'SERVE'
#!/bin/sh
www=$(dirname "$0")/www
read -r _method path _version
cr=$(printf '\r')
while IFS= read -r line && [ "$line" != "$cr" ] && [ -n "$line" ]; do :; done
file=$www/$(basename "${path%%\?*}")
if [ -f "$file" ]; then
  printf 'HTTP/1.0 200 OK\r\nContent-Length: %s\r\nConnection: close\r\n\r\n' "$(wc -c < "$file" | tr -d ' ')"
  cat "$file"
else
  printf 'HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
fi
SERVE
chmod +x "$work/serve"

qemu-img create -q -f qcow2 "$work/scratch.qcow2" 16G
qemu-img create -q -f raw "$work/rootfs.raw" "${size_mb}M"
qemu-img create -q -f raw "$work/result.tar" 256M

# Commas in QEMU option values are written twice.
q() { printf '%s' "$1" | sed 's/,/,,/g'; }

echo "==> building in a VM ($accel); this takes a few minutes, Ctrl-C stops it"
repo=$mirror/$branch/main
gw=http://10.0.2.100
"$qemu" \
  -machine "$machine" -accel "$accel" -cpu "$cpu" -smp "$cpus" -m "${memory_mb}M" \
  -kernel "$work/vmlinuz" -initrd "$work/initramfs" \
  -append "console=$console quiet ip=dhcp alpine_repo=$repo modloop=$gw/modloop-virt apkovl=$gw/gnd-build.apkovl.tar.gz" \
  -drive "file=$(q "$work/scratch.qcow2"),if=virtio,format=qcow2,discard=unmap" \
  -drive "file=$(q "$work/rootfs.raw"),if=virtio,format=raw,discard=unmap" \
  -drive "file=$(q "$work/result.tar"),if=virtio,format=raw" \
  -netdev "user,id=net0,guestfwd=tcp:10.0.2.100:80-cmd:'$(q "$work/serve")'" \
  -device virtio-net-pci,netdev=net0 \
  -device virtio-rng-pci \
  -chardev file,id=console,path=/dev/stdout,append=on -serial chardev:console \
  -display none -monitor none -no-reboot

mkdir -p "$work/result"
tar -xf "$work/result.tar" -C "$work/result" 2>/dev/null || true
if [ "$(cat "$work/result/status" 2>/dev/null)" != 0 ]; then
  echo "build-in-vm.sh: the build failed; the VM's output is above" >&2
  exit 1
fi

mkdir -p "$out"
mv "$work/result/vmlinuz" "$work/result/initramfs" "$work/result/image.json" "$out/"
mv "$work/rootfs.raw" "$out/rootfs.raw"
echo "==> done: $out ($(du -sh "$out" | cut -f1))"
