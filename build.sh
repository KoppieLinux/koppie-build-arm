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
#
# DUA paket, bukan satu:
#   qemu-user-static        -> binary /usr/bin/qemu-aarch64-static
#   qemu-user-static-binfmt -> aturan /proc/sys/fs/binfmt_misc/qemu-aarch64
# Paket pertama saja TIDAK cukup: tanpa yang kedua, kernel gak tahu harus
# nge-delegate eksekusi biner aarch64 ke qemu -> chroot mati dengan
# "exec format error" yang bikin bingung.
echo "==> Checking aarch64 emulation (qemu-user-static + binfmt)..."

_binfmt_ready() {
    ls /proc/sys/fs/binfmt_misc/ 2>/dev/null | grep -q aarch64
}

# Install keduanya sekaligus (--needed, jadi no-op kalau sudah ada).
if [[ ! -x /usr/bin/qemu-aarch64-static ]] || ! _binfmt_ready; then
    echo "    qemu-user-static / binfmt belum lengkap -> install keduanya"
    pacman -S --needed --noconfirm qemu-user-static qemu-user-static-binfmt
fi

# Aturan binfmt yang baru terpasang belum tentu kebaca kernel — systemd-binfmt
# harus daftar ulang. Restart beberapa kali gak masalah (idempoten).
if ! _binfmt_ready; then
    echo "    binfmt aarch64 belum terdaftar -> restart systemd-binfmt"
    systemctl restart systemd-binfmt 2>/dev/null || true
fi

# Kalau masih belum juga: kemungkinan systemd-binfmt belum jalan sama sekali.
# Start dulu (bukan cuma restart), tunggu sebentar, cek lagi.
if ! _binfmt_ready; then
    echo "    systemd-binfmt mungkin belum jalan -> start + tunggu"
    systemctl start systemd-binfmt 2>/dev/null || true
    for _i in 1 2 3 4 5; do
        _binfmt_ready && break
        sleep 1
    done
fi

# Cek keras TERAKHIR. Gagal di sini = jauh lebih murah daripada gagal di
# tengah pacstrap (45 menit hilang).
if ! _binfmt_ready; then
    echo "[ERROR] binfmt aarch64 tidak terdaftar, chroot tidak akan jalan."
    echo ""
    echo "        Debug manual:"
    echo "          pacman -Qq qemu-user-static qemu-user-static-binfmt"
    echo "          sudo systemctl status systemd-binfmt"
    echo "          sudo systemctl restart systemd-binfmt"
    echo "          cat /proc/sys/fs/binfmt_misc/status"
    echo "          # kalau status = disabled:"
    echo "          sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc"
    echo "          sudo systemctl enable --now systemd-binfmt"
    echo ""
    echo "        Solusi terakhir: reboot, lalu jalankan lagi build.sh"
    exit 1
fi
echo "    OK: qemu-aarch64-static + binfmt aarch64 siap"
ls /proc/sys/fs/binfmt_misc/ | grep aarch64 | sed 's/^/      -> /'

# --- ukify (opsional, buat stubble) ------------------------------------------
# mkarchiso memakai ukify buat merge devicetree ke kernel image. Kalau
# absen, dia cuma warning dan device tree tidak di-merge -> boot di
# perangkat tertentu bisa gagal. Jadi pastikan ada.
if ! command -v ukify &>/dev/null; then
    echo "    systemd-ukify belum ada -> install (buat merge devicetree)"
    pacman -S --needed --noconfirm systemd-ukify
fi

# --- Arch Linux Ports keyring (drzee) -----------------------------------------
# Paket aarch64 ditandatangani key "np <key@drzee.net>"
# (9B2C213B21883BB65CE2FB900CF25682E6BA0751). Tanpa key ini di keyring,
# SEMUA paket [forge]/[core]/[extra] gagal verifikasi ->
#   error: <pkg>: signature from "np <key@drzee.net>" is unknown trust
#   error: failed to commit transaction (invalid or corrupted package)
# yang bikin build mati setelah download 800+ paket (buang 45 menit).
#
# Kenapa gak otomatis dari pacman? Chicken-and-egg: paket keyring-nya sendiri
# ditandatangani key drzee yang belum ada -> pacman nolak. Jadi instal MANUAL
# (extract file keyring, lalu populate).
_DRZEE_FP="9B2C213B21883BB65CE2FB900CF25682E6BA0751"
_DRZEE_REPO="https://arch-linux-repo.drzee.net/arch/forge/os/aarch64"

