#!/usr/bin/env bash
set -euo pipefail

WORKDIR="$(pwd)/work"
ROOTFS="$WORKDIR/rootfs"
ISO_DIR="$WORKDIR/iso"
OUT_ISO="$(pwd)/alanabrelekos.iso"

rm -rf "$WORKDIR"
mkdir -p "$ROOTFS" "$ISO_DIR/boot/grub" "$ISO_DIR/live"

debootstrap --arch=amd64 bookworm "$ROOTFS" http://deb.debian.org/debian

mount --bind /dev "$ROOTFS/dev"
mount --bind /proc "$ROOTFS/proc"
mount --bind /sys "$ROOTFS/sys"
mount -t tmpfs tmpfs "$ROOTFS/run"

cleanup() {
  umount -lf "$ROOTFS/run" 2>/dev/null || true
  umount -lf "$ROOTFS/sys" 2>/dev/null || true
  umount -lf "$ROOTFS/proc" 2>/dev/null || true
  umount -lf "$ROOTFS/dev" 2>/dev/null || true
}
trap cleanup EXIT

cat <<'EOF' > "$ROOTFS/tmp/setup-inside.sh"
#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

cat <<'SOURCES' > /etc/apt/sources.list
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
SOURCES

apt-get update

apt-get install -y --no-install-recommends \
  linux-image-amd64 live-boot live-boot-initramfs-tools systemd-sysv squashfs-tools xorriso \
  firmware-linux firmware-linux-free firmware-misc-nonfree \
  firmware-iwlwifi firmware-realtek firmware-atheros \
  sudo bash curl wget nano htop procps iproute2 pciutils usbutils rfkill \
  parted dosfstools e2fsprogs rsync grub-pc-bin grub-efi-amd64-bin

apt-get install -y --no-install-recommends \
  network-manager network-manager-gnome wpasupplicant wireless-tools

apt-get install -y --no-install-recommends \
  pipewire pipewire-pulse wireplumber alsa-utils pavucontrol xfce4-pulseaudio-plugin

apt-get install -y --no-install-recommends \
  xfce4 xfce4-panel xfce4-terminal thunar xfce4-taskmanager \
  lightdm lightdm-gtk-greeter dbus-x11 x11-xserver-utils

apt-get install -y --no-install-recommends firefox-esr

# Domkniecie konfiguracji wszystkich pakietow przed utworzeniem initramfs
dpkg --configure -a

# Upewnienie sie, ze /sbin/init istnieje i wskazuje na poprawny init
if [ ! -e /sbin/init ]; then
  if [ -x /lib/systemd/systemd ]; then
    ln -sf /lib/systemd/systemd /sbin/init
  elif [ -x /usr/lib/systemd/systemd ]; then
    ln -sf /usr/lib/systemd/systemd /sbin/init
  fi
fi

test -e /sbin/init
ls -la /sbin/init

systemctl enable NetworkManager || true
systemctl set-default graphical.target || true

echo "alanabrelekos" > /etc/hostname
cat <<'MOTD' > /etc/motd

==========================================
            Alanabrelek OS
==========================================

MOTD

echo "root:root" | chpasswd
id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo,audio,netdev user
echo "user:user" | chpasswd

mkdir -p /home/user/Desktop
cat <<'DESK' > /home/user/Desktop/Terminal.desktop
[Desktop Entry]
Version=1.0
Type=Application
Name=Terminal
Exec=xfce4-terminal
Icon=utilities-terminal
Terminal=false
DESK

cat <<'DESK' > /home/user/Desktop/TaskManager.desktop
[Desktop Entry]
Version=1.0
Type=Application
Name=Task Manager
Exec=xfce4-taskmanager
Icon=utilities-system-monitor
Terminal=false
DESK

cat <<'DESK' > /home/user/Desktop/Audio.desktop
[Desktop Entry]
Version=1.0
Type=Application
Name=Audio Mixer
Exec=pavucontrol
Icon=multimedia-volume-control
Terminal=false
DESK

