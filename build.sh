#!/usr/bin/env bash
set -euo pipefail

# Build ISO Koppie Linux ARM (aarch64) dari host x86_64.
#
# Kenapa butuh qemu-user-static:
#   pacstrap harus MENJALANKAN binari aarch64 (mkinitcpio, systemd-sysusers,
#   scriptlet hook) di dalam chroot. Host ini x86_64, jadi binari itu butuh
#   emulator + binfmt supaya kernel otomatis nge-delegate ke qemu-aarch64.
#   Tanpa ini chroot mati dengan "exec format error".

# Resolve real user and home directory even if invoked with sudo
REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$REAL_HOME/build"
WORK_DIR="$BUILD_DIR/koppie-arm-work"
OUT_DIR="$BUILD_DIR/iso-arm"
LOG_DIR="$BUILD_DIR/logs"
LOG_FILE="$LOG_DIR/build-arm-$(date +%Y%m%d-%H%M%S).log"

# Check if mkarchiso is installed
if ! command -v mkarchiso &> /dev/null; then
    echo "[ERROR] 'mkarchiso' is not installed. Install it with: sudo pacman -S archiso"
    exit 1
fi

# Escalate privileges automatically if not already root
if [[ "$EUID" -ne 0 ]]; then
    echo "==> Requesting root privileges..."
    exec sudo "$0" "$@"
fi

# --- qemu-user-static + binfmt ------------------------------------------------
# Wajib sebelum pacstrap. Dicek SEBELUM cleanup biar gagal cepat dan jelas.
echo "==> Checking aarch64 emulation (qemu-user-static + binfmt)..."
if [[ ! -x /usr/bin/qemu-aarch64-static ]]; then
    echo "    qemu-aarch64-static belum ada -> install qemu-user-static"
    pacman -S --needed --noconfirm qemu-user-static
fi

# binfmt yang baru diinstall belum tentu kebaca kernel. Tanpa entri aarch64,
# chroot gagal dengan "exec format error" yang bikin bingung.
if ! ls /proc/sys/fs/binfmt_misc/ 2>/dev/null | grep -q aarch64; then
    echo "    binfmt aarch64 belum terdaftar -> restart systemd-binfmt"
    systemctl restart systemd-binfmt 2>/dev/null || true
fi
if ! ls /proc/sys/fs/binfmt_misc/ 2>/dev/null | grep -q aarch64; then
    echo "[ERROR] binfmt aarch64 tidak terdaftar, chroot tidak akan jalan."
    echo "        Jalankan: sudo systemctl restart systemd-binfmt   (atau reboot)"
    exit 1
fi
echo "    OK: qemu-aarch64-static + binfmt aarch64 siap"

# --- ukify (opsional, buat stubble) ------------------------------------------
# mkarchiso memakai ukify buat merge devicetree ke kernel image. Kalau
# absen, dia cuma warning dan device tree tidak di-merge -> boot di
# perangkat tertentu bisa gagal. Jadi pastikan ada.
if ! command -v ukify &>/dev/null; then
    echo "    systemd-ukify belum ada -> install (buat merge devicetree)"
    pacman -S --needed --noconfirm systemd-ukify
fi

echo "==> Cleaning up previous work directory..."
if [[ -d "$WORK_DIR" ]]; then
    rm -rf "$WORK_DIR"
fi

echo "==> Preparing build directories..."
mkdir -p "$OUT_DIR" "$LOG_DIR"

echo "==> Starting Koppie Linux ARM (aarch64) ISO build..."
echo "    Profile : $SCRIPT_DIR"
echo "    Arch    : aarch64 (di-set di profiledef.sh)"
echo "    Output  : $OUT_DIR"
echo "    Log     : $LOG_FILE"

mkarchiso -v \
    -w "$WORK_DIR" \
    -o "$OUT_DIR" \
    "$SCRIPT_DIR" 2>&1 | tee "$LOG_FILE"

# Fix output ownership back to the regular user
chown -R "$REAL_USER":"$REAL_USER" "$OUT_DIR" "$LOG_DIR"

echo "==> Build complete! ARM ISO saved to: $OUT_DIR"
ls -lh "$OUT_DIR"/*.iso 2>/dev/null || true