_drzee_key_ok() { pacman-key --list-keys "$_DRZEE_FP" >/dev/null 2>&1; }

if ! _drzee_key_ok; then
    echo "==> Arch Linux Ports keyring belum ada -> install dulu..."
    _kr_tmp="$(mktemp -d)"
    _kr_ok=0

    # Jalur 1 (utama): paket archports-keyring dari repo forge.
    # Versi/filename di-parse dari isi `desc` di forge.db, field %FILENAME%.
    # (Jangan grep nama direktori utk ".pkg.tar.zst" — di .db yang ada cuma
    #  "archports-keyring-<ver>/" + ".../desc", filename aslinya di dalam desc.
    #   Jangan juga grep -A2 '%NAME%' — yang keambil "%BASE%", bukan versi.)
    _forge_db="$_kr_tmp/forge.db"
    if curl -fsSL -m 120 -o "$_forge_db" "$_DRZEE_REPO/forge.db"; then
        _kr_file="$(tar -xOzf "$_forge_db" --wildcards 'archports-keyring-*/desc' 2>/dev/null \
            | awk '/^%FILENAME%$/{getline;print;exit}')"
        if [[ -n "$_kr_file" ]]; then
            echo "    archports-keyring: $_kr_file"
            if curl -fsSL -m 120 \
                -A 'Mozilla/5.0 (X11; Linux x86_64) pacman/7.1.0' \
                -o "$_kr_tmp/kr.pkg.tar.zst" \
                "$_DRZEE_REPO/$_kr_file"; then
                if tar --zstd -xf "$_kr_tmp/kr.pkg.tar.zst" -C "$_kr_tmp" 2>/dev/null; then
                    install -Dm644 "$_kr_tmp/usr/share/pacman/keyrings/archports.gpg" \
                        /usr/share/pacman/keyrings/archports.gpg
                    install -Dm644 "$_kr_tmp/usr/share/pacman/keyrings/archports-trusted" \
                        /usr/share/pacman/keyrings/archports-trusted
                    install -Dm644 "$_kr_tmp/usr/share/pacman/keyrings/archports-revoked" \
                        /usr/share/pacman/keyrings/archports-revoked
                    pacman-key --populate archports >/dev/null 2>&1 && _kr_ok=1
                fi
            fi
        fi
    fi

    # Jalur 2 (fallback): keyserver.
    # PENTING: jangan pakai `gpg --recv-keys` polos — itu nulis ke ~/.gnupg,
    # bukan keyring pacman (/etc/pacman.d/gnupg) -> pacman tetap gak kenal key.
    # Pakai `pacman-key` yang otomatis pakai homedir yang benar.
    if [[ "$_kr_ok" -eq 0 ]] || ! _drzee_key_ok; then
        echo "    fallback: ambil key dari keyserver..."
        if pacman-key --recv-keys "$_DRZEE_FP" >/dev/null 2>&1; then
            pacman-key --lsign-key "$_DRZEE_FP" >/dev/null 2>&1 && _kr_ok=1
        fi
        # Kalau pacman-key gagal (dirmngr/keyserver bermasalah), pakai gpg
        # tapi EKSPLISIT homedir keyring pacman.
        if ! _drzee_key_ok; then
            if gpg --homedir /etc/pacman.d/gnupg --batch --no-tty \
                   --keyserver keyserver.ubuntu.com \
                   --recv-keys "$_DRZEE_FP" >/dev/null 2>&1; then
                pacman-key --lsign-key "$_DRZEE_FP" >/dev/null 2>&1 && _kr_ok=1
            fi
        fi
    fi

    rm -rf "$_kr_tmp"

    if ! _drzee_key_ok; then
        echo "[ERROR] key Arch Linux Ports tidak bisa dipasang."
        echo "        Manual:"
        echo "          curl -fsSL -o /tmp/k.gpg \\"
        echo "            'https://arch-linux-repo.drzee.net/arch/forge/os/aarch64/archports-keyring-<ver>-any.pkg.tar.zst'"
        echo "          # extract usr/share/pacman/keyrings/* ke /usr/share/pacman/keyrings/"
        echo "          sudo pacman-key --populate archports"
        echo "          # ATAU:"
        echo "          sudo pacman-key --recv-keys $_DRZEE_FP"
        echo "          sudo pacman-key --lsign-key $_DRZEE_FP"
        exit 1
    fi
    echo "    OK: key np <key@drzee.net> [full] terpasang"