chmod +x /home/user/Desktop/*.desktop
chown -R user:user /home/user

cat <<'WIFI' > /usr/local/bin/alanabrelek-wifi
#!/usr/bin/env bash
set -euo pipefail

rfkill unblock wifi || true
nmcli radio wifi on || true

if [ "${1:-}" = "" ]; then
  nmcli device wifi rescan || true
  nmcli device wifi list
  echo ""
  echo "Polaczenie: alanabrelek-wifi \"NAZWA_SIECI\" \"HASLO\""
  exit 0
fi

SSID="$1"
PASS="${2:-}"

if [ -n "$PASS" ]; then
  nmcli device wifi connect "$SSID" password "$PASS"
else
  nmcli device wifi connect "$SSID"
fi
WIFI
chmod +x /usr/local/bin/alanabrelek-wifi

cat <<'INST' > /usr/local/bin/alanabrelek-instalator
#!/usr/bin/env bash
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
  echo "sudo alanabrelek-instalator /dev/sdX"
  exit 1
fi

DISK="${1:-}"
if [ -z "$DISK" ] || [ ! -b "$DISK" ]; then
  lsblk -d -o NAME,SIZE,MODEL
  echo "sudo alanabrelek-instalator /dev/sda"
  exit 1
fi

read -r -p "Wpisz TAK, aby zainstalowac Alanabrelek OS na $DISK: " CONFIRM
[ "$CONFIRM" = "TAK" ] || exit 1

parted -s "$DISK" mklabel msdos mkpart primary ext4 1MiB 100% set 1 boot on
sleep 2
PART="${DISK}1"
[ -b "$PART" ] || PART="${DISK}p1"

mkfs.ext4 -F "$PART"
mkdir -p /mnt/target
mount "$PART" /mnt/target

rsync -a --exclude=/proc --exclude=/sys --exclude=/dev --exclude=/run --exclude=/tmp --exclude=/mnt / /mnt/target/
mkdir -p /mnt/target/{proc,sys,dev,run,tmp,mnt}

for d in dev proc sys; do mount --bind "/$d" "/mnt/target/$d"; done
chroot /mnt/target grub-install --target=i386-pc "$DISK" || true
chroot /mnt/target update-grub || true
for d in sys proc dev; do umount -lf "/mnt/target/$d" || true; done

umount /mnt/target
echo "Gotowe: $PART"
INST
chmod +x /usr/local/bin/alanabrelek-instalator

update-initramfs -c -k all

apt-get clean
rm -rf /var/lib/apt/lists/*
EOF

chmod +x "$ROOTFS/tmp/setup-inside.sh"
chroot "$ROOTFS" /tmp/setup-inside.sh
rm -f "$ROOTFS/tmp/setup-inside.sh"

umount -lf "$ROOTFS/run" 2>/dev/null || true
umount -lf "$ROOTFS/sys" 2>/dev/null || true
umount -lf "$ROOTFS/proc" 2>/dev/null || true
umount -lf "$ROOTFS/dev" 2>/dev/null || true
rm -rf "$ROOTFS"/run/*

mksquashfs "$ROOTFS" "$ISO_DIR/live/filesystem.squashfs" -comp xz -e proc sys dev tmp run mnt

cp -L "$ROOTFS"/boot/vmlinuz-* "$ISO_DIR/boot/vmlinuz"
cp -L "$ROOTFS"/boot/initrd.img-* "$ISO_DIR/boot/initrd.img"

cat <<'EOF' > "$ISO_DIR/boot/grub/grub.cfg"
set default=0
set timeout=3

menuentry "Alanabrelek OS" {
    linux /boot/vmlinuz boot=live components
    initrd /boot/initrd.img
}

menuentry "Alanabrelek OS (Debug initramfs)" {
    linux /boot/vmlinuz boot=live components break=bottom
    initrd /boot/initrd.img
}
EOF

grub-mkrescue -o "$OUT_ISO" "$ISO_DIR"
ls -lh "$OUT_ISO"
echo "Udalo sie"