else
    echo "==> Arch Linux Ports keyring: sudah ada"
fi

echo "==> Cleaning up previous work directory..."
if [[ -d "$WORK_DIR" ]]; then
    rm -rf "$WORK_DIR"
fi

echo "==> Preparing build directories..."
mkdir -p "$OUT_DIR" "$LOG_DIR"

# --- Thermal guard (MacBook Pro 2012) ----------------------------------------
# Mesin ini (i5-3210M, 2012) default-nya nyangkut kipas di RPM minimum
# (2000/6200) walau CPU udah 75C. Beban build = 4 thread peg terus 30-45
# menit -> bisa tembus 105C (crit) -> HARD FREEZE + beep Apple.
# (Sudah kejadian sekali: build mati, restart bip 3x = kode error RAM.)
#
# Jadi: kipas dipaksa tinggi sejak awal, dan ada watchdog suhu di background
# yang MEMATIKAN build kalau mendekati crit. Kipas dikembalikan ke auto di akhir.
_FAN_DIR="$(echo /sys/devices/platform/applesmc.*/fan1_manual 2>/dev/null | head -1)"
_FAN_DIR="$(dirname "$_FAN_DIR")"
_FAN_RPM=5000                       # max 6200; 5000 cukup adem & masih aman
_TEMP_CRIT_C=98                     # crit hardware = 105C; ambil batas lebih awal
_TEMP_WARN_C=90
_THERMAL_PID=""
_FAN_WAS_MANUAL=""

_thermal_restore() {
    if [[ -n "$_FAN_WAS_MANUAL" && -d "$_FAN_DIR" ]]; then
        echo "$_FAN_WAS_MANUAL" > "$_FAN_DIR/fan1_manual" 2>/dev/null || true
        echo "==> Thermal: kipas dikembalikan ke mode auto"
    fi
}
trap _thermal_restore EXIT

if [[ -d "$_FAN_DIR" && -w "$_FAN_DIR/fan1_manual" || -w "$_FAN_DIR/fan1_output" ]]; then
    _FAN_WAS_MANUAL="$(cat "$_FAN_DIR/fan1_manual" 2>/dev/null || echo 0)"
    echo 1 > "$_FAN_DIR/fan1_manual" 2>/dev/null || true
    echo "$_FAN_RPM" > "$_FAN_DIR/fan1_output" 2>/dev/null || true
    sleep 2
    _rpm="$(cat "$_FAN_DIR/fan1_input" 2>/dev/null || echo '?')"
    echo "==> Thermal: kipas dipaksa $_FAN_RPM RPM (skrg: $_rpm)"
else
    echo "==> Thermal: kontrol kipas tidak ditemukan, lanjut tanpa guard"
fi

# Watchdog suhu: jalan di background selama build. Cek tiap 5 detik.
# Kalau >= crit-1 -> matiin build (SIGTERM ke pgid) biar mesin gak freeze.
_thermal_watchdog() {
    local coretemp zone t_c
    while true; do
        t_c=""
        # Utamakan coretemp (per-core), fallback thermal_zone
        for f in /sys/devices/platform/coretemp.*/hwmon/hwmon*/temp*_input; do
            [[ -r "$f" ]] || continue
            local v
            v="$(cat "$f" 2>/dev/null)" || continue
            [[ "$v" =~ ^[0-9]+$ ]] || continue
            if [[ -z "$t_c" || "$v" -gt "$t_c" ]]; then t_c="$v"; fi
        done
        if [[ -z "$t_c" ]]; then
            for z in /sys/class/thermal/thermal_zone*/temp; do
                [[ -r "$z" ]] || continue
                local v
                v="$(cat "$z" 2>/dev/null)" || continue
                [[ "$v" =~ ^[0-9]+$ ]] || continue
                if [[ -z "$t_c" || "$v" -gt "$t_c" ]]; then t_c="$v"; fi
            done
        fi
        [[ -n "$t_c" ]] || { sleep 5; continue; }

        if (( t_c >= _TEMP_CRIT_C * 1000 )); then
            echo ""
            echo "[THERMAL] SUHU KRITIS: $((t_c/1000))C >= ${_TEMP_CRIT_C}C -> mematikan build!"
            echo "[THERMAL] Biar mesin gak freeze. Bersihkan dulu, tunggu dingin, build ulang."
            # Matikan seluruh grup proses build (mkarchiso + pacstrap + qemu)
            kill -TERM -- "-$BUILD_PGID" 2>/dev/null || true
            sleep 10
            kill -KILL -- "-$BUILD_PGID" 2>/dev/null || true
            exit 99
        elif (( t_c >= _TEMP_WARN_C * 1000 )); then
            echo "[thermal] $((t_c/1000))C (warn >= ${_TEMP_WARN_C}C) $(date '+%H:%M:%S')"
            # paksa kipas penuh kalau masih ada headroom
            echo 6200 > "$_FAN_DIR/fan1_output" 2>/dev/null || true
        fi
        sleep 5
    done
}

echo "==> Starting Koppie Linux ARM (aarch64) ISO build..."
echo "    Profile : $SCRIPT_DIR"
echo "    Arch    : aarch64 (di-set di profiledef.sh)"
echo "    Output  : $OUT_DIR"
echo "    Log     : $LOG_FILE"

# pgid sendiri biar watchdog bisa bunuh SEMUA proses build sekaligus
# (mkarchiso -> pacstrap -> qemu-aarch64 -> mkinitcpio). Harus di-set SEBELUM
# build mulai, bukan sesudah — watchdog-nya yang nungguin nilai ini.
BUILD_PGID="$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')"
[[ -n "$BUILD_PGID" ]] || BUILD_PGID="$$"

# Nyalain watchdog suhu di background (ikut mati kalau script ini keluar).
_thermal_watchdog &
_THERMAL_PID=$!

mkarchiso -v \
    -w "$WORK_DIR" \
    -o "$OUT_DIR" \
    "$SCRIPT_DIR" 2>&1 | tee "$LOG_FILE"
BUILD_RC="${PIPESTATUS[0]}"

# Matikan watchdog setelah build selesai
[[ -n "$_THERMAL_PID" ]] && kill "$_THERMAL_PID" 2>/dev/null || true
wait "$_THERMAL_PID" 2>/dev/null || true

if [[ "$BUILD_RC" -ne 0 ]]; then
    echo ""
    echo "[ERROR] mkarchiso gagal (exit $BUILD_RC). Log: $LOG_FILE"
    echo "        Cek akhir log: tail -60 \"$LOG_FILE\""
    chown -R "$REAL_USER":"$REAL_USER" "$OUT_DIR" "$LOG_DIR" 2>/dev/null || true
    exit "$BUILD_RC"
fi

# Fix output ownership back to the regular user
chown -R "$REAL_USER":"$REAL_USER" "$OUT_DIR" "$LOG_DIR"

echo "==> Build complete! ARM ISO saved to: $OUT_DIR"
ls -lh "$OUT_DIR"/*.iso 2>/dev/null || true
